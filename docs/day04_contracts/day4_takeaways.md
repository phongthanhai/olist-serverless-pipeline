# Day 4 notes: the layer contract

The contract is in [`contracts/`](../../contracts/) at the repo root, with tests in `tests/contracts/`. This file is about the decisions behind it and what I misunderstood on the way.

Nothing here has run on AWS yet.

## What to remember

The ideas from today I want to carry into every pipeline, not just this one:

1. **A contract describes what arrives, not what I want to build.** Bronze schemas mirror the source files. The target model (gold) tells later layers what to produce. Mixing the two means reshaping data before checking it.
2. **Bronze checks one row; silver checks rows.** Bronze asks "is this row readable?" (columns, types, key present) and needs nothing but the row. Silver asks "is this row right, and how does it relate to the others?" (business rules, duplicates, versions, orphans), which needs other rows or stored state.
3. **Blank is not broken.** Turn blank text into NULL *before* casting, and only call it a cast failure when a non-blank value doesn't cast. A missing delivery date usually means "not happened yet".
4. **One input row is one output row.** A rejected row goes to quarantine once, with *all* its reason codes in an array. One row per code would count it several times and break reconciliation.
5. **Severity is data, not code.** Whether a rule quarantines or warns lives in the contract, so I can downgrade a rule without touching a job. Decide severity from evidence: a rule broken by 1.37% of real orders describes the source, not an error.
6. **Never quarantine a fact for a missing reference.** Early-arriving facts are normal. Warn in silver, give the fact an inferred key in gold, and fill the dimension in later.
7. **Lineage needs an exact address.** `_source_file` + `_source_row_num` point at one raw record. Count parsed records, not physical lines, because quoted fields can contain line breaks.
8. **Idempotency comes from deterministic keys and partitions.** Partition by batch and overwrite the partition; MERGE on a natural key; MERGE the count log on (batch, table, layer, metric). A re-run then replaces instead of appending.
9. **Log counts when you write; never recalculate them later.** After a MERGE, a row only remembers the last batch that touched it, so counting from the table afterwards drifts. And a re-run where the MERGE changes nothing must still log the same count (count rows *handed to* the MERGE, not rows it changed).
10. **The check must not come from the thing being checked.** The raw row count comes from the simulator, not the bronze job, and a missing count fails the check instead of passing as 0 = 0.
11. **Staleness needs a version, and Olist has none.** Every mutable table needs an explicit rule for "newer": a timestamp, a tie-breaker, or a version the producer supplies. Same version with different content is a conflict, not an update.
12. **Aggregating is not dropping.** A summary table built from rows doesn't consume them, so it needs no reason codes. Collapsing rows in place does.


## What's in the contract

| File | One line |
| --- | --- |
| `bronze/<table>.json` × 9 | each source CSV, column by column: source name, snake_case name, type, nullable, timestamp format |
| `bronze/_audit_columns.json` | the 4 technical columns every row carries |
| `bronze/_quarantine_table.json` | where rejected rows go, and what they keep |
| `reason_codes.json` | every reason code, with layer and severity |
| `silver/rules.json` | per table: dedup key, version, accepted values, business rules, orphan checks |
| `audit/batch_row_counts.json` + `reconciliation.sql` | the count log and the checks that prove no row is lost |

## What I got wrong first

**I thought the bronze JSONs came from my data modelling workbook.** They don't. `Data_Modelling_v3.xlsx` is the gold model: the target. Bronze describes the 9 source files as they arrive, so its columns come from profiling: same columns, snake_case, cast to a type. The flow is source → bronze → silver → gold, and the workbook tells silver and gold what to build. If bronze followed the gold model, I'd be reshaping data before I'd even checked it.

**I defined `_ingested_at` as "when the file landed in S3".** It's when the bronze job loaded the row (one value per job run). The landing date is already in the file path (`ingest_date=`), so storing it again would add nothing.

## Bronze checks a row, silver checks rows

- Bronze looks at one row on its own: can it be split into the right columns (`SCHEMA_MISMATCH`), is the primary key there (`NULL_PK`), does each value cast to its type (`CAST_FAILURE_<column>`).
- Silver looks at values and at rows together: accepted values, business rules, orphans, duplicates and versions.
- Blank text becomes NULL *before* casting, so a blank delivery date isn't a cast failure. Only primary-key columns are non-nullable in bronze. A blank `seller_id` isn't bronze's problem; it becomes the -1 Unknown member in gold.

## Two severities, all the codes

- `quarantine`: the row goes to `<layer>.quarantine`.
- `warn`: the row carries on, and the code goes into a `_warn_codes` array on the silver row.
- A row records **every** code it fails, in a `reason_codes` array. But it's still one row, never one row per code, otherwise a row failing 3 rules would count 3 times and reconciliation breaks.

**`ORPHAN_REFERENCE` has to be a warning.** Think of an order line that arrives before its product: it has no product to point at yet. If silver quarantined it, I'd be throwing away the early-arriving fact. Instead it gets an inferred product key in gold, and when the real product arrives the inferred row is filled in.

