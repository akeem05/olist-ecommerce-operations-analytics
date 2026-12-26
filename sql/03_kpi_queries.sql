-- =============================================================================
-- Project: E-Commerce Fulfillment Operations & Customer Retention Analytics
-- File:    sql/03_kpi_queries.sql
-- Engine:  SQLite 3
-- Purpose: Baseline operational KPI scorecard and hypothesis preview queries
--          built on top of fan-out-free views from sql/02_cleaning_views.sql.
-- =============================================================================

-- QUERY: Q1 - Executive Fulfillment & Revenue Scorecard
SELECT
    COUNT(*)                                                                  AS total_orders,
    SUM(is_delivered_valid)                                                   AS delivered_orders,
    ROUND(AVG(is_delivered_valid) * 100.0, 2)                                 AS delivered_pct,
    ROUND(SUM(CASE WHEN is_delivered_valid = 1 THEN gross_order_value END), 2) AS delivered_gmv,
    SUM(has_timestamp_anomaly)                                                AS timestamp_anomalies,
    ROUND(AVG(CASE WHEN is_delivered_valid = 1 THEN is_on_time_ts END) * 100.0, 2)   AS otd_pct_exact_ts,
    ROUND(AVG(CASE WHEN is_delivered_valid = 1 THEN is_on_time_date END) * 100.0, 2) AS otd_pct_calendar_day,
    ROUND(AVG(CASE WHEN is_delivered_valid = 1 AND has_timestamp_anomaly = 0 THEN seller_handling_days END), 2) AS avg_handling_days,
    ROUND(AVG(CASE WHEN is_delivered_valid = 1 AND has_timestamp_anomaly = 0 THEN carrier_transit_days END), 2) AS avg_transit_days,
    ROUND(AVG(CASE WHEN is_delivered_valid = 1 AND has_timestamp_anomaly = 0 THEN total_delivery_days END), 2)  AS avg_total_days,
    ROUND(AVG(CASE WHEN is_delivered_valid = 1 THEN latest_review_score END), 2)     AS avg_review_score,
    ROUND(AVG(CASE WHEN is_delivered_valid = 1 AND latest_review_score IS NOT NULL THEN is_negative_latest * 100.0 END), 2) AS negative_review_pct
FROM vw_orders_fulfillment;

-- QUERY: Q2 - Delivery Delay Buckets vs. Review Scores (Hypothesis H1)
SELECT
    delay_bucket,
    COUNT(*)                                                                      AS order_count,
    ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (), 2)                            AS share_pct,
    ROUND(AVG(delivery_delay_cal_days), 1)                                        AS avg_delay_days,
    ROUND(AVG(latest_review_score), 2)                                            AS avg_review_score,
    ROUND(AVG(CASE WHEN latest_review_score IS NOT NULL THEN is_negative_latest * 100.0 END), 2) AS negative_review_pct
FROM vw_orders_fulfillment
WHERE is_delivered_valid = 1
GROUP BY delay_bucket
ORDER BY
    CASE delay_bucket
        WHEN 'Early (<= -1d)' THEN 1
        WHEN 'On Time (0d)'   THEN 2
        WHEN 'Late 1-3d'      THEN 3
        WHEN 'Late 4-7d'      THEN 4
        WHEN 'Late 8-14d'     THEN 5
        WHEN 'Late 15+d'      THEN 6
        ELSE 7
    END;

-- QUERY: Q3 - Top 10 States by Late Delivery Rate (Min 200 Delivered Orders)
SELECT
    customer_state,
    COUNT(*)                                                                  AS delivered_orders,
    ROUND(AVG(is_on_time_date) * 100.0, 2)                                    AS otd_pct_date,
    ROUND((1.0 - AVG(is_on_time_date)) * 100.0, 2)                            AS late_rate_pct,
    ROUND(AVG(CASE WHEN has_timestamp_anomaly = 0 THEN seller_handling_days END), 2) AS avg_handling_days,
    ROUND(AVG(CASE WHEN has_timestamp_anomaly = 0 THEN carrier_transit_days END), 2) AS avg_transit_days,
    ROUND(AVG(latest_review_score), 2)                                        AS avg_review_score
