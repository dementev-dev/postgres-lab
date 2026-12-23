-- TASK 02-01
SELECT
    domain,
    COUNT(*) FILTER (
        WHERE run_status IN ('success', 'failed')
    ) AS executed_runs,
    COUNT(*) FILTER (WHERE run_status = 'success') AS success_runs,
    ROUND(
        100.0 * COUNT(*) FILTER (WHERE run_status = 'success')
        / NULLIF(
            COUNT(*) FILTER (WHERE run_status IN ('success', 'failed')),
            0
        ),
        1
    ) AS success_rate_pct,
    ROUND(
        (AVG(duration_sec) FILTER (WHERE run_status = 'success'))::NUMERIC,
        0
    ) AS avg_success_sec
FROM dag_runs
GROUP BY domain
ORDER BY executed_runs DESC, domain ASC;

-- TASK 02-02
SELECT
    store_city,
    COALESCE(SUM(amount) FILTER (WHERE pay_method = 'card'), 0) AS card_rev,
    COALESCE(SUM(amount) FILTER (WHERE pay_method = 'sbp'), 0) AS sbp_rev,
    COALESCE(SUM(amount) FILTER (WHERE pay_method = 'bnpl'), 0) AS bnpl_rev,
    COALESCE(SUM(amount), 0) AS total_rev,
    ROUND(
        100.0 * COALESCE(SUM(amount) FILTER (WHERE pay_method = 'sbp'), 0)
        / NULLIF(SUM(amount), 0),
        1
    ) AS sbp_share_pct
FROM checkout_receipts
GROUP BY store_city
ORDER BY total_rev DESC, store_city ASC;

-- TASK 02-03
WITH cat_sums AS (
    SELECT
        category,
        COALESCE(SUM(amount) FILTER (WHERE op_type = 'sale'), 0) AS gross_sales,
        COALESCE(
            SUM(amount) FILTER (WHERE op_type IN ('refund', 'chargeback')),
            0
        ) AS loss_total
    FROM merchant_ledger
    GROUP BY category
)
SELECT
    category,
    gross_sales,
    loss_total,
    gross_sales - loss_total AS net_gmv,
    ROUND(100.0 * loss_total / NULLIF(gross_sales, 0), 2) AS loss_rate_pct
FROM cat_sums
ORDER BY net_gmv DESC, category ASC;

-- TASK 02-04
SELECT
    tenant_id,
    COUNT(*) AS total_requests,
    COALESCE(SUM(size_mb) FILTER (WHERE op_kind = 'PUT'), 0) AS put_mb,
    ROUND(
        100.0 * COUNT(*) FILTER (WHERE http_code >= 500)
        / NULLIF(COUNT(*), 0),
        1
    ) AS error_5xx_pct
FROM s3_api_logs
GROUP BY tenant_id
HAVING COALESCE(SUM(size_mb) FILTER (WHERE op_kind = 'PUT'), 0) >= 50
   AND 100.0 * COUNT(*) FILTER (WHERE http_code >= 500)
       / NULLIF(COUNT(*), 0) > 15.0
   AND COUNT(*) FILTER (WHERE op_kind = 'DELETE') = 0
ORDER BY error_5xx_pct DESC, tenant_id ASC;

-- TASK 02-05
WITH user_channel_steps AS (
    SELECT
        channel,
        user_id,
        BOOL_OR(step_name = 'view_form') AS has_view,
        BOOL_OR(step_name = 'fill_passport') AS has_fill,
        BOOL_OR(step_name = 'scoring_ok') AS has_score,
        BOOL_OR(step_name = 'contract_signed') AS has_sign
    FROM loan_funnel_events
    GROUP BY channel, user_id
)
SELECT
    channel,
    COUNT(*) FILTER (WHERE has_view) AS viewed_users,
    COUNT(*) FILTER (WHERE has_view AND has_fill) AS filled_users,
    COUNT(*) FILTER (WHERE has_view AND has_score) AS scored_users,
    COUNT(*) FILTER (WHERE has_view AND has_sign) AS signed_users,
    ROUND(
        100.0 * COUNT(*) FILTER (WHERE has_view AND has_sign)
        / NULLIF(COUNT(*) FILTER (WHERE has_view), 0),
        1
    ) AS view_to_sign_pct
FROM user_channel_steps
GROUP BY channel
ORDER BY viewed_users DESC, channel ASC;

