-- Лабораторная работа №5. Транзакции, целостность данных и серверная логика.
-- СПИСОК ЗАПРОСОВ


-- Задание 1.1. Связанные изменения с COMMIT.
-- Выполнять на базе из лабораторных работ №1 и №2.
BEGIN;

SELECT product_id, quantity FROM stock WHERE product_id = 1;

WITH new_order AS (
    INSERT INTO orders (user_id, total_amount)
    VALUES (26, 0)
    RETURNING id
)
INSERT INTO order_items (order_id, product_id, quantity, unit_price)
SELECT n.id, p.id, 2, p.price
FROM new_order AS n
CROSS JOIN products AS p
WHERE p.id = 1;

UPDATE orders
SET total_amount = (
    SELECT SUM(quantity * unit_price)
    FROM order_items
    WHERE order_id = orders.id
)
WHERE id = currval(pg_get_serial_sequence('orders', 'id'));

UPDATE stock
SET quantity = quantity - 2, updated_at = CURRENT_TIMESTAMP
WHERE product_id = 1;

COMMIT;

SELECT o.id, o.status, o.total_amount, oi.product_id, oi.quantity,
       oi.unit_price, s.quantity AS stock_quantity
FROM orders AS o
JOIN order_items AS oi ON oi.order_id = o.id
JOIN stock AS s ON s.product_id = oi.product_id
WHERE o.id = currval(pg_get_serial_sequence('orders', 'id'));

-- Задание 1.2. Намеренная ошибка и ROLLBACK.
-- В pgAdmin выполнять отдельно: BEGIN и команды до ошибки;
-- затем ошибочный UPDATE; затем ROLLBACK и проверочные SELECT.
SELECT COUNT(*) AS orders_before FROM orders;
SELECT product_id, quantity FROM stock WHERE product_id = 1;

BEGIN;

WITH new_order AS (
    INSERT INTO orders (user_id, total_amount)
    VALUES (26, 0)
    RETURNING id
)
INSERT INTO order_items (order_id, product_id, quantity, unit_price)
SELECT n.id, p.id, 1, p.price
FROM new_order AS n
CROSS JOIN products AS p
WHERE p.id = 1;

UPDATE stock
SET quantity = quantity - 1, updated_at = CURRENT_TIMESTAMP
WHERE product_id = 1;

-- Ожидаемая ошибка: нарушается CHECK (quantity >= 0).
UPDATE stock SET quantity = -1 WHERE product_id = 1;

ROLLBACK;

SELECT COUNT(*) AS orders_after FROM orders;
SELECT product_id, quantity FROM stock WHERE product_id = 1;
SELECT COUNT(*) AS rolled_back_order_rows
FROM orders
WHERE id = currval(pg_get_serial_sequence('orders', 'id'));
-- Последовательности не откатываются: пропуск id после ROLLBACK допустим.

-- Задание 2.1. Атомарное оформление заказа.
CREATE OR REPLACE FUNCTION place_order(
    p_user integer, p_product integer, p_qty integer
)
RETURNS integer
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_id integer;
    v_price numeric(12,2);
BEGIN
    IF p_qty IS NULL OR p_qty <= 0 THEN
        RAISE EXCEPTION 'Количество должно быть положительным';
    END IF;

    SELECT price INTO v_price
    FROM products
    WHERE id = p_product AND is_active;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Активный товар не найден (id=%)', p_product;
    END IF;

    INSERT INTO orders (user_id, total_amount)
    VALUES (p_user, 0)
    RETURNING id INTO v_order_id;

    -- Проверка остатка и списание выполняются одним UPDATE.
    -- При параллельных покупках строка склада блокируется до конца транзакции.
    UPDATE stock
    SET quantity = quantity - p_qty, updated_at = CURRENT_TIMESTAMP
    WHERE product_id = p_product AND quantity >= p_qty;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Недостаточно товара на складе (id=%)', p_product;
    END IF;

    INSERT INTO order_items (order_id, product_id, quantity, unit_price)
    VALUES (v_order_id, p_product, p_qty, v_price);

    UPDATE orders
    SET total_amount = v_price * p_qty
    WHERE id = v_order_id;

    RETURN v_order_id;
END;
$$;

-- Задание 2.2. Успешный вызов.
BEGIN;

SELECT place_order(26, 1, 2) AS new_order_id;

SELECT o.id, o.total_amount, oi.product_id, oi.quantity,
       oi.unit_price, s.quantity AS stock_quantity
FROM orders AS o
JOIN order_items AS oi ON oi.order_id = o.id
JOIN stock AS s ON s.product_id = oi.product_id
WHERE o.id = currval(pg_get_serial_sequence('orders', 'id'));

-- Тестовые изменения отменяются после просмотра результата.
ROLLBACK;

-- Задание 2.3. Нехватка товара и проверка атомарности.
-- Сначала выполнить три SELECT с исходным состоянием, затем ошибочный
-- вызов отдельно (при включённом Auto commit), после него — проверки.
SELECT COUNT(*) AS orders_before FROM orders;
SELECT COUNT(*) AS items_before FROM order_items;
SELECT product_id, quantity FROM stock WHERE product_id = 1;

-- Ожидаемая ошибка: запрошенное количество превышает остаток.
SELECT place_order(26, 1, 2147483647);

SELECT COUNT(*) AS orders_after FROM orders;
SELECT COUNT(*) AS items_after FROM order_items;
SELECT product_id, quantity FROM stock WHERE product_id = 1;
SELECT COUNT(*) AS partial_order_rows
FROM orders
WHERE id = currval(pg_get_serial_sequence('orders', 'id'));

