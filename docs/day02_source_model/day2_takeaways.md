# Day 2 takeaways: source grain, ERD and bus matrix

Deliverables are in this folder: `erd.pdf` / `erd.png` (source ERD), and `bus_matrix.md` / `bus_matrix.png`. All numbers come from `profiling/profiling.md` (Day 1).

![Source ERD](erd.png)

## 1. Source grains and PKs
| Table | Grain (one row per…) | PK |
|---|---|---|
| customers | customer **per order** (99,441 rows, 96,096 real people) | `customer_id` |
| geolocation | observed zip/coordinate sample. **No natural key**: there are 261,831 exact duplicate rows | none (bronze technical key: `_source_file` + `_source_row_num`) |
| orders | order | `order_id` |
| order_items | order line (each line is one unit; there is no quantity column) | `order_id` + `order_item_id` |
| payments | payment line | `order_id` + `payment_sequential` |
| reviews | review **per order** (789 review_ids repeat across orders) | `review_id` + `order_id` |
| products | product | `product_id` |
| sellers | seller | `seller_id` |
| category_translation | Portuguese category | `product_category_name`. Is it 1:1? Unverified: check that `product_category_name_english` is unique. |

**Rule:** a grain is valid only if the PK you name is unique and never null in the data. If no set of columns is unique (geolocation), say so; don't invent a grain.

## 2. Finding a business process, step by step
1. **Event:** find something that *happens* at a point in time and that someone measures. Write it as "who does what": *a customer places an order*, *a customer pays*, *an order is delivered*, *a customer writes a review*.
2. **Grain:** take the most atomic row that event produces in the source, and say it in words before naming columns, for example *one row per order line*.
3. **Dimensions:** ask "who, what, where, when" about one row at that grain. Keep only the answers that have **one value per row** (an order line has exactly one product, but an order can have many, so product is not a dim of an order-grain fact).
4. **Facts:** the numbers measured at that grain (price, freight, payment_value, review_score, days to deliver). These are Day 3.

**Event vs thing tables:** orders, order_items, payments and reviews record events and become **facts**. Customers, products, sellers and geography describe things and become **dimensions**. Geolocation is a lookup, not an event.

## 3. ERD lessons (from 4 review rounds)
- **Every entity needs a PK marker.** Products was missing one.
- **Anchor each line on the actual FK column.** Off-by-one rows changed the meaning.
- **Read crow's foot as "parent || to child o<".** The `||` (exactly one) goes on the table that owns the PK. Putting it on the child reverses the meaning.
- **Optionality comes from the data, not intuition:**
  - Orders → items is `o<` (775 orders have no items).
  - Orders → payments is `o<` (1 order has no payment).
  - Translation → products is `o|` on the translation end (13 products use untranslated categories, 610 have no category).
  - Customers ↔ orders is `||` to `||` (`customer_id` is exactly 1:1 with orders).
- **An FK must reference a unique key.** Zip prefix → geolocation is M:N (285 zips are missing from geolocation, 4,178 geolocation zips have no customer), so it's a logical join, not an FK.
- **Types:**
  - IDs are `string`, not UUID (assumed to be 32-hex values without hyphens; verify with a length check).
  - Money is `decimal(10,2)`, not `double`, because doubles drift during reconciliation.
  - Use `string` with an accepted-values DQ check instead of enums. `order_status` has 8 values and `payment_type` includes `not_defined`.
  - Zip is a string, which keeps the leading zeros.

## 4. Why no dim_geolocation
- Geolocation has no key (one zip has up to 1,146 rows), so a dim would first need a "one row per zip" rule. That rule removes 719,317 non-duplicate rows, which need their own reason code.
- 285 customer and seller zips aren't in geolocation at all.
- Location describes the customer or the seller, so it belongs as attributes in `dim_customer` and `dim_seller` (zip, city, state). One person can show different zips across orders, so in `dim_customer` these are SCD2 candidates.
- Geolocation stays a silver lookup if you want lat/lng later.

## 5. Left for Day 3 (gold model)
- Degenerate dims (`order_id` on all facts), and whether `payment_type` and `order_status` are small dims or degenerate attributes.
- Measures per fact, and derived ones (delivery days, late flag).
- SCD1 vs SCD2 per dim column (customer location, product attributes).
- Surrogate keys, unknown/inferred members (-1) for orphan categories and zips.
- Partition column per fact (event date).
- Still open from Day 1: confirm `product_category_name_english` is unique.
