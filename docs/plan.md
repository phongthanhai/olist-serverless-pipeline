# My 30-day plan

The goal: in about 30 days, build a serverless AWS pipeline that replays Olist orders as if they were arriving live, moves them through raw → bronze → silver → gold, and shows with tests that no row is lost.

I wrote the first version of this plan on 2026-11-25, before I had looked at the data. Some of it has already changed (see "What changed since the first version" at the end), and I expect more to change. I'm treating it as a study roadmap, not a delivery schedule:

- I budget about 2–3 hours a day. If a day takes two, that's fine. Days 29–30 are buffer.
- When I learn something that breaks an earlier decision, I go back and fix the decision, and write down why in that day's notes.
- "Done when" is how I know I can move on, not a deadline.

## The rules I'm building around

### Layers

| Layer | Format | What happens | Rows go to |
| --- | --- | --- | --- |
| raw/ | Original CSV/JSON | The simulator drops files here. Never modified or deleted. | bronze |
| bronze/ | Iceberg, append-only | Schema enforcement, snake_case columns, type casting, audit columns | bronze valid table or bronze quarantine |
| silver/ | Iceberg, MERGE | Cleaning, dedup, business rules, staleness check, Glue Data Quality | silver current table or silver quarantine |
| gold/ | Iceberg, MERGE | Kimball dims (SCD2) and facts, late-arriving data | fact and dim tables; missing dim keys get inferred members, never dropped |

### No row is silently dropped

Every input row ends up in exactly one place, and for each batch the counts have to balance:

```
raw_rows                = bronze_valid + bronze_quarantine
bronze_valid            = silver_accepted + silver_quarantine
silver_accepted (facts) = gold fact rows   (unknown dims use -1 or inferred keys, not filters)
```

Duplicates and stale updates aren't deleted either. They go to quarantine with a reason code, so the equations still hold.

### Standard columns

- Audit columns (all layers): `_batch_id`, `_source_file`, `_source_row_num`, `_ingested_at`. (The first version also had `_record_hash`; I dropped it on Day 4.)
- Quarantine tables (one per layer, `bronze.quarantine` and `silver.quarantine`): `source_table`, the audit columns, plus `raw_record` (the original row as text), `reason_codes` (every code the row failed), `reason_detail`, `layer`, `quarantined_at`. Silver valid rows carry their warnings in `_warn_codes`.
- Reason codes: the catalogue, with quarantine vs warn severity, is [`contracts/reason_codes.json`](../contracts/reason_codes.json). The first version's names were renamed on Day 4 (see the table at the end).

### Decisions I don't want to keep reopening

- Iceberg everywhere except raw/. Facts partitioned by event date.
- Glue PySpark for bronze and silver; Glue or Athena SQL MERGE for gold.
- Simulator: one run = one Olist day. Replay 2017-09 to 2017-11 first (16,460 orders), extend later.
- Terraform for infrastructure (decided Day 4).
- Silver keeps an append-only history table per versioned table, keyed (key, version), insert-if-absent; the current table is derived from it (decided Day 5).
- **Stale, exactly:** a row of batch B with key k and version v is `STALE_RECORD` when silver already holds a strictly greater version of k from a batch at or before B *in batch order* (`_batch_id`), or the same batch has a greater version of k. Batch order, never processing time, so re-runs give the same verdict. Equal version is `DUPLICATE_KEY` (same content) or `KEY_CONFLICT` (different content). Full reasoning in [day05_foundation/day5_takeaways.md](day05_foundation/day5_takeaways.md) (decided Day 5).
- Sellers and products: when two versions have the same `_effective_ts` (NULL on the initial load), the later batch wins (decided Day 5).

## Week 1: design, foundation, raw → bronze

By Day 7 I want a written design and a bronze layer that never loses a row.

### Day 1: profile the source (done)
- **Why:** I can't design anything until I know what the data actually looks like.
- **Tasks:** download Olist from Kaggle; profile all 9 CSVs with pandas: row counts, keys, blanks, duplicates, date ranges, orphans between files.
- **Done when:** `profiling.md` lists counts and data quirks.
- **What I want to learn:** how to prove a primary key from the data, and why profiling should read raw text instead of what pandas guesses.
- **Where it is:** [day01_profiling/](day01_profiling/)

### Day 2: source grain, ERD and bus matrix (done)
- **Why:** to know what one row means in each file before deciding what becomes a fact or a dimension.
- **Tasks:** define each source's grain and PK; draw the source ERD; write the bus matrix (business processes × conformed dimensions).
- **Done when:** ERD and bus matrix committed.
- **What I want to learn:** reading and drawing crow's foot notation correctly; how to find a business process.
- **Where it is:** [day02_source_model/](day02_source_model/)

