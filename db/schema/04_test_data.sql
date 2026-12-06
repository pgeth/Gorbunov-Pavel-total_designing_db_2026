BEGIN;
SET LOCAL search_path = gorbunov_food, pg_catalog;

CREATE PROCEDURE insert_test_data(value int)
LANGUAGE plpgsql
SET search_path = gorbunov_food, pg_catalog, pg_temp
AS $$
DECLARE
    client_ids uuid[];
    courier_ids uuid[];
    category_ids uuid[];
    restaurant_ids uuid[];
    address_ids uuid[];
    product_ids uuid[];
    order_ids uuid[];
    now_at timestamp := LOCALTIMESTAMP;
    current_month timestamp := date_trunc('month', now_at);
    first_month timestamp := current_month - interval '5 months';
    std_restaurant restaurant_status[] := enum_range(NULL::restaurant_status);
    std_product product_status[] := enum_range(NULL::product_status);
    std_courier courier_status[] := enum_range(NULL::courier_status);
    std_order order_status[] := enum_range(NULL::order_status);
    std_payment payment_status[] := enum_range(NULL::payment_status);
    std_payment_type payment_type[] := enum_range(NULL::payment_type);
    std_entity review_entity_type[] := enum_range(NULL::review_entity_type);
    batch_name text := replace(exts.uuid_generate_v4()::text, '-', '');
    payroll_month date;
