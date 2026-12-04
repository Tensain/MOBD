-- =========================================================
-- Лабораторная работа №7. Итоговый проект
-- База данных маркетплейса: полный воспроизводимый скрипт
-- PostgreSQL 15+
--
-- Запуск в пустой базе:
--   createdb marketplace_final
--   psql -U postgres -d marketplace_final -f lab7.sql
--
-- Скрипт создаёт схему в 3НФ, наполняет её согласованными
-- данными, создаёт представления, серверную логику (функции
-- и триггеры), JSONB-характеристики, индексы и демонстрирует
-- аналитические запросы.
-- =========================================================

-- ---------------------------------------------------------
-- 0. Полная очистка (идемпотентность повторного запуска)
-- ---------------------------------------------------------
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


-- =========================================================
-- 1. СХЕМА ДАННЫХ (3НФ)
-- =========================================================

-- 1.1. Пользователи
CREATE TABLE users (
    id            BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    email         TEXT NOT NULL UNIQUE,
    password_hash TEXT NOT NULL,
    first_name    TEXT NOT NULL,
    last_name     TEXT NOT NULL,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 1.2. Продавцы (владелец — пользователь, связь 1:1)
CREATE TABLE sellers (
    id            BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    owner_user_id BIGINT NOT NULL UNIQUE,
    name          TEXT NOT NULL UNIQUE,
    description   TEXT,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT fk_sellers_owner
        FOREIGN KEY (owner_user_id) REFERENCES users(id)
        ON DELETE RESTRICT ON UPDATE CASCADE
);

-- 1.3. Категории (иерархия, самоссылка)
CREATE TABLE categories (
    id        BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent_id BIGINT,
    name      TEXT NOT NULL UNIQUE,
    CONSTRAINT fk_categories_parent
        FOREIGN KEY (parent_id) REFERENCES categories(id)
        ON DELETE RESTRICT ON UPDATE CASCADE
);

-- 1.4. Товары (+ денормализованный рейтинг и JSONB-характеристики)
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

-- 1.5. Складские остатки (1:1 с товаром)
CREATE TABLE stock (
    product_id BIGINT PRIMARY KEY,
    quantity   INTEGER NOT NULL DEFAULT 0,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT fk_stock_product
        FOREIGN KEY (product_id) REFERENCES products(id)
        ON DELETE CASCADE ON UPDATE CASCADE,
    CONSTRAINT chk_stock_quantity CHECK (quantity >= 0)
);

-- 1.6. Корзины
CREATE TABLE carts (
    id         BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id    BIGINT NOT NULL,
    status     TEXT NOT NULL DEFAULT 'active',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT fk_carts_user
        FOREIGN KEY (user_id) REFERENCES users(id)
        ON DELETE RESTRICT ON UPDATE CASCADE,
    CONSTRAINT chk_carts_status
        CHECK (status IN ('active', 'ordered', 'abandoned'))
);

-- 1.7. Позиции корзины (M:N)
CREATE TABLE cart_items (
    cart_id    BIGINT NOT NULL,
    product_id BIGINT NOT NULL,
    quantity   INTEGER NOT NULL,
    added_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (cart_id, product_id),
    CONSTRAINT fk_cart_items_cart
        FOREIGN KEY (cart_id) REFERENCES carts(id)
        ON DELETE CASCADE ON UPDATE CASCADE,
    CONSTRAINT fk_cart_items_product
        FOREIGN KEY (product_id) REFERENCES products(id)
        ON DELETE RESTRICT ON UPDATE CASCADE,
    CONSTRAINT chk_cart_items_quantity CHECK (quantity > 0)
);

-- 1.8. Адреса
CREATE TABLE addresses (
    id          BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id     BIGINT NOT NULL,
    city        TEXT NOT NULL,
    street      TEXT NOT NULL,
    house       TEXT NOT NULL,
    apartment   TEXT,
    postal_code TEXT,
    CONSTRAINT fk_addresses_user
        FOREIGN KEY (user_id) REFERENCES users(id)
        ON DELETE CASCADE ON UPDATE CASCADE
);

-- 1.9. Заказы
CREATE TABLE orders (
    id         BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id    BIGINT NOT NULL,
    address_id BIGINT,
    status     TEXT NOT NULL DEFAULT 'new',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT fk_orders_user
        FOREIGN KEY (user_id) REFERENCES users(id)
        ON DELETE RESTRICT ON UPDATE CASCADE,
    CONSTRAINT fk_orders_address
        FOREIGN KEY (address_id) REFERENCES addresses(id)
        ON DELETE SET NULL ON UPDATE CASCADE,
    CONSTRAINT chk_orders_status
        CHECK (status IN ('new', 'paid', 'processing', 'shipped', 'delivered', 'cancelled'))
);

-- 1.10. Позиции заказа (M:N)
CREATE TABLE order_items (
    order_id   BIGINT NOT NULL,
    product_id BIGINT NOT NULL,
    quantity   INTEGER NOT NULL,
    unit_price NUMERIC(12,2) NOT NULL,
    PRIMARY KEY (order_id, product_id),
    CONSTRAINT fk_order_items_order
        FOREIGN KEY (order_id) REFERENCES orders(id)
        ON DELETE CASCADE ON UPDATE CASCADE,
    CONSTRAINT fk_order_items_product
        FOREIGN KEY (product_id) REFERENCES products(id)
        ON DELETE RESTRICT ON UPDATE CASCADE,
    CONSTRAINT chk_order_items_quantity CHECK (quantity > 0),
    CONSTRAINT chk_order_items_price CHECK (unit_price > 0)
);

-- 1.11. Платежи (1:1 с заказом)
CREATE TABLE payments (
    id       BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id BIGINT NOT NULL UNIQUE,
    amount   NUMERIC(12,2) NOT NULL,
    status   TEXT NOT NULL DEFAULT 'pending',
    paid_at  TIMESTAMPTZ,
    CONSTRAINT fk_payments_order
        FOREIGN KEY (order_id) REFERENCES orders(id)
        ON DELETE CASCADE ON UPDATE CASCADE,
    CONSTRAINT chk_payments_amount CHECK (amount > 0),
    CONSTRAINT chk_payments_status
        CHECK (status IN ('pending', 'paid', 'failed', 'refunded'))
);

-- 1.12. Отзывы (один отзыв на пару пользователь–товар)
CREATE TABLE reviews (
    id         BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id    BIGINT NOT NULL,
    product_id BIGINT NOT NULL,
    score      INTEGER NOT NULL,
    comment    TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT fk_reviews_user
        FOREIGN KEY (user_id) REFERENCES users(id)
        ON DELETE CASCADE ON UPDATE CASCADE,
    CONSTRAINT fk_reviews_product
        FOREIGN KEY (product_id) REFERENCES products(id)
        ON DELETE CASCADE ON UPDATE CASCADE,
    CONSTRAINT uq_reviews_user_product UNIQUE (user_id, product_id),
    CONSTRAINT chk_reviews_score CHECK (score BETWEEN 1 AND 5)
);

-- 1.13. Доставки (1:1 с заказом)
CREATE TABLE deliveries (
    id              BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id        BIGINT NOT NULL UNIQUE,
    address_id      BIGINT NOT NULL,
    status          TEXT NOT NULL DEFAULT 'created',
    tracking_number TEXT UNIQUE,
    shipped_at      TIMESTAMPTZ,
    delivered_at    TIMESTAMPTZ,
    CONSTRAINT fk_deliveries_order
        FOREIGN KEY (order_id) REFERENCES orders(id)
        ON DELETE CASCADE ON UPDATE CASCADE,
    CONSTRAINT fk_deliveries_address
        FOREIGN KEY (address_id) REFERENCES addresses(id)
        ON DELETE RESTRICT ON UPDATE CASCADE,
    CONSTRAINT chk_deliveries_status
        CHECK (status IN ('pending', 'created', 'shipped', 'in_transit', 'delivered', 'cancelled'))
);

-- 1.14. Журнал аудита цен
CREATE TABLE product_price_audit (
    id         BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id BIGINT NOT NULL,
    old_price  NUMERIC(12,2),
    new_price  NUMERIC(12,2),
    changed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    changed_by TEXT NOT NULL DEFAULT current_user,
    CONSTRAINT fk_price_audit_product
        FOREIGN KEY (product_id) REFERENCES products(id)
        ON DELETE CASCADE ON UPDATE CASCADE
);


-- =========================================================
-- 2. НАПОЛНЕНИЕ СОГЛАСОВАННЫМИ ДАННЫМИ
-- =========================================================

-- 2.1. Пользователи — 100
INSERT INTO users (email, password_hash, first_name, last_name, created_at)
SELECT
    'user' || g || '@marketplace.ru',
    'hash_' || g,
    'Имя' || g,
    'Фамилия' || g,
    now() - ((g % 365) || ' days')::interval
FROM generate_series(1, 100) AS g;

-- 2.2. Продавцы — 10
INSERT INTO sellers (owner_user_id, name)
SELECT g, 'Продавец ' || g
FROM generate_series(1, 10) AS g;

-- 2.3. Категории — 10 (4 корневые, остальные — дочерние)
INSERT INTO categories (name, parent_id)
VALUES
    ('Электроника', NULL),
    ('Книги', NULL),
    ('Одежда', NULL),
    ('Смартфоны', 1),
    ('Ноутбуки', 1),
    ('Художественная литература', 2),
    ('Обувь', 3),
    ('Аксессуары', 3),
    ('Бытовая техника', NULL),
    ('Спорт', NULL);

-- 2.4. Товары — 1200. Категория зависит от блока из 10 товаров,
-- поэтому в каждой категории представлены все 10 продавцов.
WITH src AS (
    SELECT g, (((g - 1) / 10) % 10) + 1 AS cat
    FROM generate_series(1, 1200) AS g
)
INSERT INTO products
    (seller_id, category_id, title, description, price, is_active, attributes)
SELECT
    ((g - 1) % 10) + 1,
    cat,
    CASE
        WHEN g % 4 = 0 THEN 'Смартфон модель ' || g
        WHEN g % 4 = 1 THEN 'Книга ' || g
        WHEN g % 4 = 2 THEN 'Куртка ' || g
        ELSE 'Товар ' || g
    END,
    CASE WHEN g % 5 = 0 THEN NULL ELSE 'Описание тестового товара №' || g END,
    (1000 + random() * 49000)::numeric(12,2),
    (g % 10 <> 0),
    CASE
        WHEN cat = 4 THEN jsonb_build_object(
            'brand', 'Brand-' || ((g % 5) + 1),
            'screen_inches', ROUND((5.5 + (g % 10) * 0.1)::numeric, 1),
            'storage_gb', (ARRAY[64, 128, 256, 512])[((g % 4) + 1)::int],
            'color', (ARRAY['black', 'white', 'blue', 'red'])[((g % 4) + 1)::int],
            'dimensions', jsonb_build_object('width_mm', 70 + (g % 20), 'height_mm', 140 + (g % 30))
        )
        WHEN cat = 5 THEN jsonb_build_object(
            'brand', 'Brand-' || ((g % 5) + 1),
            'ram_gb', (ARRAY[8, 16, 32])[((g % 3) + 1)::int],
            'cpu', (ARRAY['Intel Core i5', 'Intel Core i7', 'AMD Ryzen 7'])[((g % 3) + 1)::int],
            'screen_inches', ROUND((13.0 + (g % 5) * 0.5)::numeric, 1),
            'color', (ARRAY['black', 'silver'])[((g % 2) + 1)::int]
        )
        WHEN cat IN (2, 6) THEN jsonb_build_object(
            'author', 'Автор ' || ((g % 20) + 1),
            'pages', 100 + (g % 400),
            'year', 1990 + (g % 35),
            'cover', (ARRAY['твёрдая', 'мягкая'])[((g % 2) + 1)::int]
        )
        ELSE jsonb_build_object(
            'color', (ARRAY['black', 'white', 'blue', 'red', 'green'])[((g % 5) + 1)::int],
            'weight_g', 100 + (g % 2000),
            'material', (ARRAY['хлопок', 'полиэстер', 'кожа', 'металл'])[((g % 4) + 1)::int]
        )
    END
FROM src;

-- 2.5. Остатки
INSERT INTO stock (product_id, quantity)
SELECT id, (random() * 100)::integer FROM products;

-- 2.6. Адреса — 100
INSERT INTO addresses (user_id, city, street, house)
SELECT
    g,
    CASE WHEN g % 3 = 0 THEN 'Москва'
         WHEN g % 3 = 1 THEN 'Санкт-Петербург'
         ELSE 'Казань' END,
    'Улица ' || g,
    ((g % 100) + 1)::text
FROM generate_series(1, 100) AS g;

-- 2.7. Корзины — 100
INSERT INTO carts (user_id, status)
SELECT
    g,
    CASE WHEN g % 3 = 0 THEN 'ordered'
         WHEN g % 3 = 1 THEN 'active'
         ELSE 'abandoned' END
FROM generate_series(1, 100) AS g;

-- 2.8. Позиции корзин — 300
INSERT INTO cart_items (cart_id, product_id, quantity)
SELECT
    g,
    ((g * 7 + n * 13 - 1) % 1200) + 1,
    (n % 4) + 1
FROM generate_series(1, 100) AS g
CROSS JOIN generate_series(1, 3) AS n;

-- 2.9. Заказы — 1000, распределены по 120 дням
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

-- 2.10. Позиции заказов — 3000 (по 3 разных товара на заказ)
INSERT INTO order_items (order_id, product_id, quantity, unit_price)
SELECT
    o.id,
    p.id,
    ((o.id + n) % 4) + 1,
    p.price
FROM orders AS o
CROSS JOIN generate_series(1, 3) AS n
INNER JOIN products AS p
    ON p.id = ((o.id * 3 + n * 17 - 1) % 1200) + 1;

-- 2.11. Платежи — по одному на заказ, сумма равна сумме позиций
INSERT INTO payments (order_id, amount, status, paid_at)
SELECT
    oi.order_id,
    SUM(oi.quantity * oi.unit_price),
    'paid',
    MIN(o.created_at) + interval '2 hours'
FROM order_items AS oi
INNER JOIN orders AS o ON o.id = oi.order_id
GROUP BY oi.order_id;

-- 2.12. Доставки — по одной на заказ
INSERT INTO deliveries (order_id, address_id, status, tracking_number)
SELECT
    o.id,
    o.address_id,
    CASE WHEN o.status = 'delivered' THEN 'delivered'
         WHEN o.status = 'shipped' THEN 'shipped'
         ELSE 'pending' END,
    'TRACK-' || o.id
FROM orders AS o
WHERE o.address_id IS NOT NULL;


-- =========================================================
-- 3. СЕРВЕРНАЯ ЛОГИКА: ФУНКЦИИ И ТРИГГЕРЫ
-- =========================================================

-- 3.1. Функция атомарного оформления заказа.
-- Создаёт заказ и позиции, уменьшает остатки; при нехватке
-- товара или иной ошибке не оставляет частичных изменений.
CREATE OR REPLACE FUNCTION place_order(
    p_user_id     BIGINT,
    p_address_id  BIGINT,
    p_product_ids BIGINT[],
    p_quantities  INTEGER[]
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_id BIGINT;
    v_i        INTEGER;
    v_product  BIGINT;
    v_qty      INTEGER;
    v_price    NUMERIC(12,2);
    v_stock    INTEGER;
    v_items    INTEGER;
BEGIN
    v_items := COALESCE(array_length(p_product_ids, 1), 0);
    IF v_items = 0 THEN
        RAISE EXCEPTION 'Список товаров пуст';
    END IF;
    IF v_items IS DISTINCT FROM COALESCE(array_length(p_quantities, 1), 0) THEN
        RAISE EXCEPTION 'Количество товаров и количеств не совпадает';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM users WHERE id = p_user_id) THEN
        RAISE EXCEPTION 'Пользователь % не найден', p_user_id;
    END IF;
    IF p_address_id IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM addresses WHERE id = p_address_id) THEN
        RAISE EXCEPTION 'Адрес % не найден', p_address_id;
    END IF;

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

    FOR v_i IN 1..v_items LOOP
        v_product := p_product_ids[v_i];
        v_qty     := p_quantities[v_i];
        SELECT price INTO v_price FROM products WHERE id = v_product;
        INSERT INTO order_items (order_id, product_id, quantity, unit_price)
        VALUES (v_order_id, v_product, v_qty, v_price);
        UPDATE stock
        SET quantity = quantity - v_qty, updated_at = now()
        WHERE product_id = v_product;
    END LOOP;

    RETURN v_order_id;
