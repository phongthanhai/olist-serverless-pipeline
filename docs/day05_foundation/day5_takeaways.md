# Day 5 notes: the AWS foundation, and what "stale" really means

The Terraform is in [`infra/terraform/`](../../infra/terraform/) with a run guide in [`infra/README.md`](../../infra/README.md). Two stacks: `bootstrap` (the bucket that holds Terraform state) and `foundation` (buckets, IAM roles, Glue databases, Athena workgroup).

The day started with a review of the Day 4 idempotency question, which turned into the most important note of the day, so it comes first after the summary.

Status: done. The code passes `terraform validate` and 8 offline `terraform test` checks, both stacks are applied in `us-east-1`, and the smoke test passed: Athena queried an empty Iceberg table (count 0), inserted one row (count 1), then dropped it.

## What to remember

1. **Idempotent means the same end state, data *and* logs.** Running a step once or five times must leave the same rows and the same counts. A re-run that leaves the data right but changes the reconciliation numbers is still a broken re-run.
2. **"Before" means batch order, never clock time.** Any rule that compares a batch with "what came before it" must use batch sequence (`_batch_id`). A re-run happens after later batches were processed, so a rule based on processing time sees a different world every time it runs.
3. **To judge the past, keep the past.** A current-state table forgets the version it replaced, so re-running an old batch can't be judged the way it was the first time. An append-only history table keyed (key, version) remembers it; the current table is derived from it.
4. **Remote state needs a home that exists before Terraform does.** The state bucket can't manage itself, so it lives in a tiny bootstrap stack with local state, and everything else keeps state in S3 with a lock (`use_lockfile`).
5. **One bucket per protection boundary.** Raw (immutable), the Iceberg lake, query results and artifacts need different versioning, deletion and expiry rules. Separate buckets keep each rule bucket-wide instead of a tangle of prefix exceptions.
6. **Don't stack two history systems.** Iceberg already keeps snapshots. S3 versioning on the lake would quietly keep every file that snapshot expiry deletes, so I'd pay for storage I think I've cleaned up.
7. **Grant permissions for code that exists.** The Glue role gets exactly what bronze/silver/gold need; the Lambda and Step Functions roles start almost empty and grow on the day their code is written. A policy written for imaginary code ends up as a wildcard.
8. **Wildcards only where the API forces them, and then with a condition.** `cloudwatch:PutMetricData` has no resource-level permissions, so it gets `Resource "*"` limited by a namespace condition. Every role trust policy for a service also checks `aws:SourceAccount` (the confused-deputy guard).
9. **Cost guards belong in the infrastructure, not in my memory.** The Athena workgroup enforces its settings and cancels any query scanning over 1 GiB. A budget would only alert, never stop spending, and my account doesn't allow one anyway, so caps on the resources themselves matter more.
10. **Test infrastructure before it touches the cloud.** `terraform test` with a mocked AWS provider checks the plan offline: no public bucket, raw can't be deleted, no wildcard actions, Glue can't write to raw. I checked that a test fails when I break the rule on purpose.
11. **Keep environment details out of the repo.** Random suffixes instead of account IDs in bucket names; my username in a gitignored `terraform.tfvars`; backend settings in a gitignored `backend.hcl`. A small pytest scans `infra/` for 12-digit numbers.
12. **Read the account's guardrails before writing infrastructure.** My first draft was correct for an account I control and would have failed on the one I actually use: wrong region, bucket names outside my namespace, a budget I'm not allowed to create. The account's policies are requirements, just like the data contract.

## The deep note: what makes a record stale

### Where I started

My first try at explaining the Day 4 problem: batch 1 inserts 50 rows, I re-run it, the MERGE finds the same versions and does nothing, and reconciliation now says "0 inserted, 50 stale".

That scenario was already handled by the Day 4 contract, for three reasons: the same version is not stale (stale means *strictly older*), key checks only look at earlier batches, and `accepted_rows` counts rows handed to the MERGE, not rows it changed. So an immediate re-run already logs "50 accepted".

### The real bug

Re-running an **old** batch after a **newer** one:

| Step | Silver current row for key k | Batch 5's verdict |
| --- | --- | --- |
| batch 5 runs, brings v1 | v1 (batch 5) | accepted |
| batch 7 runs, brings v2 | v2 (batch 7) | |
| batch 5 re-runs, still v1 | v2 (batch 7) | v1 < v2 → **STALE_RECORD** |

Nothing in batch 5's input changed, yet its log moved from "1 accepted" to "1 quarantined". R2 still balances, but the numbers for batch 5 differ between runs, so it isn't idempotent.

