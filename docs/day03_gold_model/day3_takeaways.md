# Day 3 takeaways: gold model design

The deliverable is in this folder: `Data_Modelling_v3.xlsx`. It has the source ERD, the bus matrix (now with `dim_time`), 5 dimension sheets and 4 fact sheets. Numbers come from `profiling/profiling.md` (Day 1). Day 2 concepts (grain, bus matrix, ERD) are in `day2/day2_takeaways.md`.

## 1. What the model looks like

| Table | Type | Grain (one row per…) | Key | Size (source) |
|---|---|---|---|---|
| dim_date | static, generated | calendar day, 2016-01-01 to 2020-12-31 | `date_sk_key` = YYYYMMDD | 1,827 + 2 special rows |
| dim_time | static, generated | second of the day | `time_sk_key` = HHMMSS | 86,400 + 1 |
| dim_customer | SCD2 | person (`customer_unique_id`) per location version | `customer_sk_key` | ~96,096 + versions |
| dim_seller | SCD2 | `seller_id` per location version | `seller_sk_key` | 3,095 + versions |
| dim_product | SCD2 on category, SCD1 on physical columns | `product_id` per category version | `product_sk_key` | 32,951 + versions |
| fact_order_lines | transaction | `order_id` × `order_item_id` | same | 112,650 |
| fact_payment_lines | transaction | `order_id` × `payment_sequential` | same | 103,886 |
| fact_order_delivery | accumulating snapshot | `order_id` | same | 99,441 (incl. 775 with no items) |
| fact_order_reviews | transaction | `review_id` × `order_id` | same | 99,224 |

## 2. Three kinds of fact table

| Kind | One row per… | Rows change after insert? | Ours |
|---|---|---|---|
| **Transaction** | event at the lowest grain | no (only corrections) | order_lines, payment_lines, order_reviews |
| **Accumulating snapshot** | process instance with a known start and end | yes, each milestone updates the row | order_delivery |
| **Periodic snapshot** | entity per period (day, month) | no, a new row per period | optional Day 21 `fct_seller_daily_snapshot` |

**How to choose:** if the business asks "how long between step A and step B?", you need an accumulating snapshot, because the lag is a column on one row. Doing it from transaction rows needs self-joins on every query.

## 3. Measures and additivity

| Kind | Meaning | Examples here | How to aggregate |
|---|---|---|---|
| Additive | can be summed across every dimension | `price`, `freight_value`, `payment_value`, `item_count` | SUM |
| Semi-additive | sums across some dims but not time | balances, stock levels (none here yet; would appear in a periodic snapshot) | SUM across entities, AVG or last value across time |
| Non-additive | never summed | `review_score`, `payment_installments`, all lags, `is_late_delivery` | AVG, MIN, MAX, ratios |

Traps specific to Olist:
- **Counting orders on a line-grain fact:** `COUNT(*)` on fact_order_lines counts lines. Use `COUNT(DISTINCT order_id)`.
- **Reviews linked to several orders:** 789 `review_id`s repeat. Count with `COUNT(DISTINCT review_id)` and average the score over distinct reviews, or a multi-order review gets counted twice.
- **Payments vs items:** the totals differ for 303 orders. Reconcile each fact only against its own source table.

## 4. Degenerate dimensions and the MERGE key

A **degenerate dimension** is a key that sits on the fact with no dim table behind it: `order_id`, `order_item_id`, `payment_sequential`, `review_id`. It has no attributes, so a dim table would just repeat the key.

The fact's grain columns are its **natural primary key**, and they are what the gold MERGE matches on:

```sql
MERGE INTO gold.fact_order_lines t
USING stg_fact_order_lines s
ON  t.order_id = s.order_id
AND t.order_item_id = s.order_item_id
WHEN MATCHED THEN UPDATE SET *
WHEN NOT MATCHED THEN INSERT *
```

**Why it's idempotent:** running the same batch twice matches every row the second time and updates it to the same values. A plain `INSERT` would double the fact.

**Degenerate attributes vs small dims:** `payment_type` (5 values) and `order_status` (8 values) are kept as text on the fact, with an accepted-values DQ check. The plan lists an optional `dim_payment_type`. Trade-off: a dim adds a join and a load job but gives a place for attributes like "is_cash_like". With no such attributes yet, the degenerate column is simpler.

