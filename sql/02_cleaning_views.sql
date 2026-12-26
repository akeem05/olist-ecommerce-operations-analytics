-- =============================================================================
-- Project: E-Commerce Fulfillment Operations & Customer Retention Analytics
-- File:    sql/02_cleaning_views.sql
-- Engine:  SQLite 3 (>= 3.25.0 for window functions)
-- Purpose: Build fan-out-free cleaning and analytical views on top of raw
--          tables without mutating ingested source data.
-- =============================================================================

-- Drop downstream views before upstream views for idempotent rebuilds
DROP VIEW IF EXISTS vw_customer_rfm_base;
DROP VIEW IF EXISTS vw_order_items_enriched;
DROP VIEW IF EXISTS vw_orders_fulfillment;
DROP VIEW IF EXISTS vw_order_reviews_agg;
DROP VIEW IF EXISTS vw_order_payments_agg;
DROP VIEW IF EXISTS vw_order_items_agg;
DROP VIEW IF EXISTS vw_products_clean;
DROP VIEW IF EXISTS vw_geolocation_zip;

-- -----------------------------------------------------------------------------
-- 1. Geolocation deduplicated to 1 row per 5-digit zip prefix
--    Filters outlier coordinates outside Brazil's bounding box
--    (including Fernando de Noronha up to ~32W longitude).
-- -----------------------------------------------------------------------------
CREATE VIEW vw_geolocation_zip AS
SELECT
    geolocation_zip_code_prefix,
    ROUND(AVG(geolocation_lat), 6) AS avg_lat,
    ROUND(AVG(geolocation_lng), 6) AS avg_lng,
    MIN(geolocation_city)          AS city_sample,
    MIN(geolocation_state)         AS state,
    COUNT(*)                       AS sample_count
FROM geolocation
WHERE geolocation_lat BETWEEN -34.0 AND 5.5
  AND geolocation_lng BETWEEN -74.5 AND -32.0
GROUP BY geolocation_zip_code_prefix;

-- -----------------------------------------------------------------------------
-- 2. Products standardized with English category fallback & volume
-- -----------------------------------------------------------------------------
CREATE VIEW vw_products_clean AS
SELECT
    p.product_id,
    p.product_category_name,
    COALESCE(
        ct.product_category_name_english,
        CASE p.product_category_name
            WHEN 'pc_gamer' THEN 'pc_gamer'
            WHEN 'portateis_cozinha_e_preparadores_de_alimentos'
                THEN 'small_appliances_kitchen_food_preparators'
            ELSE p.product_category_name
        END,
        'unknown'
    ) AS category_english,
    p.product_name_length,
    p.product_description_length,
    p.product_photos_qty,
    p.product_weight_g,
    p.product_length_cm,
    p.product_height_cm,
    p.product_width_cm,
    CASE
        WHEN p.product_length_cm IS NOT NULL
         AND p.product_height_cm IS NOT NULL
         AND p.product_width_cm  IS NOT NULL
        THEN ROUND(p.product_length_cm * p.product_height_cm * p.product_width_cm, 2)
        ELSE NULL
    END AS product_volume_cm3,
    CASE
        WHEN p.product_weight_g IS NULL
          OR p.product_length_cm IS NULL
          OR p.product_height_cm IS NULL
          OR p.product_width_cm  IS NULL
        THEN 1 ELSE 0
    END AS has_missing_dimensions
FROM products p
LEFT JOIN category_translation ct
    ON p.product_category_name = ct.product_category_name;

-- -----------------------------------------------------------------------------
-- 3. Order Items aggregated to order grain (1 row per order_id)
-- -----------------------------------------------------------------------------
CREATE VIEW vw_order_items_agg AS
SELECT
    order_id,
    COUNT(*)                              AS item_count,
    COUNT(DISTINCT product_id)            AS distinct_products,
    COUNT(DISTINCT seller_id)             AS distinct_sellers,
    ROUND(SUM(price), 2)                  AS items_subtotal,
    ROUND(SUM(freight_value), 2)          AS total_freight,
    ROUND(SUM(price + freight_value), 2)  AS gross_order_value,
    CASE
        WHEN SUM(price) > 0
        THEN ROUND(SUM(freight_value) / SUM(price), 4)
        ELSE NULL
    END                                   AS freight_to_price_ratio
