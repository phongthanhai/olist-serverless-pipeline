# Layer contracts

The schemas and rules every job and test reads, so nobody retypes them. If a job and a contract disagree, the contract wins and the job gets fixed.

| File | What it defines | Read by |
| --- | --- | --- |
| `bronze/<table>.json` (9 files) | Each source CSV: source column name, snake_case name, type, nullable, timestamp format, primary key, CSV read options | bronze job (Day 6–7) |
| `bronze/_audit_columns.json` | `_batch_id`, `_source_file`, `_source_row_num`, `_ingested_at`, and `_warn_codes` on silver tables | every job |
| `bronze/_quarantine_table.json` | Schema of `bronze.quarantine` and `silver.quarantine` | bronze and silver jobs |
| `reason_codes.json` | Every reason code, its layer and severity (`quarantine` or `warn`) | every job, tests |
| `silver/rules.json` | Per table: cleaning, dedup key, version column, accepted values, business rules, orphan checks | silver job (Day 12–13), DQ (Day 14) |
| `audit/batch_row_counts.json` | The per-batch row-count log table and the R1–R3 equations | every job, reconciliation |
| `audit/reconciliation.sql` | Athena checks R1, R2, R3, R5, R6; each query returns only failing rows | last pipeline step (Day 24) |

## Rules that hold across files

- **Bronze mirrors the source.** Columns come from the Olist CSVs (see `docs/day01_profiling/profiling.md`), not from the gold model. The only renames: `product_name_lenght` → `product_name_length`, `product_description_lenght` → `product_description_length`.
- **Bronze checks one row at a time:** structure (`SCHEMA_MISMATCH`), blank primary key (`NULL_PK`), types (`CAST_FAILURE_<column>`). Blank text becomes NULL before casting, and only primary-key columns are non-nullable.
- **Silver checks values and how rows relate:** accepted values, business rules, orphans, duplicates, versions (`DUPLICATE_KEY`, `KEY_CONFLICT`, `STALE_RECORD`).
- **Severity:** any `quarantine` code sends the row to `<layer>.quarantine` with all its codes in `reason_codes`. Rows with only `warn` codes continue, with the codes in `_warn_codes`. One input row is always one output row, so counts reconcile.
- **Every job logs its counts** to `audit.batch_row_counts` when it writes. `reconciliation.sql` checks them.
- **Re-runs:** bronze tables and quarantine tables are overwritten per `_batch_id` partition, silver and gold MERGE on their keys, and the count log MERGEs on (batch, table, layer, metric).

## Changing a contract

Bump `contract_version` in the file, update the jobs that read it, and run the tests:

```bash
pip install -r requirements-dev.txt
pytest tests/contracts -q
```

`tests/contracts/test_contracts.py` checks the files agree with each other and with profiling (9 tables, column counts, snake_case, primary keys, every code in the catalogue, rule columns exist), compiles every silver expression in Spark, and runs a small orders fixture through the rules. `tests/contracts/test_reconciliation_sql.py` runs `reconciliation.sql` on a fixture through DuckDB.
