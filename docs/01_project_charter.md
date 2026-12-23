# Project Charter: E-Commerce Fulfillment Operations & Customer Retention Analytics

## 1. Business Context & Problem Statement
Multi-vendor e-commerce marketplaces rely on third-party sellers and regional logistics carriers to fulfill customer orders. When delivery timelines slip or product descriptions misalign with expectations, customer satisfaction drops sharply—eroding repeat purchase behavior and increasing support overhead.

**Core Problem:** Operations and customer experience teams lack unified visibility into how seller dispatch delays, regional transit bottlenecks, and freight-to-price ratios impact customer review scores and long-term retention across ~100,000 historical orders.

## 2. Primary Stakeholders & Decision Questions
* **Operations & Logistics Lead:** Which states, routes, and sellers drive the highest rate of late deliveries, and is delay caused primarily by seller handling time or carrier transit time?
* **Customer Experience (CX) Manager:** At what exact threshold of delivery delay (in days) do review scores collapse from 4–5 stars to 1–2 stars?
* **Growth & Retention Lead:** What percentage of customers place repeat orders, and how can RFM (Recency, Frequency, Monetary) segmentation identify high-value cohorts for targeted retention?

## 3. Analytical Hypotheses (To Be Tested in Steps 3–4)
1. **H1 (Delivery SLA Impact):** Orders delivered after `order_estimated_delivery_date` exhibit a statistically significant drop in mean review score compared to on-time orders.
2. **H2 (Bottleneck Attribution):** Seller-to-carrier handoff delays (`order_delivered_carrier_date - order_approved_at`) account for a distinct, measurable share of total fulfillment variance in top-volume product categories.
3. **H3 (Freight Sensitivity):** High freight-to-item-price ratios correlate negatively with repeat purchase frequency in low-ticket categories.
4. **H4 (Retention Concentration):** Less than 5% of unique customers generate repeat orders, making first-order delivery experience the primary lever for marketplace retention.

## 4. Key Performance Indicators (KPI Specifications)
* **On-Time Delivery Rate (OTD %):** `(Count of delivered orders where delivered_customer_date <= estimated_delivery_date) / (Total delivered orders) * 100`
* **Delivery Delay Delta (Days):** `JULIANDAY(order_delivered_customer_date) - JULIANDAY(order_estimated_delivery_date)` *(Positive = late; Negative = early)*
* **Seller Handling Lead Time (Days):** `JULIANDAY(order_delivered_carrier_date) - JULIANDAY(order_approved_at)`
* **Repeat Customer Rate (%):** `(Count of customer_unique_id with >= 2 valid orders) / (Total unique customers) * 100`
* **Polarized Negative Review Rate (%):** `(Count of orders with review_score IN (1, 2)) / (Total reviewed orders) * 100`

## 5. Data Schema Notes & Known Join Hazards (Step 1.4 Audit)
* **`customers.customer_id` vs. `customer_unique_id`:** `customer_id` regenerates per order; always group by `customer_unique_id` for repeat-customer and RFM queries.
* **Composite Primary Keys:** `order_items` uses `(order_id, order_item_id)`, `order_payments` uses `(order_id, payment_sequential)`, and `order_reviews` uses `(review_id, order_id)`.
* **`geolocation` Row Explosion:** Multiple coordinate rows share the same `geolocation_zip_code_prefix`; aggregate (`AVG(lat)`, `AVG(lng)`) before joining.

## 6. PACE Execution Roadmap
* **Plan (Step 1):** Problem scoping, stakeholder KPI definitions, repository architecture, and 9-table relational data audit.
* **Analyze (Steps 2–3):** Relational database schema build (DDL), SQL data-cleaning views, exploratory data analysis (EDA), and statistical hypothesis testing in Python.
* **Construct (Step 4):** RFM customer segmentation model and multi-page interactive Tableau executive dashboard.
* **Execute (Step 4 Wrap-up):** Technical findings brief, operational recommendations, and repository documentation.