# Progress — Olist Serverless AWS Pipeline

_Last updated: 2026-11-30_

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

## In progress — Day 4: Contracts
### Decided
- Bronze schemas: one JSON schema file per table, defined per column, as the single source of truth.
- Audit columns: `_batch_id`, `_source_file`, `_source_row_num`, `_ingested_at` (`_record_hash` from the plan dropped).
- Reason codes have two severities: quarantine and warn. A row that fails several rules records all failing codes.
- Reconciliation: a per-batch row-count log table in the `audit` database.
- IaC: Terraform.
- Repo: `phongthanhai/olist-serverless-pipeline`, Day 1–3 docs committed.

### Still to do
- Bronze schemas for all 9 files (rename `product_name_lenght` → `product_name_length`).
- Reason-code catalogue (`ORPHAN_REFERENCE`, `BUSINESS_RULE_*`, plus the hard rules from profiling §7); hard vs warn per rule.
- Source of `effective_ts` for seller/product changes in the replay feed.
- How `batch_id` is carried from raw to gold.

## Open questions / verify
- verify: does Iceberg MERGE on Glue support multiple conditional WHEN MATCHED clauses?
- verify: Athena Iceberg month-partition syntax.
