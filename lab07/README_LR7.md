# Лабораторная работа №7. Итоговый проект

> [К оглавлению](../README.md) · Предыдущая: [ЛР6](../lab06/README_LR6.md)

Седьмая работа собирает все предыдущие темы в один воспроизводимый скрипт.
Скрипт создаёт базу маркетплейса с нуля и сам проверяет свою целостность.

## Техническое задание

| № | Пункт ТЗ | Что проверяется | Реализация |
|---:|---|---|---|
| 1 | Один воспроизводимый скрипт для пустой базы | Скрипт создаёт все объекты одной командой | `lab07/lab7.sql`, база `marketplace_final` |
| 2 | Схема в 3НФ, 14 таблиц и 53 ограничения | Нормализация, ключи, `CHECK` | Раздел 1 скрипта, раздел 1 ниже |
| 3 | Согласованные данные | Суммы, ссылки, статусы, остатки | Раздел 2 скрипта, 1002 заказа и 3003 позиции |
| 4 | Представления и материализованное представление | Четыре представления, `REFRESH ... CONCURRENTLY` | Раздел 4 скрипта, `mv_category_sales` |
| 5 | Серверная логика | `place_order`, `seller_revenue`, два триггера | Раздел 3 скрипта |
| 6 | JSONB и индексы | `products.attributes`, пять индексов, `EXPLAIN` | Раздел 5 скрипта |
| 7 | Аналитические запросы | 14 групп запросов, окна, CTE, доли | Раздел 6 скрипта |
| 8 | Контроль целостности | `rating_mismatches = 0`, словарь данных | Раздел 8 скрипта |
| 9 | Повторный запуск без ручной очистки | `DROP` в начале скрипта | Раздел 0 скрипта |

## Цель

Получить артефакт, который:

- не зависит от предыдущего состояния базы;
- выполняется одной командой на пустой базе;
- содержит структуру, данные, отчёты, серверную логику и оптимизацию;
- позволяет проверить целостность и воспроизводимость.

## Запуск

Работа запускается в отдельной пустой базе.

```bash
createdb marketplace_final
psql -U postgres -d marketplace_final -v ON_ERROR_STOP=1 -f lab07/lab7.sql
```

Команда выполняется из корня репозитория.

`ON_ERROR_STOP=1` останавливает скрипт при первой ошибке.

Скрипт идемпотентен: в начале удаляются представления, таблицы и функции
в порядке зависимостей. Повторный запуск не требует ручной очистки.

## Как устроен скрипт

| Раздел | Содержание |
|---:|---|
| 0 | Полная очистка объектов |
| 1 | Схема данных в 3НФ, 14 таблиц |
| 2 | Наполнение согласованными данными |
| 3 | Функции и триггеры |
| 4 | Четыре представления |
| 5 | Индексы и планы выполнения |
| 6 | 14 групп аналитических запросов |
| 7 | Демонстрация транзакций и серверной логики |
| 8 | Контроль целостности и словарь данных |

Порядок шагов: `DROP` → схема → данные → функции и триггеры → представления →
индексы → аналитика → контроль.

Очистка идёт от зависимых объектов к базовым, поэтому повторный запуск
не требует ручной очистки:

```sql
DROP MATERIALIZED VIEW IF EXISTS mv_category_sales CASCADE;
DROP VIEW IF EXISTS v_category_stats CASCADE;
DROP VIEW IF EXISTS v_seller_revenue CASCADE;
DROP VIEW IF EXISTS v_products_without_reviews CASCADE;

DROP TABLE IF EXISTS product_price_audit CASCADE;
DROP TABLE IF EXISTS deliveries CASCADE;
DROP TABLE IF EXISTS reviews CASCADE;
DROP TABLE IF EXISTS payments CASCADE;
DROP TABLE IF EXISTS order_items CASCADE;
DROP TABLE IF EXISTS orders CASCADE;
DROP TABLE IF EXISTS cart_items CASCADE;
DROP TABLE IF EXISTS carts CASCADE;
DROP TABLE IF EXISTS stock CASCADE;
DROP TABLE IF EXISTS products CASCADE;
DROP TABLE IF EXISTS categories CASCADE;
DROP TABLE IF EXISTS sellers CASCADE;
DROP TABLE IF EXISTS addresses CASCADE;
DROP TABLE IF EXISTS users CASCADE;

DROP FUNCTION IF EXISTS place_order(BIGINT, BIGINT, BIGINT[], INTEGER[]) CASCADE;
DROP FUNCTION IF EXISTS seller_revenue(BIGINT, DATE, DATE) CASCADE;
DROP FUNCTION IF EXISTS log_product_price_change() CASCADE;
DROP FUNCTION IF EXISTS refresh_product_rating() CASCADE;
```

