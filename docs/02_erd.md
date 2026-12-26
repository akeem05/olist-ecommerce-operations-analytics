# Relational Schema & Entity-Relationship Diagram (Olist SQLite Database)

Visual reference for `data/olist.db`, built by `sql/01_schema_ddl.sql` and populated via `src/01_load_to_sqlite.py`.

## Entity-Relationship Diagram

```mermaid
erDiagram
    customers ||--o{ orders : "places (customer_id)"
    orders ||--o{ order_items : "contains"
    orders ||--o{ order_payments : "paid_by"
    orders ||--o{ order_reviews : "reviewed_by"
    products ||--o{ order_items : "included_in"
    sellers ||--o{ order_items : "fulfilled_by"
    category_translation |o..o{ products : "translates (logical)"
    geolocation }o..o{ customers : "zip_prefix (agg first)"
    geolocation }o..o{ sellers : "zip_prefix (agg first)"

    customers {
        TEXT customer_id PK
        TEXT customer_unique_id
        TEXT customer_zip_code_prefix
        TEXT customer_city
        TEXT customer_state
    }

    geolocation {
        TEXT geolocation_zip_code_prefix
        REAL geolocation_lat
        REAL geolocation_lng
        TEXT geolocation_city
        TEXT geolocation_state
    }

    category_translation {
        TEXT product_category_name PK
        TEXT product_category_name_english
    }

    products {
        TEXT product_id PK
        TEXT product_category_name
        INTEGER product_name_length
        INTEGER product_description_length
        INTEGER product_photos_qty
        REAL product_weight_g
        REAL product_length_cm
        REAL product_height_cm
        REAL product_width_cm
    }

    sellers {
        TEXT seller_id PK
        TEXT seller_zip_code_prefix
        TEXT seller_city
        TEXT seller_state
    }

    orders {
        TEXT order_id PK
        TEXT customer_id FK
        TEXT order_status
        TEXT order_purchase_timestamp
        TEXT order_approved_at
        TEXT order_delivered_carrier_date
        TEXT order_delivered_customer_date
        TEXT order_estimated_delivery_date
    }

    order_items {
        TEXT order_id PK,FK
        INTEGER order_item_id PK
        TEXT product_id FK
        TEXT seller_id FK
        TEXT shipping_limit_date
        REAL price
        REAL freight_value
    }

    order_payments {
        TEXT order_id PK,FK
        INTEGER payment_sequential PK
        TEXT payment_type
        INTEGER payment_installments
        REAL payment_value
    }

    order_reviews {
        TEXT review_id PK
        TEXT order_id PK,FK
        INTEGER review_score
        TEXT review_comment_title
        TEXT review_comment_message
        TEXT review_creation_date
        TEXT review_answer_timestamp
    }
    ```

## Relationship Legend & Modeling Notes
* **Solid lines (`--`) — Enforced Foreign Keys:** Backed by DDL `FOREIGN KEY` constraints and verified with `PRAGMA foreign_key_check` (0 violations).
* **Dashed lines (`..`) — Logical Joins (No Hard FK):**
  * `category_translation` → `products`: Kept non-strict because raw product rows include `NULL` categories and two unmapped Portuguese names (`pc_gamer`, `portateis_cozinha_e_preparadores_de_alimentos`). Resolved via `LEFT JOIN` + `COALESCE` in `sql/02_cleaning_views.sql`.
  * `geolocation` → `customers` / `sellers`: Many coordinate rows share each 5-digit `zip_code_prefix`. **Always aggregate `geolocation` to one row per zip prefix (`AVG(lat)`, `AVG(lng)`) before joining** to prevent row multiplication.
* **`customer_id` vs. `customer_unique_id`:** Although the DDL models `customers` → `orders` as `1:N`, Olist assigns a fresh `customer_id` per order (effectively `1:1`). Retention, cohort, and RFM queries must group by **`customer_unique_id`**.
* **Composite Primary Keys:** Used on `order_items` (`order_id, order_item_id`), `order_payments` (`order_id, payment_sequential`), and `order_reviews` (`review_id, order_id`).
* **Zip Code & Timestamp Types:** Stored as `TEXT` (zero-padded 5-character postal prefixes to preserve leading zeros; ISO-8601 strings compatible with `JULIANDAY()` and `STRFTIME()`).
* **Column Standardization:** `products.product_name_length` and `products.product_description_length` correct the raw CSV spelling (`lenght`) during ingestion.

## Indexes Created (`idx_*`)
* **Dimensions:** `idx_customers_unique_id`, `idx_customers_zip`, `idx_sellers_zip`, `idx_geolocation_zip`
* **Facts:** `idx_orders_customer_id`, `idx_orders_status`, `idx_orders_purchase_ts`, `idx_order_items_product_id`, `idx_order_items_seller_id`, `idx_order_reviews_order_id`