## 5. Surrogate keys

**Why not just use the natural key on the fact?**
1. SCD2 needs several rows per natural key, so the natural key is no longer unique.
2. Special members (-1, -2, inferred) need a key that does not exist in the source.
3. Integer joins are smaller and faster than 32-character strings.

**Strategy used:** in the dim MERGE, each new row gets `max(existing key) + row_number()`. A key is never reassigned, so a re-run reuses existing keys.

| Option | Pros | Cons |
|---|---|---|
| `max + row_number` (chosen) | compact ints, readable | needs one writer at a time (Step Functions runs dims one after another) |
| hash of natural key + effective_from (e.g. `xxhash64`) | no read of max, parallel safe | bigint, tiny collision risk, key changes if a backdated split moves effective_from |
| `monotonically_increasing_id()` | easy | **different on every run: breaks idempotency.** Don't use it |

**Smart keys for date and time:** `20171129` and `142011` are surrogate keys whose value can be computed from the timestamp, so the fact load needs no lookup. This is fine because a calendar never changes. Don't use smart keys for business entities.

## 6. Special members: Unknown, Not yet occurred, Inferred

| Member | Key | When | Example |
|---|---|---|---|
| **Unknown** | -1 | the fact's natural key is null or blank, so there is nothing to look up | simulator plants a blank `seller_id` |
| **Not yet occurred** | -2 (dim_date only) | the milestone has not happened yet | `order_delivered_customer_date` null for 2,965 orders |
| **Inferred** | a real new key, `is_inferred = true` | the key is present but the dim row has not arrived yet (early-arriving fact) | order line references a `product_id` loaded in tomorrow's batch |

**Why not one "-1 for everything"?**
- "Not delivered yet" is a valid business state, not bad data. A report on "orders with unknown delivery date" should not include in-flight orders.
- An inferred member must have **its own key**. When the real row arrives, that key gets the real attributes and every fact already pointing at it becomes correct with no fact update. If you had used -1, every such fact would have to be found and re-keyed.

**Inferred member lifecycle (plan Days 18 and 19):**
1. Fact load finds `product_id = X` not in dim_product.
2. Insert a placeholder: `product_id = X`, text attributes 'Unknown', effective 1900-01-01 to 9999-12-31, `is_inferred = true`, `inferred_at = batch time`. Log `ORPHAN_REFERENCE`.
3. The fact row uses the placeholder's key. **The fact row is kept**, never dropped.
4. When the real product arrives, overwrite the placeholder **in place** (same key, no new version), set `is_inferred = false` and `resolved_at`.

**Customer special case:** the fact only knows `customer_id` (one per order), not `customer_unique_id`. The placeholder's natural key is `'INFERRED_' || customer_id`. On resolution: if that person has no row yet, overwrite in place; if they already exist, re-point the facts to their existing version and expire the placeholder.

## 7. SCD types

| Type | Behaviour | Used for |
|---|---|---|
| 0 | never changes | date and time attributes |
| 1 | overwrite, no history | product physical attributes (weight, size, name length, photos) |
| 2 | close the old row, insert a new row | customer and seller location, product category |

**SCD2 versions the whole row, not single columns.** One row = one version, and it has exactly one validity window:

| Column | Meaning |
|---|---|
| `effective_from` | start, inclusive |
| `effective_to` | end, exclusive; `9999-12-31 23:59:59` for the open row (never NULL) |
| `is_current` | true only on the open row; exactly one per natural key |
| `row_hash` | sha2 of the SCD2 columns; a new version only when it changes |

**Why per-column windows (v2 of the workbook) don't work:** a seller row with `zip_valid_to = 2001-01-02` and `city_valid_from = 2001-01-03` has no single answer to "which row was true at 2001-01-02 12:00?". The fact lookup would match no row (fact goes to -1 wrongly) or several rows (fact fans out). Either way counts stop reconciling.

**Example:** seller S moves from Campinas to São Paulo on 2018-03-01.

| seller_sk_key | seller_id | city | effective_from | effective_to | is_current |
|---|---|---|---|---|---|
| 17 | S | campinas | 1900-01-01 00:00:00 | 2018-03-01 00:00:00 | false |
| 3,102 | S | sao paulo | 2018-03-01 00:00:00 | 9999-12-31 23:59:59 | true |