FROM vw_orders_fulfillment
WHERE is_delivered_valid = 1
GROUP BY customer_state
HAVING COUNT(*) >= 200
ORDER BY late_rate_pct DESC
LIMIT 10;

-- QUERY: Q4 - Top 12 Product Categories by Volume: Handling, Freight & Ratings (H2/H3)
SELECT
    category_english,
    COUNT(*)                                                                  AS item_count,
    COUNT(DISTINCT order_id)                                                  AS order_count,
    ROUND(AVG(price), 2)                                                      AS avg_price,
    ROUND(AVG(freight_ratio_item), 3)                                         AS avg_freight_ratio,
    ROUND(AVG(is_seller_late_to_carrier) * 100.0, 2)                          AS seller_late_to_carrier_pct,
    ROUND((1.0 - AVG(is_on_time_date)) * 100.0, 2)                            AS late_delivery_pct,
    ROUND(AVG(latest_review_score), 2)                                        AS avg_review_score
FROM vw_order_items_enriched
WHERE order_status = 'delivered'
  AND is_on_time_date IS NOT NULL
GROUP BY category_english
HAVING COUNT(*) >= 500
ORDER BY item_count DESC
LIMIT 12;

-- QUERY: Q5 - Interstate vs. Intrastate Fulfillment Performance
SELECT
    CASE WHEN is_interstate = 1 THEN 'Interstate' ELSE 'Intrastate' END       AS shipping_scope,
    COUNT(*)                                                                  AS item_count,
    ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (), 2)                        AS share_pct,
    ROUND(AVG(freight_value), 2)                                              AS avg_freight,
    ROUND(AVG(freight_ratio_item), 3)                                         AS avg_freight_ratio,
    ROUND((1.0 - AVG(is_on_time_date)) * 100.0, 2)                            AS late_delivery_pct,
    ROUND(AVG(delivery_delay_cal_days), 2)                                    AS avg_delay_days,
    ROUND(AVG(latest_review_score), 2)                                        AS avg_review_score
FROM vw_order_items_enriched
WHERE order_status = 'delivered'
  AND is_on_time_date IS NOT NULL
GROUP BY is_interstate
ORDER BY is_interstate DESC;

-- QUERY: Q6 - Repeat Customer Rate & First-Order Late Impact (Hypothesis H4)
SELECT
    CASE WHEN first_order_was_late = 1 THEN 'First Order Late' ELSE 'First Order On Time' END AS cohort,
    COUNT(*)                                                                  AS unique_customers,
    SUM(is_repeat_customer)                                                   AS repeat_customers,
    ROUND(AVG(is_repeat_customer) * 100.0, 2)                                 AS repeat_rate_pct,
    ROUND(AVG(first_order_score), 2)                                          AS avg_first_review,
    ROUND(AVG(monetary), 2)                                                   AS avg_lifetime_spend
FROM vw_customer_rfm_base
GROUP BY first_order_was_late
UNION ALL
SELECT
    'TOTAL (All Customers)'                                                   AS cohort,
    COUNT(*),
    SUM(is_repeat_customer),
    ROUND(AVG(is_repeat_customer) * 100.0, 2),
    ROUND(AVG(first_order_score), 2),
    ROUND(AVG(monetary), 2)
FROM vw_customer_rfm_base;

-- QUERY: Q7 - Monthly Order Volume, Delivered GMV & On-Time Delivery Trend
SELECT
    purchase_month,
    COUNT(*)                                                                  AS total_orders,
    SUM(is_delivered_valid)                                                   AS delivered_orders,
    ROUND(SUM(CASE WHEN is_delivered_valid = 1 THEN gross_order_value END), 2) AS delivered_gmv,
    ROUND(AVG(CASE WHEN is_delivered_valid = 1 THEN is_on_time_date END) * 100.0, 2) AS otd_pct_date,
    ROUND(AVG(CASE WHEN is_delivered_valid = 1 THEN latest_review_score END), 2)     AS avg_review_score
FROM vw_orders_fulfillment
GROUP BY purchase_month
ORDER BY purchase_month ASC;