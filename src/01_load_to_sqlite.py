"""
Project: E-Commerce Fulfillment Operations & Customer Retention Analytics
File:    src/01_load_to_sqlite.py
Purpose: Create data/olist.db from sql/01_schema_ddl.sql, ingest all 9 raw
         Olist CSVs with strict FK enforcement, and run post-load integrity checks.
"""

from __future__ import annotations

import csv
import sqlite3
import sys
import time
from collections.abc import Callable
from pathlib import Path

PROJECT_ROOT = Path(__file__).resolve().parent.parent
RAW_DIR = PROJECT_ROOT / "data" / "raw"
DDL_PATH = PROJECT_ROOT / "sql" / "01_schema_ddl.sql"
DB_PATH = PROJECT_ROOT / "data" / "olist.db"

BATCH_SIZE = 50_000


def to_text(value: str | None) -> str | None:
    if value is None:
        return None
    cleaned = value.strip()
    return cleaned if cleaned != "" else None


def to_zip(value: str | None) -> str | None:
    cleaned = to_text(value)
    return cleaned.zfill(5) if cleaned is not None else None


def to_int(value: str | None) -> int | None:
    cleaned = to_text(value)
    return int(float(cleaned)) if cleaned is not None else None


def to_float(value: str | None) -> float | None:
    cleaned = to_text(value)
    return float(cleaned) if cleaned is not None else None


# (table_name, csv_filename, [(csv_column, db_column, converter), ...])
# Ordered strictly parents -> children so PRAGMA foreign_keys = ON passes.
TABLE_SPECS: list[tuple[str, str, list[tuple[str, str, Callable[[str | None], object]]]]] = [
    (
        "customers",
        "olist_customers_dataset.csv",
        [
            ("customer_id", "customer_id", to_text),
            ("customer_unique_id", "customer_unique_id", to_text),
            ("customer_zip_code_prefix", "customer_zip_code_prefix", to_zip),
            ("customer_city", "customer_city", to_text),
            ("customer_state", "customer_state", to_text),
        ],
    ),
    (
        "geolocation",
        "olist_geolocation_dataset.csv",
        [
            ("geolocation_zip_code_prefix", "geolocation_zip_code_prefix", to_zip),
            ("geolocation_lat", "geolocation_lat", to_float),
            ("geolocation_lng", "geolocation_lng", to_float),
            ("geolocation_city", "geolocation_city", to_text),
            ("geolocation_state", "geolocation_state", to_text),
        ],
    ),
    (
        "category_translation",
        "product_category_name_translation.csv",
        [
            ("product_category_name", "product_category_name", to_text),
            ("product_category_name_english",
             "product_category_name_english", to_text),
        ],
    ),
    (
        "products",
        "olist_products_dataset.csv",
        [
            ("product_id", "product_id", to_text),
            ("product_category_name", "product_category_name", to_text),
            # Fix source CSV spelling ("lenght" -> "length")
            ("product_name_lenght", "product_name_length", to_int),
            ("product_description_lenght", "product_description_length", to_int),
            ("product_photos_qty", "product_photos_qty", to_int),
            ("product_weight_g", "product_weight_g", to_float),
            ("product_length_cm", "product_length_cm", to_float),
            ("product_height_cm", "product_height_cm", to_float),
            ("product_width_cm", "product_width_cm", to_float),
        ],
    ),
    (
        "sellers",
        "olist_sellers_dataset.csv",
        [
            ("seller_id", "seller_id", to_text),
            ("seller_zip_code_prefix", "seller_zip_code_prefix", to_zip),
            ("seller_city", "seller_city", to_text),
            ("seller_state", "seller_state", to_text),
        ],
    ),
    (
        "orders",
        "olist_orders_dataset.csv",
        [
            ("order_id", "order_id", to_text),
            ("customer_id", "customer_id", to_text),
            ("order_status", "order_status", to_text),
            ("order_purchase_timestamp", "order_purchase_timestamp", to_text),
            ("order_approved_at", "order_approved_at", to_text),
            ("order_delivered_carrier_date",
             "order_delivered_carrier_date", to_text),
            ("order_delivered_customer_date",
             "order_delivered_customer_date", to_text),
            ("order_estimated_delivery_date",
             "order_estimated_delivery_date", to_text),
        ],
    ),
    (
        "order_items",
        "olist_order_items_dataset.csv",
        [
            ("order_id", "order_id", to_text),
            ("order_item_id", "order_item_id", to_int),
            ("product_id", "product_id", to_text),
            ("seller_id", "seller_id", to_text),
            ("shipping_limit_date", "shipping_limit_date", to_text),
            ("price", "price", to_float),
            ("freight_value", "freight_value", to_float),
        ],
    ),
    (
        "order_payments",
        "olist_order_payments_dataset.csv",
        [
            ("order_id", "order_id", to_text),
            ("payment_sequential", "payment_sequential", to_int),
            ("payment_type", "payment_type", to_text),
            ("payment_installments", "payment_installments", to_int),
            ("payment_value", "payment_value", to_float),
        ],
    ),
    (
        "order_reviews",
        "olist_order_reviews_dataset.csv",
        [
            ("review_id", "review_id", to_text),
            ("order_id", "order_id", to_text),
            ("review_score", "review_score", to_int),
            ("review_comment_title", "review_comment_title", to_text),
            ("review_comment_message", "review_comment_message", to_text),
            ("review_creation_date", "review_creation_date", to_text),
            ("review_answer_timestamp", "review_answer_timestamp", to_text),
        ],
    ),
]