## Схема данных

| Таблица | Назначение | Ключ |
|---|---|---|
| `users` | Пользователи | `id` |
| `sellers` | Продавцы, 1:1 с владельцем | `id`, `owner_user_id UNIQUE` |
| `categories` | Категории, иерархия | `id`, `parent_id` |
| `products` | Товары, рейтинг, JSONB | `id` |
| `stock` | Остатки, 1:1 с товаром | `product_id` |
| `carts` | Корзины | `id` |
| `cart_items` | Позиции корзин, M:N | `(cart_id, product_id)` |
| `addresses` | Адреса | `id` |
| `orders` | Заказы | `id` |
| `order_items` | Позиции заказов, M:N | `(order_id, product_id)` |
| `payments` | Платежи, 1:1 с заказом | `id`, `order_id UNIQUE` |
| `reviews` | Отзывы, 1 на пару | `id`, `UNIQUE(user_id, product_id)` |
| `deliveries` | Доставки, 1:1 с заказом | `id`, `order_id UNIQUE` |
| `product_price_audit` | Журнал изменения цен | `id` |

Схема соответствует 1НФ, 2НФ и 3НФ. Связи M:N реализованы ассоциативными
таблицами, иерархия категорий — самоссылкой `parent_id`.

Денормализация точечная:

- `products.rating` — средний рейтинг, который часто читается с карточкой товара;
- `products.attributes JSONB` — характеристики, различающиеся по категориям.

### Ограничения

| Тип | Количество |
|---|---:|
| `PRIMARY KEY` | 14 |
| `FOREIGN KEY` | 19 |
| `UNIQUE` | 8 |
| `CHECK` | 12 |
| **Итого именованных** | **53** |

Основные проверки: `price > 0`, `rating BETWEEN 0 AND 5`, `quantity >= 0`,
`score BETWEEN 1 AND 5`, допустимые статусы заказов, платежей, доставок и корзин.

## Реализация по пунктам ТЗ

### 1. Схема и ограничения

**Требование.** Создать 14 таблиц в 3НФ с 53 именованными ограничениями.

```sql
CREATE TABLE products (
    id          BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    seller_id   BIGINT NOT NULL,
    category_id BIGINT NOT NULL,
    title       TEXT NOT NULL,
    description TEXT,
    price       NUMERIC(12,2) NOT NULL,
    is_active   BOOLEAN NOT NULL DEFAULT TRUE,
    rating      NUMERIC(3,2) NOT NULL DEFAULT 0,
    attributes  JSONB,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT fk_products_seller
        FOREIGN KEY (seller_id) REFERENCES sellers(id)
        ON DELETE RESTRICT ON UPDATE CASCADE,
    CONSTRAINT fk_products_category
        FOREIGN KEY (category_id) REFERENCES categories(id)
        ON DELETE RESTRICT ON UPDATE CASCADE,
    CONSTRAINT chk_products_price CHECK (price > 0),
    CONSTRAINT chk_products_rating CHECK (rating BETWEEN 0 AND 5)
);
```

**Что происходит.** Таблица `products` хранит ссылки на продавца и категорию.
Два `CHECK` не пропускают нулевую цену и рейтинг вне диапазона 0–5.
`ON DELETE RESTRICT` защищает товар от удаления вместе с продавцом.

**Результат.** 14 таблиц, 53 именованных ограничения: 14 `PRIMARY KEY`,
19 `FOREIGN KEY`, 8 `UNIQUE`, 12 `CHECK`.

### 2. Данные

