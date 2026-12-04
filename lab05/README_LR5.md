# Лабораторная работа №5. Транзакции, PL/pgSQL и триггеры

> [К оглавлению](../README.md) · Предыдущая: [ЛР4](../lab04/README_LR4.md) · Следующая: [ЛР6](../lab06/README_LR6.md)

Пятая работа переносит часть бизнес-логики в базу данных. Транзакции защищают
связанные изменения, функция `place_order` оформляет заказ целиком,
а триггеры поддерживают аудит цены и рейтинг товара.

## Техническое задание

| № | Пункт ТЗ | Что проверяется | Реализация |
|---:|---|---|---|
| 1 | Транзакция с `COMMIT` | Несколько изменений фиксируются вместе | Заказ, позиция и списание остатка в одном блоке `BEGIN … COMMIT` |
| 2 | Транзакция с ошибкой и `ROLLBACK` | Ошибка отменяет всю транзакцию | Нарушение `chk_products_price`, затем `ROLLBACK` |
| 3 | Функция `place_order` | Атомарное оформление заказа и проверка остатка | Проверки, блокировка `FOR UPDATE`, `INSERT` и `UPDATE` |
| 4 | Функция `seller_revenue` | Выручка продавца за период | Сумма позиций оплаченных и доставленных заказов |
| 5 | Триггер аудита изменения цены | Журнал изменений цены | `trg_products_price_audit` и `log_product_price_change()` |
| 6 | Триггер пересчёта рейтинга | Средний рейтинг совпадает с отзывами | `trg_refresh_product_rating` и `refresh_product_rating()` |
| 7 | Контроль целостности | Нет расхождений рейтинга и остатков | Запрос `rating_mismatches`, проверки числа заказов |

## Цель

Освоить `BEGIN`, `COMMIT` и `ROLLBACK`, научиться писать функции на PL/pgSQL,
обрабатывать ошибки через `RAISE` и `EXCEPTION`, создавать строковые триггеры
`BEFORE` и `AFTER` и обосновывать размещение логики на стороне СУБД.

## Зависимости и запуск

Работа использует схему и данные работ 2–4. База — `marketplace`.

```bash
psql -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab05/lab5.sql
```

Команда выполняется из корня репозитория.

Скрипт добавляет столбец `products.rating`, создаёт журнал `product_price_audit`,
функции и триггеры.

## Подготовка схемы

```sql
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
```

После создания столбца рейтинг заполняется по уже имеющимся отзывам.
Денормализованное поле ускоряет чтение карточки товара. Согласованность
обеспечивает триггер.

## Реализация по пунктам ТЗ

### 1. Транзакция с COMMIT

**Требование.** Создать заказ, позицию и уменьшить остаток товара. Все три
изменения должны зафиксироваться вместе.

```sql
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
```

**Что происходит.** `currval` возвращает номер только что созданного заказа.
Остаток товара 1 уменьшается на 2. `COMMIT` фиксирует заказ, позицию и списание
одной транзакцией.

**Результат.** Остаток товара 1 — **77 → 75**.

### 2. Транзакция с ошибкой и ROLLBACK

**Требование.** Показать, что ошибка отменяет все изменения транзакции, включая
уже выполненные.

```sql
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
```

**Что происходит.** Сначала остаток товара 2 уменьшается на 5. Затем `UPDATE`
пытается записать цену `-1` и нарушает ограничение `chk_products_price`. Блок
`EXCEPTION` перехватывает ошибку, после чего `ROLLBACK` отменяет транзакцию.

**Результат.** Остаток товара 2 до и после — **25 → 25**. Списание отменено.

### 3. Функция place_order

**Требование.** Оформить заказ из нескольких товаров атомарно. При нехватке
товара или другой ошибке частичных изменений быть не должно.

```sql
CREATE OR REPLACE FUNCTION place_order(
    p_user_id BIGINT, p_address_id BIGINT,
    p_product_ids BIGINT[], p_quantities INTEGER[]
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    -- ... v_order_id, v_i, v_product, v_qty, v_price, v_stock, v_items
BEGIN
    v_items := COALESCE(array_length(p_product_ids, 1), 0);
    -- ... проверки массивов, пользователя и адреса
    FOR v_i IN 1..v_items LOOP
        v_product := p_product_ids[v_i];
        v_qty     := p_quantities[v_i];
        SELECT quantity INTO v_stock FROM stock WHERE product_id = v_product FOR UPDATE;
        -- ... проверки количества, активности товара и остатка, RAISE EXCEPTION
    END LOOP;
    INSERT INTO orders (user_id, address_id, status)
    VALUES (p_user_id, p_address_id, 'new')
    RETURNING id INTO v_order_id;
    -- ... цикл: INSERT INTO order_items, UPDATE stock
    RETURN v_order_id;
END;
$$;
```

**Что происходит.** Функция проверяет входные данные, пользователя, адрес,
активность товара и остаток. Строки склада блокируются через `FOR UPDATE`.
Только после всех проверок она создаёт заказ, позиции и списывает остатки.

Успешный вызов:

```sql
SELECT quantity AS stock_p1_before FROM stock WHERE product_id = 1;
SELECT quantity AS stock_p2_before FROM stock WHERE product_id = 2;

SELECT place_order(
    1,
    1,
    ARRAY[1, 2]::BIGINT[],
    ARRAY[2, 3]::INTEGER[]
) AS new_order_id;

SELECT quantity AS stock_p1_after,
       (SELECT quantity FROM stock WHERE product_id = 2) AS stock_p2_after
FROM stock WHERE product_id = 1;
```

