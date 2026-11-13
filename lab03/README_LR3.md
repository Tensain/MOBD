# Лабораторная работа №3. Соединения, агрегация, подзапросы, CTE и представления

> [К оглавлению](../README.md) · Предыдущая: [ЛР2](../lab02/README_LR2.md) · Следующая: [ЛР4](../lab04/README_LR4.md)

Третья работа превращает набор таблиц в прикладные отчёты: соединяет таблицы,
считает агрегаты и строит дерево категорий. Каждый пункт ТЗ показан запросом
из `lab3.sql` и результатом из [`../PR_LR3.md`](../PR_LR3.md).

## Техническое задание

| № | Пункт ТЗ | Что проверяется | Реализация |
|---:|---|---|---|
| 1 | `INNER JOIN` не менее трёх таблиц | товары с категорией, продавцом и остатком | раздел 1, задание 1 |
| 2 | `LEFT JOIN` и строки без соответствий | товары, у которых нет отзывов | раздел 2, задание 2 |
| 3 | `GROUP BY` с агрегатами | число товаров и статистика цен по категориям | раздел 3, задание 3 |
| 4 | `HAVING` | продавцы с выручкой выше 1 млн | раздел 4, задание 4 |
| 5 | Скалярный подзапрос | товары дороже средней цены | раздел 5, запрос 5.1 |
| 6 | Подзапрос с `IN` | продавцы с товарами в двух категориях | раздел 5, запрос 5.2 |
| 7 | Коррелированный `EXISTS` | категории с товаром дешевле 5000 руб. | раздел 5, запрос 5.3 |
| 8 | Обычный CTE | топ-5 продавцов по выручке и оценке | раздел 6, запрос 6.1 |
| 9 | Рекурсивный CTE | дерево категорий с путём и уровнем | раздел 6, запрос 6.2 |
| 10 | Три представления | `v_category_stats`, `v_seller_revenue`, `v_products_without_reviews` | раздел 7, задание 7 |
| 11 | Проверка представления прямым расчётом | колонка `check` со значением `OK` | раздел 7, контрольный запрос |

## Цель

Освоить `INNER JOIN` и `LEFT JOIN`, группировку с `GROUP BY` и `HAVING`,
три вида подзапросов, обычный и рекурсивный CTE, а также представления
для типовых отчётов.

## Зависимости и запуск

Работа использует схему и данные работы 2. База — `marketplace`.

```bash
psql -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab03/lab3.sql
```

Команда выполняется из корня репозитория.

Скрипт не создаёт данные. Он выполняет запросы и создаёт три представления.

## Реализация по пунктам ТЗ

Скрипт `lab3.sql` состоит из семи блоков. Номера разделов ниже совпадают
с номерами заданий в скрипте.

### 1. INNER JOIN четырёх таблиц

**Требование.** Соединить не менее трёх таблиц и вернуть активные товары
с категорией, продавцом и остатком.

```sql
SELECT
    p.id            AS product_id,
    p.title         AS product_title,
    p.price         AS product_price,
    c.name          AS category_name,
    s.name          AS seller_name,
    st.quantity     AS stock_quantity
FROM products AS p
INNER JOIN categories AS c ON c.id = p.category_id
INNER JOIN sellers    AS s ON s.id = p.seller_id
INNER JOIN stock      AS st ON st.product_id = p.id
WHERE p.is_active
ORDER BY p.id
LIMIT 15;
```

**Что происходит.** `INNER JOIN` оставляет только строки, у которых есть пара
во всех четырёх таблицах. Условие `WHERE p.is_active` убирает снятые с продажи
товары.

**Результат.** Запрос возвращает 15 строк. Первая строка — товар 1 «Книга 1»
за 5 727,91 руб., категория «Электроника», продавец 1, остаток 73.

### 2. LEFT JOIN: товары без отзывов

**Требование.** Найти строки левой таблицы, для которых нет соответствий
в связанной таблице.

```sql
SELECT
    p.id        AS product_id,
    p.title     AS product_title,
    p.price     AS product_price,
    r.review_count,
    r.avg_score
FROM products AS p
LEFT JOIN (
    SELECT
        product_id,
        COUNT(*)            AS review_count,
        ROUND(AVG(score), 2) AS avg_score
    FROM reviews
    GROUP BY product_id
) AS r ON r.product_id = p.id
WHERE r.product_id IS NULL          -- оставляем только товары БЕЗ отзывов
ORDER BY p.id
LIMIT 15;
```

