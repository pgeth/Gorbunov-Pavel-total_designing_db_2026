BEGIN;
SET LOCAL search_path = gorbunov_food, pg_catalog;

CREATE FUNCTION validate_order(p_order_id uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = gorbunov_food, pg_catalog, pg_temp
AS $$
DECLARE
    checked_order "order"%ROWTYPE;
    items_amount numeric;
    same_restaurant boolean;
    expected_status order_pay_status;
BEGIN
    SELECT * INTO checked_order
    FROM "order"
    WHERE order_id = p_order_id
    FOR NO KEY UPDATE;

    IF NOT FOUND THEN
        RETURN;
    END IF;

    PERFORM p.product_id
    FROM order_structure s
    JOIN product p USING (product_id)
    WHERE s.order_id = p_order_id
    ORDER BY p.product_id
    FOR SHARE OF p;

    SELECT round(sum(s.quantity * s.unit_price), 2),
           bool_and(p.restaurant_id = checked_order.restaurant_id)
    INTO items_amount, same_restaurant
    FROM order_structure s
    JOIN product p USING (product_id)
    WHERE s.order_id = p_order_id;

    IF same_restaurant IS DISTINCT FROM true OR items_amount <> checked_order.order_amount THEN
        RAISE EXCEPTION 'Заказ %: нужен непустой состав из одного ресторана с суммой %',
            p_order_id, checked_order.order_amount USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1 FROM review r
        WHERE r.order_id = p_order_id
          AND (r.client_id <> checked_order.client_id OR CASE r.entity_type
              WHEN 'заказ' THEN r.entity_id <> p_order_id
              WHEN 'ресторан' THEN r.entity_id <> checked_order.restaurant_id
              WHEN 'блюдо' THEN NOT EXISTS (
                  SELECT 1 FROM order_structure s
                  WHERE s.order_id = p_order_id AND s.product_id = r.entity_id
              )
          END)
    ) THEN
        RAISE EXCEPTION 'Отзыв должен относиться к клиенту и объекту заказа %', p_order_id
            USING ERRCODE = '23514';
    END IF;

    SELECT CASE
               WHEN bool_or(status = 'успех') THEN 'оплачен'
               WHEN count(*) = 0 OR bool_or(status = 'в_обработке') THEN 'ожидает'
               ELSE 'ошибка'
           END::order_pay_status
    INTO expected_status
    FROM payment
    WHERE order_id = p_order_id;

    IF checked_order.pay_status <> expected_status
       OR (checked_order.status = 'доставлен' AND expected_status <> 'оплачен')
       OR EXISTS (
           SELECT 1 FROM payment
           WHERE order_id = p_order_id AND amount <> checked_order.total_amount
       )
    THEN
        RAISE EXCEPTION 'Заказ %: сумма или статус оплаты не согласованы с попытками оплаты',
            p_order_id USING ERRCODE = '23514';
    END IF;
END;
$$;

CREATE FUNCTION check_order_consistency()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = gorbunov_food, pg_catalog, pg_temp
AS $$
BEGIN
    IF TG_OP <> 'DELETE' THEN
        PERFORM validate_order(NEW.order_id);
    END IF;
    IF TG_OP = 'DELETE' OR (TG_OP = 'UPDATE' AND OLD.order_id <> NEW.order_id) THEN
        PERFORM validate_order(OLD.order_id);
    END IF;
    RETURN NULL;
END;
$$;

-- Заказ и его позиции можно записать разными командами одной транзакции.
CREATE CONSTRAINT TRIGGER order_consistency
AFTER INSERT OR UPDATE OF client_id, restaurant_id, status, order_amount, total_amount, pay_status
ON "order" DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION check_order_consistency();

CREATE CONSTRAINT TRIGGER order_structure_consistency
AFTER INSERT OR UPDATE OR DELETE ON order_structure
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION check_order_consistency();

CREATE CONSTRAINT TRIGGER payment_consistency
AFTER INSERT OR UPDATE OR DELETE ON payment
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION check_order_consistency();

