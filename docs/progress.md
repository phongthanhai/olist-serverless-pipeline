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

### Day 5 — AWS foundation ✅
- `infra/terraform/bootstrap/` (state bucket) and `infra/terraform/foundation/` (4 buckets, Glue/Lambda/Step Functions roles, one Glue database per layer, Athena workgroup); run guide `infra/README.md`
- `infra/terraform/foundation/tests/`: 8 offline `terraform test` checks pass (mocked AWS provider); `tests/infra/`: repo hygiene (no account IDs, no state or tfvars tracked)
- `infra/scripts/athena_smoke_test.sh`: the "done when" check passed on 2026-12-03 (empty Iceberg table → count 0, one insert → count 1, dropped and cleaned up)
- Applied: both stacks, `us-east-1`; provider lock files committed
- `day05_foundation/day5_takeaways.md`
- Decisions:
  - Silver history: append-only (key, version), insert-if-absent; current table derived from it.
  - `STALE_RECORD`: strictly greater version of the key from a batch at or before B in batch order, or a greater version in the same batch. Written into `rules.json` (`conventions.stale`) and `reason_codes.json`.
  - Sellers/products: equal `_effective_ts` → later batch wins (`version_tie_breaker = _batch_id`).
  - Raw bucket versioned, deletes denied; lake not versioned (Iceberg snapshots); SSE-S3 everywhere; random bucket suffix instead of account ID.
  - Lambda and Step Functions roles get permissions on Day 9 and Day 22, not today.
  - Shared sandbox account: `us-east-1`; buckets, databases, roles and workgroup prefixed with my username (`name_prefix` in gitignored tfvars); no AWS Budget (billing denied). Lake Formation defaults leave new databases on IAM-only access, so no grants are needed (checked).
- Verified (docs): Glue 5.0 = Spark 3.5.4 / Iceberg 1.7.1; DynamicFrame `escaper` vs Spark `escape`; string → decimal cast rounds silently, overflow → NULL; Spark `TimestampType` → Iceberg `timestamptz`, `TIMESTAMP_NTZ` → `timestamp`; Iceberg Spark MERGE allows several conditional WHEN MATCHED clauses; Athena Iceberg `month()` partition transform.

## Next — Day 6: bronze job v1 (orders)
- Day 6: read raw orders with an explicit schema (PERMISSIVE, corrupt-record column), cast, quarantine, audit columns, write Iceberg.

## Open questions / verify
- verify on Day 6: a Glue `TIMESTAMP_NTZ` column reads in Athena as the same `timestamp(6)` the smoke test showed for an Athena-created Iceberg `timestamp`.
- SNS isn't available in my account: failure alerts need another route (Day 22).
- verify: Terraform with `aws login` credentials.
- Batches processed out of batch order: a later batch was judged without the late one. Decide with the watermark (Day 23).
- Backfilled (key, version) already in history from a later batch with different content. Decide with the point above.
- verify: Glue reads 99,224 reviews rows (`multiLine`, `escape` `"`); translation header BOM (probably harmless with `enforceSchema=true`).
- verify: no money value has more than 2 decimals (the cast rounds silently).
- verify: does Glue 5.0 still need `spark.sql.iceberg.handle-timestamp-without-timezone` with `TIMESTAMP_NTZ`? And pick an explicit type for `_ingested_at` (`current_timestamp()` is zoned).
- verify: `reconciliation.sql` in real Athena (only tested in DuckDB).
- verify: multiple conditional WHEN MATCHED in a real Glue 5.0 run (documented, not yet run).