def load_table(
    conn: sqlite3.Connection,
    table_name: str,
    csv_filename: str,
    columns: list[tuple[str, str, Callable[[str | None], object]]],
) -> tuple[int, int]:
    csv_path = RAW_DIR / csv_filename
    if not csv_path.exists():
        raise FileNotFoundError(f"Missing CSV file: {csv_path}")

    db_cols = [db_col for _, db_col, _ in columns]
    placeholders = ", ".join(["?"] * len(db_cols))
    insert_sql = f"INSERT INTO {table_name} ({', '.join(db_cols)}) VALUES ({placeholders})"

    csv_rows = 0
    batch: list[tuple] = []

    with csv_path.open("r", encoding="utf-8-sig", newline="") as f:
        reader = csv.DictReader(f)
        expected_headers = {csv_col for csv_col, _, _ in columns}
        actual_headers = set(reader.fieldnames or [])
        missing = expected_headers - actual_headers
        if missing:
            raise ValueError(
                f"{csv_filename} is missing expected columns: {sorted(missing)}")

        for row in reader:
            csv_rows += 1
            batch.append(tuple(conv(row[csv_col])
                         for csv_col, _, conv in columns))
            if len(batch) >= BATCH_SIZE:
                conn.executemany(insert_sql, batch)
                batch.clear()

        if batch:
            conn.executemany(insert_sql, batch)

    db_rows = conn.execute(f"SELECT COUNT(*) FROM {table_name}").fetchone()[0]
    return csv_rows, db_rows


def main() -> None:
    if not DDL_PATH.exists():
        raise FileNotFoundError(f"Missing DDL file: {DDL_PATH}")

    # Rebuild cleanly so repeated runs never leave stale pages or old schemas
    if DB_PATH.exists():
        DB_PATH.unlink()

    start = time.perf_counter()
    print(f"Building database: {DB_PATH}")
    conn = sqlite3.connect(DB_PATH)

    try:
        ddl_sql = DDL_PATH.read_text(encoding="utf-8")
        conn.executescript(ddl_sql)

        # Must be set outside any active transaction for per-connection enforcement
        conn.execute("PRAGMA foreign_keys = ON;")
        fk_status = conn.execute("PRAGMA foreign_keys;").fetchone()[0]
        if fk_status != 1:
            raise RuntimeError("Failed to enable PRAGMA foreign_keys = ON.")

        print("\nLoading tables & verifying row counts:")
        print(f"{'Table':<24} {'CSV Rows':>12} {'DB Rows':>12}   {'Status'}")
        print("-" * 60)

        all_matched = True
        with conn:
            for table_name, csv_filename, col_spec in TABLE_SPECS:
                csv_rows, db_rows = load_table(
                    conn, table_name, csv_filename, col_spec)
                ok = csv_rows == db_rows
                if not ok:
                    all_matched = False
                print(
                    f"{table_name:<24} {csv_rows:>12,} {db_rows:>12,}   {'PASS' if ok else 'FAIL'}")

        fk_violations = conn.execute("PRAGMA foreign_key_check;").fetchall()
        integrity = conn.execute("PRAGMA integrity_check;").fetchone()[0]

        elapsed = time.perf_counter() - start
        size_mb = DB_PATH.stat().st_size / (1024 * 1024)

        print("-" * 60)
        print(f"Foreign key violations: {len(fk_violations)}")
        print(f"SQLite integrity check: {integrity}")
        print(f"Database file size:     {size_mb:.2f} MB")
        print(f"Elapsed time:           {elapsed:.2f} s")

        if not all_matched or fk_violations or integrity != "ok":
            print("\nERROR: One or more post-load integrity checks failed.")
            sys.exit(1)

        print("\nSUCCESS: All 9 tables loaded and verified.")
    finally:
        conn.close()


if __name__ == "__main__":
    main()