END;
$$;

-- 3.2. Функция сводного показателя: выручка продавца за период.
CREATE OR REPLACE FUNCTION seller_revenue(
    p_seller_id BIGINT,
    p_from      DATE,
    p_to        DATE
)
RETURNS NUMERIC
LANGUAGE plpgsql
AS $$
DECLARE
    v_revenue NUMERIC(14,2) := 0;
    v_orders  INTEGER := 0;
BEGIN
    IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN
        RAISE EXCEPTION 'Некорректный период: % .. %', p_from, p_to;
    END IF;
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
    RAISE NOTICE 'Продавец %: выручка % руб. (заказов: %)', p_seller_id, v_revenue, v_orders;
    RETURN v_revenue;
END;
$$;

-- 3.3. Триггер аудита изменения цены.
CREATE OR REPLACE FUNCTION log_product_price_change()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF NEW.price IS DISTINCT FROM OLD.price THEN
        INSERT INTO product_price_audit (product_id, old_price, new_price)
        VALUES (NEW.id, OLD.price, NEW.price);
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_products_price_audit
AFTER UPDATE OF price ON products
FOR EACH ROW
EXECUTE FUNCTION log_product_price_change();

-- 3.4. Триггер поддержания денормализованного рейтинга товара.
CREATE OR REPLACE FUNCTION refresh_product_rating()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_product_id BIGINT;
BEGIN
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