**Что происходит.** Подзапрос считает число отзывов и среднюю оценку по каждому
товару. `LEFT JOIN` сохраняет все товары, а у товаров без отзывов поля
подзапроса равны `NULL`. Условие `WHERE r.product_id IS NULL` оставляет только их.

**Результат.** **700 товаров без отзывов** из 1200, то есть **58,3 %**
ассортимента. По каждому продавцу — по 70 таких товаров.

### 3. Агрегация по категориям

**Требование.** Сгруппировать товары по категориям и посчитать количество,
среднюю, минимальную и максимальную цену.

```sql
SELECT
    c.id                AS category_id,
    c.name              AS category_name,
    COUNT(p.id)         AS product_count,
    ROUND(AVG(p.price), 2) AS avg_price,
    MIN(p.price)        AS min_price,
    MAX(p.price)        AS max_price
FROM categories AS c
LEFT JOIN products AS p ON p.category_id = c.id
GROUP BY c.id, c.name
ORDER BY avg_price DESC;
```

**Что происходит.** `GROUP BY` собирает строки в группы по категории, агрегаты
считаются внутри каждой группы. `LEFT JOIN` сохраняет категории без товаров:
для них `COUNT(p.id)` вернёт 0.

**Результат.** **10 категорий по 120 товаров**. Средняя цена по витрине —
**25 231,81 руб.**, по категориям — от **24 203,28 руб.** («Аксессуары»)
до **27 075,59 руб.** («Ноутбуки»).

### 4. HAVING: продавцы с выручкой выше 1 млн

**Требование.** Отфильтровать группы после агрегации: оставить продавцов,
у которых выручка по оплаченным заказам выше 1 000 000 руб.

```sql
SELECT
    s.id            AS seller_id,
    s.name          AS seller_name,
    COUNT(DISTINCT o.id)                  AS orders_count,
    SUM(oi.quantity * oi.unit_price)      AS revenue
FROM sellers AS s
INNER JOIN products    AS p  ON p.seller_id  = s.id
INNER JOIN order_items AS oi ON oi.product_id = p.id
INNER JOIN orders      AS o  ON o.id = oi.order_id
                          AND o.status IN ('paid', 'delivered')
GROUP BY s.id, s.name
HAVING SUM(oi.quantity * oi.unit_price) > 1000000
ORDER BY revenue DESC;
```

**Что происходит.** `WHERE` здесь не используется: статус заказа проверяется
в условии соединения. `HAVING` применяется уже к готовым группам и сравнивает
сумму с порогом.

**Результат.** Порог превышают все **10 продавцов**. Лидер — продавец 1:
**16 484 247,40 руб.** за 200 заказов.

### 5. Подзапросы

**Требование.** Показать три вида подзапросов: скалярный, с `IN`
и коррелированный с `EXISTS`.

```sql
-- 5.1. Скалярный подзапрос: товары дороже средней цены витрины
SELECT
    p.id,
    p.title,
    p.price,
    (SELECT ROUND(AVG(p2.price), 2) FROM products AS p2) AS avg_market_price
FROM products AS p
WHERE p.price > (SELECT AVG(p2.price) FROM products AS p2)
ORDER BY p.price DESC
LIMIT 15;
```

```sql
-- 5.2. Подзапрос с IN: продавцы с товарами в «Смартфонах» или «Ноутбуках»
SELECT
    s.id,
    s.name
FROM sellers AS s
WHERE s.id IN (
    SELECT p.seller_id
    FROM products AS p
    WHERE p.category_id IN (
        SELECT c.id
        FROM categories AS c
        WHERE c.name IN ('Смартфоны', 'Ноутбуки')
    )
)
ORDER BY s.id;
```

```sql
-- 5.3. Коррелированный подзапрос с EXISTS
SELECT
    c.id,
    c.name
FROM categories AS c
WHERE EXISTS (
    SELECT 1
    FROM products AS p
    WHERE p.category_id = c.id
      AND p.price < 5000
)
ORDER BY c.id;
```

**Что происходит.** Скалярный подзапрос возвращает одно значение — среднюю цену.
Подзапрос с `IN` сравнивает идентификатор продавца со списком. Коррелированный
`EXISTS` зависит от текущей строки `c` и проверяет наличие хотя бы одного
дешёвого товара в категории.