FROM order_items
GROUP BY order_id;

-- -----------------------------------------------------------------------------
-- 4. Order Payments aggregated to order grain (1 row per order_id)
--    Uses ROW_NUMBER() to deterministically pick the largest tender type.
-- -----------------------------------------------------------------------------
CREATE VIEW vw_order_payments_agg AS
WITH ranked_payments AS (
    SELECT
        order_id,
        payment_type,
        ROW_NUMBER() OVER (
            PARTITION BY order_id
            ORDER BY payment_value DESC, payment_sequential ASC
        ) AS rn
    FROM order_payments
),
payment_rollup AS (
    SELECT
        order_id,
        ROUND(SUM(payment_value), 2)        AS total_payment_value,
        COUNT(*)                            AS payment_records,
        COUNT(DISTINCT payment_type)        AS distinct_payment_types,
        GROUP_CONCAT(DISTINCT payment_type) AS payment_types_used,
        MAX(payment_installments)           AS max_installments
    FROM order_payments
    GROUP BY order_id
)
SELECT
    pr.order_id,
    pr.total_payment_value,
    pr.payment_records,
    pr.distinct_payment_types,
    pr.payment_types_used,
    rp.payment_type AS primary_payment_type,
    pr.max_installments
FROM payment_rollup pr
INNER JOIN ranked_payments rp
    ON pr.order_id = rp.order_id
   AND rp.rn = 1;

-- -----------------------------------------------------------------------------
-- 5. Order Reviews aggregated to order grain (1 row per order_id)
--    Prevents duplicate order rows when one order has multiple review entries.
-- -----------------------------------------------------------------------------
CREATE VIEW vw_order_reviews_agg AS
WITH ranked_reviews AS (
    SELECT
        order_id,
        review_score,
        ROW_NUMBER() OVER (
            PARTITION BY order_id
            ORDER BY review_creation_date DESC,
                     COALESCE(review_answer_timestamp, '') DESC,
                     review_id DESC
        ) AS rn
    FROM order_reviews
),
review_rollup AS (
    SELECT
        order_id,
        COUNT(*)                                                  AS review_count,
        ROUND(AVG(review_score), 2)                               AS avg_review_score,
        MAX(CASE WHEN review_score IN (1, 2) THEN 1 ELSE 0 END)   AS has_negative_review,
        MAX(
            CASE
                WHEN review_comment_message IS NOT NULL
                 AND TRIM(review_comment_message) != ''
                THEN 1 ELSE 0
            END
        )                                                         AS has_review_comment
    FROM order_reviews
    GROUP BY order_id
)
SELECT
    rr.order_id,
    rr.review_count,
    rr.avg_review_score,
    lr.review_score AS latest_review_score,
    rr.has_negative_review,
    CASE WHEN lr.review_score IN (1, 2) THEN 1 ELSE 0 END AS is_negative_latest,
    rr.has_review_comment
FROM review_rollup rr
INNER JOIN ranked_reviews lr
    ON rr.order_id = lr.order_id
   AND lr.rn = 1;