**Требование.** Наполнить таблицы согласованными данными без ручных вставок.

```sql
INSERT INTO orders (user_id, address_id, status, created_at)
SELECT
    ((g - 1) % 100) + 1,
    ((g - 1) % 100) + 1,
    CASE WHEN g % 5 = 0 THEN 'delivered'
         WHEN g % 5 = 1 THEN 'shipped'
         WHEN g % 5 = 2 THEN 'processing'
         WHEN g % 5 = 3 THEN 'paid'
         ELSE 'new' END,
    date_trunc('day', now())
        - ((g % 120) || ' days')::interval
        + ((g % 12) || ' hours')::interval
FROM generate_series(1, 1000) AS g;
```

**Что происходит.** `INSERT ... SELECT` строит 1000 заказов из
`generate_series`. Пользователь и адрес берутся по одному правилу, статус —
по остатку от деления, дата распределена по 120 дням.

**Результат.** После демонстраций в базе 1002 заказа, 3003 позиции, 500 отзывов.
Платежи равны сумме позиций, доставки созданы по одной на заказ.

### 3. Представления

**Требование.** Дать готовые отчёты и материализованную витрину продаж.

```sql
CREATE MATERIALIZED VIEW mv_category_sales AS
SELECT
    c.id AS category_id,
    c.name AS category_name,
    COUNT(DISTINCT p.id) AS product_count,
    COUNT(DISTINCT o.id) AS orders_count,
    COALESCE(SUM(CASE WHEN o.id IS NOT NULL
                      THEN oi.quantity * oi.unit_price ELSE 0 END), 0) AS revenue
FROM categories AS c
LEFT JOIN products    AS p  ON p.category_id = c.id
LEFT JOIN order_items AS oi ON oi.product_id = p.id
LEFT JOIN orders      AS o  ON o.id = oi.order_id
                            AND o.status IN ('paid', 'delivered')
GROUP BY c.id, c.name;
```

**Что происходит.** Витрина заранее считает число товаров, число заказов
и выручку по каждой категории. Условие по статусу стоит в `ON`, поэтому
`CASE WHEN o.id IS NOT NULL` не даёт учесть отменённые заказы.

**Результат.** Всего 4 представления, включая `mv_category_sales`:
`v_category_stats`, `v_seller_revenue`, `v_products_without_reviews`.
Уникальный индекс `uq_mv_category_sales_category` разрешает
`REFRESH MATERIALIZED VIEW CONCURRENTLY`.

### 4. Серверная логика

**Требование.** Оформить заказ атомарно, посчитать выручку за период
и поддержать рейтинг товара триггером.

#### `place_order`

```sql
    FOR v_i IN 1..v_items LOOP
        v_product := p_product_ids[v_i];
        v_qty     := p_quantities[v_i];
        IF v_qty IS NULL OR v_qty <= 0 THEN
            RAISE EXCEPTION 'Некорректное количество для товара %: %', v_product, v_qty;
        END IF;
        SELECT price INTO v_price
        FROM products WHERE id = v_product AND is_active;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Товар % не найден или неактивен', v_product;
        END IF;
        SELECT quantity INTO v_stock
        FROM stock WHERE product_id = v_product FOR UPDATE;
        IF NOT FOUND THEN
            v_stock := 0;
        END IF;
        IF v_stock < v_qty THEN
            RAISE EXCEPTION 'Недостаточно товара % на складе: доступно %, запрошено %',
                v_product, v_stock, v_qty;
        END IF;
    END LOOP;

    INSERT INTO orders (user_id, address_id, status)
    VALUES (p_user_id, p_address_id, 'new')
    RETURNING id INTO v_order_id;
```

**Что происходит.** `place_order` проверяет товар, активность и остаток,
блокирует строку склада через `FOR UPDATE` и только потом создаёт заказ.
Исключение откатывает всю транзакцию, частичных изменений нет.

**Результат.** Вызов `place_order(1, 1, ARRAY[1, 2], ARRAY[2, 3])` создаёт
заказ **1002**. Остатки товаров 1 и 2 уменьшились на 2 и 3. Запрос
`ARRAY[999999]` вызывает исключение, число заказов остаётся **1002**.