-- TASK 02-06
SELECT
    u.signup_date AS cohort_date,
    COUNT(DISTINCT u.user_id) AS cohort_size,
    ROUND(
        100.0 * COUNT(DISTINCT s.user_id) FILTER (
            WHERE s.session_date - u.signup_date = 1
        ) / NULLIF(COUNT(DISTINCT u.user_id), 0),
        1
    ) AS d1_ret_pct,
    ROUND(
        100.0 * COUNT(DISTINCT s.user_id) FILTER (
            WHERE s.session_date - u.signup_date = 3
        ) / NULLIF(COUNT(DISTINCT u.user_id), 0),
        1
    ) AS d3_ret_pct,
    ROUND(
        100.0 * COUNT(DISTINCT s.user_id) FILTER (
            WHERE s.session_date - u.signup_date = 7
        ) / NULLIF(COUNT(DISTINCT u.user_id), 0),
        1
    ) AS d7_ret_pct
FROM app_signups AS u
LEFT JOIN app_sessions AS s
    ON s.user_id = u.user_id
GROUP BY u.signup_date
ORDER BY cohort_date ASC;

-- TASK 02-07
WITH cohort_totals AS (
    SELECT
        c.cohort_month,
        COUNT(DISTINCT c.customer_id) AS cohort_users,
        COALESCE(
            SUM(i.amount) FILTER (
                WHERE i.is_paid
                  AND (
                      EXTRACT(YEAR FROM age(
                          i.paid_month::TIMESTAMP,
                          c.cohort_month::TIMESTAMP
                      )) * 12
                      + EXTRACT(MONTH FROM age(
                          i.paid_month::TIMESTAMP,
                          c.cohort_month::TIMESTAMP
                      ))
                  ) = 0
            ),
            0
        ) AS rev_m0,
        COALESCE(
            SUM(i.amount) FILTER (
                WHERE i.is_paid
                  AND (
                      EXTRACT(YEAR FROM age(
                          i.paid_month::TIMESTAMP,
                          c.cohort_month::TIMESTAMP
                      )) * 12
                      + EXTRACT(MONTH FROM age(
                          i.paid_month::TIMESTAMP,
                          c.cohort_month::TIMESTAMP
                      ))
                  ) BETWEEN 0 AND 1
            ),
            0
        ) AS rev_m1,
        COALESCE(
            SUM(i.amount) FILTER (
                WHERE i.is_paid
                  AND (
                      EXTRACT(YEAR FROM age(
                          i.paid_month::TIMESTAMP,
                          c.cohort_month::TIMESTAMP
                      )) * 12
                      + EXTRACT(MONTH FROM age(
                          i.paid_month::TIMESTAMP,
                          c.cohort_month::TIMESTAMP
                      ))
                  ) BETWEEN 0 AND 2
            ),
            0
        ) AS rev_m2
    FROM customer_cohorts AS c
    LEFT JOIN subscription_invoices AS i
        ON i.customer_id = c.customer_id
    GROUP BY c.cohort_month
)
SELECT
    cohort_month,
    cohort_users,
    ROUND(rev_m0::NUMERIC / NULLIF(cohort_users, 0), 2) AS ltv_m0,
    ROUND(rev_m1::NUMERIC / NULLIF(cohort_users, 0), 2) AS ltv_m1,
    ROUND(rev_m2::NUMERIC / NULLIF(cohort_users, 0), 2) AS ltv_m2
FROM cohort_totals
ORDER BY cohort_month ASC;

-- TASK 02-08
WITH clean_participants AS (
    SELECT
        user_id,
        MIN(variant) AS variant,
        MIN(exposed_at) AS first_exposed_at
    FROM ab_exposures
    GROUP BY user_id
    HAVING COUNT(DISTINCT variant) = 1
),
user_revenue AS (
    SELECT
        cp.variant,
        cp.user_id,
        BOOL_OR(p.purchase_id IS NOT NULL) AS is_buyer,
        COALESCE(SUM(p.revenue), 0) AS paid_rev
    FROM clean_participants AS cp
    LEFT JOIN ab_purchases AS p
        ON p.user_id = cp.user_id
       AND p.purchased_at >= cp.first_exposed_at
    GROUP BY cp.variant, cp.user_id
)
SELECT
    variant,
    COUNT(*) AS clean_users,
    COUNT(*) FILTER (WHERE is_buyer) AS buyers_cnt,
    ROUND(
        100.0 * COUNT(*) FILTER (WHERE is_buyer) / NULLIF(COUNT(*), 0),
        1
    ) AS conv_pct,
    ROUND(
        (SUM(paid_rev) FILTER (WHERE is_buyer))::NUMERIC
        / NULLIF(COUNT(*) FILTER (WHERE is_buyer), 0),
        2
    ) AS arppu
FROM user_revenue
GROUP BY variant
ORDER BY variant ASC;

