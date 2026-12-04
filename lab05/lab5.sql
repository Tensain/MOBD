-- =========================================================
-- Лабораторная работа №5
-- Транзакции, целостность данных и серверная логика
-- PostgreSQL / PL/pgSQL
-- =========================================================

-- ---------------------------------------------------------
-- 0. Подготовка схемы.
-- Денормализованное поле среднего рейтинга товара
-- и журнал аудита изменения цен.
-- ---------------------------------------------------------
ALTER TABLE products
    ADD COLUMN IF NOT EXISTS rating NUMERIC(3,2) NOT NULL DEFAULT 0;

CREATE TABLE IF NOT EXISTS product_price_audit (
    id          BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id  BIGINT NOT NULL,
    old_price   NUMERIC(12,2),
    new_price   NUMERIC(12,2),
    changed_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    changed_by  TEXT NOT NULL DEFAULT current_user,
    CONSTRAINT fk_price_audit_product
        FOREIGN KEY (product_id) REFERENCES products(id)
        ON DELETE CASCADE
);

-- Первичное заполнение рейтинга по уже имеющимся отзывам.
UPDATE products AS p
SET rating = COALESCE(
    (SELECT ROUND(AVG(r.score), 2) FROM reviews AS r WHERE r.product_id = p.id),
    0
);


-- =========================================================
-- Задание 1. Демонстрация транзакции.
-- =========================================================

-- 1.1. Согласованные изменения, завершаемые COMMIT.
-- Оформляем заказ: создаём запись заказа, позицию и
-- уменьшаем остаток товара на складе.
SELECT quantity AS stock_before FROM stock WHERE product_id = 1;

BEGIN;

INSERT INTO orders (user_id, address_id, status)
VALUES (1, 1, 'new');

INSERT INTO order_items (order_id, product_id, quantity, unit_price)
SELECT currval(pg_get_serial_sequence('orders', 'id')), p.id, 2, p.price
FROM products AS p
WHERE p.id = 1;

UPDATE stock
SET quantity = quantity - 2,
    updated_at = now()
WHERE product_id = 1;

COMMIT;

SELECT quantity AS stock_after_commit FROM stock WHERE product_id = 1;

-- 1.2. Сценарий с намеренной ошибкой и ROLLBACK.
-- Сначала уменьшаем остаток, затем пытаемся записать
-- заведомо недопустимую цену (нарушение CHECK price > 0).
-- Ошибка перехватывается, после чего транзакция откатывается.
SELECT quantity AS stock_before_error FROM stock WHERE product_id = 2;

BEGIN;

UPDATE stock
SET quantity = quantity - 5,
    updated_at = now()
WHERE product_id = 2;

DO $$
BEGIN
    UPDATE products SET price = -1 WHERE id = 3;
EXCEPTION
    WHEN check_violation THEN
        RAISE NOTICE 'Ожидаемая ошибка ограничения: %', SQLERRM;
END $$;

ROLLBACK;

SELECT quantity AS stock_after_rollback FROM stock WHERE product_id = 2;
-- Значение совпадает со stock_before_error: изменение отменено.


-- =========================================================
-- Задание 2. Функция PL/pgSQL, атомарно оформляющая заказ.
-- Создаёт заказ и его позиции, уменьшает остатки, а при
-- нехватке товара или другой ошибке не оставляет частичных
-- изменений.
-- =========================================================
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
    v_order_id  BIGINT;
    v_i         INTEGER;
    v_product   BIGINT;
    v_qty       INTEGER;
    v_price     NUMERIC(12,2);
    v_stock     INTEGER;
    v_items     INTEGER;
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

    -- Проверяем все позиции и блокируем строки склада до конца
    -- транзакции, чтобы параллельные заказы не продали один товар дважды.
    FOR v_i IN 1..v_items LOOP
        v_product := p_product_ids[v_i];
        v_qty     := p_quantities[v_i];

        IF v_qty IS NULL OR v_qty <= 0 THEN
            RAISE EXCEPTION 'Некорректное количество для товара %: %', v_product, v_qty;
        END IF;

        SELECT price INTO v_price
        FROM products
        WHERE id = v_product AND is_active;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Товар % не найден или неактивен', v_product;
        END IF;

        SELECT quantity INTO v_stock
        FROM stock
        WHERE product_id = v_product
        FOR UPDATE;

        IF NOT FOUND THEN
            v_stock := 0;
        END IF;

        IF v_stock < v_qty THEN
            RAISE EXCEPTION
                'Недостаточно товара % на складе: доступно %, запрошено %',
                v_product, v_stock, v_qty;
        END IF;
    END LOOP;

    -- Все проверки пройдены — создаём заказ и позиции.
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
        SET quantity = quantity - v_qty,
            updated_at = now()
        WHERE product_id = v_product;
    END LOOP;

    RETURN v_order_id;
END;
$$;

-- 2.1. Успешное оформление заказа из двух товаров.
SELECT quantity AS stock_p1_before FROM stock WHERE product_id = 1;
SELECT quantity AS stock_p2_before FROM stock WHERE product_id = 2;

SELECT place_order(
    1,
    1,
    ARRAY[1, 2]::BIGINT[],
    ARRAY[2, 3]::INTEGER[]
) AS new_order_id;

SELECT oi.order_id, oi.product_id, oi.quantity, oi.unit_price
FROM order_items AS oi
WHERE oi.order_id = (SELECT MAX(id) FROM orders)
ORDER BY oi.product_id;

SELECT quantity AS stock_p1_after, (SELECT quantity FROM stock WHERE product_id = 2) AS stock_p2_after
FROM stock WHERE product_id = 1;

