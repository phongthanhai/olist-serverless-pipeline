# Day 3 notes: designing the gold model

The design is in `Data_Modelling_v3.xlsx`: the source ERD, the bus matrix (now with `dim_time`), 5 dimension sheets and 4 fact sheets. Numbers come from `../day01_profiling/profiling.md`, and the Day 2 ideas (grain, bus matrix) are in `../day02_source_model/day2_takeaways.md`.

How the workbook got here: I designed v1 and v2 myself and had each one reviewed (about 60% and 65% ready). My review assistant then built v3 from my v2, fixing the remaining issues and adding the three other fact sheets, while keeping my sheet styling. The fixes are listed under "What I got wrong in v1 and v2" below.

Nothing here has been built or run yet. The SQL in this file is a draft.

## What the model looks like

| Table | Type | One row per… | Key | Size (source) |
| --- | --- | --- | --- | --- |
| dim_date | static, generated | calendar day, 2016-01-01 to 2020-12-31 | `date_sk_key` = YYYYMMDD | 1,827 + 2 special rows |
| dim_time | static, generated | second of the day | `time_sk_key` = HHMMSS | 86,400 + 1 |
| dim_customer | SCD2 | person (`customer_unique_id`) per location version | `customer_sk_key` | ~96,096 + versions |
| dim_seller | SCD2 | `seller_id` per location version | `seller_sk_key` | 3,095 + versions |
| dim_product | SCD2 on category, SCD1 on physical columns | `product_id` per category version | `product_sk_key` | 32,951 + versions |
| fact_order_lines | transaction | `order_id` × `order_item_id` | same | 112,650 |
| fact_payment_lines | transaction | `order_id` × `payment_sequential` | same | 103,886 |
| fact_order_delivery | accumulating snapshot | `order_id` | same | 99,441 (incl. 775 with no items) |
| fact_order_reviews | transaction | `review_id` × `order_id` | same | 99,224 |

## What I got wrong in v1 and v2

These came out of the two review rounds, and each one taught me something:

1. **dim_customer keyed on `customer_id`.** That makes it an order-level table, so SCD2 would never fire. The key has to be the real person, `customer_unique_id`.
2. **dim_seller lost its natural key.** I replaced `seller_id` with the surrogate key, and without `seller_id` the fact load has nothing to look up. A dim needs both.
3. **fact_order_lines had no grain columns.** Without `order_id` and `order_item_id` there's no MERGE key, so re-runs would duplicate rows and counts couldn't reconcile.
4. **One generic date key.** Every date role needs its own key (purchase, shipping limit, …), plus a partition column.
5. **No SCD2 columns, no -1 rows (v1).** Orphan rows (untranslated categories, missing zips, null dates) would have had nowhere to go.
6. **A validity window per column (v2).** I gave zip and city their own `valid_from` / `valid_to`. SCD2 versions the whole row; see "SCD2 versions the whole row" below for why per-column windows break.
7. **-1 described as a "walk-in" customer (v2).** Olist has no customers without `customer_unique_id`. -1 means "key missing", not a business segment.
8. **Smaller ones:** `dim_time` was missing from the bus matrix; a payment example didn't add up ($50 + $450 ≠ $400); one lineage cell named an "HR" source system that doesn't exist. Lineage has to name the real file and column, or say "Generated" and give the rule.

## Three kinds of fact table

| Kind | One row per… | Does the row change after insert? | Mine |
| --- | --- | --- | --- |
| Transaction | event at the lowest grain | no (only corrections) | order_lines, payment_lines, order_reviews |
| Accumulating snapshot | process instance with a known start and end | yes, each milestone updates it | order_delivery |
| Periodic snapshot | entity per period | no, a new row each period | maybe `fct_seller_daily_snapshot` on Day 21 |

How I choose: if the question is "how long between step A and step B?", I want an accumulating snapshot, because the lag is a column on one row. From transaction rows it would need self-joins in every query.

## Measures and how to add them up

| Kind | Meaning | Examples here | Aggregate with |
| --- | --- | --- | --- |
| Additive | can be summed across every dimension | `price`, `freight_value`, `payment_value`, `item_count` | SUM |
| Semi-additive | sums across some dims but not time | balances, stock levels (none here yet) | SUM across entities, AVG or last value over time |
| Non-additive | never summed | `review_score`, `payment_installments`, lags, `is_late_delivery` | AVG, MIN, MAX, ratios |

Olist traps to remember:
- `COUNT(*)` on fact_order_lines counts lines, not orders. Use `COUNT(DISTINCT order_id)`.
- 789 `review_id`s repeat across orders, so count and average over `DISTINCT review_id`, or a multi-order review gets counted twice.
- Payment totals and item totals differ for 303 orders. Each fact reconciles only against its own source table.

