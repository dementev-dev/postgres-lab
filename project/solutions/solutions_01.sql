-- TASK 01-01
SELECT
    v.vm_id,
    v.hostname,
    COUNT(a.alert_id) AS critical_cnt,
    MAX(a.fired_at) AS last_critical_ts
FROM vm_instances AS v
LEFT JOIN vm_alerts AS a
    ON a.vm_id = v.vm_id
   AND a.severity = 'critical'
   AND a.fired_at >= TIMESTAMP '2026-11-10 00:00:00'
   AND a.fired_at < TIMESTAMP '2026-11-11 00:00:00'
WHERE v.state = 'running'
GROUP BY v.vm_id, v.hostname
ORDER BY critical_cnt DESC, v.vm_id ASC;

-- TASK 01-02
SELECT
    m.parcel_code,
    m.route_zone,
    m.weight_kg
FROM courier_manifest AS m
WHERE NOT EXISTS (
    SELECT 1
    FROM hub_scans AS s
    WHERE s.parcel_code = m.parcel_code
)
ORDER BY m.weight_kg DESC, m.parcel_code ASC;

-- TASK 01-03
SELECT
    c.promo_code,
    c.discount_pct AS crm_discount,
    b.discount_pct AS bill_discount,
    c.max_uses AS crm_max_uses,
    b.max_uses AS bill_max_uses,
    c.min_basket AS crm_min_basket,
    b.min_basket AS bill_min_basket
FROM crm_promos AS c
JOIN billing_promos AS b
    ON b.promo_code = c.promo_code
WHERE c.discount_pct IS DISTINCT FROM b.discount_pct
   OR c.max_uses IS DISTINCT FROM b.max_uses
   OR c.min_basket IS DISTINCT FROM b.min_basket
ORDER BY c.promo_code ASC;

-- TASK 01-04
WITH spend_by_campaign AS (
    SELECT
        campaign_id,
        SUM(spent_amount) AS campaign_spent
    FROM ad_daily_spend
    GROUP BY campaign_id
)
SELECT
    c.channel,
    COUNT(*) AS campaigns_cnt,
    SUM(c.planned_budget) AS planned_total,
    COALESCE(SUM(s.campaign_spent), 0) AS spent_total,
    SUM(c.planned_budget) - COALESCE(SUM(s.campaign_spent), 0) AS budget_left
FROM ad_campaigns AS c
LEFT JOIN spend_by_campaign AS s
    ON s.campaign_id = c.campaign_id
GROUP BY c.channel
ORDER BY planned_total DESC, c.channel ASC;

-- TASK 01-05
WITH items_agg AS (
    SELECT
        invoice_id,
        SUM(qty::BIGINT * unit_cost) AS items_total
    FROM supply_items
    GROUP BY invoice_id
),
payments_agg AS (
    SELECT
        invoice_id,
        SUM(amount) AS paid_total
    FROM supply_payments
    WHERE pay_status = 'paid'
    GROUP BY invoice_id
)
SELECT
    i.invoice_id,
    i.vendor_name,
    COALESCE(it.items_total, 0) AS items_total,
    COALESCE(p.paid_total, 0) AS paid_total,
    COALESCE(it.items_total, 0) - COALESCE(p.paid_total, 0) AS balance_due
FROM supply_invoices AS i
LEFT JOIN items_agg AS it
    ON it.invoice_id = i.invoice_id
LEFT JOIN payments_agg AS p
    ON p.invoice_id = i.invoice_id
WHERE COALESCE(it.items_total, 0) <> COALESCE(p.paid_total, 0)
ORDER BY balance_due DESC, i.invoice_id ASC;

-- TASK 01-06
WITH stg_dedup AS (
    SELECT DISTINCT
        rrn_code,
        amount
    FROM stg_acquiring
)
SELECT
    COALESCE(s.rrn_code, o.rrn_code) AS rrn_code,
    s.amount AS stg_amount,
    o.amount AS ods_amount,
    CASE
        WHEN o.rrn_code IS NULL THEN 'missing_in_ods'
        WHEN s.rrn_code IS NULL THEN 'extra_in_ods'
        ELSE 'amount_mismatch'
    END AS diff_type
FROM stg_dedup AS s
FULL OUTER JOIN ods_acquiring AS o
    ON o.rrn_code = s.rrn_code
WHERE s.rrn_code IS NULL
   OR o.rrn_code IS NULL
   OR s.amount <> o.amount
ORDER BY rrn_code ASC;

-- TASK 01-07
SELECT
    f.leg_id AS first_leg_id,
    s.leg_id AS second_leg_id,
    f.from_hub || ' -> ' || f.to_hub || ' -> ' || s.to_hub AS route,
    TRUNC(EXTRACT(EPOCH FROM (s.dep_ts - f.arr_ts)) / 60)::INT AS layover_minutes
FROM linehaul_legs AS f
JOIN linehaul_legs AS s
    ON s.from_hub = f.to_hub
   AND s.to_hub <> f.from_hub
   AND s.dep_ts >= f.arr_ts + INTERVAL '1 hour'
   AND s.dep_ts <= f.arr_ts + INTERVAL '4 hours'
