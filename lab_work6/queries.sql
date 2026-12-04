-- Лабораторная работа №6. Современные возможности PostgreSQL и оптимизация запросов.

-- 1. Характеристики товаров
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

-- 2. Извлечение значений и поиск по фрагменту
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

-- 3. Планы выполнения до добавления индексов
BEGIN;

-- При повторном запуске исходный план снимается без индексов этой работы.
DROP INDEX IF EXISTS public.idx_lab06_orders_status_total,
                     public.idx_lab06_products_price,
                     public.idx_lab06_products_attributes_gin;

ANALYZE public.orders;
ANALYZE public.products;

-- 3а. Сортировка заказов. Лабораторная работа №2, задание 5.
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, user_id, status, total_amount, created_at
FROM public.orders
ORDER BY status ASC, total_amount DESC
LIMIT 15;

-- 3б. Товары дороже среднего. Лабораторная работа №3, задание 5.1.
EXPLAIN (ANALYZE, BUFFERS)
SELECT p.title, p.price
FROM public.products AS p
WHERE p.price > (SELECT AVG(price) FROM public.products)
ORDER BY p.price DESC
LIMIT 20;

-- 4. Составной и одноколоночный B-tree
CREATE INDEX idx_lab06_orders_status_total
    ON public.orders (status ASC, total_amount DESC);

CREATE INDEX idx_lab06_products_price
    ON public.products (price);

-- 4а. Сортировка заказов с индексом
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, user_id, status, total_amount, created_at
FROM public.orders
ORDER BY status ASC, total_amount DESC
LIMIT 15;

-- 4б. Товары дороже среднего с индексом
EXPLAIN (ANALYZE, BUFFERS)
SELECT p.title, p.price
FROM public.products AS p
WHERE p.price > (SELECT AVG(price) FROM public.products)
ORDER BY p.price DESC
LIMIT 20;

-- 5а. Поиск по JSONB до GIN
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title, attributes ->> 'wifi' AS wifi
FROM public.products
WHERE attributes @> '{"wifi": "Wi-Fi 7"}'::jsonb;

-- 5б. Поиск по JSONB после добавления GIN
CREATE INDEX idx_lab06_products_attributes_gin
    ON public.products USING gin (attributes jsonb_path_ops);

EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title, attributes ->> 'wifi' AS wifi
FROM public.products
WHERE attributes @> '{"wifi": "Wi-Fi 7"}'::jsonb;

COMMIT;

-- 6. Сравнение массовой вставки с индексами и без индексов
BEGIN;

CREATE TEMP TABLE lab06_insert_source ON COMMIT DROP AS
SELECT p.category_id, p.price, p.attributes
FROM public.products AS p
CROSS JOIN generate_series(1, 40);

CREATE TEMP TABLE lab06_insert_plain (
    category_id integer,
    price numeric(12,2),
    attributes jsonb
) ON COMMIT DROP;

CREATE TEMP TABLE lab06_insert_indexed
    (LIKE lab06_insert_plain) ON COMMIT DROP;

CREATE INDEX ON lab06_insert_indexed (price);
CREATE INDEX ON lab06_insert_indexed USING gin (attributes jsonb_path_ops);

CREATE TEMP TABLE lab06_insert_runs (
    run_no integer,
    variant text,
    inserted_rows bigint,
    elapsed_ms numeric
) ON COMMIT DROP;

-- Два варианта получают один набор строк. Порядок запуска чередуется.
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

SELECT CASE variant WHEN 'lab06_insert_plain' THEN 'Без индексов'
                    ELSE 'B-tree и GIN' END AS "Вариант",
       COUNT(*) AS "Повторов",
       MIN(inserted_rows) AS "Строк за вставку",
       ROUND(percentile_cont(0.5) WITHIN GROUP (ORDER BY elapsed_ms)::numeric, 3)
           AS "Медиана, мс"
FROM pg_temp.lab06_insert_runs
GROUP BY variant
ORDER BY variant DESC;

COMMIT;