## Degenerate dimensions and the MERGE key

A degenerate dimension is a key that sits on the fact with no dim table behind it: `order_id`, `order_item_id`, `payment_sequential`, `review_id`. A dim table for it would just repeat the key.

The fact's grain columns are its natural key, and that's what the gold MERGE matches on (draft, not run yet):

```sql
MERGE INTO gold.fact_order_lines t
USING stg_fact_order_lines s
ON  t.order_id = s.order_id
AND t.order_item_id = s.order_item_id
WHEN MATCHED THEN UPDATE SET *
WHEN NOT MATCHED THEN INSERT *
```

Why this is safe to re-run: the second run matches every row and updates it to the same values. A plain `INSERT` would double the fact.

`payment_type` (5 values) and `order_status` (8 values) stay as text on the fact, with an accepted-values check. A small dim would give a place for extra attributes, but I don't have any yet, so the text column is simpler.

## Surrogate keys

Why not just put the natural key on the fact?
1. SCD2 keeps several rows per natural key, so it's no longer unique.
2. The special members (-1, -2, inferred) need keys that don't exist in the source.
3. Integer joins are smaller and faster than 32-character strings.

| Option | Good | Bad |
| --- | --- | --- |
| `max(key) + row_number()` in the dim MERGE (chosen) | compact, readable ints; a re-run reuses existing keys | needs one writer at a time (Step Functions runs dims one after another) |
| hash of natural key + effective_from | no read of max, safe in parallel | bigint, tiny collision risk, key changes if a backdated split moves effective_from |
| `monotonically_increasing_id()` | easy | different on every run, which breaks idempotency |

Date and time use smart keys (`20171129`, `142011`) computed from the timestamp, so the fact load needs no lookup. That's fine because a calendar never changes. I won't use smart keys for business entities.

## Special members: Unknown, Not yet occurred, Inferred

| Member | Key | When | Example |
| --- | --- | --- | --- |
| Unknown | -1 | the fact's natural key is blank, so there's nothing to look up | simulator plants a blank `seller_id` |
| Not yet occurred | -2 (dim_date only) | the milestone hasn't happened | `order_delivered_customer_date` blank for 2,965 orders |
| Inferred | a real new key, `is_inferred = true` | the key exists but the dim row hasn't arrived (early fact) | an order line points to a `product_id` that arrives tomorrow |

Why not -1 for everything?
- "Not delivered yet" is a normal state, not bad data. A report of "unknown delivery date" shouldn't include orders still on their way.
- An inferred member needs its own key. When the real row arrives, that key gets the real attributes and every fact pointing at it is already correct. With -1, I'd have to find and re-key all of those facts.

Inferred member lifecycle (plan Days 18–19):
1. The fact load finds `product_id = X` missing from dim_product.
2. Insert a placeholder: `product_id = X`, text attributes 'Unknown', effective 1900-01-01 to 9999-12-31, `is_inferred = true`, `inferred_at` = batch time. Log `ORPHAN_REFERENCE`.
3. The fact row uses the placeholder's key. The fact row is kept.
4. When the real product arrives, overwrite the placeholder in place (same key, no new version), set `is_inferred = false` and `resolved_at`.

Customers are a special case: the fact only knows `customer_id`, not `customer_unique_id`. So the placeholder's natural key is `'INFERRED_' || customer_id`. When it resolves: if that person has no row yet, overwrite in place; if they already exist, re-point the facts to the existing version and expire the placeholder.

## SCD types

| Type | Behaviour | Used for |
| --- | --- | --- |
| 0 | never changes | date and time attributes |
| 1 | overwrite, no history | product physical attributes (weight, size, name length, photos) |
| 2 | close the old row, insert a new one | customer and seller location, product category |

### SCD2 versions the whole row

One row is one version, with exactly one validity window:

| Column | Meaning |
| --- | --- |
| `effective_from` | start, inclusive |
| `effective_to` | end, exclusive; `9999-12-31 23:59:59` on the open row, never NULL |
| `is_current` | true only on the open row, exactly one per natural key |
| `row_hash` | sha2 of the SCD2 columns; a new version only when it changes |

This is what I got wrong in v2. With per-column windows, a seller row could have `zip_valid_to = 2001-01-02` and `city_valid_from = 2001-01-03`. Then "which row was true on 2001-01-02 at noon?" has no single answer. The fact lookup matches no row (the fact wrongly gets -1) or several (the fact fans out), and the counts stop reconciling.

Example: seller S moves from Campinas to São Paulo on 2018-03-01.

