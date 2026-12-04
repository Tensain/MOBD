# Лабораторная работа №6. JSONB, индексы и планы выполнения

> [К оглавлению](../README.md) · Предыдущая: [ЛР5](../lab05/README_LR5.md) · Следующая: [ЛР7](../lab07/README_LR7.md)

Шестая работа добавляет переменные характеристики товаров в формате `JSONB` и показывает цену индексов: чтение ускоряется, запись замедляется.

## Техническое задание

| № | Пункт ТЗ | Что проверяется | Реализация |
|---:|---|---|---|
| 1 | Добавить столбец `attributes JSONB` и заполнить его по категориям | Разные наборы полей у смартфонов, ноутбуков, книг и прочих товаров | `ALTER TABLE products ADD COLUMN attributes JSONB`; `UPDATE ... CASE` |
| 2 | Показать операторы `->` и `->>` | Разница между JSONB и текстом, приведение типа | Раздел 1, запрос 2.1 |
| 3 | Показать операторы `#>` и `#>>` | Доступ к вложенному объекту `dimensions` по пути | Раздел 2, запрос 2.2 |
| 4 | Показать операторы `@>` и `?` | Вхождение фрагмента и наличие ключа верхнего уровня | Раздел 3, запросы 2.3–2.4 |
| 5 | Снять планы `EXPLAIN (ANALYZE, BUFFERS)` до индексов | Узлы `Seq Scan` и число отброшенных строк | Раздел 4, запросы Q1–Q4 |
| 6 | Создать составной B-tree, индексы по FK и GIN | Соответствие индекса условию запроса | Раздел 5, 4 индекса и `ANALYZE` |
| 7 | Снять планы после индексов | Появление `Bitmap`/`Index Scan` и ускорение | Раздел 6, запросы Q1–Q4 |
| 8 | Измерить размеры объектов | Размер таблицы с индексами и каждого индекса | Раздел 7, `pg_size_pretty` |
| 9 | Измерить замедление вставки 50 000 строк | Сравнение таблицы с индексами и без них | Раздел 8, `DO`-блок с `clock_timestamp()` |
| 10 | Проверить результаты | Заполнение JSONB, узлы планов, порядок ускорения | Раздел «Проверка» |

## Цель

Освоить тип `JSONB` и операторы `->`, `->>`, `#>`, `#>>`, `@>`, `?`.
Научиться читать планы `EXPLAIN (ANALYZE, BUFFERS)`, создавать индексы B-tree
и GIN и измерять их влияние на чтение и вставку.

## Зависимости и запуск

Работа использует схему и данные работ 2–5. База — `marketplace`.

```bash
psql -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab06/lab6.sql
```

Команда выполняется из корня репозитория.

Скрипт добавляет столбец `products.attributes`, заполняет его, снимает планы
до и после индексации и выполняет замер массовой вставки.

## Подготовка

Скрипт отключает JIT и удаляет индексы, чтобы каждый запуск начинался
с состояния «до оптимизации».

```sql
SET jit = off;

DROP INDEX IF EXISTS idx_products_category_price;
DROP INDEX IF EXISTS idx_order_items_product;
DROP INDEX IF EXISTS idx_reviews_product;
DROP INDEX IF EXISTS idx_products_attributes_gin;

ALTER TABLE products
    ADD COLUMN IF NOT EXISTS attributes JSONB;
```

`jit = off` убирает разовую задержку компиляции и делает замеры сопоставимыми.

Характеристики заполняются одним `UPDATE` с `CASE` по категориям:

| Категория | Поля JSONB |
|---|---|
| Смартфоны (`4`) | `brand`, `screen_inches`, `storage_gb`, `color`, `dimensions` |
| Ноутбуки (`5`) | `brand`, `ram_gb`, `cpu`, `screen_inches`, `color` |
| Книги (`2`, `6`) | `author`, `pages`, `year`, `cover` |
| Остальные | `color`, `weight_g`, `material` |

```sql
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
    -- ... ветви для category_id = 5, category_id IN (2, 6) и ELSE
END;
```

