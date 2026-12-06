BEGIN;

CREATE SCHEMA gorbunov_food;
SET LOCAL search_path = gorbunov_food, pg_catalog;

CREATE TYPE restaurant_status AS ENUM ('активен', 'неактивен');
CREATE TYPE product_status AS ENUM ('доступно', 'нет_в_наличии', 'архив');
CREATE TYPE courier_status AS ENUM ('свободен', 'занят', 'на_доставке', 'уволен');
CREATE TYPE order_status AS ENUM ('создан', 'готовится', 'в_доставке', 'доставлен', 'отменён');
CREATE TYPE order_pay_status AS ENUM ('ожидает', 'оплачен', 'ошибка');
CREATE TYPE payment_status AS ENUM ('успех', 'ошибка', 'в_обработке');
CREATE TYPE payment_type AS ENUM ('карта', 'наличные', 'безнал');
CREATE TYPE review_entity_type AS ENUM ('блюдо', 'ресторан', 'заказ');

CREATE TABLE client (
    client_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    login varchar(64) NOT NULL UNIQUE,
    password varchar(32) NOT NULL CONSTRAINT client_password_md5 CHECK (password ~ '^[0-9a-f]{32}$'),
    phone_number varchar(20) NOT NULL UNIQUE
);

CREATE TABLE address (
    address_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    street varchar(128) NOT NULL,
    house_number varchar(24) NOT NULL,
    apartment_office varchar(24),
    CONSTRAINT address_physical_key UNIQUE NULLS NOT DISTINCT (street, house_number, apartment_office)
);

CREATE TABLE client_address (
    client_id uuid REFERENCES client (client_id),
    address_id uuid REFERENCES address (address_id),
    PRIMARY KEY (client_id, address_id)
);

CREATE TABLE restaurant (
    restaurant_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    restaurant_name varchar(128) NOT NULL,
    address_id uuid NOT NULL UNIQUE REFERENCES address (address_id),
    description text NOT NULL,
    work_start time NOT NULL,
    work_end time NOT NULL,
    company_details text NOT NULL,
    rating numeric CONSTRAINT restaurant_rating_range CHECK (rating BETWEEN 0 AND 5),
    status restaurant_status NOT NULL,
    CONSTRAINT restaurant_work_hours CHECK (work_end > work_start)
);

CREATE TABLE courier (
    courier_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    fio varchar(160) NOT NULL,
    phone_number varchar(20) NOT NULL,
    status courier_status NOT NULL,
    hire_date date NOT NULL,
    dismissal_date date,
    coefficient numeric(2,1) NOT NULL DEFAULT 0.1
        CONSTRAINT courier_coefficient_range CHECK (coefficient BETWEEN 0.1 AND 0.5),
    CONSTRAINT courier_dismissal_required CHECK (status <> 'уволен' OR dismissal_date IS NOT NULL),
    CONSTRAINT courier_employment_dates CHECK (dismissal_date >= hire_date)
);

CREATE TABLE courier_pay (
    year integer CONSTRAINT courier_pay_year_range CHECK (year BETWEEN 1 AND 9999),
    month integer CONSTRAINT courier_pay_month_range CHECK (month BETWEEN 1 AND 12),
    courier_id uuid REFERENCES courier (courier_id),
    amount numeric(16,2) NOT NULL CONSTRAINT courier_pay_amount_range CHECK (amount BETWEEN 0 AND 99999999999999.99),
    coefficient_used numeric(2,1) NOT NULL
        CONSTRAINT courier_pay_coefficient_range CHECK (coefficient_used BETWEEN 0.1 AND 0.5),
    PRIMARY KEY (year, month, courier_id)
);

CREATE TABLE product_category (
    product_category_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    product_category_name varchar(100) NOT NULL
);

CREATE TABLE product (
    product_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    product_name varchar(128) NOT NULL,
    product_category_id uuid NOT NULL REFERENCES product_category (product_category_id),
    price numeric(12,2) NOT NULL CONSTRAINT product_price_range CHECK (price BETWEEN 0 AND 9999999999.99),
    restaurant_id uuid NOT NULL REFERENCES restaurant (restaurant_id),
    photo_url text,
    rating numeric CONSTRAINT product_rating_range CHECK (rating BETWEEN 0 AND 5),
    status product_status NOT NULL,
    description text NOT NULL
);

CREATE TABLE "order" (
    order_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    courier_id uuid NOT NULL REFERENCES courier (courier_id),
    client_id uuid NOT NULL REFERENCES client (client_id),
    address_id uuid NOT NULL REFERENCES address (address_id),
    restaurant_id uuid NOT NULL REFERENCES restaurant (restaurant_id),
    order_timestamp timestamp NOT NULL,
    delivery_timestamp timestamp,
    order_amount numeric(14,2) NOT NULL,
    commission numeric(14,2) NOT NULL,
    total_amount numeric(14,2) NOT NULL,
    status order_status NOT NULL,
    pay_status order_pay_status NOT NULL DEFAULT 'ожидает',
    description text NOT NULL,
    CONSTRAINT order_client_address_fk FOREIGN KEY (client_id, address_id) REFERENCES client_address,
    CONSTRAINT order_delivery_required CHECK ((status = 'доставлен') = (delivery_timestamp IS NOT NULL)),
    CONSTRAINT order_delivery_chronology CHECK (delivery_timestamp >= order_timestamp),
    CONSTRAINT order_minimum_total CHECK (total_amount BETWEEN 1000 AND 999999999999.99),
    CONSTRAINT order_commission_amount CHECK (commission = round(order_amount * 0.10, 2)),
    CONSTRAINT order_total_amount CHECK (total_amount = order_amount + commission)
);

CREATE TABLE order_structure (
    order_id uuid REFERENCES "order" (order_id),
    product_id uuid REFERENCES product (product_id),
    quantity numeric(12,3) NOT NULL CONSTRAINT order_structure_quantity_positive CHECK (quantity BETWEEN 0.001 AND 999999999.999),
    unit_price numeric(12,2) NOT NULL CONSTRAINT order_structure_unit_price_range CHECK (unit_price BETWEEN 0 AND 9999999999.99),
    PRIMARY KEY (order_id, product_id)
);

CREATE TABLE payment (
    payment_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    order_id uuid NOT NULL REFERENCES "order" (order_id),
    payment_type payment_type NOT NULL,
    amount numeric(14,2) NOT NULL,
    transaction_id uuid NOT NULL UNIQUE,
    payment_timestamp timestamp NOT NULL,
    status payment_status NOT NULL
);

CREATE UNIQUE INDEX payment_one_success ON payment (order_id) WHERE status = 'успех';

CREATE TABLE review (
    review_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    client_id uuid NOT NULL REFERENCES client (client_id),
    review_timestamp timestamp NOT NULL,
    entity_id uuid NOT NULL,
    entity_type review_entity_type NOT NULL,
    order_id uuid NOT NULL REFERENCES "order" (order_id),
    description text NOT NULL,
    photo_url text,
    rating numeric(3,2) NOT NULL CONSTRAINT review_rating_range CHECK (rating BETWEEN 1 AND 5),
    CONSTRAINT review_entity_per_order UNIQUE (order_id, entity_type, entity_id)
);

CREATE INDEX order_delivered_by_courier ON "order" (delivery_timestamp, courier_id) WHERE status = 'доставлен';
CREATE INDEX payment_by_order ON payment (order_id);
CREATE INDEX review_by_entity ON review (entity_type, entity_id);
CREATE INDEX order_structure_by_product ON order_structure (product_id);

COMMIT;