**Результат.** Средняя цена по витрине — **25 231,81 руб.** Самый дорогой
товар — «Книга 925» за **49 966,88 руб.** Дополнительный `NOT EXISTS`
по пользователям возвращает пустой результат: все 100 пользователей оставили
хотя бы один отзыв.

### 6. CTE

**Требование.** Построить обычный CTE для отчёта и рекурсивный CTE для обхода
дерева категорий.

Обычный CTE разделяет расчёт на два шага: выручка продавца и средняя оценка
его товаров.

```sql
WITH seller_revenue AS (            -- шаг 1: выручка по продавцам
    SELECT p.seller_id,
           SUM(oi.quantity * oi.unit_price) AS revenue,
           COUNT(*)                         AS sold_positions
    FROM order_items AS oi
    INNER JOIN products AS p ON p.id = oi.product_id
    GROUP BY p.seller_id
),
seller_rating AS (                  -- шаг 2: средняя оценка товаров
    SELECT p.seller_id,
           ROUND(AVG(r.score), 2) AS avg_review_score,
           COUNT(r.id)            AS review_count
    FROM reviews AS r
    INNER JOIN products AS p ON p.id = r.product_id
    GROUP BY p.seller_id
)
SELECT s.id AS seller_id, s.name AS seller_name,
       sr.revenue, sr.sold_positions,
       COALESCE(st.avg_review_score, 0) AS avg_review_score,
       COALESCE(st.review_count, 0)     AS review_count
FROM seller_revenue AS sr
INNER JOIN sellers AS s ON s.id = sr.seller_id
LEFT  JOIN seller_rating AS st ON st.seller_id = s.id
ORDER BY sr.revenue DESC
LIMIT 5;
```

Рекурсивный CTE строит дерево: базовый случай выбирает корневые категории,
рекурсивный шаг присоединяет дочерние строки через `UNION ALL`.

```sql
WITH RECURSIVE category_tree AS (
    -- базовый случай: корневые категории
    SELECT c.id, c.name, c.parent_id,
           1                          AS level,
           c.name::TEXT               AS full_path
    FROM categories AS c
    WHERE c.parent_id IS NULL

    UNION ALL

    -- рекурсивный шаг: дочерние категории
    SELECT child.id, child.name, child.parent_id,
           parent.level + 1,
           parent.full_path || ' / ' || child.name
    FROM categories AS child
    INNER JOIN category_tree AS parent
            ON child.parent_id = parent.id
)
SELECT id, level,
       repeat('    ', level - 1) || full_path AS tree,
       (SELECT COUNT(*) FROM products AS p
        WHERE p.category_id = category_tree.id) AS product_count
FROM category_tree
ORDER BY full_path;
```

**Что происходит.** Первый запрос соединяет два независимых CTE с таблицей
`sellers`; `LEFT JOIN` сохраняет продавцов без отзывов, а `COALESCE` заменяет
`NULL` нулём. Второй запрос наращивает `level` и `full_path` на каждом шаге
рекурсии.

**Результат.** Топ-5 по выручке:

| Место | Продавец | Выручка, руб. | Позиций | Средняя оценка |
|---:|---|---:|---:|---:|
| 1 | Продавец 1 | 23 487 818,56 | 302 | 2,00 |
| 2 | Продавец 3 | 23 211 562,52 | — | 4,00 |
| 3 | Продавец 9 | 22 258 311,32 | — | 5,00 |
| 4 | Продавец 7 | 22 117 611,80 | — | 3,00 |
| 5 | Продавец 5 | 19 542 372,10 | — | 1,00 |

Дерево содержит **10 категорий**: 5 корневых и 5 дочерних, по 120 товаров
в каждой.

### 7. Представления

**Требование.** Создать три представления для типовых отчётов и проверить
одно из них прямым расчётом.

| Представление | Назначение |
|---|---|
| `v_category_stats` | количество товаров и статистика цен по категориям |
| `v_seller_revenue` | выручка продавца только по доставленным заказам |
| `v_products_without_reviews` | товары без отзывов |

```sql
CREATE VIEW v_seller_revenue AS
SELECT
    s.id                                AS seller_id,
    s.name                              AS seller_name,
    COUNT(DISTINCT o.id)                AS delivered_orders_count,
    COALESCE(SUM(CASE WHEN o.id IS NOT NULL
                      THEN oi.quantity * oi.unit_price ELSE 0 END), 0) AS total_revenue,
    COUNT(DISTINCT CASE WHEN o.id IS NOT NULL THEN p.id END) AS products_in_delivered_orders
FROM sellers AS s
LEFT JOIN products    AS p  ON p.seller_id = s.id
LEFT JOIN order_items AS oi ON oi.product_id = p.id
LEFT JOIN orders      AS o  ON o.id = oi.order_id
                          AND o.status = 'delivered'
GROUP BY s.id, s.name;
```

