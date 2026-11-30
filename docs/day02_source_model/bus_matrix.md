# Olist enterprise bus matrix (Kimball)

![Bus matrix](bus_matrix.png)

The rows are business processes (events), and the columns are conformed dimensions. The `dim_date` cells list the date roles each fact uses.

| Business process (event) | Fact table | Grain (one row per…) | dim_date (roles) | dim_customer | dim_product | dim_seller |
|---|---|---|---|---|---|---|
| Customer places an order | fact_order_lines | order line: `order_id` × `order_item_id` | purchase, shipping_limit | ✓ | ✓ | ✓ |
| Customer pays | fact_payment_lines | payment line: `order_id` × `payment_sequential` | purchase | ✓ | | |
| Order is fulfilled and delivered | fact_order_delivery (accumulating snapshot) | order: `order_id` | purchase, approved, carrier, delivered, estimated | ✓ | | |
| Customer reviews the order | fact_order_reviews | review per order: `review_id` × `order_id` | review_created, review_answered | ✓ | | |

## Notes
- **Geography:** zip, city and state live in `dim_customer` and `dim_seller`. There is no `dim_geolocation`. See `day2_takeaways.md` for why.
- **dim_customer key:** the natural key is `customer_unique_id` (the person), not `customer_id` (one per order).
- **Payments date:** the source has no payment timestamp, so the only date role is order purchase.
- **Blank product and seller cells:** these facts are at order grain or coarser, and one order can have several products and sellers. Adding those dims would fan out the rows.
- **fact_order_delivery:** keeps all 99,441 orders, including the 775 with no items.
- **Left for Day 3:** degenerate dims (`order_id`), `payment_type`, `order_status` and the measures.
