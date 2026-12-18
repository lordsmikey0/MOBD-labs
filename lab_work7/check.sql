-- Контрольные значения относятся к данным из seed.sql.
BEGIN;
SET LOCAL search_path = public;
SET LOCAL plpgsql.check_asserts = on;

DO $$
DECLARE
    v_id integer;
BEGIN
    ASSERT (SELECT COUNT(*) = 1200 FROM orders);
    ASSERT (SELECT COUNT(*) = 2400 FROM order_items);
    ASSERT NOT EXISTS (
        SELECT o.id
        FROM orders AS o
        LEFT JOIN order_items AS i ON i.order_id = o.id
        GROUP BY o.id
        HAVING COUNT(i.product_id) <> 2 OR SUM(i.quantity * i.unit_price) <> o.total_amount
    ), 'Состав или сумма заказа';

    ASSERT (SELECT COUNT(*) = 1200 FROM payments);
    ASSERT (SELECT COUNT(*) = 1200 FROM deliveries);
    ASSERT (SELECT COUNT(*) = 1200 AND COUNT(DISTINCT o.id) = 1200
            FROM orders AS o
            JOIN payments AS p ON p.order_id = o.id AND p.amount = o.total_amount
            JOIN deliveries AS d ON d.order_id = o.id
            JOIN addresses AS a ON a.id = d.address_id AND a.user_id = o.user_id
            WHERE d.is_delivered = (d.delivery_status = 'delivered')
              AND d.is_delivered = (o.status = 'completed')
              AND d.is_delivered = (p.status = 'paid')), 'Оплата или доставка';

    ASSERT (SELECT COUNT(*) = 12 AND SUM(product_count) = 1500 FROM category_statistics);
    ASSERT (SELECT COUNT(*) = 25 AND SUM(revenue) = (SELECT SUM(total_amount) FROM orders)
            FROM seller_revenue_report);
    ASSERT seller_revenue(25, '2026-03-01 00:00+03', '2026-04-01 00:00+03') = 1560300;
    ASSERT (SELECT COUNT(*) = 1500 FROM products WHERE jsonb_typeof(attributes) = 'object');
    ASSERT (SELECT COUNT(*) = 7 FROM products WHERE attributes @> '{"wifi":"Wi-Fi 7"}');

    BEGIN
        PERFORM place_order(26, 1, 2147483647);
        RAISE EXCEPTION 'Заказ сверх остатка принят';
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM <> 'Недостаточно товара на складе (id=1)' THEN
            RAISE;
        END IF;
    END;
    ASSERT (SELECT COUNT(*) = 1200 FROM orders);
    ASSERT (SELECT COUNT(*) = 2400 FROM order_items);
    ASSERT (SELECT quantity = 13 FROM stock WHERE product_id = 1);

    INSERT INTO orders (user_id, total_amount) VALUES (26, 0) RETURNING id INTO v_id;
    INSERT INTO order_items (order_id, product_id, quantity, unit_price)
    VALUES (v_id, 1, 2, 637);
    ASSERT (SELECT total_amount = 1274 FROM orders WHERE id = v_id);

    v_id := place_order(26, 1, 2);
    ASSERT (SELECT quantity = 11 FROM stock WHERE product_id = 1);
    ASSERT (SELECT total_amount = 1274 FROM orders WHERE id = v_id);
    UPDATE order_items SET quantity = 3 WHERE order_id = v_id;
    ASSERT (SELECT total_amount = 1911 FROM orders WHERE id = v_id);
    DELETE FROM order_items WHERE order_id = v_id;
    ASSERT (SELECT total_amount = 0 FROM orders WHERE id = v_id);

    UPDATE products SET price = price + 100 WHERE id = 1;
    UPDATE products SET price = price WHERE id = 1;
    ASSERT (SELECT COUNT(*) = 1 AND bool_and(old_price = 637 AND new_price = 737)
            FROM product_price_audit WHERE product_id = 1);
END;
$$;

ROLLBACK;

WITH daily AS (
    SELECT (o.created_at AT TIME ZONE 'Europe/Moscow')::date AS day,
           SUM(i.quantity * i.unit_price) AS revenue
    FROM orders AS o
    JOIN order_items AS i ON i.order_id = o.id
    WHERE o.status = 'completed'
    GROUP BY 1
)
SELECT day, revenue, SUM(revenue) OVER (ORDER BY day) AS running_total
FROM daily
ORDER BY day;

ANALYZE public.orders;
ANALYZE public.products;

EXPLAIN (ANALYZE, BUFFERS)
SELECT id, user_id, status, total_amount, created_at
FROM public.orders
ORDER BY status ASC, total_amount DESC
LIMIT 15;

EXPLAIN (ANALYZE, BUFFERS)
SELECT p.title, p.price
FROM public.products AS p
WHERE p.price > (SELECT AVG(price) FROM public.products)
ORDER BY p.price DESC
LIMIT 20;

EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title, attributes ->> 'wifi' AS wifi
FROM public.products
WHERE attributes @> '{"wifi": "Wi-Fi 7"}'::jsonb;