-- Задание 3. Выручка продавца за период.
CREATE OR REPLACE FUNCTION seller_revenue(
    p_seller integer, p_from timestamptz, p_to timestamptz
)
RETURNS numeric
LANGUAGE plpgsql
AS $$
DECLARE
    v_revenue numeric;
BEGIN
    IF p_from IS NULL OR p_to IS NULL OR p_from >= p_to THEN
        RAISE EXCEPTION 'Начало периода должно быть раньше его конца';
    END IF;

    SELECT COALESCE(SUM(oi.quantity * oi.unit_price), 0)
    INTO v_revenue
    FROM orders AS o
    JOIN order_items AS oi ON oi.order_id = o.id
    JOIN products AS p ON p.id = oi.product_id
    WHERE p.seller_id = p_seller
      AND o.status = 'completed'
      AND o.created_at >= p_from
      AND o.created_at < p_to;

    RETURN v_revenue;
END;
$$;

SELECT seller_revenue(
    25, '2026-03-01 00:00:00+03', '2026-04-01 00:00:00+03'
) AS revenue;

-- Контрольный расчёт обычным запросом.
SELECT COALESCE(SUM(oi.quantity * oi.unit_price), 0) AS revenue_check
FROM orders AS o
JOIN order_items AS oi ON oi.order_id = o.id
JOIN products AS p ON p.id = oi.product_id
WHERE p.seller_id = 25
  AND o.status = 'completed'
  AND o.created_at >= timestamptz '2026-03-01 00:00:00+03'
  AND o.created_at < timestamptz '2026-04-01 00:00:00+03';

-- Задание 4.1. Журнал изменения цен.
CREATE TABLE IF NOT EXISTS product_price_audit (
    id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id integer NOT NULL REFERENCES products(id),
    old_price numeric(12,2) NOT NULL,
    new_price numeric(12,2) NOT NULL,
    changed_at timestamptz NOT NULL DEFAULT CURRENT_TIMESTAMP,
    changed_by text NOT NULL DEFAULT CURRENT_USER
);

CREATE OR REPLACE FUNCTION log_product_price()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    INSERT INTO product_price_audit (product_id, old_price, new_price)
    VALUES (NEW.id, OLD.price, NEW.price);
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_product_price_audit ON products;
CREATE TRIGGER trg_product_price_audit
AFTER UPDATE OF price ON products
FOR EACH ROW
WHEN (OLD.price IS DISTINCT FROM NEW.price)
EXECUTE FUNCTION log_product_price();

-- Задание 4.2. Проверка аудита.
BEGIN;

UPDATE products SET price = price + 100 WHERE id = 1;

SELECT product_id, old_price, new_price, changed_at, changed_by
FROM product_price_audit
WHERE product_id = 1
ORDER BY id DESC;

-- Присваивание той же цены не создаёт дополнительную запись.
SELECT COUNT(*) AS audit_before FROM product_price_audit WHERE product_id = 1;
UPDATE products SET price = price WHERE id = 1;
SELECT COUNT(*) AS audit_after FROM product_price_audit WHERE product_id = 1;

ROLLBACK;

-- Задание 5.1. Поддержание суммы заказа.
-- total_amount хранит сумму quantity * unit_price позиций заказа.
CREATE OR REPLACE FUNCTION update_order_total()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    IF TG_OP IN ('UPDATE', 'DELETE') THEN
        UPDATE orders
        SET total_amount = total_amount - OLD.quantity * OLD.unit_price
        WHERE id = OLD.order_id;
    END IF;

    IF TG_OP IN ('INSERT', 'UPDATE') THEN
        UPDATE orders
        SET total_amount = total_amount + NEW.quantity * NEW.unit_price
        WHERE id = NEW.order_id;
    END IF;

    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_order_total ON order_items;
CREATE TRIGGER trg_order_total
AFTER INSERT OR UPDATE OR DELETE ON order_items
FOR EACH ROW
EXECUTE FUNCTION update_order_total();

-- Задание 5.2. Проверка INSERT, UPDATE и DELETE.
BEGIN;

INSERT INTO orders (user_id, total_amount) VALUES (26, 0);

INSERT INTO order_items (order_id, product_id, quantity, unit_price)
SELECT currval(pg_get_serial_sequence('orders', 'id')), id, 2, price
FROM products WHERE id = 1;

SELECT id, total_amount AS total_after_insert
FROM orders WHERE id = currval(pg_get_serial_sequence('orders', 'id'));

UPDATE order_items SET quantity = 3
WHERE order_id = currval(pg_get_serial_sequence('orders', 'id'));

SELECT id, total_amount AS total_after_update
FROM orders WHERE id = currval(pg_get_serial_sequence('orders', 'id'));

DELETE FROM order_items
WHERE order_id = currval(pg_get_serial_sequence('orders', 'id'));

SELECT id, total_amount AS total_after_delete
FROM orders WHERE id = currval(pg_get_serial_sequence('orders', 'id'));

ROLLBACK;

-- Задание 5.3. Совместная работа функции и триггера.
BEGIN;

SELECT place_order(26, 1, 2) AS new_order_id;

SELECT o.id, o.total_amount,
       SUM(oi.quantity * oi.unit_price) AS items_total,
       o.total_amount = SUM(oi.quantity * oi.unit_price) AS totals_match
FROM orders AS o
JOIN order_items AS oi ON oi.order_id = o.id
WHERE o.id = currval(pg_get_serial_sequence('orders', 'id'))
GROUP BY o.id, o.total_amount;

ROLLBACK;