#### `seller_revenue`

```sql
    SELECT
        COALESCE(SUM(oi.quantity * oi.unit_price), 0),
        COUNT(DISTINCT o.id)
    INTO v_revenue, v_orders
    FROM sellers AS s
    INNER JOIN products    AS p  ON p.seller_id   = s.id
    INNER JOIN order_items AS oi ON oi.product_id = p.id
    INNER JOIN orders      AS o  ON o.id          = oi.order_id
    WHERE s.id = p_seller_id
      AND o.status IN ('paid', 'delivered')
      AND o.created_at::date BETWEEN p_from AND p_to;
```

**Что происходит.** Функция суммирует позиции заказов продавца за период
и учитывает только оплаченные и доставленные заказы. Перед запросом она
проверяет границы периода.

**Результат.** `seller_revenue(1, current_date - 120, current_date)` возвращает
**15 289 556,04 руб.** за 200 заказов.

#### Триггер рейтинга

```sql
    IF TG_OP = 'DELETE' THEN
        v_product_id := OLD.product_id;
    ELSE
        v_product_id := NEW.product_id;
    END IF;
    UPDATE products
    SET rating = COALESCE(
        (SELECT ROUND(AVG(r.score), 2) FROM reviews AS r WHERE r.product_id = v_product_id),
        0
    )
    WHERE id = v_product_id;
    RETURN NULL;
END;
$$;

CREATE TRIGGER trg_refresh_product_rating
AFTER INSERT OR UPDATE OF score OR DELETE ON reviews
FOR EACH ROW
EXECUTE FUNCTION refresh_product_rating();
```

**Что происходит.** Триггер `trg_refresh_product_rating` срабатывает после
вставки, изменения оценки и удаления отзыва. Он пересчитывает `products.rating`
как среднее по отзывам или ставит 0, если отзывов нет.

**Результат.** Товар 1200 меняет рейтинг **0 → 5** после отзыва и снова **0**
после удаления. Триггер `trg_products_price_audit` пишет в
`product_price_audit` одну запись при изменении цены товара 3
с **26 978,68** на **27 978,68 руб.**

### 5. JSONB и индексы

**Требование.** Хранить разные характеристики в JSONB и ускорить ключевые запросы.

```sql
CREATE INDEX idx_products_category_price ON products (category_id, price);
CREATE INDEX idx_products_attributes_gin ON products USING GIN (attributes);
CREATE INDEX idx_order_items_product     ON order_items (product_id);
CREATE INDEX idx_reviews_product         ON reviews (product_id);
CREATE INDEX idx_orders_status_created   ON orders (status, created_at);
```

**Что происходит.** `products.attributes` заполнен у 1200 товаров.
У смартфонов хранятся бренд, экран, память, цвет и размеры, у ноутбуков —
ОЗУ и процессор, у книг — автор, страницы и год, у остальных — цвет, вес
и материал. Составной B-tree обслуживает выборку «категория + цена»,
GIN — поиск по `attributes`, остальные индексы ускоряют соединения и фильтры
по статусу. Скрипт снимает `EXPLAIN (ANALYZE, BUFFERS)` до создания индексов
и после него.

**Результат.** План меняется с `Seq Scan on products` (0.367 ms) на
`Bitmap Heap Scan` по `idx_products_category_price` (0.130 ms). JSONB-запрос
`attributes @> '{"color": "black"}'` идёт по B-tree с фильтром за 0.168 ms:
планировщик счёл это дешевле GIN.

### 6. Аналитика

**Требование.** Показать 14 групп аналитических запросов, включая окна и CTE.

```sql
WITH daily AS (
    SELECT o.created_at::date AS day,
           SUM(oi.quantity * oi.unit_price) AS day_revenue
    FROM orders AS o
    INNER JOIN order_items AS oi ON oi.order_id = o.id
    WHERE o.status IN ('paid', 'delivered')
    GROUP BY o.created_at::date
)
SELECT
    day,
    day_revenue,
    SUM(day_revenue) OVER (ORDER BY day) AS running_total,
    day_revenue - LAG(day_revenue) OVER (ORDER BY day) AS growth_abs
FROM daily
ORDER BY day
LIMIT 20;
```

