-- =========================================================
-- Лабораторная работа №3
-- Многотабличные и аналитические запросы к БД маркетплейса
-- =========================================================



-- ---------------------------------------------------------
-- Задание 1. INNER JOIN не менее трёх таблиц
-- (товар — категория — продавец)
-- Список активных товаров с названием категории и продавца.
-- Присоединим ещё таблицу складских остатков (4 таблицы).
-- ---------------------------------------------------------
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


-- ---------------------------------------------------------
-- Задание 2. LEFT JOIN — строки без соответствий
-- в связанной таблице (товары без отзывов).
-- У товаров, на которые никто не написал отзыв,
-- поля aggregated-подзапроса будут NULL.
-- ---------------------------------------------------------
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

-- Общее количество товаров без отзывов:
SELECT COUNT(*) AS products_without_reviews
FROM products AS p
LEFT JOIN reviews AS r ON r.product_id = p.id
WHERE r.id IS NULL;


-- ---------------------------------------------------------
-- Задание 3. Группировка и агрегация:
-- по каждой категории — количество товаров и средняя цена.
-- ---------------------------------------------------------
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


-- ---------------------------------------------------------
-- Задание 4. HAVING — фильтрация групп.
-- Продавцы с выручкой (по оплаченным заказам) выше 1 000 000 руб.
-- Выручка = SUM(количество * цена за единицу) по позициям
-- заказов со статусом 'paid'/'delivered'.
-- ---------------------------------------------------------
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


-- ---------------------------------------------------------
-- Задание 5. Подзапросы трёх видов.
-- ---------------------------------------------------------

-- 5.1. Скалярный подзапрос:
-- Товары с ценой ВЫШЕ средней цены по всей витрине.
-- Скалярный подзапрос возвращает одно значение (среднюю цену).
SELECT
    p.id,
    p.title,
    p.price,
    (SELECT ROUND(AVG(p2.price), 2) FROM products AS p2) AS avg_market_price
FROM products AS p
WHERE p.price > (SELECT AVG(p2.price) FROM products AS p2)
ORDER BY p.price DESC
LIMIT 15;

-- 5.2. Подзапрос с IN:
-- Продавцы, у которых есть товары в категориях
-- 'Смартфоны' или 'Ноутбуки'.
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

-- 5.3. Коррелированный подзапрос с EXISTS:
-- Категории, в которых есть хотя бы один товар дешевле 5000 руб.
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

-- Дополнительный пример NOT EXISTS:
-- Пользователи, которые ни разу не оставляли отзывы.
SELECT u.id, u.first_name, u.last_name, u.email
FROM users AS u
WHERE NOT EXISTS (
    SELECT 1 FROM reviews AS r WHERE r.user_id = u.id
)
ORDER BY u.id
LIMIT 15;


-- ---------------------------------------------------------
-- Задание 6. CTE.
-- ---------------------------------------------------------

-- 6.1. Обычный CTE — разбиение сложного запроса на шаги.
-- Отчёт: топ-5 продавцов по выручке с числом проданных позиций
-- и средней оценкой их товаров.
WITH seller_revenue AS (            -- шаг 1: выручка по продавцам
    SELECT
        p.seller_id,
        SUM(oi.quantity * oi.unit_price) AS revenue,
        COUNT(*)                         AS sold_positions
    FROM order_items AS oi
    INNER JOIN products AS p ON p.id = oi.product_id
    GROUP BY p.seller_id
),
seller_rating AS (                  -- шаг 2: средняя оценка товаров продавца
    SELECT
        p.seller_id,
        ROUND(AVG(r.score), 2) AS avg_review_score,
        COUNT(r.id)            AS review_count
    FROM reviews AS r
    INNER JOIN products AS p ON p.id = r.product_id
    GROUP BY p.seller_id
)
SELECT
    s.id                       AS seller_id,
    s.name                     AS seller_name,
    sr.revenue,
    sr.sold_positions,
    COALESCE(st.avg_review_score, 0) AS avg_review_score,
    COALESCE(st.review_count, 0)     AS review_count
FROM seller_revenue AS sr
INNER JOIN sellers AS s ON s.id = sr.seller_id
LEFT  JOIN seller_rating AS st ON st.seller_id = s.id
ORDER BY sr.revenue DESC
LIMIT 5;

