-- =========================================================
-- Лабораторная работа №6
-- Современные возможности PostgreSQL и оптимизация запросов
-- JSONB, индексы, EXPLAIN ANALYZE
-- =========================================================

-- Для сопоставимости времени выполнения отключаем JIT.
SET jit = off;

-- Удаляем индексы, чтобы каждый запуск скрипта начинался
-- с одинакового состояния «до оптимизации».
DROP INDEX IF EXISTS idx_products_category_price;
DROP INDEX IF EXISTS idx_order_items_product;
DROP INDEX IF EXISTS idx_reviews_product;
DROP INDEX IF EXISTS idx_products_attributes_gin;

-- ---------------------------------------------------------
-- 0. Подготовка схемы: столбец JSONB для характеристик.
-- ---------------------------------------------------------
ALTER TABLE products
    ADD COLUMN IF NOT EXISTS attributes JSONB;

-- Заполняем характеристики по-разному для разных категорий:
-- у смартфонов — экран и память, у ноутбуков — процессор и ОЗУ,
-- у книг — автор и число страниц, у остальных — цвет и вес.
UPDATE products
SET attributes = CASE
    WHEN category_id = 4 THEN jsonb_build_object(
        'brand', 'Brand-' || ((id % 5) + 1),
        'screen_inches', ROUND((5.5 + (id % 10) * 0.1)::numeric, 1),
        'storage_gb', (ARRAY[64, 128, 256, 512])[((id % 4) + 1)::int],
        'color', (ARRAY['black', 'white', 'blue', 'red'])[((id % 4) + 1)::int],
        'dimensions', jsonb_build_object(
            'width_mm', 70 + (id % 20),
            'height_mm', 140 + (id % 30)
        )
    )
    WHEN category_id = 5 THEN jsonb_build_object(
        'brand', 'Brand-' || ((id % 5) + 1),
        'ram_gb', (ARRAY[8, 16, 32])[((id % 3) + 1)::int],
        'cpu', (ARRAY['Intel Core i5', 'Intel Core i7', 'AMD Ryzen 7'])[((id % 3) + 1)::int],
        'screen_inches', ROUND((13.0 + (id % 5) * 0.5)::numeric, 1),
        'color', (ARRAY['black', 'silver'])[((id % 2) + 1)::int]
    )
    WHEN category_id IN (2, 6) THEN jsonb_build_object(
        'author', 'Автор ' || ((id % 20) + 1),
        'pages', 100 + (id % 400),
        'year', 1990 + (id % 35),
        'cover', (ARRAY['твёрдая', 'мягкая'])[((id % 2) + 1)::int]
    )
    ELSE jsonb_build_object(
        'color', (ARRAY['black', 'white', 'blue', 'red', 'green'])[((id % 5) + 1)::int],
        'weight_g', 100 + (id % 2000),
        'material', (ARRAY['хлопок', 'полиэстер', 'кожа', 'металл'])[((id % 4) + 1)::int]
    )
END;

-- Примеры сохранённых документов.
SELECT id, title, jsonb_pretty(attributes) AS attributes
FROM products
WHERE category_id IN (4, 5, 6)
ORDER BY id
LIMIT 5;


-- =========================================================
-- Задание 1-2. Запросы к JSONB: операторы ->, ->>, #>, #>>,
-- @> и ?.
-- =========================================================

-- 2.1. Извлечение отдельных полей: ->> даёт текст, -> — JSON.
SELECT
    id,
    title,
    attributes ->> 'brand'                    AS brand,
    attributes -> 'screen_inches'             AS screen_inches_json,
    (attributes ->> 'storage_gb')::INTEGER    AS storage_gb
FROM products
WHERE category_id = 4
ORDER BY id
LIMIT 10;

-- 2.2. Извлечение вложенного значения по пути оператором #>>.
SELECT
    id,
    title,
    attributes #>> '{dimensions,width_mm}'  AS width_mm,
    attributes #>> '{dimensions,height_mm}' AS height_mm
FROM products
WHERE category_id = 4
ORDER BY id
LIMIT 10;

-- 2.3. Фильтрация по вхождению фрагмента оператором @>.
SELECT
    id,
    title,
    attributes ->> 'brand' AS brand,
    attributes ->> 'color' AS color
FROM products
WHERE attributes @> '{"color": "black"}'
ORDER BY id
LIMIT 15;

-- 2.4. Проверка наличия ключа оператором ?.
SELECT
    COUNT(*) AS products_with_author
FROM products
WHERE attributes ? 'author';

-- 2.5. Фильтрация по вложенному фрагменту.
SELECT
    id,
    title,
    attributes #>> '{dimensions,width_mm}' AS width_mm
FROM products
WHERE attributes @> '{"dimensions": {"width_mm": 85}}'
ORDER BY id
LIMIT 10;


-- =========================================================
-- Задание 3. Планы «тяжёлых» запросов ДО индексов.
-- =========================================================

-- Прогрев кеша, чтобы сравнивать «тёплые» планы.
SELECT COUNT(*) FROM products;
SELECT COUNT(*) FROM order_items;
SELECT COUNT(*) FROM reviews;

-- Q1. Товары категории с ценой ниже порога
-- (фрагмент запросов фильтрации из ЛР2 и аналитики из ЛР3).
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title, price
FROM products
WHERE category_id = 5
  AND price < 3000;

