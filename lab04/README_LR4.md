# Лабораторная работа №4. Оконные функции и аналитика данных

> [К оглавлению](../README.md) · Предыдущая: [ЛР3](../lab03/README_LR3.md) · Следующая: [ЛР5](../lab05/README_LR5.md)

Работа показывает, как считать рейтинги, доли и нарастающие итоги, не теряя
детальные строки. Для этого используются оконные функции.

## Техническое задание

| № | Пункт ТЗ | Что проверяется | Реализация |
|---:|---|---|---|
| 1 | Подготовить данные для временной аналитики и долей | Заказы распределены по дням, продавцы присутствуют во всех категориях | Три `UPDATE`, контроль 1000 заказов за 120 дней |
| 2 | Применить `ROW_NUMBER`, `RANK`, `DENSE_RANK` | Различие функций на равных значениях и рейтинг внутри категории | Запрос 1.1 на `VALUES`, запрос 1.2 с `WINDOW w` |
| 3 | Найти топ-3 товара в каждой категории | Нумерация в окне и фильтр во внешнем запросе | CTE `ranked_products`, `WHERE price_rank <= 3` |
| 4 | Посчитать нарастающий итог выручки | Накопительная сумма по дням с рамкой `ROWS` | CTE `daily_revenue`, `SUM() OVER` |
| 5 | Посчитать долю продавца в выручке категории | Сумма по разделу на каждой строке продавца | `SUM(revenue) OVER (PARTITION BY category_id)` |
| 6 | Сравнить день с предыдущим и следующим | Сдвиг строк через `LAG` и `LEAD`, защита от деления на ноль | `LAG`, `LEAD`, `NULLIF` |
| 7 | Решить одну задачу двумя способами | Совпадение результатов окна и `GROUP BY` + `JOIN` | Запросы 6.1 и 6.2, по 605 строк |

## Цель

Освоить `OVER`, `PARTITION BY`, `ORDER BY` внутри окна и рамки `ROWS`.
Применить `ROW_NUMBER`, `RANK`, `DENSE_RANK`, агрегаты в роли оконных функций,
а также `LAG` и `LEAD`.

## Зависимости и запуск

Работа использует схему и данные работ 2–3. База — `marketplace`.

```bash
psql -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab04/lab4.sql
```

Команда выполняется из корня репозитория.

Скрипт сначала меняет часть данных, затем выполняет аналитические запросы.

## Подготовка данных

Данные работы 2 не подходили для временной аналитики:

- все заказы имели одинаковый `created_at`;
- `seller_id` совпадал с `category_id`, поэтому доля продавца всегда была 100 %.

Скрипт детерминированно исправляет это тремя `UPDATE`:

```sql
-- Заказы распределены по последним 120 дням
UPDATE orders
SET created_at =
        date_trunc('day', now())
      - ((id % 120) || ' days')::interval
      + ((id % 12) || ' hours')::interval;

-- Оплаченные платежи получают время на 2 часа позже заказа
UPDATE payments AS pay
SET paid_at = o.created_at + interval '2 hours'
FROM orders AS o
WHERE o.id = pay.order_id
  AND pay.status = 'paid';

-- Товары распределены по категориям блоками по 10
UPDATE products
SET category_id = (((id - 1) / 10) % 10) + 1;
```

Контроль выполняет отдельный запрос:

```sql
SELECT
    COUNT(*)                        AS orders_total,
    COUNT(DISTINCT created_at::date) AS distinct_days,
    MIN(created_at)::date           AS first_day,
    MAX(created_at)::date           AS last_day
FROM orders;
```

После подготовки в анализе участвуют **1000 заказов за 120 дней**.
Период — с **2026-07-13** по **2026-11-09**.

## Реализация по пунктам ТЗ

### 1. Рейтинг товаров внутри категории

**Требование.** Присвоить товарам номера и ранги внутри категории по убыванию
цены. Показать различие трёх функций ранжирования.

Набор `VALUES` содержит повторяющиеся значения 100 и 90:

