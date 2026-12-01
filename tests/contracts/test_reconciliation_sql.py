"""Runs contracts/audit/reconciliation.sql on a tiny fixture.

Athena isn't available locally, so the Athena (Trino) SQL is translated to DuckDB
with sqlglot. This proves the logic of the checks, not Athena compatibility:
the queries still need one real run in Athena (see "Still open" in the Day 4 notes).
Skipped when sqlglot or duckdb isn't installed.
"""
from pathlib import Path

import pytest

sqlglot = pytest.importorskip("sqlglot")
duckdb = pytest.importorskip("duckdb")

SQL = Path(__file__).resolve().parents[2] / "contracts" / "audit" / "reconciliation.sql"
BRONZE_TABLES = ["customers", "geolocation", "order_items", "payments", "reviews",
                 "orders", "products", "sellers", "category_translation"]

# Batch b1 balances everywhere. Batch b2 loses one row between raw and bronze
# and the silver job never logged its counts.
COUNTS = [
    ("b1", "orders", "raw", "rows_written", 10),
    ("b1", "orders", "bronze", "rows_read", 10),
    ("b1", "orders", "bronze", "valid_rows", 8),
    ("b1", "orders", "bronze", "quarantine_rows", 2),
    ("b1", "orders", "silver", "rows_read", 8),
    ("b1", "orders", "silver", "accepted_rows", 7),
    ("b1", "orders", "silver", "quarantine_rows", 1),
    ("b1", "fact_order_delivery", "gold", "rows_merged", 7),
    ("b2", "orders", "raw", "rows_written", 5),
    ("b2", "orders", "bronze", "rows_read", 5),
    ("b2", "orders", "bronze", "valid_rows", 4),
    ("b2", "orders", "bronze", "quarantine_rows", 0),
]


@pytest.fixture()
def results():
    con = duckdb.connect()
    for schema in ("bronze", "silver", "audit"):
        con.execute(f"CREATE SCHEMA {schema}")
    con.execute("""CREATE TABLE audit.batch_row_counts (
        _batch_id VARCHAR, source_table VARCHAR, layer VARCHAR, metric VARCHAR, row_count BIGINT)""")
    con.executemany("INSERT INTO audit.batch_row_counts VALUES (?, ?, ?, ?, ?)", COUNTS)
    for t in BRONZE_TABLES:
        con.execute(f"CREATE TABLE bronze.{t} (_batch_id VARCHAR)")
    con.execute("INSERT INTO bronze.orders SELECT 'b1' FROM range(8)")
    con.execute("INSERT INTO bronze.orders SELECT 'b2' FROM range(4)")
    for layer in ("bronze", "silver"):
        con.execute(f"""CREATE TABLE {layer}.quarantine (layer VARCHAR, source_table VARCHAR,
            _batch_id VARCHAR, reason_codes VARCHAR[], raw_record VARCHAR)""")
    con.execute("""INSERT INTO bronze.quarantine VALUES
        ('bronze', 'orders', 'b1', ['NULL_PK'], '{"order_id": ""}'),
        ('bronze', 'orders', 'b1', [], '{"order_id": "x"}')""")
    statements = sqlglot.transpile(SQL.read_text(), read="trino", write="duckdb")
    return [con.execute(s).fetchall() for s in statements]


def test_r1_r2_flag_only_the_broken_batch(results):
    assert results[0] == [
        ("R1", "b2", "orders", 5, 4),
        ("R2", "b2", "orders", 4, None),       # missing silver counts fail, not pass as 0 = 0
        ("R2_read", "b2", "orders", 4, None),
    ]


def test_r3_passes_when_gold_matches_silver(results):
    assert results[1] == []


def test_r5_catches_quarantine_row_without_reason(results):
    assert results[2] == [("R5", "bronze", "orders", "b1", 1)]


def test_r6_log_matches_bronze_tables(results):
    assert results[3] == []