-- -----------------------------------------------------------------------------
-- 6. Central Fulfillment View (order grain: exactly 99,441 rows)
--    Note: order_estimated_delivery_date stores midnight (00:00:00), so BOTH
--    exact timestamp delta and calendar-day delta are exposed for SLA rigor.
-- -----------------------------------------------------------------------------
CREATE VIEW vw_orders_fulfillment AS
SELECT
    o.order_id,
    o.customer_id,
    c.customer_unique_id,
    c.customer_zip_code_prefix,
    c.customer_city,
    c.customer_state,
    o.order_status,
    CASE
        WHEN o.order_status = 'delivered'
         AND o.order_delivered_customer_date IS NOT NULL
        THEN 1 ELSE 0
    END AS is_delivered_valid,
    o.order_purchase_timestamp,
    STRFTIME('%Y', o.order_purchase_timestamp)    AS purchase_year,
    STRFTIME('%Y-%m', o.order_purchase_timestamp) AS purchase_month,
    o.order_approved_at,
    o.order_delivered_carrier_date,
    o.order_delivered_customer_date,
    o.order_estimated_delivery_date,

    -- Fulfillment stage durations (days)
    CASE
        WHEN o.order_approved_at IS NOT NULL
        THEN ROUND(JULIANDAY(o.order_approved_at) - JULIANDAY(o.order_purchase_timestamp), 2)
    END AS approval_lead_time_days,
    CASE
        WHEN o.order_delivered_carrier_date IS NOT NULL
         AND o.order_approved_at IS NOT NULL
        THEN ROUND(JULIANDAY(o.order_delivered_carrier_date) - JULIANDAY(o.order_approved_at), 2)
    END AS seller_handling_days,
    CASE
        WHEN o.order_delivered_customer_date IS NOT NULL
         AND o.order_delivered_carrier_date IS NOT NULL
        THEN ROUND(JULIANDAY(o.order_delivered_customer_date) - JULIANDAY(o.order_delivered_carrier_date), 2)
    END AS carrier_transit_days,
    CASE
        WHEN o.order_delivered_customer_date IS NOT NULL
        THEN ROUND(JULIANDAY(o.order_delivered_customer_date) - JULIANDAY(o.order_purchase_timestamp), 2)
    END AS total_delivery_days,
    ROUND(JULIANDAY(o.order_estimated_delivery_date) - JULIANDAY(o.order_purchase_timestamp), 2)
        AS estimated_lead_time_days,

    -- Delivery SLA delay metrics (Positive = late, Negative = early)
    CASE
        WHEN o.order_status = 'delivered'
         AND o.order_delivered_customer_date IS NOT NULL
        THEN ROUND(JULIANDAY(o.order_delivered_customer_date) - JULIANDAY(o.order_estimated_delivery_date), 2)
    END AS delivery_delay_ts_days,
    CASE
        WHEN o.order_status = 'delivered'
         AND o.order_delivered_customer_date IS NOT NULL
        THEN CAST(ROUND(JULIANDAY(DATE(o.order_delivered_customer_date)) - JULIANDAY(DATE(o.order_estimated_delivery_date))) AS INTEGER)
    END AS delivery_delay_cal_days,
    CASE
        WHEN o.order_status = 'delivered'
         AND o.order_delivered_customer_date IS NOT NULL
        THEN CASE WHEN o.order_delivered_customer_date <= o.order_estimated_delivery_date THEN 1 ELSE 0 END
    END AS is_on_time_ts,
    CASE
        WHEN o.order_status = 'delivered'
         AND o.order_delivered_customer_date IS NOT NULL
        THEN CASE WHEN DATE(o.order_delivered_customer_date) <= DATE(o.order_estimated_delivery_date) THEN 1 ELSE 0 END
    END AS is_on_time_date,
    CASE
        WHEN o.order_status != 'delivered' OR o.order_delivered_customer_date IS NULL
            THEN 'Undelivered/Missing'
        WHEN CAST(ROUND(JULIANDAY(DATE(o.order_delivered_customer_date)) - JULIANDAY(DATE(o.order_estimated_delivery_date))) AS INTEGER) < 0
            THEN 'Early (<= -1d)'
        WHEN CAST(ROUND(JULIANDAY(DATE(o.order_delivered_customer_date)) - JULIANDAY(DATE(o.order_estimated_delivery_date))) AS INTEGER) = 0
            THEN 'On Time (0d)'
        WHEN CAST(ROUND(JULIANDAY(DATE(o.order_delivered_customer_date)) - JULIANDAY(DATE(o.order_estimated_delivery_date))) AS INTEGER) <= 3
            THEN 'Late 1-3d'
        WHEN CAST(ROUND(JULIANDAY(DATE(o.order_delivered_customer_date)) - JULIANDAY(DATE(o.order_estimated_delivery_date))) AS INTEGER) <= 7
            THEN 'Late 4-7d'
        WHEN CAST(ROUND(JULIANDAY(DATE(o.order_delivered_customer_date)) - JULIANDAY(DATE(o.order_estimated_delivery_date))) AS INTEGER) <= 14
            THEN 'Late 8-14d'
        ELSE 'Late 15+d'
    END AS delay_bucket,

    -- Out-of-sequence timestamp audit flag (quantified rather than dropped)
    CASE
        WHEN (o.order_approved_at IS NOT NULL AND o.order_approved_at < o.order_purchase_timestamp)
          OR (o.order_delivered_carrier_date IS NOT NULL AND o.order_approved_at IS NOT NULL AND o.order_delivered_carrier_date < o.order_approved_at)
          OR (o.order_delivered_customer_date IS NOT NULL AND o.order_delivered_carrier_date IS NOT NULL AND o.order_delivered_customer_date < o.order_delivered_carrier_date)
          OR (o.order_delivered_customer_date IS NOT NULL AND o.order_delivered_customer_date < o.order_purchase_timestamp)
        THEN 1 ELSE 0
    END AS has_timestamp_anomaly,

    -- Aggregated item, payment, and review attributes
    oi.item_count,
    oi.distinct_products,
    oi.distinct_sellers,
    oi.items_subtotal,
    oi.total_freight,
    oi.gross_order_value,
    oi.freight_to_price_ratio,
    op.total_payment_value,
    op.primary_payment_type,
    op.max_installments,
    rv.review_count,
    rv.avg_review_score,
    rv.latest_review_score,
    rv.has_negative_review,
    rv.is_negative_latest,
    rv.has_review_comment
