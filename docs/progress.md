# Progress — Olist Serverless AWS Pipeline

_Last updated: 2026-12-01_

## Done
### Day 1 — Profiling ✅
- `day01_profiling/`: `profiling.ipynb`, `profiling.md`, `profiling_takeaways.md`, `dataset_overview.ipynb` (source context from the Kaggle data card)
- Grains, PKs, FK orphans, duplicates, cast failures and rule violations profiled on all 9 files (raw read as string).
- City variants (raw → normalised distinct, names with variants): customer_city 4,119 → 4,119 (0); seller_city 611 → 606 (4); geolocation_city 8,011 → 5,965 (2,037).
- Translation is 1:1: 71 rows, 71 distinct values in each column.

### Day 2 — Source ERD & bus matrix ✅
- `day02_source_model/`: `erd.pdf|png`, `bus_matrix.md|png`, `day2_takeaways.md`
- Source grains confirmed: order_items = `order_id + order_item_id`; reviews = `review_id + order_id` (count DISTINCT review_id); customers is per order (96,096 real people via `customer_unique_id`).
- Corrections: "purchased" = order placed; approval = `order_approved_at` (nullable); no payment timestamp exists, so payment dates come from purchase dates; Dim_Date must reach 2020-04-09.

### Day 3 — Detailed dimensional design ✅
- `day03_gold_model/Data_Modelling_v3.xlsx`: ERD, bus matrix (+dim_time), dim design sheets, and 4 fact sheets: `fact_order_lines`, `fact_payment_lines`, `fact_order_delivery` (accumulating snapshot), `fact_order_reviews`.
- `day03_gold_model/day3_takeaways.md`
- Still to do: a star schema diagram (the plan's "done when" asks for one).
- Decisions:
  - SCD2 = one window per row: `effective_from`, `effective_to` (9999-12-31), `is_current`, `row_hash`, plus `is_inferred`/`inferred_at`/`resolved_at`.
  - dim_customer keyed on `customer_unique_id`; `customer_id` used only as a silver lookup.
  - dim_product: SCD2 on category only; physical attributes SCD1 (`type1_hash`).
  - Special members: -1 Unknown in every dim; -2 "Not yet occurred" in dim_date.
  - Facts: grain columns = MERGE key, one date key per role, `batch_id` for reconciliation, reason_code per reject.
  - Facts partitioned by month of the event timestamp (daily would hold too few rows per partition).
  - `payment_type` and `order_status` are text columns on the facts; no dim_payment_type (optional in plan).
- Concepts covered: storage vs compute partitions, small files, shuffle, skew, broadcasting dims.

### Day 4 — Layer contracts ✅
- `contracts/`: 9 bronze schemas, audit and quarantine columns, `reason_codes.json`, `silver/rules.json`, `audit/batch_row_counts.json`, `audit/reconciliation.sql`
- `tests/contracts/`: 66 tests pass locally (JSON consistency, silver rules compiled in PySpark 3.5.4, orders fixture, reconciliation SQL on a DuckDB fixture)
- `day04_contracts/day4_takeaways.md`
- Decisions:
  - Bronze mirrors the source CSVs (from profiling, not the gold workbook); only PK columns non-nullable; blank → NULL before casting; both `_lenght` columns renamed; zips stay strings.
  - Audit columns: `_batch_id`, `_source_file`, `_source_row_num`, `_ingested_at` (bronze run start). `_record_hash` dropped.
  - Severity quarantine or warn; a row records all failing codes in `reason_codes`; silver valid rows carry `_warn_codes`. One quarantine table per layer with `source_table`.
  - Codes renamed: `NULL_PK`, `CAST_FAILURE_<column>`, `DUPLICATE_KEY`, `STALE_RECORD`; new `KEY_CONFLICT`.
  - Warn: `ORPHAN_REFERENCE`, carrier before approval, weight = 0, payment value = 0, delivered before carrier, status/date mismatches.
  - Versions: orders = latest milestone timestamp + status rank; reviews = `review_answer_timestamp`; sellers/products = simulator `_effective_ts`; the rest immutable.
  - Geolocation: no collapse in silver; `silver.geolocation_zip` aggregate instead.
  - Reconciliation: each job logs counts to `audit.batch_row_counts` (MERGE on batch, table, layer, metric); raw count comes from the simulator.
  - Bronze and quarantine tables partitioned by `_batch_id` so a re-run overwrites its batch.

## Next — Day 5: AWS foundation
- Terraform: S3 buckets, IAM roles, Glue databases (`bronze`, `silver`, `gold`, `audit`), Athena workgroup, budget alert.

## Open questions / verify
- Re-running an old batch after a later batch replaced the same key in silver (needs version history in silver?). Decide by Day 13.
- verify: Glue reads 99,224 reviews rows (multiLine, escape `"`); translation header BOM.
- verify: no money value has more than 2 decimals (decimal(10,2) rounds silently).
- verify: Glue 5.0 Spark timestamp → Iceberg type, and how Athena reads it.
- verify: `reconciliation.sql` in real Athena (only tested in DuckDB).
- verify: does Iceberg MERGE on Glue support multiple conditional WHEN MATCHED clauses?
- verify: Athena Iceberg month-partition syntax.