```sql
WITH demo(value) AS (
    VALUES (100), (100), (90), (80)
)
SELECT
    value,
    ROW_NUMBER() OVER (ORDER BY value DESC) AS row_number,
    RANK()       OVER (ORDER BY value DESC) AS rank,
    DENSE_RANK() OVER (ORDER BY value DESC) AS dense_rank
FROM demo
ORDER BY value DESC;
```

**Что происходит.** `ROW_NUMBER` нумерует строки подряд. `RANK` даёт равным
значениям одинаковый ранг и пропускает следующий номер. `DENSE_RANK`
не пропускает номера.

**Результат.** На равных значениях функции расходятся:

| value | `ROW_NUMBER` | `RANK` | `DENSE_RANK` |
|---:|---:|---:|---:|
| 100 | 1 | 1 | 1 |
| 100 | 2 | 1 | 1 |
| 90 | 3 | 3 | 2 |
| 80 | 4 | 4 | 3 |

На реальных товарах цены уникальны, поэтому все три функции совпадают.
Именованное окно `w` задаёт раздел и порядок один раз для трёх вызовов:

```sql
SELECT
    c.name                                              AS category,
    p.title                                             AS product,
    p.price,
    ROW_NUMBER() OVER w                                 AS row_number,
    RANK()       OVER w                                 AS rank,
    DENSE_RANK() OVER w                                 AS dense_rank
FROM products AS p
INNER JOIN categories AS c ON c.id = p.category_id
WHERE p.category_id = 4
WINDOW w AS (PARTITION BY p.category_id ORDER BY p.price DESC)
ORDER BY p.price DESC
LIMIT 20;
```

**Результат.** Запрос возвращает первые 20 строк рейтинга категории
«Смартфоны» (`category_id = 4`). Три колонки рангов содержат одинаковые числа.

### 2. Топ-3 товара в каждой категории

**Требование.** Оставить по три самых дорогих товара в каждой из 10 категорий.

```sql
WITH ranked_products AS (
    SELECT
        c.name AS category_name,
        p.id   AS product_id,
        p.title,
        p.price,
        ROW_NUMBER() OVER (
            PARTITION BY p.category_id
            ORDER BY p.price DESC, p.id
        ) AS price_rank
    FROM products AS p
    INNER JOIN categories AS c ON c.id = p.category_id
)
SELECT
    category_name,
    price_rank,
    product_id,
    title,
    price
FROM ranked_products
WHERE price_rank <= 3
ORDER BY category_name, price_rank;
```

**Что происходит.** `ROW_NUMBER()` нумерует товары внутри категории по убыванию
цены. Сортировка дополнена `p.id`, иначе при равных ценах порядок не определён.
Фильтр `WHERE price_rank <= 3` стоит во внешнем запросе, потому что оконная
функция вычисляется после `WHERE`.

**Результат.** **30 строк** — по три товара в каждой из 10 категорий.

### 3. Нарастающий итог выручки

**Требование.** Посчитать выручку по дням и накопительную сумму с начала
периода. Учитывать только заказы со статусом `paid` или `delivered`.

```sql
WITH daily_revenue AS (
    SELECT
        o.created_at::date                       AS day,
        SUM(oi.quantity * oi.unit_price)         AS day_revenue
    FROM orders AS o
    INNER JOIN order_items AS oi ON oi.order_id = o.id
    WHERE o.status IN ('paid', 'delivered')
    GROUP BY o.created_at::date
)
SELECT
    day,
    day_revenue,
    SUM(day_revenue) OVER (
        ORDER BY day
        ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
    ) AS running_total
FROM daily_revenue
ORDER BY day
LIMIT 30;
```

**Что происходит.** CTE `daily_revenue` сворачивает строки до одного значения
на день. Оконная `SUM` с рамкой `ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT
ROW` складывает все предыдущие дни вместе с текущим.

**Результат.** Ряд начинается 2026-07-14, `running_total` не уменьшается:

| day | day_revenue | running_total |
|---|---:|---:|
| 2026-07-14 | 1 170 986,01 | 1 170 986,01 |
| 2026-07-17 | 1 479 513,68 | 2 650 499,69 |
| 2026-07-19 | 1 163 578,18 | 3 814 077,87 |
| 2026-07-22 | 1 525 709,60 | 5 339 787,47 |
| 2026-07-24 | 1 989 529,08 | 7 329 316,55 |

### 4. Доля продавца в выручке категории

**Требование.** Для каждого продавца показать его выручку, выручку категории
и долю в процентах.

```sql
WITH seller_category_revenue AS (
    SELECT
        c.id                                 AS category_id,
        c.name                               AS category_name,
        s.id                                 AS seller_id,
        s.name                               AS seller_name,
        SUM(oi.quantity * oi.unit_price)     AS revenue
    FROM sellers AS s
    INNER JOIN products    AS p  ON p.seller_id   = s.id
    INNER JOIN categories  AS c  ON c.id          = p.category_id
    INNER JOIN order_items AS oi ON oi.product_id = p.id
    INNER JOIN orders      AS o  ON o.id          = oi.order_id
                                AND o.status IN ('paid', 'delivered')
    GROUP BY c.id, c.name, s.id, s.name
)
```

Основной запрос делит выручку продавца на выручку раздела:

```sql
SELECT
    category_name,
    seller_name,
    revenue,
    SUM(revenue) OVER (PARTITION BY category_id) AS category_revenue,
    ROUND(
        100.0 * revenue
        / SUM(revenue) OVER (PARTITION BY category_id),
        2
    ) AS revenue_share_pct
FROM seller_category_revenue
ORDER BY category_name, revenue DESC;
```

**Что происходит.** CTE `seller_category_revenue` считает выручку по парам
«категория — продавец». Оконная `SUM(revenue) OVER (PARTITION BY category_id)`
повторяет общую выручку категории на каждой строке продавца.

**Результат.** В каждой категории **10 продавцов**, сумма долей — **100 %**.
Фрагмент по категории «Аксессуары»:

| Продавец | Выручка, руб. | Выручка категории | Доля |
|---|---:|---:|---:|
| Продавец 1 | 1 921 066,08 | 9 215 793,91 | 20,85 % |
| Продавец 3 | 1 459 784,84 | 9 215 793,91 | 15,84 % |
| Продавец 6 | 1 262 820,06 | 9 215 793,91 | 13,70 % |
| Продавец 8 | 848 051,97 | 9 215 793,91 | 9,20 % |
| Продавец 2 | 798 663,30 | 9 215 793,91 | 8,67 % |

### 5. Сравнение с предыдущим и следующим днём

**Требование.** Для каждого дня показать выручку предыдущего и следующего дня,
а также абсолютный и процентный прирост.

```sql
WITH daily_revenue AS (
    SELECT
        o.created_at::date               AS day,
        SUM(oi.quantity * oi.unit_price) AS day_revenue
    FROM orders AS o
    INNER JOIN order_items AS oi ON oi.order_id = o.id
    WHERE o.status IN ('paid', 'delivered')
    GROUP BY o.created_at::date
)
SELECT
    day,
    day_revenue,
    LAG(day_revenue)  OVER (ORDER BY day) AS prev_day_revenue,
    LEAD(day_revenue) OVER (ORDER BY day) AS next_day_revenue,
    day_revenue - LAG(day_revenue) OVER (ORDER BY day) AS growth_abs,
    ROUND(
        100.0 * (day_revenue - LAG(day_revenue) OVER (ORDER BY day))
        / NULLIF(LAG(day_revenue) OVER (ORDER BY day), 0),
        2
    ) AS growth_pct
FROM daily_revenue
ORDER BY day
LIMIT 30;
```

**Что происходит.** `LAG` читает выручку предыдущего дня, `LEAD` — следующего.
Разность с текущим днём даёт `growth_abs`. Деление на `NULLIF(..., 0)`
защищает от деления на ноль.

**Результат.** В ряду **120 дней**. Запрос с `LIMIT 30` показывает первые
30 строк. В первой строке `prev_day_revenue`, `growth_abs` и `growth_pct`
равны `NULL`: предыдущего дня нет.