| seller_sk_key | seller_id | city | effective_from | effective_to | is_current |
| --- | --- | --- | --- | --- | --- |
| 17 | S | campinas | 1900-01-01 00:00:00 | 2018-03-01 00:00:00 | false |
| 3,102 | S | sao paulo | 2018-03-01 00:00:00 | 9999-12-31 23:59:59 | true |

An order on 2018-02-28 gets key 17, one on 2018-03-02 gets 3,102, so revenue by seller city stays correct over time.

Other details I need to remember:
- **SCD1 inside an SCD2 dim (dim_product):** a weight correction is applied to every version of that `product_id`, with no new version. A second hash (`type1_hash`) tracks those columns. If weight were inside `row_hash`, a correction would create a fake version.
- **The first version starts at 1900-01-01.** If it started at the first order, a late-arriving earlier order would find no row.
- **No NULL `effective_to`.** Otherwise every lookup needs `OR effective_to IS NULL`, and one day I'd forget it.

## Where the version timestamps come from

An SCD2 window is only as good as its `effective_from`, and Olist dims have no "changed at" column:

| Dim | Source of effective_from |
| --- | --- |
| dim_customer | from orders: sort a person's orders by `order_purchase_timestamp` and start a new version when (zip, city, state) differs from the previous order |
| dim_seller, dim_product | initial load 1900-01-01; later changes use the simulator's `effective_ts`, falling back to the batch time (being decided on Day 4) |

A backdated change (an `effective_ts` in the past) has to split the version that covers that date, not just close the current one. Facts in the split part then point at the wrong version and need re-keying (plan Day 21). For customers, the simplest correct approach is probably to rebuild all versions of that person from their full order history and MERGE on (`customer_unique_id`, `effective_from`).

## The SCD2 MERGE (draft, simple case: changes arrive in order)

For Glue Spark with Iceberg. `stg_seller` holds one row per `seller_id` from the batch, with `row_hash`, `effective_from`, and a pre-assigned `seller_sk_key` for new rows.

```sql
MERGE INTO gold.dim_seller t
USING (
  -- copy 1: changed rows, keyed to close the current version
  SELECT s.seller_id AS merge_key, s.*
  FROM stg_seller s
  JOIN gold.dim_seller d ON d.seller_id = s.seller_id AND d.is_current
  WHERE d.row_hash <> s.row_hash
  UNION ALL
  -- copy 2: new or changed rows, NULL key forces an insert
  SELECT NULL AS merge_key, s.*
  FROM stg_seller s
  LEFT JOIN gold.dim_seller d ON d.seller_id = s.seller_id AND d.is_current
  WHERE d.seller_id IS NULL
     OR (d.row_hash <> s.row_hash AND NOT d.is_inferred)
) u
ON t.seller_id = u.merge_key AND t.is_current
WHEN MATCHED AND t.is_inferred THEN UPDATE SET
  seller_zip_code_prefix = u.seller_zip_code_prefix, seller_city = u.seller_city,
  seller_state = u.seller_state, row_hash = u.row_hash,
  is_inferred = false, resolved_at = current_timestamp()
WHEN MATCHED THEN UPDATE SET
  effective_to = u.effective_from, is_current = false
WHEN NOT MATCHED THEN INSERT (
  seller_sk_key, seller_id, seller_zip_code_prefix, seller_city, seller_state,
  effective_from, effective_to, is_current, row_hash, is_inferred, inferred_at, resolved_at)
VALUES (
  u.seller_sk_key, u.seller_id, u.seller_zip_code_prefix, u.seller_city, u.seller_state,
  u.effective_from, TIMESTAMP '9999-12-31 23:59:59', true, u.row_hash, false, NULL, NULL)
```

- On a re-run every hash matches the current row, so both copies are empty and nothing changes.
- Inferred rows are left out of copy 2, so they're overwritten in place instead of closed and duplicated.
- Backdated changes aren't covered; they need a window-split step before this MERGE.

## Point-in-time lookup in the fact load

```sql
LEFT JOIN gold.dim_seller d
  ON  d.seller_id = f.seller_id
  AND f.order_purchase_timestamp >= d.effective_from
  AND f.order_purchase_timestamp <  d.effective_to
```

- The window is half-open, `[from, to)`, so a timestamp exactly on a boundary matches one version, never two.
- LEFT JOIN, never INNER. An inner join silently drops facts with no dim match.
- Order of steps: (1) -1 where the natural key is blank, (2) create inferred members for keys missing from the dim, (3) the lookup. After step 2 every fact matches exactly one row.
- Use the business event time (`order_purchase_timestamp`), not the load time. Loading yesterday's order today must still pick yesterday's version.
- Check after the load: no NULL dim keys, and fact rows = silver accepted rows.