### The fix

- An append-only history table per versioned silver table, keyed (key, version), insert-if-absent. Nothing is ever updated or deleted in it.
- The current table holds the highest version per key and is MERGEd from history.
- Batch 5 is judged only against history rows from batches ≤ 5. Batch 7's v2 is invisible to it, on the first run and on every re-run.
- Immutable tables (order_items, payments, ...) need no history table: their rows are never replaced, so the current table is its own history.

### The definition

> A row of batch B with key k and version v is **STALE_RECORD** when silver already holds a version of k that is **strictly greater** than v and came from a batch **at or before B in batch order** (`_batch_id` ≤ B), or when another row of k in batch B itself has a greater version.

Every word is there for a reason:

- **Strictly greater.** An equal version isn't stale. Same version and same content is `DUPLICATE_KEY`; same version and different content is `KEY_CONFLICT`.
- **In batch order.** My draft said "processed at or before B". That breaks exactly the case above: when batch 5 re-runs, batch 7 *was processed before it* in clock time, so v2 would count and the bug would come back. Batch order never changes, so it gives the same answer on every run.
- **Silver already holds.** Only accepted rows define a stored version. A row that was quarantined never makes another row stale.
- **Or the same batch.** Two versions of one key in one batch: the greater one is accepted, the older one is `STALE_RECORD`. It's an older version, not a copy, so `DUPLICATE_KEY` would be the wrong code.

It's written into `contracts/silver/rules.json` (`conventions.stale`) and `reason_codes.json`.

### What it does *not* fix

Batch order only protects a batch from batches that come *after* it. If batch 6 is processed late, after batch 7, batch 6 itself gets the right verdict. But batch 7 was already judged without batch 6. If batch 6 had carried v3, batch 7's v2 should have been stale and wasn't. So batches must be processed in batch order, and a late batch means re-running it and every batch after it. That's for the watermark design on Day 23.

## The foundation

| Resource | Why it's set up this way |
| --- | --- |
| state bucket (bootstrap) | versioned, encrypted, TLS-only, `prevent_destroy`; S3 native locking via `use_lockfile`, so no DynamoDB table |
| `raw` bucket | versioned; bucket policy denies `DeleteObject` and `DeleteObjectVersion` to everyone. The simulator may overwrite a batch file (same `batch_id`), and versioning keeps the old copy |
| `lake` bucket | `bronze/`, `silver/`, `gold/`, `audit/` prefixes = Glue database locations. No versioning (Iceberg snapshots instead), no expiry rules |
| `athena-results` bucket | results expire after 7 days |
| `artifacts` bucket | `glue/scripts/`, `glue/temp/` (expires after 7 days), Lambda packages, simulator state; versioned so the state file can be restored |
| every bucket | SSE-S3, public access blocked, ACLs off, deny non-TLS requests |
| Glue role | list the 3 pipeline buckets; read raw; read/write/delete the 4 lake prefixes; read scripts; Glue temp; catalog actions on the 4 databases only; Glue log groups; Glue metrics |
| Lambda role | writes its own logs only (Day 9 adds S3 and audit) |
| Step Functions role | trust policy only (Day 22 adds permissions) |
| Glue databases | `bronze`, `silver`, `gold`, `audit` |
| Athena workgroup | engine v3 (Iceberg MERGE needs it), settings enforced, 1 GiB scan cap per query, SSE-S3 results |

SSE-KMS would add per-request cost and key policies for nothing I need yet, so it's SSE-S3.

Every name in a shared namespace starts with my username (`name_prefix` in `terraform.tfvars`): buckets `<username>-olist-raw-<suffix>`, databases `<username>_olist_bronze`, roles `<username>-olist-glue-job`, workgroup `<username>-olist`.

## The account changed the design

I run this in a shared sandbox account, not one I own. Its policies decided several things after my first draft:

| Rule in the account | What I changed |
| --- | --- |
| only `us-east-1` | both stacks default to `us-east-1` |
| S3 only for buckets named `<username>-*` | every bucket starts with my username, set in a gitignored tfvars file |
| shared by other users | Glue databases, roles and the workgroup get the same prefix. The contracts keep logical names (`silver.orders`) and the jobs will get the real database name as a parameter |
| no billing, budgets or Cost Explorer | removed the AWS Budget |
| SNS isn't available | nothing on Day 5, but the plan's failure alerts (Catch → SNS) need another route by Day 22 |
| Glue interactive sessions denied | ETL jobs only, which was the plan anyway |
| MFA required | sign in with `aws login` |
| Lake Formation default permissions give `IAM_ALLOWED_PRINCIPALS` ALL on new databases and tables (checked with `aws lakeformation get-data-lake-settings`) | nothing: my databases are governed by IAM alone, so the Glue role's IAM policy is enough and no Lake Formation grants are needed |
| account ends on a fixed date | download anything I want to keep, and clean up everything I created |

