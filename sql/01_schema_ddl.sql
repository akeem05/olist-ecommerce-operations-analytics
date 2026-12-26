-- =============================================================================
-- Project: E-Commerce Fulfillment Operations & Customer Retention Analytics
-- File:    sql/01_schema_ddl.sql
-- Engine:  SQLite 3
-- Purpose: Create the normalized 9-table Olist relational schema, integrity
--          constraints, and analytical indexes.
-- =============================================================================

PRAGMA foreign_keys = ON;

-- -----------------------------------------------------------------------------
-- 1. Drop tables in reverse dependency order (children before parents)
--    Allows idempotent rebuilds during development.
-- -----------------------------------------------------------------------------
DROP TABLE IF EXISTS order_reviews;
DROP TABLE IF EXISTS order_payments;
DROP TABLE IF EXISTS order_items;
DROP TABLE IF EXISTS orders;
DROP TABLE IF EXISTS sellers;
DROP TABLE IF EXISTS products;
DROP TABLE IF EXISTS category_translation;
DROP TABLE IF EXISTS geolocation;
DROP TABLE IF EXISTS customers;

-- -----------------------------------------------------------------------------
-- 2. Dimension & Lookup Tables
-- -----------------------------------------------------------------------------

-- Customers: customer_id is unique per order; customer_unique_id identifies
-- the actual person across repeat purchases (use for RFM & retention).
CREATE TABLE customers (
    customer_id              TEXT PRIMARY KEY,
    customer_unique_id       TEXT NOT NULL,
    customer_zip_code_prefix TEXT NOT NULL,
    customer_city            TEXT NOT NULL,
    customer_state           TEXT NOT NULL CHECK (LENGTH(customer_state) = 2)
);

-- Geolocation: Raw spatial reference containing multiple lat/lng samples per
-- zip code prefix (no PK by design; aggregate before joining to avoid fan-out).
CREATE TABLE geolocation (
    geolocation_zip_code_prefix TEXT NOT NULL,
    geolocation_lat             REAL NOT NULL,
    geolocation_lng             REAL NOT NULL,
    geolocation_city            TEXT NOT NULL,
    geolocation_state           TEXT NOT NULL CHECK (LENGTH(geolocation_state) = 2)
);

-- Category Translation: Portuguese-to-English lookup table (71 rows).
CREATE TABLE category_translation (
    product_category_name         TEXT PRIMARY KEY,
    product_category_name_english TEXT NOT NULL
);

-- Products: Note that product_category_name is intentionally nullable with no
-- hard FK because raw Olist data contains NULLs and two unmapped categories.
-- Columns product_name_length and product_description_length fix the raw CSV
-- typo ("lenght") during Python ingestion.
CREATE TABLE products (
    product_id                 TEXT PRIMARY KEY,
    product_category_name      TEXT,
    product_name_length        INTEGER CHECK (product_name_length >= 0),
    product_description_length INTEGER CHECK (product_description_length >= 0),
    product_photos_qty         INTEGER CHECK (product_photos_qty >= 0),
    product_weight_g           REAL CHECK (product_weight_g >= 0),
    product_length_cm          REAL CHECK (product_length_cm >= 0),
    product_height_cm          REAL CHECK (product_height_cm >= 0),
    product_width_cm           REAL CHECK (product_width_cm >= 0)
);

-- Sellers: Third-party merchant dimension.
CREATE TABLE sellers (
    seller_id              TEXT PRIMARY KEY,
    seller_zip_code_prefix TEXT NOT NULL,
    seller_city            TEXT NOT NULL,
    seller_state           TEXT NOT NULL CHECK (LENGTH(seller_state) = 2)
);

-- -----------------------------------------------------------------------------
-- 3. Fact Tables
-- -----------------------------------------------------------------------------

-- Orders: Central lifecycle fact table linking customers to fulfillment events.
CREATE TABLE orders (
    order_id                      TEXT PRIMARY KEY,
    customer_id                   TEXT NOT NULL,
    order_status                  TEXT NOT NULL CHECK (
        order_status IN (
            'delivered', 'shipped', 'canceled', 'unavailable',
            'invoiced', 'processing', 'created', 'approved'
        )
    ),
    order_purchase_timestamp      TEXT NOT NULL,
    order_approved_at             TEXT,
    order_delivered_carrier_date  TEXT,
    order_delivered_customer_date TEXT,
    order_estimated_delivery_date TEXT NOT NULL,
    FOREIGN KEY (customer_id) REFERENCES customers (customer_id)
);

-- Order Items: Line-item grain (composite PK: one order can hold N items).
CREATE TABLE order_items (
    order_id            TEXT NOT NULL,
    order_item_id       INTEGER NOT NULL CHECK (order_item_id >= 1),
    product_id          TEXT NOT NULL,
    seller_id           TEXT NOT NULL,
    shipping_limit_date TEXT NOT NULL,
    price               REAL NOT NULL CHECK (price >= 0),
    freight_value       REAL NOT NULL CHECK (freight_value >= 0),
    PRIMARY KEY (order_id, order_item_id),
    FOREIGN KEY (order_id)   REFERENCES orders (order_id),
    FOREIGN KEY (product_id) REFERENCES products (product_id),
    FOREIGN KEY (seller_id)  REFERENCES sellers (seller_id)
);

-- Order Payments: Payment-method grain (orders can split across multiple tenders).
CREATE TABLE order_payments (
    order_id             TEXT NOT NULL,
    payment_sequential   INTEGER NOT NULL CHECK (payment_sequential >= 1),
    payment_type         TEXT NOT NULL,
    payment_installments INTEGER NOT NULL CHECK (payment_installments >= 0),
    payment_value        REAL NOT NULL CHECK (payment_value >= 0),
    PRIMARY KEY (order_id, payment_sequential),
    FOREIGN KEY (order_id) REFERENCES orders (order_id)
);

-- Order Reviews: Feedback grain. Composite PK handles rare multi-order review_ids.
CREATE TABLE order_reviews (
    review_id               TEXT NOT NULL,
    order_id                TEXT NOT NULL,
    review_score            INTEGER NOT NULL CHECK (review_score BETWEEN 1 AND 5),
    review_comment_title    TEXT,
    review_comment_message  TEXT,
    review_creation_date    TEXT NOT NULL,
    review_answer_timestamp TEXT,
    PRIMARY KEY (review_id, order_id),
    FOREIGN KEY (order_id) REFERENCES orders (order_id)
);

-- -----------------------------------------------------------------------------
-- 4. Indexes for Analytical Joins & Filtering Performance
-- -----------------------------------------------------------------------------
CREATE INDEX idx_customers_unique_id    ON customers (customer_unique_id);
CREATE INDEX idx_customers_zip          ON customers (customer_zip_code_prefix);
CREATE INDEX idx_sellers_zip            ON sellers (seller_zip_code_prefix);
CREATE INDEX idx_geolocation_zip        ON geolocation (geolocation_zip_code_prefix);

CREATE INDEX idx_orders_customer_id     ON orders (customer_id);
CREATE INDEX idx_orders_status          ON orders (order_status);
CREATE INDEX idx_orders_purchase_ts     ON orders (order_purchase_timestamp);

CREATE INDEX idx_order_items_product_id ON order_items (product_id);
CREATE INDEX idx_order_items_seller_id  ON order_items (seller_id);
CREATE INDEX idx_order_reviews_order_id ON order_reviews (order_id);