-- 2.2. Ошибка «недостаточно товара»: заказ не создаётся.
DO $$
DECLARE
    v_before BIGINT;
    v_after  BIGINT;
BEGIN
    SELECT COUNT(*) INTO v_before FROM orders;
    BEGIN
        PERFORM place_order(1, 1, ARRAY[1]::BIGINT[], ARRAY[999999]::INTEGER[]);
    EXCEPTION
        WHEN OTHERS THEN
            RAISE NOTICE 'Ожидаемая ошибка: %', SQLERRM;
    END;
    SELECT COUNT(*) INTO v_after FROM orders;
    RAISE NOTICE 'Заказов до вызова: %, после: % (изменений нет)', v_before, v_after;
END $$;

-- 2.3. Ошибка в середине оформления (повтор товара нарушает
-- первичный ключ order_items) — частичные изменения откатываются.
DO $$
DECLARE
    v_orders_before BIGINT;
    v_orders_after  BIGINT;
    v_stock_before  INTEGER;
    v_stock_after   INTEGER;
BEGIN
    SELECT COUNT(*) INTO v_orders_before FROM orders;
    SELECT quantity INTO v_stock_before FROM stock WHERE product_id = 5;

    BEGIN
        PERFORM place_order(1, 1, ARRAY[5, 5]::BIGINT[], ARRAY[1, 1]::INTEGER[]);
    EXCEPTION
        WHEN OTHERS THEN
            RAISE NOTICE 'Ожидаемая ошибка: %', SQLERRM;
    END;

    SELECT COUNT(*) INTO v_orders_after FROM orders;
    SELECT quantity INTO v_stock_after FROM stock WHERE product_id = 5;

    RAISE NOTICE 'Заказов до: %, после: %; остаток товара 5 до: %, после: %',
        v_orders_before, v_orders_after, v_stock_before, v_stock_after;
END $$;


-- =========================================================
-- Задание 3. Функция, возвращающая сводный показатель:
-- выручка продавца за период. Используются переменные и
-- запрос внутри функции.
-- =========================================================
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

    RAISE NOTICE
        'Продавец %: выручка % руб. за % .. % (заказов: %)',
        p_seller_id, v_revenue, p_from, p_to, v_orders;

    RETURN v_revenue;
END;
$$;

SELECT seller_revenue(1, (current_date - 120), current_date) AS seller_1_revenue;
SELECT seller_revenue(2, (current_date - 120), current_date) AS seller_2_revenue;

-- Сводная таблица по всем продавцам за тот же период.
SELECT
    s.id,
    s.name,
    seller_revenue(s.id, (current_date - 120), current_date) AS revenue
FROM sellers AS s
ORDER BY revenue DESC;


-- =========================================================
-- Задание 4. Триггер аудита изменения цены товара.
-- =========================================================
CREATE OR REPLACE FUNCTION log_product_price_change()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF NEW.price IS DISTINCT FROM OLD.price THEN
        INSERT INTO product_price_audit
            (product_id, old_price, new_price)
        VALUES
            (NEW.id, OLD.price, NEW.price);
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_products_price_audit ON products;

CREATE TRIGGER trg_products_price_audit
AFTER UPDATE OF price ON products
FOR EACH ROW
EXECUTE FUNCTION log_product_price_change();

-- Демонстрация: было / стало и запись в журнале.
SELECT id, title, price AS price_before FROM products WHERE id = 3;

UPDATE products SET price = price + 1000 WHERE id = 3;

SELECT id, title, price AS price_after FROM products WHERE id = 3;

SELECT id, product_id, old_price, new_price, changed_at, changed_by
FROM product_price_audit
WHERE product_id = 3
ORDER BY id;

-- Обновление без изменения цены не должно порождать запись.
UPDATE products SET title = title WHERE id = 3;
SELECT COUNT(*) AS audit_rows_after_title_update
FROM product_price_audit
WHERE product_id = 3;


-- =========================================================
-- Задание 5. Триггер, поддерживающий денормализованное поле:
-- средний рейтинг товара пересчитывается при изменении отзывов.
-- =========================================================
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
        (SELECT ROUND(AVG(r.score), 2)
         FROM reviews AS r
         WHERE r.product_id = v_product_id),
        0
    )
    WHERE id = v_product_id;

    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_refresh_product_rating ON reviews;

CREATE TRIGGER trg_refresh_product_rating
AFTER INSERT OR UPDATE OF score OR DELETE ON reviews
FOR EACH ROW
EXECUTE FUNCTION refresh_product_rating();

-- Демонстрация на товаре 1200, у которого ещё нет отзывов.
SELECT id, title, rating FROM products WHERE id = 1200;

INSERT INTO reviews (user_id, product_id, score, comment)
VALUES (100, 1200, 5, 'Отличный товар');

SELECT id, rating AS rating_after_first_review FROM products WHERE id = 1200;

INSERT INTO reviews (user_id, product_id, score, comment)
VALUES (99, 1200, 3, 'Средний товар');

SELECT id, rating AS rating_after_second_review FROM products WHERE id = 1200;

UPDATE reviews SET score = 4 WHERE user_id = 99 AND product_id = 1200;

SELECT id, rating AS rating_after_update FROM products WHERE id = 1200;

DELETE FROM reviews WHERE product_id = 1200 AND user_id IN (99, 100);

SELECT id, rating AS rating_after_delete FROM products WHERE id = 1200;

-- Контроль: рейтинг всех товаров совпадает с расчётом по отзывам.
SELECT COUNT(*) AS rating_mismatches
FROM products AS p
WHERE p.rating IS DISTINCT FROM COALESCE(
    (SELECT ROUND(AVG(r.score), 2) FROM reviews AS r WHERE r.product_id = p.id),
    0
);