### 6. Одна задача двумя способами

**Требование.** Найти товары дороже средней цены своей категории двумя
способами: оконной функцией и через `GROUP BY` + `JOIN`.

```sql
-- 6.1. Способ 1 — оконная функция AVG() OVER (PARTITION BY).
SELECT *
FROM (
    SELECT
        c.name AS category_name,
        p.title,
        p.price,
        ROUND(AVG(p.price) OVER (PARTITION BY p.category_id), 2) AS avg_category_price,
        ROUND(p.price - AVG(p.price) OVER (PARTITION BY p.category_id), 2) AS diff
    FROM products AS p
    INNER JOIN categories AS c ON c.id = p.category_id
) AS t
WHERE price > avg_category_price
ORDER BY category_name, price DESC
LIMIT 20;
```

Второй способ решает ту же задачу через группировку:

```sql
-- 6.2. Способ 2 — группировка и соединение с подзапросом.
SELECT
    c.name AS category_name,
    p.title,
    p.price,
    ROUND(avg_p.avg_price, 2) AS avg_category_price,
    ROUND(p.price - avg_p.avg_price, 2) AS diff
FROM products AS p
INNER JOIN categories AS c ON c.id = p.category_id
INNER JOIN (
    SELECT category_id, AVG(price) AS avg_price
    FROM products
    GROUP BY category_id
) AS avg_p ON avg_p.category_id = p.category_id
WHERE p.price > avg_p.avg_price
ORDER BY c.name, p.price DESC
LIMIT 20;
```

**Что происходит.** В первом способе `AVG(price) OVER (PARTITION BY
category_id)` считает среднее на лету, детальные строки сохраняются. Во втором
способе подзапрос считает средние по категориям, затем соединение возвращает
эти средние в строки товаров.

**Результат.** Полный набор без `LIMIT` содержит **605 строк** в каждом способе,
то есть **605 = 605**. В скрипте стоит `LIMIT 20`, поэтому на экран выводятся
первые 20 строк. Оконный вариант короче: не нужен отдельный агрегирующий
подзапрос и повторное соединение.

## Результаты

| Проверка | Результат |
|---|---|
| Заказы / дни | 1000 / 120 |
| Период | 2026-07-13 … 2026-11-09 |
| Топ-3 по 10 категориям | 30 строк |
| Доля продавцов в категории | 10 продавцов, сумма 100 % |
| Сравнение двух способов | 605 = 605 строк |
| Различие рангов | показано на равных значениях |

## Проверка

```bash
psql -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab04/lab4.sql
```

Ожидается:

- 1000 заказов за 120 дней;
- 30 строк в топ-3 по категориям;
- монотонно возрастающий `running_total`;
- сумма долей продавцов в каждой категории — 100 %;
- полный результат обоих вариантов запроса из задания 6 — 605 строк
  (в скрипте стоит `LIMIT 20`).

## Ограничения

- Подготовительные `UPDATE` меняют данные. Они не меняют структуру и ограничения,
  но влияют на результаты работ 3 и 5, если запускать их повторно.
- `now()` входит в расчёт дат. Поэтому конкретные даты зависят от дня запуска.
- `ROW_NUMBER` в топ-3 требует дополнительной сортировки по `p.id`.
  Без неё при равных ценах порядок не определён.
- Явная рамка `ROWS` нужна для предсказуемого нарастающего итога.
- Запросы с `LIMIT 30` показывают только первые 30 строк. Полный ряд длиннее.
- Оконные функции не заменяют `GROUP BY`. Они дополняют детальные строки
  агрегатами.

## Файлы

- `lab4.sql` — подготовка данных и аналитические запросы.
- [`../PR_LR4.md`](../PR_LR4.md) — отчёт с полными текстами запросов и результатами.
- [`../lab03/README_LR3.md`](../lab03/README_LR3.md) — предыдущая работа, CTE и представления.
- [`../lab05/README_LR5.md`](../lab05/README_LR5.md) — следующая работа, транзакции, PL/pgSQL и триггеры.
- [`../README.md`](../README.md) — оглавление курса.
