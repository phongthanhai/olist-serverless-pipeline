"""Checks that the files in contracts/ agree with each other and with the Day 1 profiling.

Run from the repo root:
    pytest tests/contracts -q

The JSON checks need only the standard library. The Spark checks are skipped
if pyspark isn't installed.
"""
import json
import os
import re
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
CONTRACTS = ROOT / "contracts"
BRONZE = CONTRACTS / "bronze"

# From docs/day01_profiling/profiling.md section 1 (columns in the Kaggle files).
PROFILED_COLUMN_COUNTS = {
    "customers": 5,
    "geolocation": 5,
    "order_items": 7,
    "payments": 5,
    "reviews": 7,
    "orders": 8,
    "products": 9,
    "sellers": 4,
    "category_translation": 2,
}
ALLOWED_TYPES = {"string", "int", "bigint", "double", "decimal(10,2)", "timestamp"}
SNAKE = re.compile(r"^_?[a-z][a-z0-9_]*$")


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


TABLES = {p.stem: load(p) for p in sorted(BRONZE.glob("*.json")) if not p.stem.startswith("_")}
AUDIT = load(BRONZE / "_audit_columns.json")
QUARANTINE = load(BRONZE / "_quarantine_table.json")
CODES = load(CONTRACTS / "reason_codes.json")
SILVER = load(CONTRACTS / "silver" / "rules.json")
COUNTS = load(CONTRACTS / "audit" / "batch_row_counts.json")

AUDIT_NAMES = {c["name"] for c in AUDIT["columns"]}
CODE_BY_NAME = {c["code"]: c for c in CODES["codes"]}


def col_names(table):
    return [c["name"] for c in TABLES[table]["columns"]]


def code_exists(code):
    if code in CODE_BY_NAME:
        return True
    return any(c.get("is_pattern") and code.startswith(c["code"].split("<")[0]) for c in CODES["codes"])


# ---------- bronze ----------

def test_all_nine_tables_have_a_contract():
    assert set(TABLES) == set(PROFILED_COLUMN_COUNTS)


@pytest.mark.parametrize("table", sorted(PROFILED_COLUMN_COUNTS))
def test_olist_columns_match_profiling(table):
    olist_cols = [c for c in TABLES[table]["columns"] if c.get("origin", "olist") == "olist"]
    assert len(olist_cols) == PROFILED_COLUMN_COUNTS[table]


@pytest.mark.parametrize("table", sorted(PROFILED_COLUMN_COUNTS))
def test_columns_are_well_formed(table):
    t = TABLES[table]
    names = col_names(table)
    assert t["table"] == table
    assert len(names) == len(set(names)), "duplicate target name"
    assert len({c["source_name"] for c in t["columns"]}) == len(names), "duplicate source name"
    for c in t["columns"]:
        assert SNAKE.match(c["name"]), c["name"]
        assert c["type"] in ALLOWED_TYPES, c
        assert ("cast_format" in c) == (c["type"] == "timestamp"), c
    assert not set(names) & AUDIT_NAMES, "table column collides with an audit column"


@pytest.mark.parametrize("table", sorted(PROFILED_COLUMN_COUNTS))
def test_only_primary_key_columns_are_not_nullable(table):
    t = TABLES[table]
    for c in t["columns"]:
        assert c["nullable"] == (c["name"] not in t["primary_key"]), c["name"]
    assert set(t["primary_key"]) <= set(col_names(table))


def test_misspelled_source_columns_are_renamed():
    names = col_names("products")
    assert "product_name_length" in names and "product_description_length" in names
    assert not any("lenght" in n for n in names)


def test_zip_codes_stay_strings():
    for table, t in TABLES.items():
        for c in t["columns"]:
            if "zip_code_prefix" in c["name"]:
                assert c["type"] == "string", (table, c["name"])


def test_reviews_read_multiline():
    assert TABLES["reviews"]["read_options"]["multiLine"] is True


def test_effective_ts_only_on_sellers_and_products():
    with_eff = {t for t in TABLES if "_effective_ts" in col_names(t)}
    assert with_eff == {"sellers", "products"}


def test_audit_columns_are_the_agreed_four():
    assert [c["name"] for c in AUDIT["columns"]] == ["_batch_id", "_source_file", "_source_row_num", "_ingested_at"]


def test_quarantine_table_has_audit_columns_and_reason_codes():
    names = [c["name"] for c in QUARANTINE["columns"]]
    assert AUDIT_NAMES <= set(names)
    assert {"source_table", "raw_record", "reason_codes", "reason_detail", "layer", "quarantined_at"} <= set(names)
    rc = next(c for c in QUARANTINE["columns"] if c["name"] == "reason_codes")
    assert rc["type"] == "array<string>"


# ---------- reason codes ----------

