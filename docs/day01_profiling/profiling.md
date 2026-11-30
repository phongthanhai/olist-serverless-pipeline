# Olist source profiling (Day 1)

Source: Kaggle Olist dataset, 9 CSVs in `raw_data/` (all files modified 2021-10-01).
Produced by `profiling.ipynb` (read-only on `raw_data/`, re-runnable). Numbers below are **facts** from the run on 2026-11-26 unless marked otherwise.
Section 8 (city name variants) failed on that first run because of a pyarrow issue. I fixed it and re-ran it on 2026-11-27; the counts are in §6 Q5.

Source system context (what Kaggle says about the data, plus their schema diagram) is in `dataset_overview.ipynb`. Where this file says something the data card doesn't, it comes from my own profiling.

## 1. Inventory

| table | rows | cols | MB | exact dup rows | notes |
|---|---:|---:|---:|---:|---|
| customers | 99,441 | 5 | 8.62 | 0 | |
| geolocation | 1,000,163 | 5 | 58.44 | 261,831 (26.18%) | 19,015 distinct zip prefixes |
| order_items | 112,650 | 7 | 14.72 | 0 | |
| payments | 103,886 | 5 | 5.51 | 0 | |
| reviews | 99,224 | 7 | 13.78 | 0 | CRLF; 5,495 extra physical lines from line breaks inside quoted comments |
| orders | 99,441 | 8 | 16.84 | 0 | |
| products | 32,951 | 9 | 2.27 | 0 | |
| sellers | 3,095 | 4 | 0.17 | 0 | |
| category_translation | 71 | 2 | 0.00 | 0 | UTF-8 BOM + CRLF |

## 2. Grain and primary keys

| table | grain (one row per…) | PK | valid? | evidence |
|---|---|---|---|---|
| customers | customer per order | customer_id | yes | `customer_unique_id`: 96,096 distinct (3,345 extra rows) = real person |
| geolocation | zip + coordinate sample | none | n/a | zip repeats up to 1,146×; zip+lat+lng still repeats (720,154 distinct) |
| order_items | item line | order_id + order_item_id | yes | order_item_id 1..21 |
| payments | payment line | order_id + payment_sequential | yes | payment_sequential 1..29 |
| reviews | review **per order** | review_id + order_id | yes | `review_id` alone fails: 789 ids repeat (814 extra rows), same review text linked to several orders; 547 orders have >1 review |
| orders | order | order_id | yes | `customer_id` is also unique in orders (1:1) |
| products | product | product_id | yes | |
| sellers | seller | seller_id | yes | |
| category_translation | category | product_category_name | yes | `product_category_name_english` is also unique (71 = 71), so it's a 1:1 mapping (checked 2026-11-27) |

No blank values in any key column.

## 3. Relationships

| relationship | orphan child rows (distinct keys) | parent keys with no child | cardinality |
|---|---|---|---|
| orders.customer_id -> customers | 0 | 0 | 1:1 |
| order_items.order_id -> orders | 0 | 775 orders with no items | 1:N (max 21) |
| order_items.product_id -> products | 0 | 0 | 1:N |
| order_items.seller_id -> sellers | 0 | 0 | 1:N |
| payments.order_id -> orders | 0 | 1 order with no payment | 1:N (max 29) |
| reviews.order_id -> orders | 0 | 768 orders with no review | 1:N (max 3) |
| products.product_category_name -> translation | 13 (2: `portateis_cozinha_e_preparadores_de_alimentos` ×10, `pc_gamer` ×3); plus 610 blank | 0 | 1:N |
| customers.zip -> geolocation | 278 (157 zips) | 4,178 | M:N, fans out |
| sellers.zip -> geolocation | 7 (7 zips) | 16,776 | M:N, fans out |

## 4. Nulls / blanks (only columns with blanks)

| table.column | blank | % |
|---|---:|---:|
| reviews.review_comment_title | 87,658 | 88.34 |
| reviews.review_comment_message | 58,274 | 58.73 |
| orders.order_approved_at | 160 | 0.16 |
| orders.order_delivered_carrier_date | 1,783 | 1.79 |
| orders.order_delivered_customer_date | 2,965 | 2.98 |
| products.category / name_lenght / description_lenght / photos_qty | 610 each | 1.85 |
| products.weight_g / length_cm / height_cm / width_cm | 2 each | 0.01 |

Blanks in order dates are expected for orders not yet at that milestone; they are not errors.

## 5. Dates (strict `%Y-%m-%d %H:%M:%S`, 0 parse failures in every column)

| column | min | max |
|---|---|---|
| orders.order_purchase_timestamp | 2016-09-04 | 2018-10-17 |
| orders.order_approved_at | 2016-09-15 | 2018-09-03 |
| orders.order_delivered_carrier_date | 2016-10-08 | 2018-09-11 |
| orders.order_delivered_customer_date | 2016-10-11 | 2018-10-17 |
| orders.order_estimated_delivery_date | 2016-09-30 | 2018-11-12 |
| order_items.shipping_limit_date | 2016-09-19 | **2020-04-09** (after the last order) |
| reviews.review_creation_date | 2016-10-02 | 2018-08-31 |
| reviews.review_answer_timestamp | 2016-10-07 | 2018-10-29 |