-- TASK 02-09
SELECT
    darkstore_id,
    COUNT(*) AS valid_orders,
    ROUND(
        100.0 * COUNT(*) FILTER (WHERE order_status = 'cancelled_store')
        / NULLIF(COUNT(*), 0),
        1
    ) AS store_cancel_pct,
    ROUND(
        100.0 * COUNT(*) FILTER (
            WHERE order_status = 'delivered' AND actual_min <= promised_min
        ) / NULLIF(COUNT(*) FILTER (WHERE order_status = 'delivered'), 0),
        1
    ) AS on_time_pct,
    COUNT(*) FILTER (
        WHERE order_status = 'delivered' AND actual_min - promised_min > 15
    ) AS severe_late_cnt,
    ROUND(
        SUM(
            CASE
                WHEN order_status = 'cancelled_store'
                    THEN 0.25 * basket_amount
                WHEN order_status = 'delivered'
                     AND actual_min - promised_min > 15
                    THEN 0.25 * basket_amount
                WHEN order_status = 'delivered'
                     AND actual_min - promised_min BETWEEN 1 AND 15
                    THEN 0.10 * basket_amount
                ELSE 0.00
            END
        )::NUMERIC,
        2
    ) AS compensation_sum
FROM express_deliveries
WHERE order_status <> 'cancelled_client'
GROUP BY darkstore_id
ORDER BY compensation_sum DESC, darkstore_id ASC;

-- TASK 02-10
SELECT
    s.tier_level AS start_tier,
    COUNT(*) AS start_accounts,
    COUNT(*) FILTER (WHERE e.tier_level > s.tier_level) AS upgraded_cnt,
    COUNT(*) FILTER (WHERE e.tier_level = s.tier_level) AS kept_tier_cnt,
    COUNT(*) FILTER (WHERE e.tier_level < s.tier_level) AS downgraded_cnt,
    COUNT(*) FILTER (WHERE e.account_id IS NULL) AS churned_cnt,
    SUM(COALESCE(e.mrr, 0) - s.mrr) AS net_mrr_delta
FROM billing_snapshots AS s
LEFT JOIN billing_snapshots AS e
    ON e.account_id = s.account_id
   AND e.snap_point = 'q_end'
WHERE s.snap_point = 'q_start'
GROUP BY s.tier_level
ORDER BY start_tier ASC;

-- TASK 02-11
WITH receipt_cats AS (
    SELECT DISTINCT
        receipt_id,
        category_code
    FROM pos_basket_lines
),
cat_totals AS (
    SELECT
        category_code,
        COUNT(*) AS cat_receipts
    FROM receipt_cats
    GROUP BY category_code
),
pairs AS (
    SELECT
        a.category_code AS cat_a,
        b.category_code AS cat_b,
        COUNT(*) AS pair_receipts
    FROM receipt_cats AS a
    JOIN receipt_cats AS b
        ON b.receipt_id = a.receipt_id
       AND a.category_code < b.category_code
    GROUP BY a.category_code, b.category_code
    HAVING COUNT(*) >= 2
)
SELECT
    p.cat_a,
    p.cat_b,
    p.pair_receipts,
    ROUND(
        100.0 * p.pair_receipts / NULLIF(ta.cat_receipts, 0),
        1
    ) AS conf_a_to_b_pct,
    ROUND(
        100.0 * p.pair_receipts / NULLIF(tb.cat_receipts, 0),
        1
    ) AS conf_b_to_a_pct
FROM pairs AS p
JOIN cat_totals AS ta
    ON ta.category_code = p.cat_a
JOIN cat_totals AS tb
    ON tb.category_code = p.cat_b
ORDER BY p.pair_receipts DESC, p.cat_a ASC, p.cat_b ASC;

-- TASK 02-12
WITH node_stats AS (
    SELECT
        node_id,
        COUNT(*) AS total_packets,
        COUNT(*) FILTER (
            WHERE crc_error
               OR temp_c IS NULL
               OR temp_c < -40.0
               OR temp_c > 85.0
        ) AS bad_packets,
        ROUND(
            (AVG(temp_c) FILTER (
                WHERE NOT crc_error
                  AND temp_c IS NOT NULL
                  AND temp_c BETWEEN -40.0 AND 85.0
            ))::NUMERIC,
            1
        ) AS avg_valid_temp,
        MIN(battery_pct) AS min_battery_pct
    FROM sensor_packets
    GROUP BY node_id
)
SELECT
    node_id,
    total_packets,
    ROUND(100.0 * bad_packets / NULLIF(total_packets, 0), 1) AS bad_packet_pct,
    avg_valid_temp,
    min_battery_pct,
    CASE
        WHEN 100.0 * bad_packets / NULLIF(total_packets, 0) >= 50.0
             OR min_battery_pct < 15
            THEN 'CRITICAL'
        WHEN 100.0 * bad_packets / NULLIF(total_packets, 0) >= 20.0
             OR min_battery_pct < 30
            THEN 'DEGRADED'
        ELSE 'HEALTHY'
    END AS health_status
FROM node_stats
ORDER BY node_id ASC;