-- 2.13. Отзывы — 500. Триггер автоматически считает рейтинг.
INSERT INTO reviews (user_id, product_id, score, comment)
SELECT
    ((g - 1) % 100) + 1,
    g,
    (g % 5) + 1,
    CASE WHEN g % 4 = 0 THEN NULL ELSE 'Тестовый отзыв №' || g END
FROM generate_series(1, 500) AS g;


-- =========================================================
-- 4. АНАЛИТИЧЕСКИЕ ПРЕДСТАВЛЕНИЯ
-- =========================================================

-- 4.1. Статистика по категориям.
CREATE VIEW v_category_stats AS
SELECT
    c.id                    AS category_id,
    c.name                  AS category_name,
    c.parent_id,
    COUNT(p.id)             AS product_count,
    ROUND(AVG(p.price), 2)  AS avg_price,
    MIN(p.price)            AS min_price,
    MAX(p.price)            AS max_price,
    ROUND(AVG(NULLIF(p.rating, 0)), 2) AS avg_rating
FROM categories AS c
LEFT JOIN products AS p ON p.category_id = c.id
GROUP BY c.id, c.name, c.parent_id;

-- 4.2. Выручка продавцов по доставленным заказам.
CREATE VIEW v_seller_revenue AS
SELECT
    s.id AS seller_id,
    s.name AS seller_name,
    COUNT(DISTINCT o.id) AS delivered_orders_count,
    COALESCE(SUM(CASE WHEN o.id IS NOT NULL
                      THEN oi.quantity * oi.unit_price ELSE 0 END), 0) AS total_revenue,
    COUNT(DISTINCT CASE WHEN o.id IS NOT NULL THEN p.id END) AS products_in_delivered_orders