FROM orders o
INNER JOIN customers c
    ON o.customer_id = c.customer_id
LEFT JOIN vw_order_items_agg oi
    ON o.order_id = oi.order_id
LEFT JOIN vw_order_payments_agg op
    ON o.order_id = op.order_id
LEFT JOIN vw_order_reviews_agg rv
    ON o.order_id = rv.order_id;

-- -----------------------------------------------------------------------------
-- 7. Enriched Line-Item View (item grain: exactly 112,650 rows)
--    Used for category, seller, interstate, and route bottleneck analysis.
-- -----------------------------------------------------------------------------
CREATE VIEW vw_order_items_enriched AS
SELECT
    oi.order_id,
    oi.order_item_id,
    o.order_status,
    STRFTIME('%Y-%m', o.order_purchase_timestamp) AS purchase_month,
    o.order_purchase_timestamp,
    oi.product_id,
    p.category_english,
    p.product_weight_g,
    p.product_volume_cm3,
    oi.seller_id,
    s.seller_city,
    s.seller_state,
    c.customer_unique_id,
    c.customer_city,
    c.customer_state,
    CASE WHEN s.seller_state != c.customer_state THEN 1 ELSE 0 END AS is_interstate,
    s.seller_state || ' -> ' || c.customer_state                   AS route,
    oi.price,
    oi.freight_value,
    ROUND(oi.price + oi.freight_value, 2)                          AS item_total_value,
    CASE
        WHEN oi.price > 0 THEN ROUND(oi.freight_value / oi.price, 4)
        ELSE NULL
    END AS freight_ratio_item,
    oi.shipping_limit_date,
    o.order_delivered_carrier_date,
    o.order_delivered_customer_date,
    o.order_estimated_delivery_date,
    CASE
        WHEN o.order_delivered_carrier_date IS NOT NULL
         AND o.order_delivered_carrier_date > oi.shipping_limit_date
        THEN 1 ELSE 0
    END AS is_seller_late_to_carrier,
    CASE
        WHEN o.order_status = 'delivered'
         AND o.order_delivered_customer_date IS NOT NULL
        THEN CAST(ROUND(JULIANDAY(DATE(o.order_delivered_customer_date)) - JULIANDAY(DATE(o.order_estimated_delivery_date))) AS INTEGER)
    END AS delivery_delay_cal_days,
    CASE
        WHEN o.order_status = 'delivered'
         AND o.order_delivered_customer_date IS NOT NULL
        THEN CASE WHEN DATE(o.order_delivered_customer_date) <= DATE(o.order_estimated_delivery_date) THEN 1 ELSE 0 END
    END AS is_on_time_date,
    rv.avg_review_score,
    rv.latest_review_score