**Что происходит.** CTE `daily` считает выручку по дням. Оконная функция
`SUM ... OVER (ORDER BY day)` даёт нарастающий итог, `LAG` — абсолютный прирост
к предыдущему дню.

**Результат.** Дерево категорий — 10 строк, 5 корневых и 5 дочерних.
Топ-3 товара в категории — 30 строк. Нарастающий итог:

| day | day_revenue | running_total |
|---|---:|---:|
| 2026-07-14 | 1 254 843,31 | 1 254 843,31 |
| 2026-07-17 | 1 270 349,61 | 2 525 192,92 |
| 2026-07-19 | 1 690 429,45 | 4 215 622,37 |
| 2026-07-22 | 1 481 181,31 | 5 696 803,68 |

Доля продавца в категории «Аксессуары»: продавец 1 — **20,31 %**,
продавец 6 — **15,79 %**, продавец 5 — **11,76 %**. Сумма долей — 100 %.

### 7. Контроль целостности

**Требование.** Проверить, что денормализованный рейтинг совпадает с отзывами.

```sql
SELECT COUNT(*) AS rating_mismatches
FROM products AS p
WHERE p.rating IS DISTINCT FROM COALESCE(
    (SELECT ROUND(AVG(r.score), 2) FROM reviews AS r WHERE r.product_id = p.id), 0
);
```

**Что происходит.** Запрос сравнивает `products.rating` со средним баллом
отзывов по каждому товару. `IS DISTINCT FROM` корректно обрабатывает `NULL`.

**Результат.** `rating_mismatches = 0`. Все 14 таблиц созданы, 53 ограничения
активны. Словарь данных и список ограничений выведены через
`information_schema`.

## Данные

| Таблица | Строк |
|---|---:|
| `users` | 100 |
| `sellers` | 10 |
| `categories` | 10 |
| `products` | 1200 |
| `stock` | 1200 |
| `carts` | 100 |
| `cart_items` | 300 |
| `addresses` | 100 |
| `orders` | 1002 |
| `order_items` | 3003 |
| `payments` | 1000 |
| `reviews` | 500 |
| `deliveries` | 1000 |

`orders` и `order_items` больше базовых 1000/3000, потому что после наполнения
демонстрируются транзакция `COMMIT` (+1 заказ, +1 позиция) и успешный вызов
`place_order` (+1 заказ, +2 позиции).

## Проверка

```bash
createdb marketplace_final
psql -U postgres -d marketplace_final -v ON_ERROR_STOP=1 -f lab07/lab7.sql
```

Ожидается:

- код завершения `0`;
- 14 таблиц и 53 ограничения;
- 1002 заказа, 3003 позиции, 500 отзывов;
- `rating_mismatches = 0`;
- работают `place_order`, `seller_revenue` и оба триггера;
- представления возвращают данные;
- `REFRESH MATERIALIZED VIEW CONCURRENTLY` выполняется без ошибок.

## Ограничения

- Скрипт учебный. `DROP ... CASCADE` в начале допустим только для
  воспроизводимой сборки, не для production.
- `mv_category_sales` требует `REFRESH` после изменений. Для production нужен
  регламент обновления.
- Денормализованный `rating` поддерживается триггером. Прямое изменение
  `products.rating` нарушит согласованность.
- JSONB не проверяется схемой. Корректность структуры контролирует приложение.
- При росте данных нужно проверить план JSONB-запроса: GIN может стать выгоднее
  B-tree с фильтром.
- Для роста нагрузки стоит партиционировать `orders` и `order_items` по дате,
  добавить мониторинг медленных запросов и пересматривать набор индексов.

## Файлы

- `lab7.sql` — полный воспроизводимый скрипт итогового проекта.
- [`../PR_LR7.md`](../PR_LR7.md) — отчёт с архитектурой, результатами и вопросами к защите.
- [`../lab06/README_LR6.md`](../lab06/README_LR6.md) — предыдущая работа, JSONB и индексы.
- [`../README.md`](../README.md) — общее описание репозитория.