## Q&A with myself

**Q: Why isn't the state bucket in the foundation stack?**
Terraform needs the bucket before it can store state in it. If the bucket were in the same stack, `terraform destroy` could delete the file it's writing to. The bootstrap stack is one bucket with local state; losing that local file only means `terraform import`ing one bucket.

**Q: Why not use `AWSGlueServiceRole`?**
That managed policy is written for any Glue user, so it's broader than my jobs need (for example S3 access to any bucket named `aws-glue-*`). My own policy lists every action and resource. The cost: if a job needs something I didn't think of, Day 6 will show me with an AccessDenied, and I'll add exactly that.

**Q: Why can Glue list the whole bucket but only read some prefixes?**
`ListBucket` is a bucket-level action, and Spark and Iceberg list with prefixes I don't control. Listing shows key names, not data, so the restriction that matters is on `GetObject`/`PutObject`.

**Q: Does the raw bucket's deny policy stop the simulator from rewriting a day?**
No. Overwriting is `PutObject`, which creates a new version. Only deleting is denied, for every principal including me. To tear the bucket down I'll have to remove that statement first, which is the point.

**Q: Why does the smoke test drop and delete before it creates?**
So it's idempotent. If a run fails halfway, the next run starts clean instead of failing on "table already exists".

## Review results I checked against the docs

From my verification pass and the review:

- Glue 5.0 = Spark 3.5.4 and Iceberg 1.7.1.
- CSV options have two spellings. The Glue DynamicFrame option is `escaper`; the Spark reader option is `escape`. Day 6 reads with `spark.read` (PERMISSIVE mode and the corrupt-record column only exist there), so it's `multiLine=true, escape='"'`.
- Casting a string to `decimal(10,2)` in Spark 3.5 with ANSI off rounds extra decimals silently and turns overflow into NULL. `spark.sql.decimalOperations.allowPrecisionLoss` only affects arithmetic, not casts. Overflow is already caught as `CAST_FAILURE_<column>` (a non-blank value that cast to NULL); rounding isn't.
- Spark's default `TimestampType` becomes Iceberg `timestamptz`. Olist times have no zone, so I'll use `TIMESTAMP_NTZ`, which becomes Iceberg `timestamp`.
- Iceberg's Spark MERGE accepts several `WHEN MATCHED AND <condition>` clauses, evaluated in order. A matched row that fits no condition stays unchanged; in copy-on-write its data file still gets rewritten, so that's a cost question, not a correctness one.

- Athena reads an Iceberg `timestamp` column as `timestamp(6)`: no time zone, microsecond precision. `decimal(10,2)` stays `decimal(10,2)`. (From the smoke test, on a table Athena created.)

## Still open

- Failure alerts without SNS (Day 22). One option: a failure log table plus CloudWatch alarms I check in the console.
- verify: does Terraform read `aws login` credentials directly, or do I need `aws configure export-credentials` first?
- Ask the trainer whether my own (idle, free) Athena workgroup is fine.
- Day 6 Glue jobs: 2 DPU, 30-minute timeout, at most 1 retry, and logs kept 7 days. Default Glue log groups are shared, so I'll need my own log group with retention.

- Batches processed out of batch order (see "What it does not fix"). Decide with the watermark on Day 23.
- A backfilled batch whose (key, version) is already in history from a *later* batch with different content: insert-if-absent keeps the later row. Settle together with the point above.
- verify on Day 6: a column Glue writes as `TIMESTAMP_NTZ` shows up in Athena as the same `timestamp(6)`.
- verify: whether Glue 5.0 still needs `spark.sql.iceberg.handle-timestamp-without-timezone` when the column is `TIMESTAMP_NTZ`.
- `current_timestamp()` returns a zoned timestamp, so `_ingested_at` needs an explicit type decision before Day 6.
- verify: BOM on the real translation file. With an explicit schema and `enforceSchema=true` Spark skips the header and never reads its names, so it's probably harmless.
- verify: profile price, freight and payment values for more than 2 decimals.
- verify: Glue jobs may need catalog access to the `default` database even though I only use my four. I'll find out from the first Day 6 run.
- Still from Day 4: `reconciliation.sql` has only run in DuckDB.