def test_codes_are_unique_and_valid():
    codes = [c["code"] for c in CODES["codes"]]
    assert len(codes) == len(set(codes))
    for c in CODES["codes"]:
        assert c["severity"] in CODES["severities"]
        assert c["layer"] in {"bronze", "silver", "gold"}


def test_orphan_reference_never_quarantines():
    assert CODE_BY_NAME["ORPHAN_REFERENCE"]["severity"] == "warn"


def silver_rule_entries():
    for table, spec in SILVER["tables"].items():
        for r in spec["rules"]:
            yield table, r["code"], r["columns"]
        for a in spec["accepted_values"]:
            yield table, a["code"], [a["column"]]
        for o in spec["orphans"]:
            yield table, "ORPHAN_REFERENCE", [o["column"]]


def test_every_silver_code_is_in_the_catalogue():
    for table, code, _ in silver_rule_entries():
        assert code_exists(code), (table, code)


def test_every_silver_catalogue_code_is_used():
    used = {code for _, code, _ in silver_rule_entries()} | {"DUPLICATE_KEY", "KEY_CONFLICT", "STALE_RECORD"}
    defined = {c["code"] for c in CODES["codes"] if c["layer"] == "silver"}
    assert defined == used


# ---------- silver ----------

def test_silver_covers_every_table():
    assert set(SILVER["tables"]) == set(TABLES)


def test_silver_rules_use_real_columns():
    for table, spec in SILVER["tables"].items():
        cols = set(col_names(table))
        assert set(spec["dedup_key"]) <= cols, table
        for _, code, columns in (e for e in silver_rule_entries() if e[0] == table):
            assert set(columns) <= cols, (table, code, columns)
        for o in spec["orphans"]:
            assert o["parent_column"] in col_names(o["parent"]), (table, o)


def test_dedup_key_is_the_primary_key_except_geolocation():
    for table, spec in SILVER["tables"].items():
        if table == "geolocation":
            assert spec["dedup_key"] == col_names("geolocation")
        else:
            assert spec["dedup_key"] == TABLES[table]["primary_key"], table


def test_reviews_are_not_deduped_on_review_id_alone():
    assert SILVER["tables"]["reviews"]["dedup_key"] == ["review_id", "order_id"]


# ---------- reconciliation log ----------

def test_equations_only_use_defined_metrics():
    metrics = {f"{layer}.{m}" for layer, ms in COUNTS["metrics"].items() for m in ms}
    for eq in COUNTS["equations"]:
        text = eq["check"] + " " + eq.get("also", "")
        for ref in re.findall(r"\b(raw|bronze|silver|gold)\.([a-z_]+)", text):
            assert ".".join(ref) in metrics, (eq["id"], ref)


def test_r3_maps_every_fact_to_a_silver_table():
    r3 = next(e for e in COUNTS["equations"] if e["id"] == "R3")
    assert set(r3["fact_sources"]) == {"fact_order_lines", "fact_payment_lines", "fact_order_delivery", "fact_order_reviews"}
    assert set(r3["fact_sources"].values()) <= set(TABLES)


# ---------- Spark: expressions compile, and the null convention behaves ----------

@pytest.fixture(scope="module")
def spark():
    pyspark_sql = pytest.importorskip("pyspark.sql")
    # Spark workers must use the same Python as the test run.
    os.environ.setdefault("PYSPARK_PYTHON", sys.executable)
    s = (pyspark_sql.SparkSession.builder.master("local[1]")
         .appName("contract-tests")
         .config("spark.sql.session.timeZone", "UTC")
         .config("spark.ui.enabled", "false")
         .getOrCreate())
    yield s
    s.stop()


def empty_df(spark, table):
    """Empty bronze table: contract columns plus the audit columns (version tie-breakers may use _batch_id)."""
    cols = TABLES[table]["columns"] + AUDIT["columns"]
    ddl = ", ".join(f"`{c['name']}` {c['type']}" for c in cols)
    return spark.createDataFrame([], ddl)


def violates(assert_expr):
    return f"NOT coalesce({assert_expr}, true)"


@pytest.mark.parametrize("table", sorted(SILVER["tables"]))
def test_silver_expressions_compile(spark, table):
    spec = SILVER["tables"][table]
    df = empty_df(spark, table)
    exprs = [violates(r["assert"]) for r in spec["rules"]]
    if spec["version"] != "immutable":
        exprs.append(spec["version"])
    if "version_tie_breaker" in spec:
        exprs.append(spec["version_tie_breaker"])
    if exprs:
        df.selectExpr(*exprs).collect()  # raises AnalysisException on a bad expression or column