**Что происходит.** Условие `o.status = 'delivered'` стоит в `ON` у `LEFT JOIN`
и само по себе не удаляет позиции. Поэтому сумма считается через `CASE`:
в неё попадают только строки, где заказ действительно найден. `COALESCE`
возвращает 0, если доставленных заказов нет.

Проверка сравнивает `v_seller_revenue.total_revenue` с прямым расчётом
по каждому продавцу:

```sql
WITH direct AS (
    SELECT
        p.seller_id,
        COALESCE(SUM(CASE WHEN o.id IS NOT NULL
                          THEN oi.quantity * oi.unit_price ELSE 0 END), 0) AS revenue
    FROM products AS p
    LEFT JOIN order_items AS oi ON oi.product_id = p.id
    LEFT JOIN orders AS o       ON o.id = oi.order_id
                               AND o.status = 'delivered'
    GROUP BY p.seller_id
)
SELECT
    s.name                        AS seller_name,
    d.revenue                     AS direct_calc,
    v.total_revenue               AS view_value,
    CASE WHEN d.revenue = v.total_revenue
         THEN 'OK' ELSE 'MISMATCH' END AS check
FROM direct AS d
INNER JOIN sellers AS s          ON s.id = d.seller_id
INNER JOIN v_seller_revenue AS v ON v.seller_id = d.seller_id
ORDER BY d.revenue DESC;
```

**Результат.** Продавец 1 — **8 174 942,30 руб.** (100 доставленных заказов,
40 товаров). Продавец 9 — **7 992 125,14 руб.**, продавец 7 — **7 159 814,10 руб.**
У продавцов 3, 5, 8 и 10 доставленных заказов нет, поэтому выручка равна 0.
Контрольный запрос возвращает **10 строк `OK`**.

## Результаты

| Проверка | Результат |
|---|---|
| Товары без отзывов | 700 из 1200 (58,3 %) |
| Категорий и товаров | 10 категорий по 120 товаров |
| Средняя цена витрины | 25 231,81 руб. |
| Лидер по оплаченной выручке | Продавец 1 — 16 484 247,40 руб. |
| Лидер по доставленной выручке | Продавец 1 — 8 174 942,30 руб. |
| Проверка представления | 10 строк `OK` |

## Проверка

Контрольный запрос из раздела 7 сравнивает `v_seller_revenue.total_revenue`
с прямым расчётом по каждому продавцу. Ожидается 10 строк со значением `OK`.

Дополнительно проверяются:

| Что проверяется | Ожидаемое значение |
|---|---|
| Число товаров без отзывов | 700 |
| Доля товаров без отзывов | 58,3 % |
| Число категорий | 10 |
| Товаров в категории | 120 |
| Средняя цена витрины | 25 231,81 руб. |
| Продавцов с выручкой выше 1 млн | 10 |
| Строк `OK` в контрольном запросе | 10 |

## Ограничения

- Представления не материализованы. Они пересчитываются при каждом обращении.
  В работе 7 для одной витрины добавлено материализованное представление.
- `v_seller_revenue` считает только доставленные заказы. Для выручки по всем
  оплаченным заказам нужен отдельный запрос с `status IN ('paid', 'delivered')`.
- Рекурсивный CTE не защищён от циклов. Для текущего дерева из двух уровней
  этого достаточно.
- Числа зависят от состояния данных. Работа 4 меняет даты заказов и распределение
  товаров по категориям. Если запустить `lab3.sql` после
  [`../lab04/lab4.sql`](../lab04/lab4.sql), часть результатов изменится.
- `NOT EXISTS` по пользователям возвращает пустой результат: все 100 пользователей
  имеют отзывы.

## Файлы

- `lab3.sql` — запросы и три представления.
- [`../PR_LR3.md`](../PR_LR3.md) — отчёт с результатами и контрольными вопросами.
- [`../lab02/README_LR2.md`](../lab02/README_LR2.md) — предыдущая работа, схема и данные.
- [`../lab04/README_LR4.md`](../lab04/README_LR4.md) — следующая работа, оконные функции.
- [`../README.md`](../README.md) — оглавление дисциплины.
