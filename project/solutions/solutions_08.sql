-- Эталонные решения модуля 08 (Код-ревью и рефакторинг запроса стажера)

-- TASK 08-01
SELECT
    c.campaign_id,
    c.campaign_name,
    COUNT(e.event_id) AS opens_cnt,
    MAX(e.occurred_at) AS last_open_at
FROM push_campaigns AS c
LEFT JOIN push_events AS e
    ON e.campaign_id = c.campaign_id
   AND e.event_type = 'OPEN'
WHERE c.is_active = TRUE
GROUP BY c.campaign_id, c.campaign_name
ORDER BY opens_cnt DESC, c.campaign_id ASC;

-- TASK 08-02
SELECT
    s.courier_id,
    s.courier_name,
    s.zone_code
FROM courier_shifts AS s
WHERE s.on_duty = TRUE
  AND NOT EXISTS (
      SELECT 1
      FROM current_orders AS o
      WHERE o.courier_id = s.courier_id
        AND o.order_state IN ('PICKING', 'DELIVERING')
  )
ORDER BY s.zone_code, s.courier_id;

-- TASK 08-03
WITH shipments_by_invoice AS (
    SELECT
        invoice_id,
        SUM(shipped_amount) AS total_shipped
    FROM invoice_shipments
    GROUP BY invoice_id
),
payments_by_invoice AS (
    SELECT
        invoice_id,
        SUM(paid_amount) AS total_paid
    FROM invoice_payments
    GROUP BY invoice_id
)
SELECT
    i.invoice_id,
    i.client_name,
    i.billed_amount,
    COALESCE(s.total_shipped, 0.00) AS total_shipped,
    COALESCE(p.total_paid, 0.00) AS total_paid,
    i.billed_amount - COALESCE(p.total_paid, 0.00) AS debt_amount
FROM b2b_invoices AS i
LEFT JOIN shipments_by_invoice AS s
    ON s.invoice_id = i.invoice_id
LEFT JOIN payments_by_invoice AS p
    ON p.invoice_id = i.invoice_id
ORDER BY i.invoice_id;
-- TASK 08-04
SELECT
    card_id,
    entry_id,
    posted_at,
    amount_rub,
    SUM(amount_rub) OVER (
        PARTITION BY card_id
        ORDER BY posted_at, entry_id
        ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
    ) AS balance_after
FROM card_ledger
ORDER BY card_id, posted_at, entry_id;

-- TASK 08-05
SELECT
    COALESCE(s.segment_code, 'UNASSIGNED') AS segment_code,
    COUNT(*) AS orders_cnt,
    SUM(o.order_amount) AS revenue_rub
FROM orders AS o
LEFT JOIN dim_customer_segments AS s
    ON s.customer_id = o.customer_id
   AND o.ordered_at >= s.valid_from
   AND (o.ordered_at < s.valid_to OR s.valid_to IS NULL)
GROUP BY COALESCE(s.segment_code, 'UNASSIGNED')
ORDER BY revenue_rub DESC, segment_code ASC;

-- TASK 08-06
WITH user_m1 AS (
    SELECT
        s.user_id,
        CAST(DATE_TRUNC('month', s.signup_date) AS DATE) AS cohort_month,
        EXISTS (
            SELECT 1
            FROM paid_orders AS p
            WHERE p.user_id = s.user_id
              AND p.paid_date >= CAST(
                  DATE_TRUNC('month', s.signup_date) + INTERVAL '1 month'
                  AS DATE
              )
              AND p.paid_date < CAST(
                  DATE_TRUNC('month', s.signup_date) + INTERVAL '2 months'
                  AS DATE
              )
        ) AS has_m1_order
    FROM app_signups AS s
)
SELECT
    cohort_month,
    COUNT(*) AS cohort_users_cnt,
    COUNT(*) FILTER (WHERE has_m1_order) AS m1_retained_users,
    ROUND(
        100.0 * COUNT(*) FILTER (WHERE has_m1_order) / COUNT(*),
        1
    ) AS m1_retention_pct
FROM user_m1
GROUP BY cohort_month
ORDER BY cohort_month;
-- TASK 08-07
SELECT
    m.manifest_id,
    m.warehouse_code,
    COALESCE(m.payload ->> 'carrier_code', 'SELF_PICKUP') AS carrier_code,
    b.boxes_cnt,
    b.total_weight_kg
FROM stg_delivery_manifests AS m
CROSS JOIN LATERAL (
    SELECT
        COUNT(*) AS boxes_cnt,
        COALESCE(SUM((el.val ->> 'weight_kg')::NUMERIC), 0.00)::NUMERIC(10,2)
            AS total_weight_kg
    FROM jsonb_array_elements(
        CASE
            WHEN jsonb_typeof(m.payload -> 'boxes') = 'array'
                THEN m.payload -> 'boxes'
            ELSE '[]'::JSONB
        END
    ) AS el(val)
) AS b
ORDER BY m.manifest_id;