An order on 2018-02-28 gets key 17, one on 2018-03-02 gets key 3,102. Revenue by seller city stays historically correct.

**Mixing SCD1 into an SCD2 dim (dim_product):** a weight change is applied to **every version** of that `product_id`, with no new version. Track it with a second hash (`type1_hash`) so the two kinds of change are detected separately. If the weight were inside `row_hash`, a weight correction would create a fake new version.

**First version starts at 1900-01-01:** if the first version started at the first observed order, a late-arriving earlier order would find no row. Starting at a sentinel makes the windows cover all of time with no gaps.

## 8. Where do version timestamps come from?

The SCD2 window is only as good as its `effective_from`. Olist dims have **no change timestamps**, so:

| Dim | Source of effective_from |
|---|---|
| dim_customer | derived from orders: sort a person's orders by `order_purchase_timestamp`, start a new version when (zip, city, state) differs from the previous order |
| dim_seller, dim_product | initial load 1900-01-01; later changes use the replay simulator's `effective_ts`, else the batch ingestion time (decide in Day 4 contract) |

**Backdated (late) changes:** a change whose `effective_ts` is in the past must **split the version that covers that date**, not just close the current one. Facts that fall in the split part then point at the wrong version and must be re-keyed (plan Day 21). For customers the simplest correct approach is to rebuild all versions of the affected person from their full order history, then MERGE on (`customer_unique_id`, `effective_from`).

## 9. The SCD2 MERGE pattern (simple case: changes arrive in order)

Glue Spark with Iceberg. `stg_seller` holds one row per `seller_id` from the batch, with `row_hash`, `effective_from` and a pre-assigned `seller_sk_key` for new rows.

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

- **Idempotent:** on a re-run every hash matches the current row, so both copies are empty and nothing changes.
- **Inferred rows** are excluded from copy 2, so they are overwritten in place rather than closed and duplicated.
- **Not covered here:** backdated changes (section 8). Those need a window-split step before this MERGE.
- verify: multiple `WHEN MATCHED` clauses with conditions are supported in Iceberg's Spark MERGE for the Glue version you pick. If you run MERGE from Athena instead, check Athena's Iceberg MERGE syntax separately.

## 10. Point-in-time lookup in the fact load

```sql
LEFT JOIN gold.dim_seller d
  ON  d.seller_id = f.seller_id
  AND f.order_purchase_timestamp >= d.effective_from
  AND f.order_purchase_timestamp <  d.effective_to
```

- **Half-open window `[from, to)`:** a timestamp exactly on a boundary matches one version, never two.
- **LEFT JOIN, never INNER:** an inner join silently drops facts with no dim match. That breaks the hard rule.
- **Order of operations:** (1) assign -1 where the natural key is null, (2) create inferred members for keys missing from the dim, (3) run the lookup. After step 2 every fact matches exactly one row.
- **Which timestamp?** The business event time (`order_purchase_timestamp`), not the load time. Loading yesterday's order today must still pick yesterday's version.
- **DQ check after load:** `count(*) where customer_key is null = 0`, and the fact row count equals the silver accepted count.

## 11. Role-playing dimensions

One physical `dim_date` serves many meanings. Each fact column names its role: `purchase_date_key`, `shipping_limit_date_key`, `approved_date_key`, `delivered_customer_date_key`… In Athena, join `dim_date` once per role with an alias (`JOIN dim_date d_purchase ON …`). Views like `v_dim_purchase_date` can give analysts friendly column names.

**dim_date range comes from the data, not the calendar:** `shipping_limit_date` runs to **2020-04-09**, after the last order. A range that stopped at 2018 would leave those facts without a date row. Generating whole years (2016 to 2020) keeps it simple.

**Why a separate dim_time:** combining date and time at second grain would be 1,827 × 86,400 ≈ 158 million rows. Two small dims give the same analysis.

**Sort columns:** month and day names sort alphabetically (April before January). Always carry `month_num` and `day_of_week_num`.

## 12. The accumulating snapshot (fact_order_delivery)

