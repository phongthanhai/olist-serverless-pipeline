-- Reconciliation checks (Athena, engine v3). Contract: audit/batch_row_counts.json.
-- Each query returns ONLY failing rows. An empty result = pass. The pipeline's last step
-- runs them and fails the run if any query returns a row (plan Day 24).
-- A missing count is a failure too: a job that forgot to log must not pass as "0 = 0".
-- Read-only, so re-running is always safe.

-- R1 + R2: raw -> bronze -> silver, per batch and table.
WITH c AS (
    SELECT
        _batch_id,
        source_table,
        max(CASE WHEN layer = 'raw'    AND metric = 'rows_written'    THEN row_count END) AS raw_written,
        max(CASE WHEN layer = 'bronze' AND metric = 'rows_read'       THEN row_count END) AS bronze_read,
        max(CASE WHEN layer = 'bronze' AND metric = 'valid_rows'      THEN row_count END) AS bronze_valid,
        max(CASE WHEN layer = 'bronze' AND metric = 'quarantine_rows' THEN row_count END) AS bronze_quarantine,
        max(CASE WHEN layer = 'silver' AND metric = 'rows_read'       THEN row_count END) AS silver_read,
        max(CASE WHEN layer = 'silver' AND metric = 'accepted_rows'   THEN row_count END) AS silver_accepted,
        max(CASE WHEN layer = 'silver' AND metric = 'quarantine_rows' THEN row_count END) AS silver_quarantine
    FROM audit.batch_row_counts
    WHERE layer IN ('raw', 'bronze', 'silver')
    GROUP BY _batch_id, source_table
),
checks AS (
    SELECT _batch_id, source_table, 'R1' AS check_id,
           raw_written AS expected, bronze_valid + bronze_quarantine AS actual
    FROM c
    UNION ALL
    SELECT _batch_id, source_table, 'R1_read', raw_written, bronze_read FROM c
    UNION ALL
    SELECT _batch_id, source_table, 'R2', bronze_valid, silver_accepted + silver_quarantine FROM c
    UNION ALL
    SELECT _batch_id, source_table, 'R2_read', bronze_valid, silver_read FROM c
)
SELECT check_id, _batch_id, source_table, expected, actual
FROM checks
WHERE expected IS NULL OR actual IS NULL OR expected <> actual
ORDER BY _batch_id, source_table, check_id;

-- R3: silver accepted fact source rows = gold fact rows, per batch.
WITH fact_sources (fact_table, source_table) AS (
    VALUES ('fact_order_lines',    'order_items'),
           ('fact_payment_lines',  'payments'),
           ('fact_order_delivery', 'orders'),
           ('fact_order_reviews',  'reviews')
),
silver_accepted AS (
    SELECT _batch_id, source_table, row_count
    FROM audit.batch_row_counts
    WHERE layer = 'silver' AND metric = 'accepted_rows'
),
gold_merged AS (
    SELECT _batch_id, source_table AS fact_table, row_count
    FROM audit.batch_row_counts
    WHERE layer = 'gold' AND metric = 'rows_merged'
)
SELECT 'R3' AS check_id, s._batch_id, f.fact_table,
       s.row_count AS expected, g.row_count AS actual
FROM silver_accepted s
JOIN fact_sources f ON f.source_table = s.source_table
LEFT JOIN gold_merged g ON g._batch_id = s._batch_id AND g.fact_table = f.fact_table
WHERE g.row_count IS NULL OR g.row_count <> s.row_count
ORDER BY s._batch_id, f.fact_table;

-- R5: every quarantine row has at least one reason code and its raw record.
SELECT 'R5' AS check_id, layer, source_table, _batch_id, count(*) AS bad_rows
FROM (
    SELECT layer, source_table, _batch_id, reason_codes, raw_record FROM bronze.quarantine
    UNION ALL
    SELECT layer, source_table, _batch_id, reason_codes, raw_record FROM silver.quarantine
) q
WHERE reason_codes IS NULL OR cardinality(reason_codes) = 0
   OR raw_record IS NULL OR raw_record = ''
GROUP BY layer, source_table, _batch_id;

-- R6: the bronze log matches the tables. Bronze tables and bronze.quarantine are
-- overwritten per _batch_id partition, so counting them per batch is exact.
-- (Silver tables are MERGEd, so their rows can't be counted per batch this way.)
-- One UNION branch per bronze table; the job that creates the tables can generate this list.
WITH bronze_actual AS (
    SELECT 'customers' AS source_table, _batch_id, count(*) AS n FROM bronze.customers GROUP BY _batch_id
    UNION ALL SELECT 'geolocation', _batch_id, count(*) FROM bronze.geolocation GROUP BY _batch_id
    UNION ALL SELECT 'order_items', _batch_id, count(*) FROM bronze.order_items GROUP BY _batch_id
    UNION ALL SELECT 'payments', _batch_id, count(*) FROM bronze.payments GROUP BY _batch_id
    UNION ALL SELECT 'reviews', _batch_id, count(*) FROM bronze.reviews GROUP BY _batch_id
    UNION ALL SELECT 'orders', _batch_id, count(*) FROM bronze.orders GROUP BY _batch_id
    UNION ALL SELECT 'products', _batch_id, count(*) FROM bronze.products GROUP BY _batch_id
    UNION ALL SELECT 'sellers', _batch_id, count(*) FROM bronze.sellers GROUP BY _batch_id
    UNION ALL SELECT 'category_translation', _batch_id, count(*) FROM bronze.category_translation GROUP BY _batch_id
),
quarantine_actual AS (
    SELECT source_table, _batch_id, count(*) AS n FROM bronze.quarantine GROUP BY source_table, _batch_id
),
logged AS (
    SELECT source_table, _batch_id,
           max(CASE WHEN metric = 'valid_rows'      THEN row_count END) AS valid_rows,
           max(CASE WHEN metric = 'quarantine_rows' THEN row_count END) AS quarantine_rows
    FROM audit.batch_row_counts
    WHERE layer = 'bronze'
    GROUP BY source_table, _batch_id
)
SELECT 'R6' AS check_id, l._batch_id, l.source_table,
       l.valid_rows, coalesce(b.n, 0) AS valid_in_table,
       l.quarantine_rows, coalesce(q.n, 0) AS quarantine_in_table
FROM logged l
LEFT JOIN bronze_actual b     ON b.source_table = l.source_table AND b._batch_id = l._batch_id
LEFT JOIN quarantine_actual q ON q.source_table = l.source_table AND q._batch_id = l._batch_id
WHERE l.valid_rows IS NULL OR l.quarantine_rows IS NULL
   OR l.valid_rows <> coalesce(b.n, 0)
   OR l.quarantine_rows <> coalesce(q.n, 0)
ORDER BY l._batch_id, l.source_table;