FROM sellers AS s
LEFT JOIN products    AS p  ON p.seller_id = s.id
LEFT JOIN order_items AS oi ON oi.product_id = p.id
LEFT JOIN orders      AS o  ON o.id = oi.order_id AND o.status = 'delivered'
GROUP BY s.id, s.name;

-- 4.3. Товары без отзывов.
CREATE VIEW v_products_without_reviews AS
SELECT
    p.id AS product_id,
    p.title AS product_title,
    p.price AS product_price,
    s.name AS seller_name,
    c.name AS category_name
FROM products AS p
LEFT JOIN reviews AS r ON r.product_id = p.id
INNER JOIN sellers AS s ON s.id = p.seller_id
INNER JOIN categories AS c ON c.id = p.category_id
WHERE r.id IS NULL;

-- 4.4. Материализованное представление продаж по категориям.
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

CREATE UNIQUE INDEX uq_mv_category_sales_category
    ON mv_category_sales (category_id);


-- =========================================================
-- 5. ИНДЕКСЫ И ОПТИМИЗАЦИЯ
-- =========================================================

-- 5.1. План «до» для запроса категория + цена.
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title, price
FROM products
WHERE category_id = 5 AND price < 3000;

-- 5.2. Индексы под ключевые запросы.
CREATE INDEX idx_products_category_price ON products (category_id, price);
CREATE INDEX idx_products_attributes_gin ON products USING GIN (attributes);
CREATE INDEX idx_order_items_product     ON order_items (product_id);
CREATE INDEX idx_reviews_product         ON reviews (product_id);
CREATE INDEX idx_orders_status_created   ON orders (status, created_at);

