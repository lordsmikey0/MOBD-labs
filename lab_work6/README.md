# Лабораторная работа №6 — Современные возможности PostgreSQL и оптимизация запросов

**Дисциплина:** Математические основы баз данных  
**Предметная область:** Маркетплейс  
**СУБД:** PostgreSQL 18  
**Инструмент:** pgAdmin 4  
**Автор:** Провкин Алексей Сергеевич, БВТ2502  
**Год:** 2026

## Содержание

1. [Цель работы](#цель-работы)
2. [Исходные данные](#исходные-данные)
3. [Характеристики товаров в JSONB](#1-характеристики-товаров-в-jsonb)
4. [Извлечение значений и поиск по фрагменту](#2-извлечение-значений-и-поиск-по-фрагменту)
5. [Планы выполнения до добавления индексов](#3-планы-выполнения-до-добавления-индексов)
6. [Сравнение планов после добавления B-tree](#4-сравнение-планов-после-добавления-b-tree)
7. [Поиск по JSONB с GIN](#5-поиск-по-jsonb-с-gin)
8. [Сравнение времени массовой вставки](#6-сравнение-времени-массовой-вставки)
9. [Вывод](#вывод)

## Цель работы

Освоить хранение характеристик товаров в JSONB и оценить влияние индексов B-tree и GIN на выполнение запросов и массовую вставку. Сравнить планы по типу сканирования, фактическому времени и обращениям к буферам.

## Исходные данные

Используется сквозная база маркетплейса из [лабораторной работы №1](../lab_work1/README.md) с тестовыми данными из [лабораторной работы №2](../lab_work2/README.md). На момент выполнения в базе `postgres` было 1500 товаров в восьми категориях и 1204 заказа.

Все команды приведены в [queries.sql](queries.sql). Для просмотра каждого плана и таблицы результатов блоки выполняются последовательно в одной вкладке Query Tool.

## 1. Характеристики товаров в JSONB

**Задача.** Добавить столбец для характеристик и заполнить его для разных категорий товаров.

```sql
ALTER TABLE public.products ADD COLUMN IF NOT EXISTS attributes jsonb;

UPDATE public.products AS p
SET attributes = CASE p.category_id
    WHEN 5 THEN jsonb_build_object(
        'screen_inches', 6.1 + (p.id / 8 % 4) * 0.1,
        'storage_gb', (ARRAY[64, 128, 256])[1 + p.id / 8 % 3])
    WHEN 6 THEN jsonb_build_object(
        'ram_gb', (ARRAY[8, 16, 32])[1 + p.id / 8 % 3],
        'wifi', CASE WHEN p.id / 8 % 31 = 0 THEN 'Wi-Fi 7' ELSE 'Wi-Fi 6' END)
    WHEN 7 THEN jsonb_build_object('wireless', p.id / 8 % 2 = 0)
    WHEN 8 THEN jsonb_build_object('material', 'wood')
    WHEN 9 THEN jsonb_build_object('power_w', 5 + p.id / 8 % 16)
    WHEN 10 THEN jsonb_build_object('pages', 200 + p.id / 8)
    WHEN 11 THEN jsonb_build_object('pages', 300 + p.id / 8, 'language', 'ru')
    WHEN 12 THEN jsonb_build_object('weight_kg', 1 + p.id / 8 % 10)
END
WHERE p.attributes IS NULL AND p.category_id BETWEEN 5 AND 12;

SELECT c.name AS category, COUNT(*) AS products,
       COUNT(p.attributes) AS with_attributes,
       (array_agg(p.attributes ORDER BY p.id))[1] AS example
FROM public.products AS p
JOIN public.categories AS c ON c.id = p.category_id
GROUP BY c.id, c.name
ORDER BY c.id;
```

Набор ключей зависит от категории. У смартфонов хранятся диагональ и объём памяти, у ноутбуков — оперативная память и версия Wi-Fi, у книг — число страниц, у светильников — мощность. Проверочная выборка показала, что JSONB заполнен у всех 1500 товаров.

![Количество заполненных характеристик и примеры JSONB по восьми категориям](assets/task01_attributes.png)

## 2. Извлечение значений и поиск по фрагменту

**Задача.** Извлечь значения операторами `->` и `->>`, затем найти товары по фрагменту JSONB с помощью `@>`.

```sql
SELECT id, attributes -> 'ram_gb' AS ram_json,
       pg_typeof(attributes -> 'ram_gb') AS json_type,
       attributes ->> 'ram_gb' AS ram_text,
       pg_typeof(attributes ->> 'ram_gb') AS text_type
FROM public.products
WHERE category_id = 6
ORDER BY id
LIMIT 5;

SELECT id, attributes ->> 'ram_gb' AS ram_gb,
       attributes ->> 'wifi' AS wifi
FROM public.products
WHERE attributes @> '{"wifi": "Wi-Fi 7"}'::jsonb
ORDER BY id;
```

Оператор `->` возвращает значение типа `jsonb`, а `->>` — текст типа `text`. Это подтверждают столбцы `json_type` и `text_type` для одинаковых значений оперативной памяти.

![Операторы извлечения JSONB и типы их результатов](assets/task02_extract.png)

Фрагмент `{"wifi": "Wi-Fi 7"}` найден у семи товаров. Оператор `@>` проверяет наличие пары «ключ — значение» внутри документа с характеристиками.

![Семь товаров с Wi-Fi 7](assets/task02_contains.png)

## 3. Планы выполнения до добавления индексов

**Задача.** Получить исходные планы двух запросов из предыдущих работ.

Перед измерениями выполнена команда `ANALYZE` для таблиц `orders` и `products`. Время взято из строки `Execution Time` в плане. `BUFFERS` показывает обращения к страницам данных и индексов.

### 3.1. Сортировка заказов

Запрос из [лабораторной работы №2, задание 5](../lab_work2/queries.sql) выбирает первые 15 заказов по статусу и убыванию суммы.

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, user_id, status, total_amount, created_at
FROM public.orders
ORDER BY status ASC, total_amount DESC
LIMIT 15;
```

План использует `Seq Scan` по всем 1204 заказам, затем сортировку `top-N heapsort`. Время выполнения — 0,416 мс.

![Сортировка заказов до B-tree: последовательное сканирование и Sort](assets/task03_orders_before.png)

### 3.2. Товары дороже средней цены

Запрос из [лабораторной работы №3, задание 5.1](../lab_work3/queries.sql) вычисляет среднюю цену и отбирает 20 самых дорогих товаров выше этой границы.

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT p.title, p.price
FROM public.products AS p
WHERE p.price > (SELECT AVG(price) FROM public.products)
ORDER BY p.price DESC
LIMIT 20;
```

Первый `Seq Scan` читает 1500 строк для расчёта средней цены. Второй `Seq Scan` находит 737 товаров дороже среднего. Узел `Sort` определяет первые 20. Время выполнения — 0,714 мс.

![Выборка товаров дороже среднего до B-tree](assets/task03_products_before.png)

## 4. Сравнение планов после добавления B-tree

**Задача.** Подобрать индексы по условиям запросов и повторить измерения.

```sql
CREATE INDEX idx_lab06_orders_status_total
    ON public.orders (status ASC, total_amount DESC);

CREATE INDEX idx_lab06_products_price
    ON public.products (price);
```

Составной индекс заказов повторяет порядок `ORDER BY status ASC, total_amount DESC`. После его добавления PostgreSQL читает первые 15 записей через `Index Scan` в нужном порядке. Отдельный узел сортировки исчезает.

![Сортировка заказов через составной B-tree](assets/task04_orders_after.png)

Индекс по цене используется дважды. Для средней цены PostgreSQL читает все 1500 цен через `Index Only Scan`. В этом плане `Heap Fetches = 0`. Для выборки товаров используется `Index Scan Backward` с условием `price > AVG(price)`. Обратный обход даёт порядок по убыванию цены, поэтому чтение останавливается после первых 20 подходящих товаров.

![Index Only Scan для средней цены и Index Scan Backward для выборки](assets/task04_products_after.png)

| Запрос | План до добавления | План после добавления | До, мс | После, мс | Обращения к общим буферам, до → после |
|---|---|---|---:|---:|---:|
| Первые 15 заказов | `Seq Scan` и `Sort` | `Index Scan` | 0,416 | 0,085 | 19 → 17 |
| 20 товаров дороже средней цены | Два `Seq Scan` и `Sort` | `Index Only Scan` и `Index Scan Backward` | 0,714 | 0,428 | 120 → 29 |

## 5. Поиск по JSONB с GIN

**Задача.** Создать GIN-индекс и подтвердить его использование в запросе с `@>`.

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title, attributes ->> 'wifi' AS wifi
FROM public.products
WHERE attributes @> '{"wifi": "Wi-Fi 7"}'::jsonb;
```

До создания индекса PostgreSQL выполняет `Seq Scan`, находит 7 подходящих товаров и отбрасывает 1493 строки. Время выполнения — 0,538 мс, обращений к общим буферам — 60.

![Поиск по JSONB до GIN: Seq Scan](assets/task05_gin_before.png)

```sql
CREATE INDEX idx_lab06_products_attributes_gin
    ON public.products USING gin (attributes jsonb_path_ops);
```

Для поиска по вхождению используется класс операторов `jsonb_path_ops`. После создания индекса узел `Bitmap Index Scan` находит кандидатов, а `Bitmap Heap Scan` извлекает строки и проверяет условие вхождения. Запрос возвращает те же 7 строк. Время выполнения — 0,056 мс, обращений к общим буферам — 10.

![Поиск по JSONB после GIN: Bitmap Index Scan и Bitmap Heap Scan](assets/task05_gin_after.png)

## 6. Сравнение времени массовой вставки

**Задача.** Измерить стоимость обслуживания индексов при вставке одинакового набора записей.

Из 1500 товаров сформирован набор из 60 000 строк. Один и тот же `INSERT … SELECT` выполнялся в две временные таблицы одинаковой структуры. В первой не было индексов, во второй созданы B-tree по цене и GIN по характеристикам. Перед каждой парой вставок таблицы очищались, а порядок вариантов чередовался. Выполнено по пять замеров для каждого варианта.

Время каждого `INSERT` измеряется через `clock_timestamp()`. Медиана определяется функцией `percentile_cont(0.5)`.

```sql
DO $$
DECLARE
    run_no integer;
    target text;
    started_at timestamptz;
    inserted_rows bigint;
    elapsed_ms numeric;
BEGIN
    FOR run_no IN 1..5 LOOP
        TRUNCATE pg_temp.lab06_insert_plain, pg_temp.lab06_insert_indexed;
        FOR target IN
            SELECT table_name
            FROM (VALUES ('lab06_insert_plain'), ('lab06_insert_indexed')) AS t(table_name)
            ORDER BY CASE WHEN run_no % 2 = 1 THEN table_name END DESC,
                     table_name ASC
        LOOP
            started_at := clock_timestamp();
            EXECUTE format(
                'INSERT INTO pg_temp.%I SELECT * FROM pg_temp.lab06_insert_source', target
            );
            GET DIAGNOSTICS inserted_rows = ROW_COUNT;
            elapsed_ms := EXTRACT(EPOCH FROM clock_timestamp() - started_at) * 1000;
            INSERT INTO pg_temp.lab06_insert_runs
            VALUES (run_no, target, inserted_rows, elapsed_ms);
        END LOOP;
    END LOOP;
END;
$$;
```

```sql
SELECT CASE variant WHEN 'lab06_insert_plain' THEN 'Без индексов'
                    ELSE 'B-tree и GIN' END AS "Вариант",
       COUNT(*) AS "Повторов",
       MIN(inserted_rows) AS "Строк за вставку",
       ROUND(percentile_cont(0.5) WITHIN GROUP (ORDER BY elapsed_ms)::numeric, 3)
           AS "Медиана, мс"
FROM pg_temp.lab06_insert_runs
GROUP BY variant
ORDER BY variant DESC;
```

| Вариант | Строк за вставку | Повторов | Медиана, мс |
|---|---:|---:|---:|
| Без индексов | 60 000 | 5 | 34,644 |
| С B-tree и GIN | 60 000 | 5 | 215,921 |

В этом эксперименте медианное время вставки с индексами было в 6,23 раза больше. При записи PostgreSQL дополнительно обновляет структуры обоих индексов.

![Медианное время массовой вставки с индексами и без них](assets/task06_insert_benchmark.png)

## Вывод

Характеристики всех товаров сохранены в JSONB и проверены запросами на извлечение и вхождение. Составной B-tree убрал сортировку заказов, индекс по цене ускорил выборку товаров дороже среднего, а GIN заменил последовательное сканирование при поиске по фрагменту JSONB. Эксперимент с массовой вставкой показал стоимость поддержки индексов при записи, поэтому их выбор обоснован конкретными запросами чтения и подтверждён планами выполнения.