**Результат.** Номер заказа — **1002**. Остаток товара 1 — **75 → 73**,
товара 2 — **25 → 22**. При запросе `ARRAY[999999]` функция вызывает исключение
«Недостаточно товара 1 на складе: доступно 73, запрошено 999999», число заказов
остаётся **1002**. При повторной передаче товара 5 заказов тоже **1002**,
остаток товара 5 — **45**.

### 4. Функция seller_revenue

**Требование.** Посчитать выручку продавца за период. Учитываются только
оплаченные и доставленные заказы.

```sql
CREATE OR REPLACE FUNCTION seller_revenue(
    p_seller_id BIGINT, p_from DATE, p_to DATE
)
RETURNS NUMERIC
LANGUAGE plpgsql
AS $$
DECLARE
    v_revenue NUMERIC(14,2) := 0; v_orders INTEGER := 0;
BEGIN
    IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN
        RAISE EXCEPTION 'Некорректный период: % .. %', p_from, p_to;
    END IF;
    SELECT COALESCE(SUM(oi.quantity * oi.unit_price), 0), COUNT(DISTINCT o.id)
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
```

**Что происходит.** Функция проверяет период, суммирует позиции заказов и
считает число разных заказов. Результат выводится через `RAISE NOTICE` и
возвращается как `NUMERIC`.

**Результат.** Выручка продавца 1 за 120 дней — **16 484 247,40 руб.**,
продавца 2 — **5 352 435,02 руб.**

| Место | Продавец | Выручка, руб. |
|---:|---|---:|
| 1 | Продавец 1 | 16 484 247,40 |
| 2 | Продавец 6 | 9 549 908,50 |
| 3 | Продавец 9 | 7 992 125,14 |
| 4 | Продавец 7 | 7 159 814,10 |
| 5 | Продавец 3 | 7 094 678,68 |

### 5. Триггер аудита цены

**Требование.** Записывать в журнал каждое изменение цены товара. Изменение
других полей не должно создавать запись.

```sql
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
```

**Что происходит.** Триггер `AFTER UPDATE OF price` вызывает функцию для каждой
изменённой строки. Функция сравнивает `OLD.price` и `NEW.price` и при различии
пишет строку в `product_price_audit`.

**Результат.** Цена товара 3 изменена с **29 055,17** на **30 055,17 руб.**
В журнале появилась **одна** запись с `changed_by = postgres`. Обновление только
названия товара новую запись не создаёт.

### 6. Триггер рейтинга

**Требование.** Поддерживать поле `products.rating` в согласии с отзывами при
вставке, изменении оценки и удалении отзыва.

```sql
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
```

```sql
DROP TRIGGER IF EXISTS trg_refresh_product_rating ON reviews;

CREATE TRIGGER trg_refresh_product_rating
AFTER INSERT OR UPDATE OF score OR DELETE ON reviews
FOR EACH ROW
EXECUTE FUNCTION refresh_product_rating();
```

**Что происходит.** Функция определяет товар по `NEW` или `OLD` и пересчитывает
средний рейтинг. Если отзывов нет, рейтинг равен 0. Триггер `AFTER` возвращает
`NULL`, потому что результат не используется.

**Результат.** Рейтинг товара 1200: **0 → 5 → 4 → 4,5 → 0**.

| Действие | Оценки | Рейтинг |
|---|---|---:|
| Исходно | нет отзывов | 0,00 |
| Добавлен отзыв | 5 | 5,00 |
| Добавлен второй | 5, 3 | 4,00 |
| Оценка изменена на 4 | 5, 4 | 4,50 |
| Отзывы удалены | нет | 0,00 |

Контроль по всем товарам: расхождений между `products.rating` и расчётом
по `reviews` — **`rating_mismatches = 0`**.

## Результаты

| Проверка | Результат |
|---|---|
| Остаток после `COMMIT` | 77 → 75 |
| Остаток после `ROLLBACK` | 25 → 25 |
| Новый заказ | 1002, остатки 75/25 → 73/22 |
| Нехватка товара | заказов 1002 → 1002 |
| Запись аудита цены | 1 запись по товару 3 |
| Рейтинг товара 1200 | 0 → 5 → 4 → 4,5 → 0 |
| Расхождения рейтинга | `rating_mismatches = 0` |

## Проверка

```bash
psql -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab05/lab5.sql
```

Ожидается:

- остаток товара 1: 77 → 75 после `COMMIT`;
- остаток товара 2: 25 → 25 после `ROLLBACK`;
- новый заказ `1002`, остатки 75/25 → 73/22;
- выручка продавца 1 — 16 484 247,40 руб.;
- одна запись аудита по товару 3;
- рейтинг товара 1200: 0 → 5 → 4 → 4,5 → 0;
- `rating_mismatches = 0`.

## Ограничения

- `place_order` проверяет все позиции до создания заказа. Это снижает риск гонок,
  но при очень больших заказах увеличивает время удержания блокировок.
- Триггеры строковые. При массовом изменении отзывов функция вызывается
  для каждой строки.
- Аудит хранит только изменения цены. Другие поля товара не журналируются.
- `product_price_audit` не очищается при повторном запуске. Записи накапливаются.
- Логика в базе едина для всех клиентов, но её сложнее отлаживать и переносить
  на другую СУБД.
- Денормализованный `rating` требует триггера. Прямое изменение `products.rating`
  в обход отзывов нарушит согласованность.

## Файлы

- `lab5.sql` — транзакции, функции `place_order` и `seller_revenue`, два триггера.
- [`../PR_LR5.md`](../PR_LR5.md) — отчёт с полными текстами функций и результатами.
- [`../lab04/README_LR4.md`](../lab04/README_LR4.md) — предыдущая работа, оконные функции.
- [`../lab06/README_LR6.md`](../lab06/README_LR6.md) — следующая работа, JSONB и индексы.
- [`../README.md`](../README.md) — общее описание репозитория.