Severity calls from the profiling numbers:

| Rule | Rows in source | Severity | Why |
| --- | ---: | --- | --- |
| carrier before approval | 1,359 | warn | 1.37% of orders; too common to be an error |
| weight = 0 | 4 | warn | quarantining a product would push its order lines onto an inferred member |
| payment value = 0 | 9 | warn | probably vouchers |
| installments < 1 | 2 | quarantine | |
| lat/lng outside Brazil | 42 | quarantine | geolocation is a lookup, not a fact |
| date order, price, freight, review score | 0 | quarantine | |

## Audit columns and re-runs

| Column | Who sets it | What it is |
| --- | --- | --- |
| `_batch_id` | simulator, in the file name | one simulated Olist day; never changes after raw |
| `_source_file` | bronze job | full S3 URI of the raw file |
| `_source_row_num` | bronze job | parsed record number in that file (not the line number: review comments contain line breaks) |
| `_ingested_at` | bronze job | when the bronze run started |

`_source_file` + `_source_row_num` point at exactly one raw record. Bronze is partitioned by `_batch_id`, so re-running a batch overwrites that partition instead of appending a second copy. Same for the quarantine tables (partitioned by table and batch), and the count log MERGEs on its key.

## What makes a record stale

A record is stale when it's an older version of something silver already has. Olist has no `updated_at`, so each table needs a version rule:

| Table | Version |
| --- | --- |
| orders | the latest milestone timestamp (purchase, approved, carrier, delivered). Cancelled orders have no timestamp, so a status rank breaks ties |
| reviews | `review_answer_timestamp` |
| order_items, payments, customers, geolocation, translation | never updated: a second row with the same key is a duplicate (same content) or a conflict (different content) |
| sellers, products | `_effective_ts`, a column the simulator adds. It's blank on the initial load and read as 1900-01-01 |

Older than stored → `STALE_RECORD`, and only the incoming row is quarantined. Same version but different content → `KEY_CONFLICT`, because neither one can be called newer. That code wasn't in my first list; it came out of thinking through what "same key" can mean.

## Geolocation: aggregate, don't collapse

Day 1 left this open: one row per zip removes 719,317 rows that aren't exact copies, and each would need a reason code. I avoided the problem instead: silver keeps every row that isn't an exact copy, and the zip → coordinates lookup is a separate table (`silver.geolocation_zip`) built as an average per zip. An aggregate doesn't consume input rows, just like a gold summary, so nothing needs a reason code. Exact copies go to `DUPLICATE_KEY`.

## Reconciliation

```
R1  raw.rows_written    = bronze.valid_rows + bronze.quarantine_rows
R2  bronze.valid_rows   = silver.accepted_rows + silver.quarantine_rows
R3  silver.accepted_rows (order_items, payments, orders, reviews) = gold.rows_merged (the 4 facts)
```

- Each job logs its own counts when it writes. I can't count from the tables later, because a gold MERGE re-stamps rows with the newest batch.
- The raw count comes from the simulator, not the bronze job. Otherwise bronze would be checking itself.
- `accepted_rows` counts rows that passed and went into the MERGE, even if the MERGE changed nothing. If I counted "rows changed", a re-run would log 0 and R2 would fail on a perfectly good re-run.
- A missing count is a failure. A job that forgot to log mustn't pass as 0 = 0.

## Q&A with myself

**Q: Is reason_codes.json just a list of names?**
No. Each code has a layer and a severity, and the severity is what the job acts on: quarantine or carry on with a warning. Putting severity in the contract means I can change a rule from quarantine to warn without touching job code.

**Q: How do I test a contract before there's a pipeline?**
Test the contract itself. The tests check that the files agree with each other and with profiling (9 tables, column counts, snake_case, primary keys, every code exists), compile each silver rule in local Spark against the bronze schema, and run a tiny orders fixture through the rules. The reconciliation SQL runs on a fixture in DuckDB. 66 tests pass.

## Still open

- Re-running an *old* batch after a later batch has already replaced the same key in silver: the old batch can't see the version it originally replaced. Probably needs version history in silver. Decide by Day 13.
- verify: a Glue job reads exactly 99,224 rows from reviews with `multiLine` and `escape = "`.
- verify: Spark reads the translation header without the BOM (`strip_bom_from_header` in the contract assumes I may have to strip it myself).
- verify: no price, freight or payment value has more than 2 decimals. Casting to `decimal(10,2)` would round silently.
- verify: how Glue 5.0 writes a Spark `timestamp` to Iceberg (with or without time zone) and how Athena reads it. Olist timestamps carry no time zone.
- verify: `reconciliation.sql` only ran in DuckDB through a translator. It needs one real run in Athena.
- The number of negative payment values isn't in profiling.md (I only recorded the zeros).
- The `_batch_id` format gets decided with the simulator (Day 8).