ORDER BY layover_minutes ASC, first_leg_id ASC, second_leg_id ASC;

-- TASK 01-08
SELECT
    b.branch_id,
    b.city,
    m.month_start,
    COUNT(c.contract_id) AS contracts_cnt,
    COALESCE(SUM(c.contract_sum), 0) AS revenue_sum
FROM branches AS b
CROSS JOIN report_months AS m
LEFT JOIN b2b_contracts AS c
    ON c.branch_id = b.branch_id
   AND DATE_TRUNC('month', c.signed_date)::DATE = m.month_start
WHERE b.is_open = TRUE
GROUP BY b.branch_id, b.city, m.month_start
ORDER BY b.branch_id ASC, m.month_start ASC;

-- TASK 01-09
WITH mandatory_total AS (
    SELECT COUNT(*) AS req_cnt
    FROM dq_rules
    WHERE is_mandatory = TRUE
)
SELECT
    m.mart_id,
    m.mart_name,
    COUNT(DISTINCT r.rule_id) AS passed_rules_cnt
FROM dwh_marts AS m
CROSS JOIN mandatory_total AS mt
LEFT JOIN dq_check_runs AS c
    ON c.mart_id = m.mart_id
   AND c.run_date = DATE '2026-11-15'
   AND c.passed = TRUE
LEFT JOIN dq_rules AS r
    ON r.rule_id = c.rule_id
GROUP BY m.mart_id, m.mart_name, mt.req_cnt
HAVING COUNT(DISTINCT r.rule_id) FILTER (WHERE r.is_mandatory = TRUE) = mt.req_cnt
ORDER BY passed_rules_cnt DESC, m.mart_id ASC;

-- TASK 01-10
WITH inbound_agg AS (
    SELECT
        sku_id,
        SUM(qty) AS in_qty
    FROM inbound_receipts
    GROUP BY sku_id
),
outbound_agg AS (
    SELECT
        sku_id,
        SUM(qty) AS out_qty
    FROM outbound_picks
    WHERE pick_status = 'picked'
    GROUP BY sku_id
),
stock_calc AS (
    SELECT
        s.sku_id,
        s.sku_name,
        COALESCE(i.in_qty, 0) - COALESCE(o.out_qty, 0) AS book_qty
    FROM sku_catalog AS s
    LEFT JOIN inbound_agg AS i
        ON i.sku_id = s.sku_id
    LEFT JOIN outbound_agg AS o
        ON o.sku_id = s.sku_id
)
SELECT
    sc.sku_id,
    sc.sku_name,
    sc.book_qty,
    sa.counted_qty,
    sa.counted_qty - sc.book_qty AS discrepancy
FROM stock_calc AS sc
LEFT JOIN shelf_audit AS sa
    ON sa.sku_id = sc.sku_id
WHERE sa.counted_qty IS DISTINCT FROM sc.book_qty
ORDER BY sc.sku_id ASC;

-- TASK 01-11
WITH charges_agg AS (
    SELECT
        sub_id,
        COALESCE(SUM(amount) FILTER (WHERE charge_kind = 'capture'), 0)
        - COALESCE(SUM(amount) FILTER (WHERE charge_kind = 'refund'), 0) AS net_paid
    FROM gateway_charges
    GROUP BY sub_id
)
SELECT
    s.sub_id,
    s.user_email,
    s.plan_price,
    COALESCE(c.net_paid, 0) AS net_paid,
    s.plan_price - COALESCE(c.net_paid, 0) AS shortfall
FROM user_subscriptions AS s
LEFT JOIN charges_agg AS c
    ON c.sub_id = s.sub_id
WHERE EXISTS (
    SELECT 1
    FROM access_grants AS g
    WHERE g.sub_id = s.sub_id
      AND g.revoked_at IS NULL
)
  AND COALESCE(c.net_paid, 0) < s.plan_price
ORDER BY shortfall DESC, s.sub_id ASC;

-- TASK 01-12
WITH broker_agg AS (
    SELECT
        batch_id,
        SUM(accepted_rows) AS accepted_rows
    FROM broker_offsets
    GROUP BY batch_id
),
sink_agg AS (
    SELECT
        batch_id,
        SUM(written_rows) AS written_rows
    FROM sink_commits
    WHERE commit_state = 'committed'
    GROUP BY batch_id
),
audit AS (
    SELECT
        p.batch_id,
        p.topic_name,
        p.produced_rows,
        COALESCE(b.accepted_rows, 0) AS accepted_rows,
        COALESCE(s.written_rows, 0) AS written_rows
    FROM producer_batches AS p
    LEFT JOIN broker_agg AS b
        ON b.batch_id = p.batch_id
    LEFT JOIN sink_agg AS s
        ON s.batch_id = p.batch_id
)
SELECT
    batch_id,
    topic_name,
    produced_rows,
    accepted_rows,
    written_rows,
    CASE
        WHEN accepted_rows <> produced_rows THEN 'broker_loss'
        ELSE 'sink_loss'
    END AS failure_stage
FROM audit
WHERE accepted_rows <> produced_rows
   OR written_rows <> accepted_rows
ORDER BY batch_id ASC;
