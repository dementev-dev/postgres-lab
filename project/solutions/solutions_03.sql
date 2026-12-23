-- TASK 03-01
WITH ranked_cdc AS (
    SELECT
        product_id,
        title,
        price,
        op,
        lsn AS last_lsn,
        ROW_NUMBER() OVER (
            PARTITION BY product_id
            ORDER BY event_ts DESC, lsn DESC
        ) AS rn
    FROM cdc_products
)
SELECT
    product_id,
    title,
    price,
    last_lsn
FROM ranked_cdc
WHERE rn = 1
  AND op <> 'D'
ORDER BY product_id;

-- TASK 03-02
WITH ranked_sellers AS (
    SELECT
        region,
        seller_id,
        gmv,
        DENSE_RANK() OVER (
            PARTITION BY region
            ORDER BY gmv DESC
        ) AS tier_place,
        RANK() OVER (
            PARTITION BY region
            ORDER BY gmv DESC
        ) AS competition_place
    FROM seller_monthly_gmv
)
SELECT
    region,
    seller_id,
    gmv,
    tier_place,
    competition_place
FROM ranked_sellers
WHERE tier_place <= 2
ORDER BY region, gmv DESC, seller_id;

-- TASK 03-03
WITH full_history AS (
    SELECT
        client_id,
        utm_medium,
        utm_campaign,
        ROW_NUMBER() OVER (
            PARTITION BY client_id
            ORDER BY visit_ts ASC, visit_id ASC
        ) AS touch_number
    FROM touchpoints
),
paid_history AS (
    SELECT
        client_id,
        utm_medium AS first_paid_medium,
        utm_campaign,
        touch_number,
        ROW_NUMBER() OVER (
            PARTITION BY client_id
            ORDER BY touch_number ASC
        ) AS paid_rn
    FROM full_history
    WHERE utm_medium <> 'organic'
)
SELECT
    client_id,
    first_paid_medium,
    utm_campaign,
    touch_number
FROM paid_history
WHERE paid_rn = 1
ORDER BY client_id;

-- TASK 03-04
WITH ranked_queries AS (
    SELECT
        pool_name,
        ROW_NUMBER() OVER (
            PARTITION BY pool_name
            ORDER BY peak_mem_mb DESC, duration_ms DESC, query_id ASC
        ) AS rank_in_pool,
        query_id,
        user_name,
        peak_mem_mb,
        MAX(peak_mem_mb) OVER (
            PARTITION BY pool_name
        ) AS pool_max_mem
    FROM cluster_query_log
    WHERE state <> 'CANCELLED'
)
SELECT
    pool_name,
    rank_in_pool,
    query_id,
    user_name,
    peak_mem_mb,
    ROUND(100.0 * peak_mem_mb / pool_max_mem, 1) AS pct_of_pool_max
FROM ranked_queries
WHERE rank_in_pool <= 2
ORDER BY pool_name, rank_in_pool;

-- TASK 03-05
WITH ranked_readings AS (
    SELECT
        meter_id,
        reading_date,
        kwh_value,
        source_sys,
        ROW_NUMBER() OVER (
            PARTITION BY meter_id, reading_date
            ORDER BY
                CASE source_sys
                    WHEN 'smart_gateway' THEN 1
                    WHEN 'mobile_app'    THEN 2
                    WHEN 'manual_csv'    THEN 3
                END,
                loaded_at DESC,
                reading_id DESC
        ) AS rn
    FROM stg_meter_readings
)
SELECT
    meter_id,
    reading_date,
    kwh_value,
    source_sys
FROM ranked_readings
WHERE rn = 1
ORDER BY meter_id, reading_date;

-- TASK 03-06
WITH ranked_deals AS (
    SELECT
        client_id,
        deal_id,
        amount,
        ROW_NUMBER() OVER (
            PARTITION BY client_id
            ORDER BY amount DESC, closed_date DESC, deal_id ASC
        ) AS rn,
        FIRST_VALUE(amount) OVER (
            PARTITION BY client_id
            ORDER BY amount DESC, closed_date DESC, deal_id ASC
        ) AS top_amount
    FROM corp_deals
)
SELECT
    client_id,
    deal_id AS second_deal_id,
    amount AS second_amount,
    top_amount,
    top_amount - amount AS gap_from_top
FROM ranked_deals
WHERE rn = 2
ORDER BY client_id;

-- TASK 03-07
WITH ranked_quotes AS (
    SELECT
        part_sku,
        ROW_NUMBER() OVER (
            PARTITION BY part_sku
            ORDER BY unit_price ASC, lead_days ASC, supplier_id ASC
        ) AS slot,
        COUNT(*) OVER (
            PARTITION BY part_sku
        ) AS quotes_cnt,
        supplier_id,
        unit_price,
        lead_days,
        MIN(unit_price) OVER (
            PARTITION BY part_sku
        ) AS best_price
    FROM part_quotes
)
SELECT
    part_sku,
    slot,
    supplier_id,
    unit_price,
    lead_days,
    ROUND(unit_price - best_price, 2) AS over_best_price
FROM ranked_quotes
WHERE quotes_cnt >= 3
  AND slot <= 2
ORDER BY part_sku, slot;