ANALYZE products;
ANALYZE order_items;
ANALYZE reviews;
ANALYZE orders;

-- 5.3. План «после»: используется Bitmap Index Scan.
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title, price
FROM products
WHERE category_id = 5 AND price < 3000;

-- 5.4. GIN-индекс для поиска по JSONB.
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title
FROM products
WHERE attributes @> '{"color": "black"}' AND category_id = 4;


-- =========================================================
-- 6. НАБОР АНАЛИТИЧЕСКИХ ЗАПРОСОВ
-- =========================================================

-- 6.1. Многотабличное соединение: товар — категория — продавец — склад.
SELECT
    p.id AS product_id,
    p.title,
    p.price,
    c.name AS category_name,
    s.name AS seller_name,
    st.quantity AS stock_quantity
FROM products AS p
INNER JOIN categories AS c ON c.id = p.category_id
INNER JOIN sellers    AS s ON s.id = p.seller_id
INNER JOIN stock      AS st ON st.product_id = p.id
WHERE p.is_active
ORDER BY p.id
LIMIT 10;

-- 6.2. LEFT JOIN: товары без отзывов.
SELECT
    p.id, p.title, p.price, p.rating
FROM products AS p
LEFT JOIN reviews AS r ON r.product_id = p.id
WHERE r.id IS NULL
ORDER BY p.id
LIMIT 10;

