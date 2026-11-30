# Day 2 notes: source grain, ERD and bus matrix

Files in this folder: `erd.pdf` / `erd.png` (the source ERD) and `bus_matrix.md` / `bus_matrix.png`. Numbers come from `../day01_profiling/profiling.md`.

![Source ERD](erd.png)

## The grains I wrote first, and what I had to fix

My first list of grains had seven right and two wrong:

| Table | What I wrote | What the data says |
| --- | --- | --- |
| customers | one row per customer | one row per `customer_id`, which is one record **per order** (99,441 rows, but only 96,096 real people by `customer_unique_id`) |
| geolocation | one row per zip prefix and its coordinates | **no valid grain**: there are 261,831 exact duplicate rows, and one zip has up to 1,146 rows. Best described as "observed zip and coordinate samples, no key" |
| category_translation | one row per category, 1:1 mapping | correct, but at the time I hadn't checked it. On 2026-11-27 I confirmed both columns have 71 distinct values |

The final grains and keys:

| Table | One row per… | PK |
| --- | --- | --- |
| customers | customer record per order | `customer_id` |
| geolocation | observed zip/coordinate sample | none (bronze technical key: `_source_file` + `_source_row_num`) |
| orders | order | `order_id` |
| order_items | order line (one unit per line; there's no quantity column) | `order_id` + `order_item_id` |
| payments | payment line | `order_id` + `payment_sequential` |
| reviews | review per order (789 review_ids repeat across orders) | `review_id` + `order_id` |
| products | product | `product_id` |
| sellers | seller | `seller_id` |
| category_translation | Portuguese category | `product_category_name` |

The rule I took from this: a grain only counts if the key I name is unique and never blank in the data. If nothing is unique, I say so instead of making one up.

## What I got wrong in the ERD (4 review rounds)

- **Products had no PK marker.** It took two rounds before it was fixed.
- **Lines anchored on the wrong rows.** In order_items the products line landed on `order_item_id` and `seller_id` had no line at all. Being one row off changes the meaning.
- **Crow's foot ends swapped.** After fixing the marker, I put the ends of products → order_items the wrong way round, so it read as "one order line has many products". The `||` goes on the table that owns the PK (products), and the crow's foot `o<` goes on the child (order_items).
- **Optionality has to come from the data:**
  - orders → items is `o<`, because 775 orders have no items
  - orders → payments is `o<`, because 1 order has no payment
  - the translation end of translation → products is `o|`, because 13 products use untranslated categories and 610 have none
  - customers ↔ orders is exactly 1:1
- **Zip "FKs" weren't FKs.** An FK has to point at a unique key, and zip prefix isn't unique in geolocation. 285 customer and seller zips aren't in geolocation at all. So these are many-to-many logical joins, drawn without FK labels.
- **Types:** IDs are `string`, not UUID; money is `decimal(10,2)`, not `double` (doubles drift when you add them up and compare); enums are `string` plus an accepted-values check (`order_status` has 8 values, not 2); zip is `string` to keep leading zeros.

## Q&A with myself

**Q: How do I actually find a business process? I know the order is process → grain → dims → facts, but it's hard to picture in plain words.**
A business process is something that happens and leaves a record each time: an event I can count. I ask four questions in order:
1. **What happens?** Look for a verb: a customer places an order, pays, gets the delivery, writes a review. "Being a customer" isn't an event, so it becomes a dimension.
2. **What does one row record?** That's the grain, and I settle it before anything else: "one product line in one order".
3. **Who, what, where, when?** The things that describe that one event, with exactly one value per row, become dimensions. An order line has one product, but an order can have many, so product isn't a dimension of an order-level fact.
4. **How much?** The numbers I add up become facts: price, freight, payment value, days to deliver.

**Q: In the high-level bus matrix, do I need columns and degenerate dimensions already?**
No. The high-level matrix is business processes × conformed dimensions, usually with the grain and the date roles noted. Its job is to show which dimensions are shared. Degenerate dimensions like `order_id`, `payment_type`, `order_status` and the measures belong in each fact's detailed design (Day 3).

**Q: Is the grain of a business process the same as the grain of the source table?**
Only for tables that record events. order_items, payments, reviews and orders become facts and keep their grain (orders becomes an accumulating snapshot: one row per order whose milestone dates fill in over time). customers, products, sellers, geolocation and translation describe things, so they become dimensions or lookups and have no process grain. Also, a fact grain is a choice: I could roll order lines up to one row per order, but keeping the lowest level is the Kimball default.

## Things I corrected after Day 2

When I rephrased the bus matrix in my own words in the workbook, three points were off:

- I wrote `order_line_id`, which isn't a real column. The grain is `order_id` × `order_item_id`.
- I treated "purchased" as "payment finished". Purchased means the order was placed; payment approval is `order_approved_at`, which can be blank. And there's no payment timestamp at all, so payment "dates" are really purchase dates.
- Reviews have to be counted with `COUNT(DISTINCT review_id)`, because one review can be linked to several orders.

## Why there's no dim_geolocation

- Geolocation has no key, so a dimension would first need a "one row per zip" rule. That rule removes 719,317 rows that aren't exact duplicates, and they'd need their own reason code.
- 285 customer and seller zips aren't in geolocation anyway.
- Location describes the customer or the seller, so zip, city and state go into `dim_customer` and `dim_seller`. One person can show up with different zips across orders, which makes them SCD2 candidates in `dim_customer`.
- Geolocation can stay a silver lookup if I want latitude and longitude later.

## Still open

- assumption: IDs are 32-character hex strings without hyphens. verify with a length check in bronze.