-- TASK 03-08
WITH audit_enriched AS (
    SELECT
        booking_id,
        ROW_NUMBER() OVER (
            PARTITION BY booking_id
            ORDER BY rev_no ASC
        ) AS rn_asc,
        COUNT(*) OVER (
            PARTITION BY booking_id
        ) AS revisions_cnt,
        FIRST_VALUE(room_code) OVER (
            PARTITION BY booking_id
            ORDER BY rev_no ASC
        ) AS initial_room,
        FIRST_VALUE(headcount) OVER (
            PARTITION BY booking_id
            ORDER BY rev_no ASC
        ) AS initial_headcount,
        FIRST_VALUE(room_code) OVER (
            PARTITION BY booking_id
            ORDER BY rev_no DESC
        ) AS final_room,
        FIRST_VALUE(headcount) OVER (
            PARTITION BY booking_id
            ORDER BY rev_no DESC
        ) AS final_headcount,
        FIRST_VALUE(status) OVER (
            PARTITION BY booking_id
            ORDER BY rev_no DESC
        ) AS final_status
    FROM booking_audit
)
SELECT
    booking_id,
    revisions_cnt,
    initial_room,
    initial_headcount,
    final_room,
    final_headcount,
    final_status,
    (final_room <> initial_room) AS room_changed
FROM audit_enriched
WHERE rn_asc = 1
ORDER BY booking_id;

-- TASK 03-09
WITH golden AS (
    SELECT
        inn,
        company_name,
        updated_at AS last_updated_at,
        ROW_NUMBER() OVER (
            PARTITION BY inn
            ORDER BY updated_at DESC, record_id DESC
        ) AS rn,
        FIRST_VALUE(kpp) OVER (
            PARTITION BY inn
            ORDER BY
                CASE WHEN kpp IS NOT NULL THEN 0 ELSE 1 END,
                updated_at DESC,
                record_id DESC
        ) AS kpp,
        FIRST_VALUE(contact_email) OVER (
            PARTITION BY inn
            ORDER BY
                CASE WHEN contact_email IS NOT NULL THEN 0 ELSE 1 END,
                updated_at DESC,
                record_id DESC
        ) AS contact_email
    FROM stg_counterparties
)
SELECT
    inn,
    company_name,
    kpp,
    contact_email,
    last_updated_at
FROM golden
WHERE rn = 1
ORDER BY inn;

-- TASK 03-10
WITH brand_filtered AS (
    SELECT
        category_id,
        item_id,
        brand,
        score,
        ROW_NUMBER() OVER (
            PARTITION BY category_id, brand
            ORDER BY score DESC, item_id ASC
        ) AS brand_rn
    FROM reco_candidates
),
shelf_ranked AS (
    SELECT
        category_id,
        ROW_NUMBER() OVER (
            PARTITION BY category_id
            ORDER BY score DESC, item_id ASC
        ) AS shelf_pos,
        item_id,
        brand,
        score
    FROM brand_filtered
    WHERE brand_rn <= 2
)
SELECT
    category_id,
    shelf_pos,
    item_id,
    brand,
    score
FROM shelf_ranked
WHERE shelf_pos <= 4
ORDER BY category_id, shelf_pos;

-- TASK 03-11
WITH region_filtered AS (
    SELECT
        store_id,
        region,
        annual_rev,
        COUNT(*) OVER (PARTITION BY region) AS region_stores_cnt
    FROM store_annual_sales
),
bucketed AS (
    SELECT
        region,
        annual_rev,
        NTILE(4) OVER (
            PARTITION BY region
            ORDER BY annual_rev DESC, store_id ASC
        ) AS quartile
    FROM region_filtered
    WHERE region_stores_cnt >= 4
),
quartile_agg AS (
    SELECT
        region,
        quartile,
        COUNT(*) AS stores_cnt,
        MIN(annual_rev) AS min_rev,
        MAX(annual_rev) AS max_rev,
        SUM(annual_rev) AS quartile_rev
    FROM bucketed
    GROUP BY region, quartile
)
SELECT
    region,
    quartile,
    stores_cnt,
    min_rev,
    max_rev,
    quartile_rev,
    ROUND(
        100.0 * quartile_rev / SUM(quartile_rev) OVER (PARTITION BY region),
        1
    ) AS region_share_pct
FROM quartile_agg
ORDER BY region, quartile;

-- TASK 03-12
WITH latest_events AS (
    SELECT
        job_id,
        queue_name,
        priority,
        event_type,
        event_ts,
        ROW_NUMBER() OVER (
            PARTITION BY job_id
            ORDER BY event_ts DESC, event_id DESC
        ) AS rn
    FROM job_queue_events
),
active_ranked AS (
    SELECT
        queue_name,
        job_id,
        priority,
        event_type,
        COUNT(*) OVER (
            PARTITION BY queue_name
        ) AS active_jobs_cnt,
        COUNT(*) FILTER (WHERE event_type = 'enqueued') OVER (
            PARTITION BY queue_name
        ) AS queued_cnt,
        ROW_NUMBER() OVER (
            PARTITION BY queue_name
            ORDER BY priority ASC, event_ts ASC, job_id ASC
        ) AS queue_rn
    FROM latest_events
    WHERE rn = 1
      AND event_type IN ('enqueued', 'started')
)
SELECT
    queue_name,
    active_jobs_cnt,
    queued_cnt,
    job_id AS next_job_id,
    priority AS next_job_priority
FROM active_ranked
WHERE queue_rn = 1
ORDER BY queue_name;