-- 6.2. Рекурсивный CTE — обход дерева категорий.
-- Формирует полный путь от корня до каждой категории и её уровень.
WITH RECURSIVE category_tree AS (
    -- базовый случай: корневые категории (parent_id IS NULL)
    SELECT
        c.id,
        c.name,
        c.parent_id,
        1                          AS level,
        c.name::TEXT               AS full_path
    FROM categories AS c
    WHERE c.parent_id IS NULL

    UNION ALL

    -- рекурсивный шаг: дочерние категории
    SELECT
        child.id,
        child.name,
        child.parent_id,
        parent.level + 1,
        parent.full_path || ' / ' || child.name
    FROM categories AS child
    INNER JOIN category_tree AS parent
            ON child.parent_id = parent.id
)
SELECT
    id,
    level,
    repeat('    ', level - 1) || full_path AS tree,
    (
        SELECT COUNT(*)
        FROM products AS p
        WHERE p.category_id = category_tree.id
    ) AS product_count
FROM category_tree
ORDER BY full_path;


-- ---------------------------------------------------------
-- Задание 7. Представления для типовых отчётов.
-- ---------------------------------------------------------

-- Удаляем при повторном запуске скрипта
DROP VIEW IF EXISTS v_category_stats CASCADE;
DROP VIEW IF EXISTS v_seller_revenue CASCADE;
DROP VIEW IF EXISTS v_products_without_reviews CASCADE;

-- 7.1. Представление «Статистика по категориям»:
-- количество товаров, средняя/минимальная/максимальная цена.
CREATE VIEW v_category_stats AS
SELECT
    c.id                    AS category_id,
    c.name                  AS category_name,
    c.parent_id,
    COUNT(p.id)             AS product_count,
    ROUND(AVG(p.price), 2)  AS avg_price,
    MIN(p.price)            AS min_price,
    MAX(p.price)            AS max_price
FROM categories AS c
LEFT JOIN products AS p ON p.category_id = c.id
GROUP BY c.id, c.name, c.parent_id;

-- 7.2. Представление «Выручка продавцов»:
-- выручка по доставленным заказам, число заказов и товаров.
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

-- 7.3. Представление «Товары без отзывов» (зона роста для маркетинга).
CREATE VIEW v_products_without_reviews AS
SELECT
    p.id       AS product_id,
    p.title    AS product_title,
    p.price    AS product_price,
    s.name     AS seller_name,
    c.name     AS category_name
FROM products AS p
LEFT JOIN reviews   AS r ON r.product_id = p.id
INNER JOIN sellers  AS s ON s.id = p.seller_id
INNER JOIN categories AS c ON c.id = p.category_id
WHERE r.id IS NULL;

-- --- Демонстрация обращения к представлениям ---

-- Отчёт 1: статистика по категориям (только «листья» дерева)
SELECT *
FROM v_category_stats
WHERE product_count > 0
ORDER BY avg_price DESC;

-- Отчёт 2: выручка продавцов (TOP-10)
SELECT *
FROM v_seller_revenue
ORDER BY total_revenue DESC
LIMIT 10;

-- Контроль корректности представления: сравнение прямого расчёта
-- и данных из представления по каждому продавцу.
-- В колонке check должно быть 'OK', если значения совпадают.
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

-- Отчёт 3: сколько товаров без отзывов и их разбивка по продавцам
SELECT
    seller_name,
    COUNT(*)         AS no_review_products,
    ROUND(AVG(product_price), 2) AS avg_price
FROM v_products_without_reviews
GROUP BY seller_name
ORDER BY no_review_products DESC;

-- Представления можно соединять с обычными таблицами:
-- доля «молчунов» (товаров без отзывов) в каждой категории
SELECT
    v.category_name,
    v.no_review,
    t.total,
    ROUND(100.0 * v.no_review / t.total, 1) AS no_review_share_pct
FROM (
    SELECT category_name, COUNT(*) AS no_review
    FROM v_products_without_reviews
    GROUP BY category_name
) AS v
INNER JOIN (
    SELECT category_name, SUM(product_count) AS total
    FROM v_category_stats
    GROUP BY category_name
) AS t USING (category_name)
ORDER BY no_review_share_pct DESC;