BEGIN
    IF value IS NULL OR value < 1 OR value > 2147483647 / 5 THEN
        RAISE EXCEPTION 'value должно быть положительным целым числом, для которого value * 5 помещается в integer'
            USING ERRCODE = '22023';
    END IF;

    SELECT array_agg(exts.uuid_generate_v4() ORDER BY i),
           array_agg(exts.uuid_generate_v4() ORDER BY i),
           array_agg(exts.uuid_generate_v4() ORDER BY i),
           array_agg(exts.uuid_generate_v4() ORDER BY i)
    INTO client_ids, courier_ids, category_ids, restaurant_ids
    FROM generate_series(1, value) AS series(i);

    SELECT array_agg(exts.uuid_generate_v4() ORDER BY i),
           array_agg(exts.uuid_generate_v4() ORDER BY i),
           array_agg(exts.uuid_generate_v4() ORDER BY i)
    INTO address_ids, product_ids, order_ids
    FROM generate_series(1, 5 * value) AS series(i);

    INSERT INTO client (client_id, login, password, phone_number)
    SELECT id, 'client_' || replace(id::text, '-', ''), md5(random()::text),
           '+' || (('x' || substr(id::text, 1, 8) || substr(id::text, 25, 7))::bit(60)::bigint)
    FROM unnest(client_ids) AS ids(id);

    INSERT INTO address (address_id, street, house_number, apartment_office)
    SELECT address_ids[i], 'Учебная ' || batch_name, i::text,
           CASE WHEN i > value AND i % 2 = 0 THEN (1 + i % 100)::text END
    FROM generate_series(1, 5 * value) AS series(i);

    INSERT INTO client_address (client_id, address_id)
    SELECT client_ids[i], address_ids[value + (i - 1) * 4 + j]
    FROM generate_series(1, value) AS clients(i)
    CROSS JOIN generate_series(1, 4) AS addresses(j);

    INSERT INTO restaurant (
        restaurant_id, restaurant_name, address_id, description, work_start, work_end, company_details, status
    )
    SELECT restaurant_ids[i], 'Ресторан ' || i, address_ids[i], 'Ресторан из тестового набора',
           time '09:00', time '23:00', 'Учебные реквизиты ' || i, std_restaurant[1 + (i % 5 = 0)::int]
    FROM generate_series(1, value) AS series(i);

    INSERT INTO courier (courier_id, fio, phone_number, status, hire_date, dismissal_date)
    SELECT courier_ids[i], 'Курьер ' || i, '+7800' || lpad(i::text, 10, '0'),
           std_courier[CASE WHEN i = value AND value > 1 THEN 4 ELSE 1 + (i - 1) % 3 END],
           first_month::date, CASE WHEN i = value AND value > 1 THEN current_date END
    FROM generate_series(1, value) AS series(i);

    INSERT INTO product_category (product_category_id, product_category_name)
    SELECT category_ids[i], 'Категория ' || i
    FROM generate_series(1, value) AS series(i);

    INSERT INTO product (
        product_id, product_name, product_category_id, price, restaurant_id, photo_url, status, description
    )
    SELECT product_ids[(i - 1) * 5 + j], 'Блюдо ' || i || '.' || j,
           category_ids[1 + (i + j - 2) % value], 1000 + j * 50,
           restaurant_ids[i], CASE WHEN j % 2 = 0 THEN 'https://example.com/menu/' || i || '/' || j END,
           std_product[1 + (j - 1) % 3], 'Позиция тестового меню'
    FROM generate_series(1, value) AS restaurants(i)
    CROSS JOIN generate_series(1, 5) AS menu(j);

    WITH seeds AS (
        SELECT i, j, (i - 1) * 5 + j AS idx, 1 + (i + j - 2) % value AS customer,
               CASE WHEN j <= 2 THEN std_order[4] ELSE std_order[1 + (i + j - 2) % 5] END AS status,
               CASE WHEN j = 1 THEN current_month
                    WHEN j = 2 AND i = 1 THEN first_month
                    ELSE current_month - (1 + (i + j - 2) % 5) * interval '1 month'
               END AS ordered_at,
               (1000 + (1 + (j - 1) / 3) * 50) * (1 + (j % 2) * 0.5) AS subtotal
        FROM generate_series(1, value) AS restaurants(i)
        CROSS JOIN generate_series(1, 5) AS orders(j)
    )
    INSERT INTO "order" (
        order_id, courier_id, client_id, address_id, restaurant_id, order_timestamp, delivery_timestamp,
        order_amount, commission, total_amount, status, description
    )
    SELECT order_ids[idx], courier_ids[CASE WHEN j = 1 THEN 1 ELSE 1 + (i + j - 2) % value END],
           client_ids[customer], address_ids[value + (customer - 1) * 4 + 1 + (j - 1) % 4],
           restaurant_ids[i], ordered_at,
           CASE WHEN status = std_order[4] THEN least(ordered_at + interval '30 minutes', now_at) END,
           subtotal, round(subtotal * 0.10, 2), subtotal + round(subtotal * 0.10, 2), status, 'Тестовый заказ'
    FROM seeds;

    INSERT INTO order_structure (order_id, product_id, quantity, unit_price)
    SELECT order_ids[(i - 1) * 5 + j], p.product_id, 1 + (j % 2) * 0.5, p.price
    FROM generate_series(1, value) AS restaurants(i)
    CROSS JOIN generate_series(1, 5) AS orders(j)
    JOIN product p ON p.product_id = product_ids[(i - 1) * 5 + 1 + (j - 1) / 3];

    INSERT INTO payment (order_id, payment_type, amount, transaction_id, payment_timestamp, status)
    SELECT o.order_id, std_payment_type[1 + ((s.ord - 1) % 3)::int], o.total_amount,
           exts.uuid_generate_v4(), o.order_timestamp, std_payment[1]
    FROM unnest(order_ids) WITH ORDINALITY AS s(id, ord)
    JOIN "order" o ON o.order_id = s.id;

    INSERT INTO review (client_id, review_timestamp, entity_id, entity_type, order_id, description, photo_url, rating)
    SELECT o.client_id, coalesce(o.delivery_timestamp, o.order_timestamp),
           CASE s.ord % 3 WHEN 0 THEN os.product_id WHEN 1 THEN o.restaurant_id ELSE o.order_id END,
           std_entity[1 + (s.ord % 3)::int], o.order_id, 'Тестовый отзыв',
           CASE WHEN s.ord % 2 = 0 THEN 'https://example.com/photos/' || o.order_id END,
           1 + s.ord % 5
    FROM unnest(order_ids) WITH ORDINALITY AS s(id, ord)
    JOIN "order" o ON o.order_id = s.id
    JOIN order_structure os ON os.order_id = o.order_id;

    -- Сначала начисление за месяц, затем коэффициент для следующего месяца.
    FOR payroll_month IN
        SELECT month_start::date
        FROM generate_series(first_month, current_month, interval '1 month') AS months(month_start)
    LOOP
        WITH deliveries AS (
            SELECT courier_id, count(*) AS delivery_count, sum(commission) AS commission_total
            FROM "order"
            WHERE status = 'доставлен'
              AND delivery_timestamp >= payroll_month
              AND delivery_timestamp < payroll_month + interval '1 month'
              AND courier_id = ANY (courier_ids)
            GROUP BY courier_id
        ), calculation AS MATERIALIZED (
            SELECT c.courier_id, c.coefficient,
                   round(c.coefficient * coalesce(d.commission_total, 0), 2) AS amount,
                   delivery_coefficient(coalesce(d.delivery_count, 0)) AS next_coefficient
            FROM unnest(courier_ids) AS new_courier(id)
            JOIN courier c ON c.courier_id = new_courier.id
            LEFT JOIN deliveries d ON d.courier_id = c.courier_id
        ), paid AS (
            INSERT INTO courier_pay (year, month, courier_id, amount, coefficient_used)
            SELECT extract(year FROM payroll_month), extract(month FROM payroll_month),
                   courier_id, amount, coefficient
            FROM calculation
            RETURNING courier_id
        )
        UPDATE courier c
        SET coefficient = calc.next_coefficient
        FROM calculation calc JOIN paid USING (courier_id)
        WHERE c.courier_id = calc.courier_id
          AND (c.dismissal_date IS NULL OR c.dismissal_date >= payroll_month + interval '1 month');
    END LOOP;
END;
$$;

CREATE PROCEDURE erase_test_data()
LANGUAGE sql
SET search_path = gorbunov_food, pg_catalog, pg_temp
AS $$
    TRUNCATE TABLE review, payment, order_structure, "order", courier_pay, product,
                   product_category, restaurant, courier, client_address, client, address;
$$;

COMMIT;