Volume is thin before 2017-01 and after 2018-08. Replay window 2017-09-01..2017-11-30 = **16,460 orders** (Nov 2017 is a peak: 7,544).

## 6. Data quirks

| # | quirk | handling |
|---|---|---|
| Q1 | Zip prefixes have leading zeros; pandas infers int64 and loses them | bronze: string, compare as text |
| Q2 | All timestamps arrive as text | bronze: explicit format cast -> `TYPE_CAST_FAILED` |
| Q3 | Mixed quoting (some ids quoted, some not) | real CSV parser, quote `"` |
| Q4 | reviews: line breaks inside quoted comments, CRLF | Spark CSV `multiLine=true` for reviews; count parsed records, never lines. verify: Glue job reads 99,224 rows |
| Q5 | Same city with/without accents (`são paulo` / `sao paulo`); 26.18% exact dup rows in geolocation; up to 1,146 rows per zip | silver: normalise text (trim, lowercase, strip accents); one row per zip (Day 12). Names with variants after normalising: customer_city 0 (4,119 → 4,119), seller_city 4 (611 → 606), geolocation_city 2,037 (8,011 → 5,965). City and state come from customers and sellers; geolocation is used only for coordinates |
| Q6 | category_translation has a UTF-8 BOM | pandas strips it; verify: header in Spark is `product_category_name`, not `﻿product_category_name` |
| Q7 | products: integer columns with blanks become float64 in pandas; names misspelled at source (`_lenght`) | bronze: nullable int; keep or rename in contract (Day 4) |
| Q8 | 42 geolocation points outside Brazil (lat up to 45, lng up to 121) | silver `BUSINESS_RULE_LAT_LNG_IN_BRAZIL` |
| Q9 | Payments total ≠ items + freight for 303 orders | R4 compares each measure with its own source, never payments vs items |

## 7. Business-rule preview (violating rows)

| rule | rows | proposal |
|---|---:|---|
| PRICE_POSITIVE, FREIGHT_NON_NEGATIVE, REVIEW_SCORE_1_TO_5, DELIVERED_AFTER_PURCHASE, APPROVED_AFTER_PURCHASE, ANSWER_AFTER_CREATION | 0 | keep as hard rules (plan Day 13) |
| PAYMENT_VALUE_ZERO | 9 | warn only (likely vouchers) |
| INSTALLMENTS_AT_LEAST_1 (installments = 0) | 2 | quarantine |
| CARRIER_AFTER_APPROVED | 1,359 (1.37%) | warn only: too common to be an error; quarantining would pull real orders out of gold |
| DELIVERED_AFTER_CARRIER | 23 | warn only |
| DELIVERED_STATUS_HAS_DATE (delivered, no date) | 8 | warn only |
| UNDELIVERED_STATUS_NO_DATE (not delivered, has date) | 6 | warn only |
| WEIGHT_POSITIVE (weight = 0) | 4 | quarantine or SCD1-correct |
| LAT_LNG_IN_BRAZIL | 42 | quarantine (geolocation is a lookup, not a fact) |

Status values: delivered 96,478 · shipped 1,107 · canceled 625 · unavailable 609 · invoiced 314 · processing 301 · created 5 · approved 2.
Payment types: credit_card 76,795 · boleto 19,784 · voucher 5,775 · debit_card 1,529 · not_defined 3.

## 8. Reason codes these findings map to

| finding | layer | reason_code |
|---|---|---|
| blank PK part (none in source; simulator plants them) | bronze | `NULL_PRIMARY_KEY` |
| unparseable date/number (none in source) | bronze | `TYPE_CAST_FAILED` |
| 261,831 geolocation exact copies | silver | `DUPLICATE` |
| rule violations above | silver | `BUSINESS_RULE_<name>` |
| 13 untranslated categories, 285 zip orphans | gold | `ORPHAN_REFERENCE` (inferred member, row kept) |

## 9. Decisions for Days 2–4

1. **dim_customer natural key = `customer_unique_id`.** `customer_id` is 1:1 with orders, so it is an order attribute, not a customer.
2. **reviews grain = review_id + order_id.** Don't dedupe on review_id alone, or 814 legitimate rows land in `DUPLICATE`.
3. **Geolocation one-row-per-zip** removes 981,148 rows, of which only 261,831 are exact copies. The other 719,317 need their own reason code (e.g. `BUSINESS_RULE_ONE_ROW_PER_ZIP`) or the bronze → silver count won't balance.
4. **Hard vs warn rules:** only rules with near-zero violations quarantine; the rest go to Glue DQ as warnings (table §7). Recommendation, decide on Day 4.
5. 775 orders without items still belong in `fact_order_delivery`; inner joins to items would lose them.