-- Q2. Позиции заказов по конкретному товару
-- (фрагмент расчёта выручки продавца из ЛР3).
EXPLAIN (ANALYZE, BUFFERS)
SELECT order_id, quantity, unit_price
FROM order_items
WHERE product_id = 42;

-- Q3. Отзывы по конкретному товару
-- (фрагмент запроса «товары без отзывов» из ЛР3).
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, user_id, score
FROM reviews
WHERE product_id = 100;

-- Q4. Поиск товаров по характеристике JSONB.
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title
FROM products
WHERE attributes @> '{"color": "black"}' AND category_id = 4;


-- =========================================================
-- Задание 4-5. Создание индексов и повторный анализ планов.
-- =========================================================

-- B-tree: составной индекс под условие «категория + цена».
CREATE INDEX IF NOT EXISTS idx_products_category_price
    ON products (category_id, price);

-- B-tree по внешнему ключу: PostgreSQL не индексирует FK автоматически.
CREATE INDEX IF NOT EXISTS idx_order_items_product
    ON order_items (product_id);

CREATE INDEX IF NOT EXISTS idx_reviews_product
    ON reviews (product_id);

-- GIN: инвертированный индекс для поиска по JSONB оператором @>.
CREATE INDEX IF NOT EXISTS idx_products_attributes_gin
    ON products USING GIN (attributes);

-- Обновляем статистику после массового изменения данных.
ANALYZE products;
ANALYZE order_items;
ANALYZE reviews;

-- Q1 после индекса.
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title, price
FROM products
WHERE category_id = 5
  AND price < 3000;

-- Q2 после индекса.
EXPLAIN (ANALYZE, BUFFERS)
SELECT order_id, quantity, unit_price
FROM order_items
WHERE product_id = 42;

-- Q3 после индекса.
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, user_id, score
FROM reviews
WHERE product_id = 100;

-- Q4 после GIN-индекса.
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title
FROM products
WHERE attributes @> '{"color": "black"}' AND category_id = 4;

-- Размеры таблиц и индексов.
SELECT
    pg_size_pretty(pg_total_relation_size('products'))            AS products_total,
    pg_size_pretty(pg_relation_size('idx_products_category_price')) AS idx_cat_price_size,
    pg_size_pretty(pg_relation_size('idx_products_attributes_gin')) AS idx_gin_size,
    pg_size_pretty(pg_relation_size('idx_order_items_product'))     AS idx_order_items_size,
    pg_size_pretty(pg_relation_size('idx_reviews_product'))         AS idx_reviews_size;


-- =========================================================
-- Задание 6. Обратная сторона индексов: сравнение времени
-- массовой вставки в таблицу с индексами и без них.
-- =========================================================
DROP TABLE IF EXISTS bench_no_idx;
DROP TABLE IF EXISTS bench_idx;

CREATE TABLE bench_no_idx (
    id          BIGINT,
    category_id BIGINT,
    price       NUMERIC(12,2),
    title       TEXT
);

CREATE TABLE bench_idx (
    id          BIGINT,
    category_id BIGINT,
    price       NUMERIC(12,2),
    title       TEXT
);

CREATE INDEX bench_idx_category ON bench_idx (category_id);
CREATE INDEX bench_idx_price    ON bench_idx (price);
CREATE INDEX bench_idx_title    ON bench_idx (title);

DO $$
DECLARE
    t0 TIMESTAMPTZ;
    t1 TIMESTAMPTZ;
    v_no_idx_ms  NUMERIC;
    v_idx_ms     NUMERIC;
    v_rows       INTEGER := 50000;
BEGIN
    -- Вставка без индексов.
    TRUNCATE bench_no_idx;
    t0 := clock_timestamp();
    INSERT INTO bench_no_idx (id, category_id, price, title)
    SELECT g, (g % 10) + 1, (1000 + random() * 49000)::numeric(12,2), 'Товар ' || g
    FROM generate_series(1, v_rows) AS g;
    t1 := clock_timestamp();
    v_no_idx_ms := ROUND(EXTRACT(EPOCH FROM (t1 - t0)) * 1000, 2);

    -- Вставка с тремя индексами.
    TRUNCATE bench_idx;
    t0 := clock_timestamp();
    INSERT INTO bench_idx (id, category_id, price, title)
    SELECT g, (g % 10) + 1, (1000 + random() * 49000)::numeric(12,2), 'Товар ' || g
    FROM generate_series(1, v_rows) AS g;
    t1 := clock_timestamp();
    v_idx_ms := ROUND(EXTRACT(EPOCH FROM (t1 - t0)) * 1000, 2);

    RAISE NOTICE 'Вставка % строк: без индексов — % мс, с индексами — % мс, замедление — x%',
        v_rows, v_no_idx_ms, v_idx_ms,
        ROUND(v_idx_ms / NULLIF(v_no_idx_ms, 0), 2);
END $$;

SELECT
    (SELECT COUNT(*) FROM bench_no_idx) AS rows_no_idx,
    (SELECT COUNT(*) FROM bench_idx)    AS rows_idx;

DROP TABLE bench_no_idx;
DROP TABLE bench_idx;