Характеристики получили все **1200** товаров. Ключ `author` есть у **240** товаров —
по 120 в двух книжных категориях.

## Реализация по пунктам ТЗ

### 1. Извлечение полей

**Требование.** Показать операторы `->` и `->>` на одном запросе
и привести числовое поле к `INTEGER`.

```sql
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
```

**Что происходит.** `->>` возвращает текст, `->` возвращает `JSONB`.
Приведение `::INTEGER` нужно для числовых операций.

**Результат.** Выборка вернула 10 смартфонов из 1200 товаров с JSONB.
Поле `brand` имеет тип `TEXT`, поле `screen_inches_json` — тип `JSONB`.

### 2. Вложенный путь

**Требование.** Достать значения из вложенного объекта `dimensions`
оператором `#>>`.

```sql
SELECT
    id,
    title,
    attributes #>> '{dimensions,width_mm}'  AS width_mm,
    attributes #>> '{dimensions,height_mm}' AS height_mm
FROM products
WHERE category_id = 4
ORDER BY id
LIMIT 10;
```

**Что происходит.** `#>` принимает путь из ключей и возвращает `JSONB`,
`#>>` возвращает текст. Путь задаётся массивом `'{dimensions,width_mm}'`.

**Результат.** У товаров 31–39 ширина 81–89 мм, высота 141–149 мм.
У товара 40 ширина снова 70 мм: остаток от деления даёт период 20.

### 3. Фильтрация и проверка ключа

**Требование.** Найти документы по вхождению фрагмента оператором `@>`
и посчитать товары с ключом `author` оператором `?`.

```sql
SELECT
    id,
    title,
    attributes ->> 'brand' AS brand,
    attributes ->> 'color' AS color
FROM products
WHERE attributes @> '{"color": "black"}'
ORDER BY id
LIMIT 15;

SELECT
    COUNT(*) AS products_with_author
FROM products
WHERE attributes ? 'author';
```

**Что происходит.** `@>` проверяет вхождение фрагмента целиком, включая
вложенные объекты. `?` проверяет наличие ключа верхнего уровня.

**Результат.** Ключ `author` есть у **240** товаров — по 120 в категориях 2 и 6.
Фрагменту `{"color": "black"}` соответствуют **240** документов.

### 4. Планы до индексов

**Требование.** Снять планы четырёх запросов до индексации и увидеть,
что все они читают таблицу целиком.

```sql
-- Прогрев кеша, чтобы сравнивать «тёплые» планы.
SELECT COUNT(*) FROM products;
SELECT COUNT(*) FROM order_items;
SELECT COUNT(*) FROM reviews;

EXPLAIN (ANALYZE, BUFFERS)
SELECT order_id, quantity, unit_price
FROM order_items
WHERE product_id = 42;
```

**Что происходит.** `EXPLAIN` с `ANALYZE` выполняет запрос и показывает
фактические строки и блоки. `BUFFERS` добавляет работу с кешем.

```text
Seq Scan on order_items
  Filter: (product_id = 42)
  Rows Removed by Filter: 3001
  Buffers: shared hit=23
```

**Результат.**

| Запрос | Узел | Оценка строк | Факт. строк | Время, мс |
|---|---|---:|---:|---:|
| Q1: `category_id = 5 AND price < 3000` | `Seq Scan on products` | 7 | 4 | 0.328 |
| Q2: `order_items.product_id = 42` | `Seq Scan on order_items` | 2 | 2 | 0.270 |
| Q3: `reviews.product_id = 100` | `Seq Scan on reviews` | 1 | 1 | 0.061 |
| Q4: `attributes @> '{"color": "black"}' AND category_id = 4` | `Seq Scan on products` | 30 | 36 | 0.384 |

Все запросы читали таблицу целиком. `Rows Removed by Filter`: 1196, 3001, 499, 1164.

### 5. Индексы

**Требование.** Создать составной B-tree под условие «категория + цена»,
индексы по внешним ключам и GIN по `JSONB`.