CREATE CONSTRAINT TRIGGER review_consistency
AFTER INSERT OR UPDATE OF order_id, client_id, entity_type, entity_id ON review
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION check_order_consistency();

CREATE FUNCTION prevent_product_reassignment()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = gorbunov_food, pg_catalog, pg_temp
AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM order_structure WHERE product_id = OLD.product_id) THEN
        RAISE EXCEPTION 'Блюдо % уже входит в заказ: смена ресторана запрещена', OLD.product_id
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER product_restaurant_guard
BEFORE UPDATE OF restaurant_id ON product
FOR EACH ROW WHEN (OLD.restaurant_id IS DISTINCT FROM NEW.restaurant_id)
EXECUTE FUNCTION prevent_product_reassignment();

CREATE FUNCTION sync_payment_status()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = gorbunov_food, pg_catalog, pg_temp
AS $$
DECLARE
    affected_orders uuid[];
    affected_order uuid;
    new_status order_pay_status;
BEGIN
    CASE TG_OP
        WHEN 'INSERT' THEN affected_orders := ARRAY[NEW.order_id];
        WHEN 'DELETE' THEN affected_orders := ARRAY[OLD.order_id];
        ELSE affected_orders := ARRAY[OLD.order_id, NEW.order_id];
    END CASE;

    FOR affected_order IN SELECT DISTINCT id FROM unnest(affected_orders) AS ids(id) ORDER BY id
    LOOP
        PERFORM 1 FROM "order" WHERE order_id = affected_order FOR NO KEY UPDATE;

        SELECT CASE
                   WHEN bool_or(status = 'успех') THEN 'оплачен'
                   WHEN count(*) = 0 OR bool_or(status = 'в_обработке') THEN 'ожидает'
                   ELSE 'ошибка'
               END::order_pay_status
        INTO new_status
        FROM payment
        WHERE order_id = affected_order;

        UPDATE "order" SET pay_status = new_status
        WHERE order_id = affected_order AND pay_status <> new_status;
    END LOOP;
    RETURN NULL;
END;
$$;

CREATE TRIGGER payment_status_change
AFTER INSERT OR UPDATE OF status, order_id OR DELETE ON payment
FOR EACH ROW EXECUTE FUNCTION sync_payment_status();

CREATE FUNCTION rating_change()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = gorbunov_food, pg_catalog, pg_temp
AS $$
DECLARE
    old_type review_entity_type;
    old_id uuid;
    new_type review_entity_type;
    new_id uuid;
    target record;
    average_rating numeric;
BEGIN
    IF TG_OP <> 'INSERT' THEN
        old_type := OLD.entity_type;
        old_id := OLD.entity_id;
    END IF;
    IF TG_OP <> 'DELETE' THEN
        new_type := NEW.entity_type;
        new_id := NEW.entity_id;
    END IF;

    FOR target IN
        SELECT DISTINCT entity_type, entity_id
        FROM (VALUES (old_type, old_id), (new_type, new_id)) AS targets(entity_type, entity_id)
        WHERE entity_type IN ('блюдо', 'ресторан')
        ORDER BY entity_type, entity_id
    LOOP
        IF target.entity_type = 'блюдо' THEN
            PERFORM 1 FROM product WHERE product_id = target.entity_id FOR NO KEY UPDATE;
        ELSE
            PERFORM 1 FROM restaurant WHERE restaurant_id = target.entity_id FOR NO KEY UPDATE;
        END IF;

        SELECT round(avg(rating), 2) INTO average_rating
        FROM review
        WHERE entity_type = target.entity_type AND entity_id = target.entity_id;

        IF target.entity_type = 'блюдо' THEN
            UPDATE product SET rating = average_rating WHERE product_id = target.entity_id;
        ELSE
            UPDATE restaurant SET rating = average_rating WHERE restaurant_id = target.entity_id;
        END IF;
    END LOOP;
    RETURN NULL;
END;
$$;

CREATE TRIGGER review_rating_change
AFTER INSERT OR UPDATE OR DELETE ON review
FOR EACH ROW EXECUTE FUNCTION rating_change();

COMMIT;