### Day 3: design gold (done, star diagram still to draw)
- **Why:** the gold model decides what bronze and silver need to carry.
- **Tasks:** grain for every fact; dim attributes; SCD1 vs SCD2 per column; surrogate key strategy; unknown and inferred members.
- **Done when:** gold model doc and diagram exist.
- **What I want to learn:** SCD2 windows, point-in-time lookups, and how to keep facts when a dim row is missing.
- **Where it is:** [day03_gold_model/](day03_gold_model/)

### Day 4: write the layer contract (done)
- **Why:** so every job and test reads the same schemas and rules instead of me retyping them.
- **Tasks:** bronze schemas as JSON per table; reason-code catalogue (quarantine vs warn); silver business rules; reconciliation (per-batch row-count log table); repo layout.
- **Done when:** `contracts/` folder with schemas and rules.
- **What I want to learn:** where audit columns come from and how they keep re-runs idempotent; what makes a record stale.
- **Where it is:** [../contracts/](../contracts/), notes in [day04_contracts/](day04_contracts/)

### Day 5: AWS foundation (code written, apply pending)
- **Why:** everything after this needs buckets, roles and databases.
- **Tasks:** with Terraform: S3 buckets and prefixes; IAM roles for Glue, Lambda and Step Functions; Glue databases (`bronze`, `silver`, `gold`, `audit`); Athena workgroup with a results bucket; an AWS Budget alert (dropped: my account doesn't allow budgets).
- **Done when:** Athena can query an empty test table.
- **What I want to learn:** Terraform basics and remote state; least-privilege IAM for Glue.
- **Where it is:** [../infra/](../infra/), notes in [day05_foundation/](day05_foundation/)
- **Changed from the first version:** runs in a shared sandbox account: `us-east-1` only, every name prefixed with my username, no budget; 4 buckets (raw, lake, athena-results, artifacts); the Lambda and Step Functions roles start with logging only or nothing, and get permissions on Day 9 and Day 22.

### Day 6: bronze job v1 (orders only)
- **Why:** get one table right before generalising.
- **Tasks:** read the raw CSV with an explicit schema in PERMISSIVE mode with a corrupt-record column; snake_case columns; cast types; split valid vs quarantine with reason codes; add audit columns; write Iceberg.
- **Done when:** orders loads and raw = valid + quarantine.
- **What I want to learn:** how Spark handles malformed rows; writing Iceberg tables from Glue.

### Day 7: bronze for all 9 tables
- **Why:** one config-driven job is easier to test and maintain than nine.
- **Tasks:** generalise the job (table name as a parameter); plant 5–10 broken rows by hand and check each lands in quarantine with the right reason.
- **Done when:** all tables in bronze and the reconciliation query passes.
- **What I want to learn:** how to make one job read its behaviour from the contracts.

## Week 2: simulator, silver, data quality

By Day 14 data should arrive on a schedule with realistic mess, and silver should turn it into trusted current-state tables.

### Day 8: simulator design
- **Tasks:** replay calendar; file naming (`raw/<table>/ingest_date=YYYY-MM-DD/<batch_id>.csv`); a state file in S3 for the current simulated day; list of chaos scenarios and their rates.
- **Done when:** simulator spec is in the repo.
- **What I want to learn:** how to fake "live" data from a static dataset without breaking reconciliation.

### Day 9: Lambda simulator v1
- **Tasks:** emit one simulated day of orders, items, payments, customers, sellers and products. Same day = same `batch_id`, overwrite not append.
- **Done when:** a manual invoke writes a correct day.
- **What I want to learn:** making a Lambda idempotent.

### Day 10: add chaos
- **Tasks:** reviews and payments delayed 1–30 days; facts sent before their dims; 2–3% duplicate resends; broken rows; synthetic SCD changes (seller city, product category, customer zip) with a past `effective_ts`; out-of-order updates. Log every injection to `audit/simulator_log`.
- **Done when:** the log shows each scenario at least once.

### Day 11: schedule it
- **Tasks:** EventBridge Scheduler → Lambda. Run 10 simulated days and bronze them with manual job runs.
- **Done when:** 10 days in bronze and reconciliation passes per batch.

### Day 12: silver v1
- **Tasks:** trim and normalise strings; normalise city names; translate categories; geolocation zip lookup (`silver.geolocation_zip`); exact duplicates → quarantine `DUPLICATE_KEY`.
- **Done when:** silver tables exist and duplicates are in quarantine, not dropped.
- **Settled on Day 4:** silver keeps the 719,317 geolocation rows that aren't exact copies; the one-row-per-zip lookup is a separate aggregate (`silver.geolocation_zip`), so they need no reason code.

### Day 13: silver v2
- **Tasks:** business rules (price > 0, freight ≥ 0, delivered ≥ purchase, valid status values, review score 1–5) → `BUSINESS_RULE_*`; append-only history table per versioned table (insert-if-absent on key + version); current table MERGEd from history; `STALE_RECORD` judged against history from batches at or before the current one in batch order.
- **Done when:** out-of-order test updates are caught as stale.
- **What I want to learn:** MERGE semantics in Iceberg and how to pick a version timestamp when Olist has no `updated_at`.

### Day 14: data quality
- **Tasks:** Glue Data Quality rulesets on silver (completeness, uniqueness, referential checks, row-count balance vs bronze). Fail the job on critical rules, warn on others. Results to `audit/dq_results`.
- **Done when:** DQ results are queryable in Athena.

## Week 3: gold, with late and early data

By Day 21 the star schema should stay correct even when data arrives late, early or out of order.

### Day 15: static dims and special members
- **Tasks:** generate `dim_date` (2016-01-01 to 2020-12-31) and `dim_time`; seed -1 Unknown rows in every dim and -2 "Not yet occurred" in `dim_date`.
- **Done when:** static dims loaded.
- **Changed from the first version:** no `dim_geography` (location lives in `dim_customer` and `dim_seller`) and no `dim_payment_type` (kept as a column on the fact). The first version also had a junk dim for order flags; I haven't looked at that yet.

### Day 16: dim_customer and dim_seller as SCD2
- **Tasks:** `effective_from`, `effective_to`, `is_current`, `row_hash`; change detection by hash; Iceberg MERGE closes the old row and inserts the new one.
- **Done when:** a synthetic seller move creates 2 versions.

### Day 17: dim_product and backdated changes
- **Tasks:** SCD2 on category, SCD1 on physical attributes. A change with a past `effective_ts` splits the right version window, not just the current one.
- **Done when:** a backdated change produces correct windows.

### Day 18: fact_order_lines and fact_payment_lines
- **Tasks:** point-in-time surrogate key lookup (`effective_from <= event_ts < effective_to`); missing dim → create an inferred member and use its key; log `ORPHAN_REFERENCE`.
- **Done when:** every silver fact row is present in gold.

### Day 19: resolve inferred members, late facts
- **Tasks:** when the real dim row arrives, update the inferred row in place (no new version) and clear the flag. Late-arriving facts MERGE into the old event-date partition.
- **Done when:** the early-fact scenario ends with a real dim row and the correct fact key.

### Day 20: fact_order_delivery and fact_order_reviews
- **Tasks:** accumulating snapshot, one row per order with milestone date keys and lag measures, updated by MERGE as milestones arrive; reviews with response lag.
- **Done when:** a late delivery date updates the existing row without creating a duplicate.

### Day 21: re-keying and business queries
- **Tasks:** optional periodic snapshot (`fct_seller_daily_snapshot`); re-key facts affected by late SCD changes; write 5 business queries in Athena.
- **Done when:** the business queries return sensible results.

## Week 4: orchestration, tests, delivery

By Day 30 the pipeline should run unattended, and a test suite should show it's correct and safe to re-run.

### Day 22: Step Functions
- **Tasks:** bronze (Map over tables) → silver → DQ gate → gold dims → gold facts → reconciliation. Retries with backoff, Catch → failure alert (SNS isn't available in my account; pick another route). Pass `batch_id` through every step.
- **Done when:** one end-to-end run succeeds.

### Day 23: run unattended
- **Tasks:** an EventBridge rule triggers the state machine after each simulator run; a watermark table so each run picks up only new batches, in batch order (a late batch means re-running it and every later batch, see Day 5 notes). Run 20+ simulated days.
- **Done when:** 20 days processed with no manual step.

### Day 24: reconciliation suite
- **Tasks:** Athena SQL as the last pipeline step: per-batch counts across layers, sums of price and payment value raw vs gold, orphan counts, quarantine by reason. Results to `audit/reconciliation`; a non-zero difference fails the run.
- **Done when:** the suite passes on all batches.

### Day 25: idempotency tests
- **Tasks:** re-run the same batch 2× and 3×; re-run the whole state machine for a past day; compare row counts and table hashes before and after.
- **Done when:** zero difference after re-runs.

### Day 26: scenario tests
- **Tasks:** pytest with small fixtures, run locally with PySpark: late fact, early fact / inferred member, backdated SCD2, stale update, duplicate resend, broken schema. One test per scenario with the expected end state.
- **Done when:** all scenario tests pass.

### Day 27: failure and backfill
- **Tasks:** kill a job mid-run and resume; replay a 5-day gap; use Iceberg time travel to check and roll back a bad load; CloudWatch alarms on failures and DQ breaches.
- **Done when:** recovery runbook written and tried once.

### Day 28: docs
- **Tasks:** README, architecture and data model diagrams, design decisions and trade-offs, cost report, how to run. Optional QuickSight dashboard.
- **Done when:** someone who hasn't seen the project can follow the repo.

### Days 29–30: buffer
- Fix what slipped, extend the replay window, record a 3-minute demo.

## Test catalogue

Each test has a fixed input and an expected end state, and only an exact match passes.

| ID | Category | Scenario | Expected result |
| --- | --- | --- | --- |
| R1 | Reconciliation | Count per batch, raw → bronze | raw = bronze_valid + bronze_quarantine |
| R2 | Reconciliation | Count per batch, bronze → silver | bronze_valid = silver_accepted + silver_quarantine |
| R3 | Reconciliation | Fact rows silver → gold | Equal counts; no fact dropped for a missing dim |
| R4 | Reconciliation | Sum of price, freight, payment value | Raw (valid) = gold, to the cent |
| R5 | Reconciliation | Every quarantine row | Has a non-empty `reason_codes` and `raw_record` |
| I1 | Idempotency | Re-run the same batch through all layers | Row counts and table checksums unchanged |
| I2 | Idempotency | Simulator re-invoked for the same day | Same batch_id, file overwritten, no duplicate data |
| I3 | Idempotency | Re-run the SCD2 load with no source change | No new versions created |
| L1 | Late-arriving fact | Review arrives 20 days after the order | Lands in the correct event-date partition; delivery row updated |
| L2 | Early-arriving fact | Order item before its seller exists | Fact uses an inferred seller key; later resolved in place, fact key unchanged |
| L3 | Late SCD change | Seller move with an effective_ts in the past | Version windows split correctly; affected facts re-keyed |
| S1 | SCD2 | Seller changes city | Old row closed (effective_to, is_current = false), new row current |
| S2 | SCD1 | Product weight corrected | Overwritten in place, no new version |
| U1 | Upsert | Order status update arrives | Silver row updated, not duplicated |
| U2 | Stale record | Older status arrives after a newer one | Current row unchanged; incoming row → stale quarantine |
| D1 | Duplicate | File resent | Copies → `DUPLICATE_KEY` quarantine; counts balance |
| Q1 | Schema | Extra or missing column, bad date, text in a number column | Row → bronze quarantine with the matching reason code |
| F1 | Failure | Job killed mid-run, then re-run | Final state same as a clean run |
| F2 | Backfill | 5-day gap replayed | Same result as processing those days on time |

## What changed since the first version

| What | First version | Now | Why |
| --- | --- | --- | --- |
| Fact names | fct_order_item, fct_payment, fct_order_fulfillment, fct_review | fact_order_lines, fact_payment_lines, fact_order_delivery, fact_order_reviews | Settled on Day 2–3 together with the bus matrix |
| Geography | dim_geography (Day 15) | zip, city, state in dim_customer and dim_seller | Geolocation has no key, and 285 zips aren't in it (Day 2) |
| Payment type | optional dim_payment_type | text column on the fact | No extra attributes to put in a dim yet (Day 3) |
| Audit columns | included `_record_hash` | dropped | Decided on Day 4 |
| Reconciliation at gold | by `batch_id` on the row | per-batch row-count log table in `audit` | batch_id on a row only shows the last batch that wrote it (Day 4) |
| Reason code names | `TYPE_CAST_FAILED`, `NULL_PRIMARY_KEY`, `DUPLICATE`, `STALE_UPDATE` | `CAST_FAILURE_<column>`, `NULL_PK`, `DUPLICATE_KEY`, `STALE_RECORD`, plus `KEY_CONFLICT` | One code per failing column; Day 1 profiling.md keeps the old names as a record (Day 4) |
| Reason codes per row | one `reason_code` | `reason_codes` array with every failing code, severity quarantine or warn | A row failing several rules shouldn't hide the others (Day 4) |
| Geolocation one row per zip | dedup in silver | separate aggregate table | Collapsing would drop 719,317 non-duplicate rows (Day 4) |
| SCD version for sellers and products | not defined | simulator column `_effective_ts` | Olist has no change timestamp (Day 4) |
| Silver upsert | MERGE into one current table | append-only history (key, version) + current table derived from it | Re-running an old batch after a newer one changed its verdict (Day 5) |
| Stale record | older than the stored row | strictly older than a version from a batch at or before it, in batch order | Comparing with "whatever is stored now" isn't idempotent (Day 5) |
| Sellers/products version ties | `KEY_CONFLICT` | later batch wins | `_effective_ts` is NULL on the initial load (Day 5) |
| AWS account | one I control | shared sandbox: `us-east-1`, names prefixed with my username, no budgets, no SNS | That's the account I have access to (Day 5) |
| Glue database names | `bronze`, `silver`, `gold`, `audit` | `<username>_olist_<layer>`; contracts keep logical names | The account is shared (Day 5) |

The plan file I started from also had my review assistant's instructions. They're in [review_assistant_setup.md](review_assistant_setup.md).