```sql
CREATE INDEX IF NOT EXISTS idx_products_category_price
    ON products (category_id, price);

CREATE INDEX IF NOT EXISTS idx_order_items_product
    ON order_items (product_id);

CREATE INDEX IF NOT EXISTS idx_reviews_product
    ON reviews (product_id);

CREATE INDEX IF NOT EXISTS idx_products_attributes_gin
    ON products USING GIN (attributes);
```

```sql
ANALYZE products;
ANALYZE order_items;
ANALYZE reviews;
```

**Что происходит.** PostgreSQL не индексирует внешние ключи автоматически:
индекс нужен для соединений и проверок. `ANALYZE` обновляет статистику
после массового `UPDATE`; без него планировщик может выбрать неверную стратегию.

**Результат.** Созданы 4 индекса: 3 B-tree и 1 GIN. Порядок столбцов
`(category_id, price)` совпадает с условием Q1.

### 6. Планы после индексов

**Требование.** Снять те же планы после индексации и сравнить время.

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title, price
FROM products
WHERE category_id = 5
  AND price < 3000;

EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title
FROM products
WHERE attributes @> '{"color": "black"}' AND category_id = 4;
```

**Что происходит.** Планировщик заменяет `Seq Scan` на `Bitmap Heap Scan`
и `Index Scan`. Для Q4 два индекса объединяются узлом `BitmapAnd`.

```text
Bitmap Heap Scan on products
  Recheck Cond: ((attributes @> '{"color": "black"}') AND (category_id = 4))
  ->  BitmapAnd
        ->  Bitmap Index Scan on idx_products_attributes_gin
        ->  Bitmap Index Scan on idx_products_category_price
```

**Результат.**

| Запрос | Узел после | До, мс | После, мс | Ускорение |
|---|---|---:|---:|---:|
| Q1 | `Bitmap Heap Scan` + `idx_products_category_price` | 0.328 | 0.140 | ×2.34 |
| Q2 | `Bitmap Heap Scan` + `idx_order_items_product` | 0.270 | 0.073 | ×3.70 |
| Q3 | `Index Scan using idx_reviews_product` | 0.061 | 0.057 | ×1.07 |
| Q4 | `Bitmap Heap Scan` + `BitmapAnd` (B-tree + GIN) | 0.384 | 0.271 | ×1.42 |

Q1: `Index Cond` покрывает и категорию, и диапазон цены.
Q2: вместо 3003 строк прочитаны две; `Buffers` — 2 блока вместо 23.
Q3: таблица мала, выигрыш в пределах погрешности, но план уже индексный.
Q4: `BitmapAnd` объединяет 120 строк категории 4 и 240 документов
с чёрным цветом; пересечение — 36 строк.

### 7. Размеры объектов

**Требование.** Измерить размер таблицы `products` со всеми индексами
и размер каждого индекса.

```sql
SELECT
    pg_size_pretty(pg_total_relation_size('products'))            AS products_total,
    pg_size_pretty(pg_relation_size('idx_products_category_price')) AS idx_cat_price_size,
    pg_size_pretty(pg_relation_size('idx_products_attributes_gin')) AS idx_gin_size,
    pg_size_pretty(pg_relation_size('idx_order_items_product'))     AS idx_order_items_size,
    pg_size_pretty(pg_relation_size('idx_reviews_product'))         AS idx_reviews_size;
```

**Что происходит.** `pg_total_relation_size` считает таблицу вместе
с индексами, `pg_relation_size` — один объект.

**Результат.**

| Объект | Размер |
|---|---:|
| `products` со всеми индексами | 848 kB |
| `idx_products_category_price` | 64 kB |
| `idx_products_attributes_gin` | 88 kB |
| `idx_order_items_product` | 72 kB |
| `idx_reviews_product` | 32 kB |

GIN — самый большой индекс: он хранит отдельные ключи и значения документов.

### 8. Замер вставки

**Требование.** Сравнить вставку 50 000 строк в таблицу без индексов
и в таблицу с тремя индексами.

```sql
CREATE TABLE bench_no_idx (id BIGINT, category_id BIGINT,
                           price NUMERIC(12,2), title TEXT);