-- TASK 08-08
WITH daily_with_prev AS (
    SELECT
        service_name,
        report_date,
        requests_cnt,
        is_promo,
        LAG(report_date) OVER (
            PARTITION BY service_name
            ORDER BY report_date
        ) AS prev_date,
        LAG(requests_cnt) OVER (
            PARTITION BY service_name
            ORDER BY report_date
        ) AS prev_day_requests
    FROM service_daily_requests
)
SELECT
    service_name,
    report_date,
    prev_day_requests,
    requests_cnt,
    ROUND(
        (requests_cnt - prev_day_requests) * 100.0
        / NULLIF(prev_day_requests, 0),
        1
    ) AS growth_pct
FROM daily_with_prev
WHERE is_promo = FALSE
  AND prev_date = report_date - 1
  AND requests_cnt >= 1.5 * prev_day_requests
ORDER BY report_date, service_name;

-- TASK 08-09
WITH merchant_daily AS (
    SELECT
        p.merchant_id,
        COUNT(*) AS captured_cnt,
        SUM(p.amount_rub) AS captured_rub
    FROM payment_transactions AS p
    WHERE p.tx_status = 'CAPTURED'
      AND p.processed_at >= TIMESTAMP '2026-05-20 00:00:00'
                            AT TIME ZONE 'Europe/Moscow'
      AND p.processed_at <  TIMESTAMP '2026-05-21 00:00:00'
                            AT TIME ZONE 'Europe/Moscow'
    GROUP BY p.merchant_id
),
joined AS (
    SELECT
        m.merchant_id,
        m.merchant_name,
        COALESCE(d.captured_cnt, 0) AS captured_cnt,
        COALESCE(d.captured_rub, 0.00) AS captured_rub
    FROM merchants AS m
    LEFT JOIN merchant_daily AS d
        ON d.merchant_id = m.merchant_id
)
SELECT
    merchant_id,
    merchant_name,
    captured_cnt,
    captured_rub,
    COALESCE(
        ROUND(
            captured_rub * 100.0
            / NULLIF(SUM(captured_rub) OVER (), 0),
            2
        ),
        0.00
    ) AS day_share_pct
FROM joined
ORDER BY captured_rub DESC, merchant_id ASC;
-- TASK 08-10
WITH overdue_islands AS (
    SELECT
        loan_id,
        (snap_date - DATE '2000-01-01')
            - ROW_NUMBER() OVER (
                PARTITION BY loan_id
                ORDER BY snap_date
            ) AS island_grp
    FROM loan_daily_status
    WHERE status = 'OVERDUE'
),
episode_lengths AS (
    SELECT
        loan_id,
        CAST(COUNT(*) AS INT) AS episode_days
    FROM overdue_islands
    GROUP BY loan_id, island_grp
)
SELECT
    loan_id,
    COUNT(*) AS episodes_cnt,
    SUM(episode_days) AS total_overdue_days,
    MAX(episode_days) AS max_episode_days
FROM episode_lengths
GROUP BY loan_id
ORDER BY max_episode_days DESC, loan_id ASC;

-- TASK 08-11
SELECT
    a.app_id,
    a.user_id,
    a.applied_at,
    COALESCE(r.risk_grade, 'UNRATED') AS risk_grade,
    cb.known_cb_90d_cnt
FROM bnpl_applications AS a
LEFT JOIN LATERAL (
    SELECT rl.risk_grade
    FROM user_risk_log AS rl
    WHERE rl.user_id = a.user_id
      AND rl.assigned_at <= a.applied_at
    ORDER BY rl.assigned_at DESC
    LIMIT 1
) AS r ON TRUE
CROSS JOIN LATERAL (
    SELECT COUNT(*) AS known_cb_90d_cnt
    FROM chargeback_notices AS cn
    WHERE cn.user_id = a.user_id
      AND cn.purchase_at >= a.applied_at - INTERVAL '90 days'
      AND cn.purchase_at <= a.applied_at
      AND cn.bank_notified_at <= a.applied_at
) AS cb
ORDER BY a.app_id;

-- TASK 08-12
WITH ranked_cdc AS (
    SELECT
        sub_id,
        plan_code,
        mrr_usd,
        op,
        ROW_NUMBER() OVER (
            PARTITION BY sub_id
            ORDER BY event_ts DESC, cdc_lsn DESC
        ) AS rn
    FROM stg_subscriptions_cdc
),
active_subs AS (
    SELECT
        sub_id,
        plan_code,
        mrr_usd
    FROM ranked_cdc
    WHERE rn = 1
      AND op <> 'D'
)
SELECT
    p.plan_code,
    p.plan_name,
    COUNT(a.sub_id) AS active_subs_cnt,
    COALESCE(SUM(a.mrr_usd), 0.00) AS active_mrr_usd
FROM billing_plans AS p
LEFT JOIN active_subs AS a
    ON a.plan_code = p.plan_code
GROUP BY p.plan_code, p.plan_name
ORDER BY active_mrr_usd DESC, p.plan_code ASC;