-- 6.3. Агрегация по категориям.
SELECT * FROM v_category_stats ORDER BY avg_price DESC;

-- 6.4. HAVING: продавцы с выручкой выше 1 000 000.
SELECT
    s.name AS seller_name,
    COUNT(DISTINCT o.id) AS orders_count,
    SUM(oi.quantity * oi.unit_price) AS revenue
FROM sellers AS s
INNER JOIN products    AS p  ON p.seller_id = s.id
INNER JOIN order_items AS oi ON oi.product_id = p.id
INNER JOIN orders      AS o  ON o.id = oi.order_id
                            AND o.status IN ('paid', 'delivered')
GROUP BY s.id, s.name
HAVING SUM(oi.quantity * oi.unit_price) > 1000000
ORDER BY revenue DESC;

-- 6.5. Скалярный подзапрос: товары дороже средней цены.
SELECT id, title, price,
       (SELECT ROUND(AVG(price), 2) FROM products) AS avg_price
FROM products
WHERE price > (SELECT AVG(price) FROM products)
ORDER BY price DESC
LIMIT 5;

-- 6.6. Подзапрос с IN: продавцы, у которых есть книги.
SELECT s.id, s.name
FROM sellers AS s
WHERE s.id IN (
    SELECT p.seller_id
    FROM products AS p
    WHERE p.category_id IN (SELECT id FROM categories WHERE name IN ('Книги', 'Художественная литература'))
)
ORDER BY s.id;

-- 6.7. Коррелированный EXISTS: категории с товарами дешевле 5000.
SELECT c.id, c.name
FROM categories AS c
WHERE EXISTS (
    SELECT 1 FROM products AS p
    WHERE p.category_id = c.id AND p.price < 5000
)
ORDER BY c.id;