CREATE TABLE bench_idx    (id BIGINT, category_id BIGINT,
                           price NUMERIC(12,2), title TEXT);

CREATE INDEX bench_idx_category ON bench_idx (category_id);
CREATE INDEX bench_idx_price    ON bench_idx (price);
CREATE INDEX bench_idx_title    ON bench_idx (title);

DO $$
DECLARE
    t0 TIMESTAMPTZ; t1 TIMESTAMPTZ;
    v_no_idx_ms NUMERIC; v_idx_ms NUMERIC;
    v_rows INTEGER := 50000;
BEGIN
    -- ... замер без индексов, затем замер с индексами
    INSERT INTO bench_idx (id, category_id, price, title)
    SELECT g, (g % 10) + 1, (1000 + random() * 49000)::numeric(12,2), 'Товар ' || g
    FROM generate_series(1, v_rows) AS g;
    -- ...
    RAISE NOTICE 'Вставка % строк: без индексов — % мс, с индексами — % мс, замедление — x%',
        v_rows, v_no_idx_ms, v_idx_ms,
        ROUND(v_idx_ms / NULLIF(v_no_idx_ms, 0), 2);
END $$;
```

**Что происходит.** Время снимается функцией `clock_timestamp()` до и после
`INSERT ... generate_series`. Обе таблицы очищаются через `TRUNCATE`,
поэтому замер повторяем.

**Результат.**

| Сценарий | Строк | Время, мс | Замедление |
|---|---:|---:|---:|
| Без индексов | 50 000 | 165.04 | — |
| С тремя индексами | 50 000 | 1170.89 | ×7.09 |

Каждая вставка обновляет все индексы и пишет дополнительный WAL.
Поэтому индексы создают под конкретные запросы, а не на все столбцы.

## Результаты

| Метрика | Значение |
|---|---|
| Товаров с JSONB | 1200 |
| Товаров с ключом `author` | 240 |
| Лучшее ускорение чтения | Q2 — ×3.70 |
| Замедление вставки | ×7.09 |
| Размер GIN | 88 kB |
| Общий размер `products` | 848 kB |

## Проверка

```bash
psql -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab06/lab6.sql
```

Ожидается:

- `products.attributes` заполнен у 1200 товаров;
- Q1–Q4 до индексации используют `Seq Scan`;
- после индексации появляются `Bitmap`/`Index Scan`;
- Q2 ускоряется примерно в 3,70 раза;
- вставка 50 000 строк с индексами замедляется примерно в 7 раз.

Проверить наличие ключа `author` можно отдельно:

```sql
SELECT COUNT(*) FROM products WHERE attributes ? 'author';  -- 240
```

## Ограничения

- Время зависит от оборудования, кеша и версии PostgreSQL. Сравнивайте
  не абсолютные значения, а узлы плана и порядок величин.
- `SET jit = off` нужен только для чистоты учебного замера. В рабочей системе
  JIT обычно оставляют включённым.
- `lab6.sql` удаляет и создаёт индексы. В рабочей базе так делать нельзя.
- Замер вставки выполняется на отдельных таблицах `bench_no_idx` и `bench_idx`.
  Они удаляются в конце.
- Составной индекс `(category_id, price)` эффективен, когда условие использует
  левый префикс. Индекс по одному `price` здесь не создавался.
- GIN ускоряет поиск по JSONB, но занимает больше места и замедляет запись.

## Файлы

- [lab6.sql](lab6.sql) — скрипт работы: JSONB, запросы, индексы, планы, замер вставки.
- [PR_LR6.md](../PR_LR6.md) — описание изменений и полные планы выполнения.
- [README_LR5.md](../lab05/README_LR5.md) — предыдущая работа.
- [README_LR7.md](../lab07/README_LR7.md) — следующая работа.
- [README.md](../README.md) — оглавление курса.