FROM order_items oi
INNER JOIN orders o
    ON oi.order_id = o.order_id
INNER JOIN customers c
    ON o.customer_id = c.customer_id
INNER JOIN sellers s
    ON oi.seller_id = s.seller_id
INNER JOIN vw_products_clean p
    ON oi.product_id = p.product_id
LEFT JOIN vw_order_reviews_agg rv
    ON oi.order_id = rv.order_id;

-- -----------------------------------------------------------------------------
-- 8. Customer RFM Base View (customer_unique_id grain, valid delivered orders)
--    Dynamic snapshot date = 1 day after the latest delivered order timestamp.
-- -----------------------------------------------------------------------------
CREATE VIEW vw_customer_rfm_base AS
WITH snapshot AS (
    SELECT DATE(MAX(order_purchase_timestamp), '+1 day') AS ref_date
    FROM vw_orders_fulfillment
    WHERE is_delivered_valid = 1
),
ordered_customer AS (
    SELECT
        customer_unique_id,
        order_id,
        customer_state,
        order_purchase_timestamp,
        COALESCE(gross_order_value, 0) AS gross_order_value,
        is_on_time_date,
        latest_review_score,
        ROW_NUMBER() OVER (
            PARTITION BY customer_unique_id
            ORDER BY order_purchase_timestamp ASC, order_id ASC
        ) AS rn_first,
        ROW_NUMBER() OVER (
            PARTITION BY customer_unique_id
            ORDER BY order_purchase_timestamp DESC, order_id DESC
        ) AS rn_last
    FROM vw_orders_fulfillment
    WHERE is_delivered_valid = 1
)
SELECT
    oc.customer_unique_id,
    MAX(CASE WHEN oc.rn_last = 1 THEN oc.customer_state END) AS customer_state,
    MIN(oc.order_purchase_timestamp)                         AS first_order_date,
    MAX(oc.order_purchase_timestamp)                         AS last_order_date,
    CAST(
        ROUND(JULIANDAY(s.ref_date) - JULIANDAY(DATE(MAX(oc.order_purchase_timestamp))))
        AS INTEGER
    )                                                        AS recency_days,
    COUNT(DISTINCT oc.order_id)                              AS frequency,
    ROUND(SUM(oc.gross_order_value), 2)                      AS monetary,
    ROUND(AVG(oc.gross_order_value), 2)                      AS avg_order_value,
    ROUND(AVG(oc.latest_review_score), 2)                    AS avg_review_score,
    SUM(CASE WHEN oc.is_on_time_date = 0 THEN 1 ELSE 0 END)  AS late_order_count,
    ROUND(AVG(CASE WHEN oc.is_on_time_date = 0 THEN 1.0 ELSE 0.0 END), 4) AS late_order_rate,
    MAX(CASE WHEN oc.rn_first = 1 THEN CASE WHEN oc.is_on_time_date = 0 THEN 1 ELSE 0 END END)
                                                             AS first_order_was_late,
    MAX(CASE WHEN oc.rn_first = 1 THEN oc.latest_review_score END)
                                                             AS first_order_score,
    CASE WHEN COUNT(DISTINCT oc.order_id) >= 2 THEN 1 ELSE 0 END AS is_repeat_customer
FROM ordered_customer oc
CROSS JOIN snapshot s
GROUP BY oc.customer_unique_id, s.ref_date;