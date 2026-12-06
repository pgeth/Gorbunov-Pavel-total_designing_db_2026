BEGIN;
SET LOCAL search_path = gorbunov_food, pg_catalog;

CREATE PROCEDURE add_product(
    p_restaurant_id uuid,
    p_product_category_id uuid,
    p_name varchar,
    p_price numeric,
    p_rating numeric,
    p_status product_status,
    p_description text,
    p_photo_url text DEFAULT NULL
)
LANGUAGE plpgsql
SET search_path = gorbunov_food, pg_catalog, pg_temp
AS $$
BEGIN
    IF p_price < 0 OR p_rating < 0 OR p_rating > 5 THEN
        RAISE EXCEPTION 'Недопустимая цена (%) или рейтинг (%) блюда', p_price, p_rating
            USING ERRCODE = '23514';
    END IF;

    INSERT INTO product (restaurant_id, product_category_id, product_name, price, rating, status, description, photo_url)
    VALUES (p_restaurant_id, p_product_category_id, p_name, p_price, p_rating, p_status, p_description, p_photo_url);
EXCEPTION
    WHEN foreign_key_violation THEN
        RAISE EXCEPTION 'Не найден ресторан % или категория %', p_restaurant_id, p_product_category_id
            USING ERRCODE = '23503', DETAIL = SQLERRM;
    WHEN check_violation OR numeric_value_out_of_range THEN
        RAISE EXCEPTION 'Недопустимая цена (%) или рейтинг (%) блюда', p_price, p_rating
            USING ERRCODE = '23514', DETAIL = SQLERRM;
END;
$$;

CREATE FUNCTION delivery_coefficient(delivery_count bigint)
RETURNS numeric
LANGUAGE sql IMMUTABLE STRICT
SET search_path = pg_catalog
AS $$
    SELECT CASE
        WHEN delivery_count > 500 THEN 0.5
        WHEN delivery_count > 250 THEN 0.3
        WHEN delivery_count > 150 THEN 0.2
        ELSE 0.1
    END;
$$;

CREATE PROCEDURE courier_salary()
LANGUAGE plpgsql
SET search_path = gorbunov_food, pg_catalog, pg_temp
AS $$
DECLARE
    month_start date := date_trunc('month', LOCALTIMESTAMP)::date;
    pay_year int := extract(year FROM month_start);
    pay_month int := extract(month FROM month_start);
BEGIN
    -- Сериализует расчёт за один месяц, чтобы сохранить исходный коэффициент при повторе.
    PERFORM pg_advisory_xact_lock('gorbunov_food.courier_pay'::regclass::oid::bigint);

    WITH delivery AS (
        SELECT courier_id, count(*) AS delivery_count, sum(commission) AS commission_total
        FROM "order"
        WHERE status = 'доставлен'
          AND delivery_timestamp >= month_start
          AND delivery_timestamp < month_start + interval '1 month'
        GROUP BY courier_id
    ), calculation AS MATERIALIZED (
        SELECT c.courier_id,
               round(coalesce(d.commission_total, 0) * coalesce(p.coefficient_used, c.coefficient), 2) AS amount,
               coalesce(p.coefficient_used, c.coefficient) AS coefficient_used,
               delivery_coefficient(coalesce(d.delivery_count, 0)) AS next_coefficient
        FROM courier c
        LEFT JOIN delivery d USING (courier_id)
        LEFT JOIN courier_pay p ON p.courier_id = c.courier_id AND p.year = pay_year AND p.month = pay_month
    ), saved AS (
        INSERT INTO courier_pay (year, month, courier_id, amount, coefficient_used)
        SELECT pay_year, pay_month, courier_id, amount, coefficient_used FROM calculation
        ON CONFLICT (year, month, courier_id) DO UPDATE SET amount = EXCLUDED.amount
        RETURNING courier_id
    )
    UPDATE courier c
    SET coefficient = calc.next_coefficient
    FROM calculation calc JOIN saved USING (courier_id)
    WHERE c.courier_id = calc.courier_id AND c.status <> 'уволен';
END;
$$;

CREATE FUNCTION get_statistic()
RETURNS TABLE (
    restaurant_name varchar,
    best_product_name varchar,
    total_amount numeric,
    avg_amount numeric,
    best_user varchar
)
LANGUAGE sql VOLATILE
SET search_path = gorbunov_food, pg_catalog, pg_temp
AS $$
    WITH delivered AS MATERIALIZED (
        SELECT order_id, restaurant_id, client_id, total_amount
        FROM "order"
        WHERE status = 'доставлен'
    ), totals AS (
        SELECT restaurant_id, sum(total_amount) AS total_amount, avg(total_amount) AS avg_amount
        FROM delivered
        GROUP BY restaurant_id
    ), best_products AS (
        SELECT DISTINCT ON (d.restaurant_id) d.restaurant_id, s.product_id
        FROM delivered d JOIN order_structure s USING (order_id)
        GROUP BY d.restaurant_id, s.product_id
        ORDER BY d.restaurant_id, sum(s.quantity) DESC, random()
    ), best_clients AS (
        SELECT DISTINCT ON (restaurant_id) restaurant_id, client_id
        FROM delivered
        GROUP BY restaurant_id, client_id
        ORDER BY restaurant_id, count(*) DESC, random()
    )
    SELECT r.restaurant_name, p.product_name, coalesce(t.total_amount, 0), t.avg_amount, c.login
    FROM restaurant r
    LEFT JOIN totals t USING (restaurant_id)
    LEFT JOIN best_products bp USING (restaurant_id)
    LEFT JOIN product p ON p.product_id = bp.product_id
    LEFT JOIN best_clients bc ON bc.restaurant_id = r.restaurant_id
    LEFT JOIN client c ON c.client_id = bc.client_id;
$$;

CREATE VIEW how_much_money AS
WITH RECURSIVE sales AS (
    SELECT date_trunc('month', delivery_timestamp)::date AS month_start,
           sum(order_amount) AS sum_no_commission,
           sum(total_amount) AS sum_with_commission
    FROM "order"
    WHERE status = 'доставлен'
    GROUP BY 1
), bounds AS (
    SELECT min(month_start) AS first_month, max(month_start) AS last_month FROM sales
), months AS (
    SELECT first_month AS month_start FROM bounds WHERE first_month IS NOT NULL
    UNION ALL
    SELECT (m.month_start + interval '1 month')::date
    FROM months m CROSS JOIN bounds b WHERE m.month_start < b.last_month
), salaries AS (
    SELECT make_date(year, month, 1) AS month_start, sum(amount) AS courier_pay
    FROM courier_pay
    GROUP BY 1
), monthly AS (
    SELECT m.month_start,
           coalesce(s.sum_no_commission, 0) AS sum_no_commission,
           coalesce(s.sum_with_commission, 0) AS sum_with_commission,
           coalesce(s.sum_with_commission - s.sum_no_commission, 0) AS commission,
           coalesce(p.courier_pay, 0) AS courier_pay
    FROM months m LEFT JOIN sales s USING (month_start) LEFT JOIN salaries p USING (month_start)
), previous AS (
    SELECT *, lag(commission) OVER (ORDER BY month_start) AS prev_commission
    FROM monthly
)
SELECT to_char(month_start, 'YYYY-MM') AS year_month,
       sum_no_commission, sum_with_commission, commission, prev_commission,
       commission - prev_commission AS commission_diff,
       courier_pay, commission - courier_pay AS net_profit
FROM previous
ORDER BY month_start;

COMMIT;
