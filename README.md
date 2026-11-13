# Базы данных. Маркетплейс

Учебный проект по дисциплине «Базы данных». Проект показывает полный путь от схемы
до аналитики: проектирование, наполнение, запросы, соединения, оконные функции,
транзакции, серверная логика, JSONB, индексы и итоговая сборка.

**Автор:** Лёвин Михаил, группа БВТ2502  
**СУБД:** PostgreSQL 18.6  
**Инструменты:** `psql`, pgAdmin 4

## Структура репозитория

```text
МОБД/
├── README.md                                этот файл, точка входа
├── PR_LR1.md … PR_LR7.md                    исходные отчёты по работам
├── lab01/
│   ├── README_LR1.md                        описание работы 1
│   ├── lab1.sql                             схема базы
│   └── lab01_sceme.png                      ER-диаграмма
├── lab02/
│   ├── README_LR2.md
│   └── lab2.sql
├── lab03/
│   ├── README_LR3.md
│   └── lab3.sql
├── lab04/
│   ├── README_LR4.md
│   └── lab4.sql
├── lab05/
│   ├── README_LR5.md
│   └── lab5.sql
├── lab06/
│   ├── README_LR6.md
│   └── lab6.sql
├── lab07/
│   ├── README_LR7.md
│   └── lab7.sql
└── Учебное пособие МОБД.pdf                 учебное пособие
```

Каждая папка `labNN` содержит описание работы `README_LR{n}.md` и её SQL-скрипт
`lab{n}.sql`. Файлы не зависят от других папок, кроме порядка запуска.

## Лабораторные работы

| № | Тема | Главный результат | Скрипт | Описание |
|---:|---|---|---|---|
| 1 | Проектирование схемы | 13 таблиц, 13 PK, 18 FK, схема в 3НФ | [`lab01/lab1.sql`](lab01/lab1.sql) | [`lab01/README_LR1.md`](lab01/README_LR1.md) |
| 2 | Наполнение и выборки | 1200 товаров, 1000 заказов, 3000 позиций, 8 блоков выборок | [`lab02/lab2.sql`](lab02/lab2.sql) | [`lab02/README_LR2.md`](lab02/README_LR2.md) |
| 3 | Соединения и представления | 700 товаров без отзывов, 10 категорий по 120 товаров, 3 представления | [`lab03/lab3.sql`](lab03/lab3.sql) | [`lab03/README_LR3.md`](lab03/README_LR3.md) |
| 4 | Оконные функции | Рейтинги, доли, топ-3 в группе, сравнение двух способов на 605 строках | [`lab04/lab4.sql`](lab04/lab4.sql) | [`lab04/README_LR4.md`](lab04/README_LR4.md) |
| 5 | Транзакции и триггеры | Атомарный заказ, аудит цены, рейтинг без расхождений | [`lab05/lab5.sql`](lab05/lab5.sql) | [`lab05/README_LR5.md`](lab05/README_LR5.md) |
| 6 | JSONB и индексы | Ускорение Q2 в 3,70 раза, замедление вставки в 7,09 раза | [`lab06/lab6.sql`](lab06/lab6.sql) | [`lab06/README_LR6.md`](lab06/README_LR6.md) |
| 7 | Итоговый проект | 14 таблиц, 53 ограничения, 1002 заказа, один скрипт сборки | [`lab07/lab7.sql`](lab07/lab7.sql) | [`lab07/README_LR7.md`](lab07/README_LR7.md) |

Исходные отчёты с решениями, проверками и результатами лежат в
[`PR_LR1.md`](PR_LR1.md)–[`PR_LR7.md`](PR_LR7.md).

## Требования

- PostgreSQL 18.x (проект проверен на 18.6).
- `psql` или pgAdmin 4.
- Microsoft Word или LibreOffice — только для чтения документов `.docx`.

## Быстрый старт

Создайте учебную базу и запустите скрипты по порядку. Все команды выполняются
из корня репозитория.

```bash
createdb -U postgres marketplace
psql -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab01/lab1.sql
psql -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab02/lab2.sql
psql -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab03/lab3.sql
psql -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab04/lab4.sql
psql -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab05/lab5.sql
psql -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab06/lab6.sql
```

Флаг `ON_ERROR_STOP=1` останавливает выполнение при первой ошибке.

Итоговая работа запускается в отдельной пустой базе. Скрипт `lab07/lab7.sql`
сам создаёт все объекты и данные.

```bash
createdb marketplace_final
psql -U postgres -d marketplace_final -v ON_ERROR_STOP=1 -f lab07/lab7.sql
```

## Схема данных

Основные таблицы:

- справочники: `users`, `sellers`, `categories`;
- каталог: `products`, `stock`;
- корзина и заказ: `carts`, `cart_items`, `orders`, `order_items`;
- исполнение: `addresses`, `payments`, `deliveries`;
- обратная связь: `reviews`.

Связи `M:N` реализованы через `cart_items` и `order_items`. Иерархия категорий
построена на самоссылке `categories.parent_id`. ER-диаграмма находится в
[`lab01/lab01_sceme.png`](lab01/lab01_sceme.png), SQL-определение — в
[`lab01/lab1.sql`](lab01/lab1.sql).

## Проверка результатов

После работ 1–3 проверьте ключевые значения.

```sql
SELECT COUNT(*) AS products FROM products;          -- 1200
SELECT COUNT(*) AS orders FROM orders;              -- 1000
SELECT COUNT(*) AS order_items FROM order_items;    -- 3000
SELECT COUNT(*) AS no_reviews FROM (
    SELECT p.id
    FROM products AS p
    LEFT JOIN reviews AS r ON r.product_id = p.id
    WHERE r.id IS NULL
) AS q;                                             -- 700
```

После работы 5 количество заказов и позиций растёт: транзакция `COMMIT` добавляет
один заказ и одну позицию, вызов `place_order` — ещё один заказ и две позиции.
Поэтому после `lab05/lab5.sql` ожидается 1002 заказа и 3003 позиции.

Для лабораторной работы 7 ожидается:

- код завершения `0`;
- 14 таблиц и 53 именованных ограничения;
- 1002 заказа, 3003 позиции, 500 отзывов;
- `rating_mismatches = 0`;
- повторный запуск не требует ручной очистки базы.

## Порядок запуска и важные замечания

- Запускайте работы 1–6 по порядку: работа 3 использует данные работы 2,
  работы 4–6 используют схему и данные предыдущих работ.
- `lab06/lab6.sql` удаляет и создаёт индексы для чистоты замеров. В рабочей базе
  так делать нельзя.
- `lab07/lab7.sql` содержит `DROP ... CASCADE` для воспроизводимой сборки.
  Это допустимо только в учебной базе.
- Для `deliveries` допустимы статусы `pending`, `created`, `shipped`, `in_transit`,
  `delivered`, `cancelled`. Если в вашей копии схемы `pending` запрещён,
  используйте `created`.
- Внешние ключи в PostgreSQL не индексируются автоматически. Индексы по внешним
  ключам добавлены явно в `lab06/lab6.sql`.
- Числа в отчётах получены на данных, которые создают скрипты. Функция `random()`
  делает отдельные значения недетерминированными.