-- 6.8. Рекурсивный CTE: дерево категорий.
WITH RECURSIVE category_tree AS (
    SELECT id, name, parent_id, 1 AS level, name::TEXT AS full_path
    FROM categories WHERE parent_id IS NULL
    UNION ALL
    SELECT child.id, child.name, child.parent_id, parent.level + 1,
           parent.full_path || ' / ' || child.name
    FROM categories AS child
    INNER JOIN category_tree AS parent ON child.parent_id = parent.id
)
SELECT id, level, repeat('    ', level - 1) || full_path AS tree
FROM category_tree
ORDER BY full_path;

-- 6.9. Оконные функции: три самых дорогих товара в категории.
WITH ranked AS (
    SELECT
        c.name AS category_name,
        p.title,
        p.price,
        ROW_NUMBER() OVER (PARTITION BY p.category_id ORDER BY p.price DESC, p.id) AS rn
    FROM products AS p
    INNER JOIN categories AS c ON c.id = p.category_id
)
SELECT category_name, rn, title, price
FROM ranked
WHERE rn <= 3
ORDER BY category_name, rn;

-- 6.10. Оконные функции: нарастающий итог и прирост по дням.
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

-- 6.11. Доля продавца в выручке категории.
WITH seller_category AS (
    SELECT
        c.id AS category_id,
        c.name AS category_name,
        s.name AS seller_name,
        SUM(oi.quantity * oi.unit_price) AS revenue
    FROM sellers AS s
    INNER JOIN products    AS p  ON p.seller_id = s.id
    INNER JOIN categories  AS c  ON c.id = p.category_id
    INNER JOIN order_items AS oi ON oi.product_id = p.id
    INNER JOIN orders      AS o  ON o.id = oi.order_id
                                AND o.status IN ('paid', 'delivered')
    GROUP BY c.id, c.name, s.id, s.name
)
SELECT
    category_name,
    seller_name,
    revenue,
    ROUND(100.0 * revenue / SUM(revenue) OVER (PARTITION BY category_id), 2) AS share_pct
FROM seller_category
ORDER BY category_name, revenue DESC;

-- 6.12. JSONB: извлечение полей и фильтрация по фрагменту.
SELECT
    id,
    title,
    attributes ->> 'brand' AS brand,
    (attributes ->> 'storage_gb')::INTEGER AS storage_gb,
    attributes #>> '{dimensions,width_mm}' AS width_mm
FROM products
WHERE attributes @> '{"color": "black"}'
  AND category_id = 4
ORDER BY id
LIMIT 10;

-- 6.13. Обращение к представлениям.
SELECT * FROM v_seller_revenue ORDER BY total_revenue DESC LIMIT 5;
SELECT COUNT(*) AS products_without_reviews FROM v_products_without_reviews;

-- 6.14. Материализованное представление и его обновление.
SELECT * FROM mv_category_sales ORDER BY revenue DESC;
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_category_sales;
SELECT * FROM mv_category_sales ORDER BY revenue DESC LIMIT 5;


-- =========================================================
-- 7. ДЕМОНСТРАЦИЯ ТРАНЗАКЦИЙ И СЕРВЕРНОЙ ЛОГИКИ
-- =========================================================

-- 7.1. Транзакция с COMMIT.
BEGIN;
INSERT INTO orders (user_id, address_id, status) VALUES (1, 1, 'new');
INSERT INTO order_items (order_id, product_id, quantity, unit_price)
SELECT currval(pg_get_serial_sequence('orders', 'id')), p.id, 1, p.price
FROM products AS p WHERE p.id = 1;
UPDATE stock SET quantity = quantity - 1, updated_at = now() WHERE product_id = 1;
COMMIT;

-- 7.2. Транзакция с намеренной ошибкой и ROLLBACK.
BEGIN;
UPDATE stock SET quantity = quantity - 5 WHERE product_id = 2;
DO $$
BEGIN
    UPDATE products SET price = -1 WHERE id = 3;
EXCEPTION WHEN check_violation THEN
    RAISE NOTICE 'Ожидаемая ошибка: %', SQLERRM;
