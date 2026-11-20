# Лабораторная работа №5 — Транзакции, целостность данных и серверная логика

**Дисциплина:** Математические основы баз данных\
**Предметная область:** Маркетплейс\
**СУБД:** PostgreSQL\
**Инструмент:** pgAdmin 4\
**Автор:** Провкин Алексей Сергеевич, БВТ2502\
**Год:** 2026

## Содержание

1. [Цель работы](#цель-работы)
2. [Исходные данные](#исходные-данные)
3. [Транзакции: COMMIT и ROLLBACK](#1-транзакции-commit-и-rollback)
4. [Атомарное оформление заказа](#2-атомарное-оформление-заказа)
5. [Выручка продавца за период](#3-выручка-продавца-за-период)
6. [Аудит изменения цен](#4-аудит-изменения-цен)
7. [Автоматический пересчёт суммы заказа](#5-автоматический-пересчёт-суммы-заказа)
8. [Распределение логики между базой данных и приложением](#6-распределение-логики-между-базой-данных-и-приложением)
9. [Вывод](#вывод)

## Цель работы

Освоить транзакции PostgreSQL, функции на PL/pgSQL и триггеры на данных маркетплейса. Продемонстрировать фиксацию и откат связанных изменений, реализовать атомарное оформление заказа, рассчитать выручку продавца, организовать аудит цен и автоматическое поддержание суммы заказа.

## Исходные данные

Используется база данных из [лабораторной работы №1](../lab_work1/README.md), наполненная тестовыми данными в [лабораторной работе №2](../lab_work2/README.md).

Для воспроизведения результатов последовательно выполняются [marketplace.sql](../lab_work1/marketplace.sql), [seed_AI_GENERATED.sql](../lab_work2/seed_AI_GENERATED.sql) и задания из [queries.sql](queries.sql).

В исходном наборе 250 пользователей, 25 продавцов, 1500 товаров, 1200 заказов и 2400 позиций заказов. В примерах оформления используется покупатель с `id = 26` и товар с `id = 1`. Цена товара равна 637,00, начальный остаток — 13 единиц. Выручка рассчитывается по позициям завершённых заказов (`status = 'completed'`).

## 1. Транзакции: COMMIT и ROLLBACK

**Задача:** выполнить связанные изменения с фиксацией, затем повторить сценарий с намеренной ошибкой и показать отмену изменений.

### 1.1. Фиксация изменений

```sql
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
```

Внутри транзакции создаётся заказ с двумя единицами товара, добавляется его позиция, рассчитывается сумма и уменьшается остаток. CTE `new_order` передаёт идентификатор созданного заказа в `INSERT` позиции через `RETURNING id`. Команда `COMMIT` сохраняет все изменения.

При первом выполнении на исходных данных создаётся заказ №1201 на сумму 1274,00. Складской остаток уменьшается с 13 до 11. Проверочный запрос связывает заказ, его позицию и складскую запись. `currval` возвращает последний идентификатор заказа, полученный в текущем соединении.

> **Место для скриншота:** Созданный заказ, его сумма и остаток после COMMIT.

<!-- ![Созданный заказ, его сумма и остаток после COMMIT](assets/task01_1.png) -->

### 1.2. Отмена изменений при ошибке

```sql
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
```

До начала транзакции выводятся количество заказов и остаток товара. Затем создаются новый заказ и позиция, а остаток уменьшается на единицу. Присваивание `quantity = -1` нарушает ограничение `CHECK (quantity >= 0)` и переводит транзакцию в состояние ошибки. `ROLLBACK` отменяет все её изменения.

> **Место для скриншота:** Ошибка ограничения CHECK при отрицательном остатке.

<!-- ![Ошибка ограничения CHECK при отрицательном остатке](assets/task01_2.png) -->

После отката количество заказов остаётся равным 1201, остаток — 11. Запрос `rolled_back_order_rows` возвращает 0: созданный внутри отменённой транзакции заказ отсутствует.

> **Место для скриншота:** Количество заказов и остаток до и после ROLLBACK.

<!-- ![Количество заказов и остаток до и после ROLLBACK](assets/task01_3.png) -->

Сценарий демонстрирует атомарность: заказ, позиция и списание сохраняются вместе либо полностью отменяются. Согласованность поддерживается ограничениями таблиц. Изоляция определяет видимость изменений для параллельных транзакций, а долговечность обеспечивает сохранение результата после успешного `COMMIT`. Эти четыре свойства составляют ACID.

## 2. Атомарное оформление заказа

**Задача:** создать функцию PL/pgSQL, которая оформляет заказ и уменьшает остаток, а при нехватке товара возбуждает исключение без частичных изменений.

### 2.1. Функция place_order

```sql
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
```

Функция принимает идентификаторы покупателя и товара, а также количество. Локальные переменные `v_order_id` и `v_price` хранят номер нового заказа и текущую цену. `SELECT ... INTO` получает цену активного товара, `RETURNING ... INTO` — идентификатор заказа.

Количество проверяется до записи данных. Списание выполняется одним `UPDATE` с условием `quantity >= p_qty`, поэтому проверка остатка и его уменьшение составляют одну операцию. Блокировка строки склада сохраняется до завершения транзакции. Если подходящая строка не обновлена, `IF NOT FOUND` вызывает `RAISE EXCEPTION`. Исключение отменяет и уже выполненную вставку заказа.

Цена сохраняется в `order_items.unit_price`, сумма записывается в `orders.total_amount`, а `RETURN` возвращает идентификатор заказа. Функция выполняется внутри транзакции вызывающей команды.

### 2.2. Успешное оформление

```sql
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
```

Вызов оформляет две единицы товара на сумму 1274,00. Внутри демонстрационной транзакции остаток уменьшается с 11 до 9. После просмотра результата `ROLLBACK` отменяет тестовую покупку.

> **Место для скриншота:** Результат place_order и созданная позиция заказа.

<!-- ![Результат place_order и созданная позиция заказа](assets/task02_1.png) -->

### 2.3. Проверка нехватки товара

```sql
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
```

Запрос 2147483647 единиц вызывает исключение «Недостаточно товара на складе (id=1)». Количество заказов до и после вызова равно 1201, количество позиций — 2401, остаток — 11. Значение `partial_order_rows = 0` подтверждает отсутствие частично созданного заказа.

> **Место для скриншота:** Исключение функции при недостаточном остатке.

<!-- ![Исключение функции при недостаточном остатке](assets/task02_2.png) -->

> **Место для скриншота:** Проверка количества заказов, позиций и остатка после исключения.

<!-- ![Проверка количества заказов, позиций и остатка после исключения](assets/task02_3.png) -->

## 3. Выручка продавца за период

**Задача:** реализовать функцию, возвращающую сводный показатель с использованием переменной и запроса внутри PL/pgSQL.

```sql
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
```

Функция `seller_revenue` получает продавца и границы периода. Переменная `v_revenue` принимает сумму `quantity * unit_price` по завершённым заказам. Начало периода включается, конец исключается. Границы марта заданы с московским смещением `+03`. Если подходящих позиций нет, `COALESCE` возвращает 0.

Для продавца №25 за март 2026 года функция возвращает 1 560 300,00. Контрольный запрос без функции даёт такое же значение.

> **Место для скриншота:** Выручка продавца из функции и контрольного запроса.

<!-- ![Выручка продавца из функции и контрольного запроса](assets/task03.png) -->

## 4. Аудит изменения цен

**Задача:** автоматически записывать старую и новую цену товара в журнал при её изменении.

### 4.1. Таблица журнала и триггер

```sql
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
```

Таблица `product_price_audit` хранит идентификатор товара, старую и новую цену, время изменения и имя пользователя PostgreSQL. Функция `log_product_price` использует `OLD.price` и `NEW.price` для записи значений до и после обновления.

Триггер `trg_product_price_audit` выполняется `AFTER UPDATE OF price` для каждой изменённой строки. Условие `IS DISTINCT FROM` разрешает запись только при фактическом изменении цены.

### 4.2. Проверка журнала

```sql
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
```

Цена товара №1 повышается с 637,00 до 737,00. Журнал автоматически получает строку с этими значениями. Повторное присваивание той же цены оставляет количество записей неизменным: `audit_before` и `audit_after` равны 1. В конце `ROLLBACK` отменяет изменение цены вместе с тестовой записью аудита.

> **Место для скриншота:** Запись журнала со старой и новой ценой товара.

<!-- ![Запись журнала со старой и новой ценой товара](assets/task04_1.png) -->

> **Место для скриншота:** Одинаковое количество записей при присваивании прежней цены.

<!-- ![Одинаковое количество записей при присваивании прежней цены](assets/task04_2.png) -->

## 5. Автоматический пересчёт суммы заказа

**Задача:** поддерживать денормализованное поле `orders.total_amount` при изменении позиций заказа.

### 5.1. Триггерная функция

```sql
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
```

Сумма заказа хранится в `orders`, хотя её можно вычислить по позициям. Триггер `trg_order_total` поддерживает это поле автоматически после `INSERT`, `UPDATE` и `DELETE` в `order_items`.

Переменная `TG_OP` определяет событие. При удалении или изменении вычитается прежняя стоимость `OLD.quantity * OLD.unit_price`. При добавлении или изменении прибавляется новая стоимость `NEW.quantity * NEW.unit_price`. Если позиция переносится в другой заказ, обновляются суммы обоих заказов. Изменение суммы через `UPDATE orders` выполняется в той же транзакции, что и изменение позиции.

Используется триггер уровня строки `FOR EACH ROW`, поскольку для расчёта нужны значения конкретной позиции. Для `AFTER`-триггера возвращаемое значение не используется, поэтому функция возвращает `NULL`.

### 5.2. Добавление, изменение и удаление позиции

```sql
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
```

Создаётся тестовый заказ с нулевой суммой. После вставки двух единиц товара сумма автоматически становится 1274,00. Изменение количества на 3 увеличивает её до 1911,00. После удаления позиции сумма возвращается к 0,00. `ROLLBACK` удаляет тестовый заказ.

> **Место для скриншота:** Суммы заказа после INSERT, UPDATE и DELETE позиции.

<!-- ![Суммы заказа после INSERT, UPDATE и DELETE позиции](assets/task05_1.png) -->

### 5.3. Совместная работа с оформлением заказа

```sql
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
```

После создания триггера функция `place_order` по-прежнему оформляет две единицы товара на сумму 1274,00. Значения `total_amount` и `items_total` совпадают, а `totals_match` равно `true`.

> **Место для скриншота:** Совпадение суммы заказа и стоимости позиций после вызова функции.

<!-- ![Совпадение суммы заказа и стоимости позиций после вызова функции](assets/task05_2.png) -->

## 6. Распределение логики между базой данных и приложением

**Задача:** обосновать размещение логики маркетплейса.

| Логика | Место выполнения | Обоснование |
|---|---|---|
| Проверка внешних ключей, допустимых количеств и цен | База данных | Ограничения действуют при любом способе записи данных |
| Создание заказа, его позиций и списание остатка | База данных | Связанные изменения должны выполняться атомарно; остаток защищается при параллельных покупках |
| Аудит изменения цены | База данных | Триггер записывает изменение независимо от того, какое приложение выполнило UPDATE |
| Поддержание суммы заказа | База данных | Сумма обновляется в одной транзакции с позициями |
| Расчёт выручки продавца | База данных | Агрегация выполняется рядом с данными, приложение получает готовый показатель |
| Интерфейс каталога, корзины и оформления | Приложение | Отображение и взаимодействие с пользователем зависят от интерфейса |
| Предварительная проверка полей формы | Приложение | Позволяет сразу показать понятное сообщение до отправки запроса |
| Взаимодействие с платёжным сервисом и отправка уведомлений | Приложение | Требует обращения к внешним сервисам и обработки их ответов |

Размещение функций и триггеров в PostgreSQL даёт единые правила для всех клиентов и сокращает количество отдельных запросов при оформлении заказа. При этом серверную логику необходимо учитывать при сопровождении: триггеры выполняются автоматически, а функции зависят от структуры таблиц. В приложении остаются пользовательские сценарии, представление данных и работа с внешними сервисами.

## Вывод

В ходе работы продемонстрированы фиксация связанных изменений через `COMMIT` и их отмена через `ROLLBACK` после нарушения ограничения. Реализована функция атомарного оформления заказа с проверкой остатка и исключением при нехватке товара. Отсутствие частичных изменений проверено по заказам, позициям и складу.

Создана функция расчёта выручки продавца за период, результат которой совпал с контрольным запросом. Реализованы аудит цен и автоматическое поддержание суммы заказа при добавлении, изменении и удалении позиций. Проверена совместная работа функции оформления и триггера. Обосновано распределение логики между PostgreSQL и приложением.