def test_order_rules_flag_the_right_rows(spark):
    """Fixture: one clean order, one per rule. Expected codes per order_id."""
    rows = [
        # order_id, status, purchase, approved, carrier, delivered
        ("ok",        "delivered", "2017-10-01 10:00:00", "2017-10-01 11:00:00", "2017-10-02 09:00:00", "2017-10-05 12:00:00"),
        ("shipping",  "shipped",   "2017-10-01 10:00:00", "2017-10-01 11:00:00", "2017-10-02 09:00:00", None),
        ("approve_early", "approved", "2017-10-01 10:00:00", "2017-09-30 11:00:00", None, None),
        ("carrier_early", "shipped",  "2017-10-01 10:00:00", "2017-10-03 11:00:00", "2017-10-02 09:00:00", None),
        ("no_date",   "delivered", "2017-10-01 10:00:00", "2017-10-01 11:00:00", "2017-10-02 09:00:00", None),
        ("bad_status", "lost",     "2017-10-01 10:00:00", None, None, None),
    ]
    df = spark.createDataFrame(rows, "order_id string, order_status string, p string, a string, c string, d string").selectExpr(
        "order_id", "order_status",
        "to_timestamp(p) AS order_purchase_timestamp", "to_timestamp(a) AS order_approved_at",
        "to_timestamp(c) AS order_delivered_carrier_date", "to_timestamp(d) AS order_delivered_customer_date",
    )
    spec = SILVER["tables"]["orders"]
    checks = [(r["code"], violates(r["assert"])) for r in spec["rules"]]
    for a in spec["accepted_values"]:
        values = ", ".join(f"'{v}'" for v in a["values"])
        checks.append((a["code"], f"{a['column']} IS NULL OR {a['column']} NOT IN ({values})"))
    found = {}
    for row in df.collect():
        r = row.asDict()
        found[r["order_id"]] = set()
    for code, expr in checks:
        for row in df.where(expr).select("order_id").collect():
            found[row.order_id].add(code)

    assert found == {
        "ok": set(),
        "shipping": set(),  # blank delivery date = not happened yet, not a violation
        "approve_early": {"BUSINESS_RULE_DATE_ORDER"},
        "carrier_early": {"BUSINESS_RULE_CARRIER_AFTER_APPROVED"},
        "no_date": {"BUSINESS_RULE_DELIVERED_STATUS_HAS_DATE"},
        "bad_status": {"ACCEPTED_VALUES_ORDER_STATUS"},
    }
    severities = {CODE_BY_NAME[c]["severity"] for c in found["carrier_early"]}
    assert severities == {"warn"}  # the 1,359-row rule keeps the order


def test_order_version_orders_milestones_and_breaks_ties(spark):
    spec = SILVER["tables"]["orders"]
    rows = [
        ("o1", "shipped",   "2017-10-01 10:00:00", "2017-10-01 11:00:00", "2017-10-02 09:00:00", None),
        ("o1", "delivered", "2017-10-01 10:00:00", "2017-10-01 11:00:00", "2017-10-02 09:00:00", "2017-10-05 12:00:00"),
        ("o1", "canceled",  "2017-10-01 10:00:00", "2017-10-01 11:00:00", "2017-10-02 09:00:00", "2017-10-05 12:00:00"),
    ]
    df = spark.createDataFrame(rows, "order_id string, order_status string, p string, a string, c string, d string").selectExpr(
        "order_status",
        "to_timestamp(p) AS order_purchase_timestamp", "to_timestamp(a) AS order_approved_at",
        "to_timestamp(c) AS order_delivered_carrier_date", "to_timestamp(d) AS order_delivered_customer_date",
    )
    ranked = df.selectExpr("order_status", f"{spec['version']} AS v", f"{spec['version_tie_breaker']} AS t") \
               .orderBy("v", "t").collect()
    assert [r.order_status for r in ranked] == ["shipped", "delivered", "canceled"]


@pytest.mark.parametrize("table", sorted(PROFILED_COLUMN_COUNTS))
def test_cast_rule_separates_blank_from_bad(spark, table):
    """CAST_FAILURE fires only when a non-blank value turns NULL after the cast."""
    typed = [c for c in TABLES[table]["columns"] if c["type"] != "string"]
    if not typed:
        pytest.skip("no non-string columns")
    c = typed[0]
    bad = "not-a-value"
    good = {"timestamp": "2017-10-02 10:56:33", "int": "3", "bigint": "3",
            "double": "-23.5", "decimal(10,2)": "29.99"}[c["type"]]
    df = spark.createDataFrame([(good,), ("",), (bad,)], "raw string")
    if c["type"] == "timestamp":
        cast = f"to_timestamp(nullif(trim(raw), ''), '{c['cast_format']}')"
    else:
        cast = f"CAST(nullif(trim(raw), '') AS {c['type']})"
    failed = df.where(f"nullif(trim(raw), '') IS NOT NULL AND {cast} IS NULL").collect()
    assert [r.raw for r in failed] == [bad]