END $$;
ROLLBACK;

-- 7.3. Успешное оформление заказа функцией.
SELECT place_order(1, 1, ARRAY[1, 2]::BIGINT[], ARRAY[2, 3]::INTEGER[]) AS new_order_id;

-- 7.4. Нехватка товара: исключение и отсутствие изменений.
DO $$
DECLARE v_before BIGINT; v_after BIGINT;
BEGIN
    SELECT COUNT(*) INTO v_before FROM orders;
    BEGIN
        PERFORM place_order(1, 1, ARRAY[1]::BIGINT[], ARRAY[999999]::INTEGER[]);
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'Ожидаемая ошибка: %', SQLERRM;
    END;
    SELECT COUNT(*) INTO v_after FROM orders;
    RAISE NOTICE 'Заказов до: %, после: %', v_before, v_after;
END $$;

-- 7.5. Сводный показатель функцией.
SELECT seller_revenue(1, (current_date - 120), current_date) AS seller_1_revenue;

-- 7.6. Триггер аудита цены.
SELECT price AS price_before FROM products WHERE id = 3;
UPDATE products SET price = price + 1000 WHERE id = 3;
SELECT product_id, old_price, new_price, changed_at
FROM product_price_audit WHERE product_id = 3 ORDER BY id;

-- 7.7. Триггер рейтинга.
SELECT id, rating AS rating_before FROM products WHERE id = 1200;
INSERT INTO reviews (user_id, product_id, score, comment)
VALUES (100, 1200, 5, 'Отличный товар');
SELECT id, rating AS rating_after FROM products WHERE id = 1200;
DELETE FROM reviews WHERE user_id = 100 AND product_id = 1200;


-- =========================================================
-- 8. КОНТРОЛЬ ЦЕЛОСТНОСТИ И СЛОВАРЬ ДАННЫХ
-- =========================================================

-- 8.1. Количество записей по таблицам.
SELECT 'users' AS table_name, COUNT(*) AS rows FROM users
UNION ALL SELECT 'sellers', COUNT(*) FROM sellers
UNION ALL SELECT 'categories', COUNT(*) FROM categories
UNION ALL SELECT 'products', COUNT(*) FROM products
UNION ALL SELECT 'stock', COUNT(*) FROM stock
UNION ALL SELECT 'carts', COUNT(*) FROM carts
UNION ALL SELECT 'cart_items', COUNT(*) FROM cart_items
UNION ALL SELECT 'addresses', COUNT(*) FROM addresses
UNION ALL SELECT 'orders', COUNT(*) FROM orders
UNION ALL SELECT 'order_items', COUNT(*) FROM order_items
UNION ALL SELECT 'payments', COUNT(*) FROM payments
UNION ALL SELECT 'reviews', COUNT(*) FROM reviews
UNION ALL SELECT 'deliveries', COUNT(*) FROM deliveries
ORDER BY table_name;

-- 8.2. Проверка согласованности денормализованного рейтинга.
SELECT COUNT(*) AS rating_mismatches
FROM products AS p
WHERE p.rating IS DISTINCT FROM COALESCE(
    (SELECT ROUND(AVG(r.score), 2) FROM reviews AS r WHERE r.product_id = p.id), 0
);

-- 8.3. Словарь данных: таблицы и их столбцы.
SELECT
    c.table_name,
    c.ordinal_position,
    c.column_name,
    c.data_type,
    c.is_nullable,
    c.column_default
FROM information_schema.columns AS c
WHERE c.table_schema = 'public'
  AND c.table_name IN (
      'users', 'sellers', 'categories', 'products', 'stock',
      'carts', 'cart_items', 'addresses', 'orders', 'order_items',
      'payments', 'reviews', 'deliveries', 'product_price_audit'
  )
ORDER BY c.table_name, c.ordinal_position;

-- 8.4. Ограничения целостности.
SELECT
    tc.table_name,
    tc.constraint_name,
    tc.constraint_type
FROM information_schema.table_constraints AS tc
WHERE tc.table_schema = 'public'
ORDER BY tc.table_name, tc.constraint_type, tc.constraint_name;
