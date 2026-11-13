-- =========================================================
-- Лабораторная работа №4
-- Оконные функции и аналитика данных
-- PostgreSQL
-- =========================================================

-- ---------------------------------------------------------
-- 0. Подготовка данных.
-- В лабораторной работе №2 заказы создавались без явного
-- created_at, поэтому все они получили одинаковую метку
-- времени, и анализ «по дням» был бы вырожденным (одна строка).
-- Распределим заказы по последним 120 дням детерминированно,
-- чтобы получить содержательный временной ряд.
-- ---------------------------------------------------------
UPDATE orders
SET created_at =
        date_trunc('day', now())
      - ((id % 120) || ' days')::interval
      + ((id % 12) || ' hours')::interval;

-- Оплаченным платежам проставим время оплаты на 2 часа позже заказа.
UPDATE payments AS pay
SET paid_at = o.created_at + interval '2 hours'
FROM orders AS o
WHERE o.id = pay.order_id
  AND pay.status = 'paid';

-- В сценарии наполнения категория товара совпадала с продавцом
-- (seller_id = category_id), поэтому в каждой категории был ровно
-- один продавец и доля всегда составляла 100 %. Для содержательной
-- аналитики распределим товары по категориям независимо от продавца:
-- блоки по 10 подряд идущих товаров поочерёдно относятся к разным
-- категориям, поэтому в каждой категории присутствуют все продавцы.
UPDATE products
SET category_id = (((id - 1) / 10) % 10) + 1;

-- Проверка: сколько дней и заказов участвует в аналитике.
SELECT
    COUNT(*)                        AS orders_total,
    COUNT(DISTINCT created_at::date) AS distinct_days,
    MIN(created_at)::date           AS first_day,
    MAX(created_at)::date           AS last_day
FROM orders;


-- =========================================================
-- Задание 1. Рейтинг товаров по цене внутри категории
-- с помощью ROW_NUMBER, RANK и DENSE_RANK.
-- =========================================================

-- 1.1. Различие функций на строках с равными значениями.
-- Во вспомогательном наборе есть повторяющиеся значения 100 и 90.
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

-- 1.2. Применение к товарам: первые 20 строк рейтинга
-- внутри категории «Смартфоны» (category_id = 4).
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

-- Пояснение: при отсутствии равных цен все три функции дают
-- одинаковые номера. На строках с равной ценой ROW_NUMBER
-- нумерует их подряд (1, 2, 3, 4), RANK даёт одинаковый ранг
-- и пропускает следующие номера (1, 1, 3, 4), а DENSE_RANK
-- даёт одинаковый ранг без пропусков (1, 1, 2, 3).
-- В таблице products цены уникальны, поэтому различие
-- наглядно показано в запросе 1.1.


-- =========================================================
-- Задание 2. Три самых дорогих товара в каждой категории.
-- Нумерация в окне и фильтрация во внешнем запросе через CTE.
-- =========================================================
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


-- =========================================================
-- Задание 3. Нарастающий итог выручки по дням.
-- Выручка = сумма(количество * цена) по оплаченным
-- и доставленным заказам.
-- =========================================================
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


-- =========================================================
-- Задание 4. Доля выручки каждого продавца в выручке
-- его категории: SUM(...) OVER (PARTITION BY ...).
-- =========================================================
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


-- =========================================================
-- Задание 5. LAG и LEAD: сравнение выручки текущего дня
-- с предыдущим и следующим, расчёт прироста.
-- =========================================================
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


-- =========================================================
-- Задание 6. Одна задача двумя способами:
-- товары с ценой выше средней цены своей категории.
-- =========================================================

-- 6.1. Способ 1 — оконная функция AVG() OVER (PARTITION BY).
-- Детальные строки товаров сохраняются рядом со средней ценой.
-- Оконные функции вычисляются после WHERE, поэтому фильтр
-- по вычисленному окну вынесен во внешний запрос.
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

-- 6.2. Способ 2 — обычная группировка + соединение с подзапросом.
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

-- Пояснение: оконная функция удобнее тем, что не требует
-- отдельного подзапроса и повторного соединения: средняя цена
-- по категории вычисляется «на лету» и доступна в той же
-- строке, что и детальные данные. Обычная группировка
-- схлопывает строки, поэтому для сохранения детализации
-- приходится сначала агрегировать, а затем соединять результат
-- с исходной таблицей. Результаты обоих запросов совпадают.