## Role-playing dimensions

One physical `dim_date` plays many roles. Each fact column names its role (`purchase_date_key`, `shipping_limit_date_key`, `approved_date_key`, …), and in Athena I join `dim_date` once per role with an alias.

- The range comes from the data: `shipping_limit_date` goes up to 2020-04-09, after the last order. Generating whole years 2016–2020 keeps it simple.
- `dim_time` is separate because date × time at second grain would be 1,827 × 86,400 ≈ 158 million rows.
- Month and day names sort alphabetically, so I keep `month_num` and `day_of_week_num`.

## fact_order_delivery (accumulating snapshot)

- One row per order for its whole life. The MERGE on `order_id` inserts it at purchase and updates it as approval, carrier and delivery dates arrive. A late delivery date updates the row, never adds one (plan Day 20 test).
- Milestone date keys start at -2 and are replaced when the milestone happens.
- Lags are columns (`approval_lag_hours`, `purchase_to_delivery_days`, `delivery_vs_estimate_days`), NULL until both ends exist. Averaged, never summed.
- Driven from orders with a LEFT JOIN to items, so the 775 orders with no items stay (`item_count = 0`).
- The 1,359 carrier-before-approval orders give a negative-looking lag. They're kept and flagged, not quarantined.
- Partitioned on `order_purchase_timestamp`, which never changes. Partitioning on delivery date would move rows between partitions on every update.

## Partitioning

- Facts use an Iceberg hidden partition, `month(order_purchase_timestamp)`. Queries that filter on the timestamp skip the other months automatically.
- Why month and not day: ~112,000 lines over ~25 months is ~4,500 rows a month. Daily partitions would be ~750 partitions of ~150 rows: lots of tiny files, slower queries, more S3 requests. The cost is that a late fact rewrites a month's files instead of a day's, which is cheap at this size.
- Dims are small (100k rows or less), so no partitioning.
- verify: Athena's `PARTITIONED BY (month(col))` syntax for Iceberg tables.

## Q&A with myself

**Q: How does partitioning work, and why might bronze end up with several output files?**
Partitioning splits a table into folders by a column's value, like `purchase_month=2017-11/`. When a query filters on that column, Athena reads only the matching folders (partition pruning), and since Athena charges by bytes scanned, that saves money too. A partition is also a natural unit for re-runs: I can MERGE one month instead of the whole table.
Several files per partition are normal: each Spark task writes its own file into every partition it has rows for. 8 tasks across 3 months can write up to 24 files. That's fine until they get tiny and numerous (the small-files problem). Fixes are `repartition("purchase_month")` or `coalesce(n)` before writing, or Iceberg compaction later. At Olist's size, one file per partition is a sensible target.

**Q: Is that storage partitioning or parallel computing? And is it related to skew and shuffle?**
Both, and they're linked. Storage partitions (folders on S3) are about reading less. Compute partitions (Spark's in-memory chunks) are about parallelism: each one is a task on one core. They meet on read (Spark builds tasks from files, so many tiny files means many tiny tasks) and on write (each task writes a file into each storage partition it touches).
A shuffle moves rows between executors so matching keys end up together (join, groupBy, distinct, window functions). It goes over the network and disk, so it's usually the most expensive step. Skew is when one key has far more rows than the rest, so one task does most of the work after a shuffle. For Olist, the plan is to broadcast the small dims in the gold joins (no shuffle at all) and repartition by month before writing.
verify: the default `spark.sql.shuffle.partitions` and whether AQE coalescing is on by default in the Glue version I pick.

## Reconciliation at gold

Each fact has to balance against silver for every batch:

| Fact | Check |
| --- | --- |
| fact_order_lines | silver order_items accepted = gold rows (a key can be -1 or inferred, but the row exists) |
| fact_payment_lines | silver payments accepted = gold rows |
| fact_order_delivery | silver orders accepted = gold rows (99,441 in the full load, not 98,666) |
| fact_order_reviews | silver reviews accepted = gold rows |

On Day 3 I noticed a problem: `batch_id` on a gold row only shows the batch that last wrote it, so a re-processed row moves to the newer batch and per-batch counts drift. On Day 4 I decided to use a per-batch row-count log table in the `audit` database instead, written by each job. The details will be in `contracts/`.

## Still open

- verify: Iceberg's Spark MERGE accepts several conditional `WHEN MATCHED` clauses in the Glue version I pick. If I run MERGE from Athena instead, check Athena's syntax separately.
- Draw a star schema diagram (the plan's Day 3 "done when" asks for one).