- **One row per order for its whole life.** The MERGE on `order_id` inserts it at purchase and updates it as approval, carrier and delivery dates arrive. A late delivery date updates the existing row, never adds one (plan Day 20 test).
- **Milestone keys start at -2** and are replaced when the milestone happens.
- **Lags are columns** (`approval_lag_hours`, `purchase_to_delivery_days`, `delivery_vs_estimate_days`) and are NULL until both ends exist. Average them, never sum them.
- **Driven from orders, LEFT JOIN to items,** so the 775 orders with no items stay (`item_count = 0`).
- **Warn rules stay warn:** 1,359 orders handed to the carrier before approval produce a negative-looking lag. They are real behaviour, so they are kept and flagged, not quarantined.
- **Partition on a column that never changes** (`order_purchase_timestamp`). Partitioning on delivery date would move rows between partitions on every update.

## 13. Partitioning

- Partition facts by event date (plan rule) using an Iceberg **hidden partition transform**: `month(order_purchase_timestamp)`. Queries that filter on the timestamp prune partitions automatically.
- **Why month, not day:** ~112,000 lines over ~25 months is ~4,500 rows a month. Day partitions would create ~750 partitions of ~150 rows each: many tiny files, slower queries and more S3 requests. Trade-off: a late fact rewrites a month's files instead of a day's, which is cheap at this size.
- verify: Athena `CREATE TABLE … PARTITIONED BY (month(col))` for Iceberg tables and the transform names in the Athena docs.
- Dims are small (≤ 100k rows): no partitioning.

## 14. No silent drops at gold: reconciliation

Each fact must balance against silver for every batch:

| Fact | Equation |
|---|---|
| fact_order_lines | silver order_items accepted = gold rows (any key may be -1 or inferred, but the row exists) |
| fact_payment_lines | silver payments accepted = gold rows |
| fact_order_delivery | silver orders accepted = gold rows (99,441 in full load, not 98,666) |
| fact_order_reviews | silver reviews accepted = gold rows; `COUNT(DISTINCT review_id)` ≤ rows |

```sql
-- Athena: per-batch reconciliation for order lines (expected: 0 rows returned)
SELECT s.batch_id, s.n_silver, coalesce(g.n_gold, 0) AS n_gold
FROM (SELECT batch_id, count(*) AS n_silver FROM silver.order_items GROUP BY batch_id) s
LEFT JOIN (SELECT batch_id, count(*) AS n_gold FROM gold.fact_order_lines GROUP BY batch_id) g
  ON g.batch_id = s.batch_id
WHERE s.n_silver <> coalesce(g.n_gold, 0);
```

Caveat: `batch_id` on gold is the batch that **last** wrote the row, so a re-processed row moves to the newer batch. Reconcile on the batch being loaded, or keep a per-batch row log written by the job (decide in Day 4 contract).

## 15. Pitfalls caught in review

1. **Wrong dim grain:** keying dim_customer on `customer_id` makes it an order-grain table and SCD2 never fires. Key on the real person.
2. **Natural key missing from the dim:** without `seller_id` the fact can't be looked up.
3. **Per-column validity windows:** see section 7.
4. **Fact without its grain columns:** no MERGE key, so re-runs duplicate and counts can't reconcile.
5. **One generic `date_key`:** every date role needs its own named key.
6. **Free-text "HR" or "POS" source systems:** lineage must name the real file and column, or say "Generated" with the rule.
7. **Inner joins to dims:** silent drops.
8. **NULL `effective_to` for the open row:** every lookup then needs `OR effective_to IS NULL`, and someone will forget it.
9. **"Walk-in" Unknown customer:** Olist has no customers without `customer_unique_id`. -1 means "key missing", not a business segment.

## 16. Left for Day 4 (contracts)

- Bronze schemas for all 9 files, including renaming `product_name_lenght` → `product_name_length`.
- Reason codes: `ORPHAN_REFERENCE`, `BUSINESS_RULE_PAYMENT_TYPE_ACCEPTED`, `BUSINESS_RULE_ORDER_STATUS_ACCEPTED`, `BUSINESS_RULE_ONE_ROW_PER_ZIP`, plus the hard rules from profiling §7.
- Hard vs warn per rule (weight = 0, carrier before approval).
- Where the seller/product change `effective_ts` comes from in the replay feed.
- How `batch_id` is carried from raw to gold for reconciliation.
- Still open from Day 1: confirm `product_category_name_english` is unique.
