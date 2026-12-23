# E-Commerce Fulfillment Operations & Customer Retention Analytics

End-to-end operational analytics and customer segmentation system built on ~100,000 multi-vendor e-commerce orders (Olist Brazilian E-Commerce Dataset) using **SQL**, **Python**, and **Tableau**, structured around Google's **PACE (Plan, Analyze, Construct, Execute)** analytical lifecycle.

## Business Objectives
1. **Fulfillment Bottleneck Diagnosis:** Quantify seller handling lead times vs. carrier transit delays across states and product categories.
2. **Customer Satisfaction Impact:** Statistically test how delivery delays affect customer review scores (1–5 stars).
3. **Retention & Cohort Segmentation:** Engineer **RFM (Recency, Frequency, Monetary)** customer segments to identify repeat-purchase drivers.

## Tech Stack
- **Database & Querying:** SQLite / PostgreSQL (Relational Schema Design, DDL, Cleaning & Analytical Views)
- **Analysis & Statistics:** Python (`pandas`, `numpy`, `scipy.stats`, `matplotlib`, `seaborn`)
- **BI & Visualization:** Tableau Public
- **Version Control:** Git & GitHub

## Repository Structure
- `docs/` — PACE Project Charter, relational Entity-Relationship Diagram (ERD), and executive findings brief.
- `sql/` — Relational DDL schema (`01_schema_ddl.sql`), data-cleaning views (`02_cleaning_views.sql`), and KPI queries.
- `notebooks/` — Python exploratory data analysis (EDA) and statistical hypothesis testing (`.ipynb`).
- `src/` — Modular Python scripts for automated CSV-to-SQLite ingestion and data validation.
- `dashboards/` — Interactive Tableau executive dashboard files and static exports.

## Data Setup
Raw CSV files are excluded from version control via `.gitignore`. To reproduce locally:
1. Download the **Brazilian E-Commerce Public Dataset by Olist** (`olistbr/brazilian-ecommerce`) from Kaggle.
2. Extract all 9 CSV files directly into `data/raw/`.