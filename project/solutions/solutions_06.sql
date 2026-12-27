-- TASK 06-01
SELECT
    COALESCE(d.dept_code, 'UNASSIGNED') AS dept_code,
    COUNT(*) AS payouts_cnt,
    SUM(p.bonus_rub) AS total_bonus_rub
FROM fact_bonus_payouts AS p
LEFT JOIN dim_employee_dept_scd2 AS d
    ON d.employee_id = p.employee_id
   AND p.payout_date >= d.valid_from
   AND (d.valid_to IS NULL OR p.payout_date < d.valid_to)
GROUP BY COALESCE(d.dept_code, 'UNASSIGNED')
ORDER BY total_bonus_rub DESC, dept_code ASC;

-- TASK 06-02
WITH marked AS (
    SELECT
        account_id,
        changed_at,
        plan_code,
        monthly_fee_usd,
        LAG(plan_code) OVER w AS prev_plan_code,
        LAG(monthly_fee_usd) OVER w AS prev_fee_usd
    FROM raw_plan_changelog
    WINDOW w AS (PARTITION BY account_id ORDER BY changed_at)
),
version_starts AS (
    SELECT
        account_id,
        changed_at AS valid_from,
        plan_code,
        monthly_fee_usd
    FROM marked
    WHERE prev_plan_code IS NULL
       OR plan_code <> prev_plan_code
       OR monthly_fee_usd <> prev_fee_usd
)
SELECT
    account_id,
    ROW_NUMBER() OVER w AS version_num,
    plan_code,
    monthly_fee_usd,
    valid_from,
    LEAD(valid_from) OVER w AS valid_to,
    (LEAD(valid_from) OVER w IS NULL) AS is_current
FROM version_starts
WINDOW w AS (PARTITION BY account_id ORDER BY valid_from)
ORDER BY account_id, version_num;

-- TASK 06-03
SELECT
    m.snapshot_date,
    COUNT(l.version_id) AS open_loans_cnt,
    COUNT(l.version_id) FILTER (
        WHERE l.loan_status = 'OVERDUE'
    ) AS overdue_loans_cnt,
    COALESCE(SUM(l.principal_rub), 0) AS portfolio_rub
FROM report_month_ends AS m
LEFT JOIN loan_portfolio_scd2 AS l
    ON l.valid_from <= m.snapshot_date
   AND (l.valid_to IS NULL OR m.snapshot_date < l.valid_to)
   AND l.loan_status IN ('ACTIVE', 'OVERDUE')
GROUP BY m.snapshot_date
ORDER BY m.snapshot_date;

-- TASK 06-04
SELECT
    d.decl_id,
    d.currency_code,
    d.declared_at,
    d.declared_amount,
    r.rate_rub AS applied_rate,
    ROUND(d.declared_amount * r.rate_rub, 2) AS amount_rub
FROM customs_declarations AS d
LEFT JOIN LATERAL (
    SELECT f.rate_rub
    FROM fx_published_rates AS f
    WHERE f.currency_code = d.currency_code
      AND f.published_at <= d.declared_at
    ORDER BY f.published_at DESC
    LIMIT 1
) AS r ON TRUE
ORDER BY d.decl_id;


-- TASK 06-05
WITH ordered_versions AS (
    SELECT
        merchant_id,
        valid_from,
        valid_to,
        MAX(COALESCE(valid_to, 'infinity'::DATE)) OVER (
            PARTITION BY merchant_id
            ORDER BY valid_from, COALESCE(valid_to, 'infinity'::DATE), sk_id
            ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
        ) AS prev_max_to
    FROM dds_merchant_commission_scd2
),
merchant_audit AS (
    SELECT
        merchant_id,
        COUNT(*) AS versions_cnt,
        COALESCE(BOOL_OR(valid_from < prev_max_to), FALSE) AS has_overlap,
        COALESCE(BOOL_OR(valid_from > prev_max_to), FALSE) AS has_gap,
        COUNT(*) FILTER (WHERE valid_to IS NULL) > 1 AS multiple_open
    FROM ordered_versions
    GROUP BY merchant_id
)
SELECT
    merchant_id,
    versions_cnt,
    has_overlap,
    has_gap,
    multiple_open
FROM merchant_audit
WHERE has_overlap OR has_gap
ORDER BY merchant_id;

-- TASK 06-06
SELECT
    t.client_id,
    t.tier_code,
    m.manager_login,
    GREATEST(t.valid_from, m.valid_from) AS effective_from,
    NULLIF(
        LEAST(
            COALESCE(t.valid_to, 'infinity'::DATE),
            COALESCE(m.valid_to, 'infinity'::DATE)
        ),
        'infinity'::DATE
    ) AS effective_to
FROM client_tier_scd2 AS t
JOIN client_manager_scd2 AS m
    ON m.client_id = t.client_id
   AND GREATEST(t.valid_from, m.valid_from)
       < LEAST(
           COALESCE(t.valid_to, 'infinity'::DATE),
           COALESCE(m.valid_to, 'infinity'::DATE)
       )
ORDER BY t.client_id, effective_from;

-- TASK 06-07
WITH base_intervals AS (
    SELECT
        sku_id,
        base_price,
        changed_at AS valid_from,
        LEAD(changed_at) OVER (
            PARTITION BY sku_id
            ORDER BY changed_at
        ) AS valid_to
    FROM base_price_changes
),
priced_lines AS (
    SELECT
        ol.line_id,
        ol.sku_id,
        ol.ordered_at,
        ol.qty,
        bi.base_price,
        LEAST(bi.base_price, MIN(pw.promo_price)) AS applied_price
    FROM order_lines AS ol
    JOIN base_intervals AS bi
        ON bi.sku_id = ol.sku_id
       AND bi.valid_from <= ol.ordered_at
       AND (bi.valid_to IS NULL OR ol.ordered_at < bi.valid_to)
    LEFT JOIN promo_price_windows AS pw
        ON pw.sku_id = ol.sku_id
       AND pw.starts_at <= ol.ordered_at
       AND ol.ordered_at < pw.ends_at
    GROUP BY
        ol.line_id,
        ol.sku_id,
        ol.ordered_at,
        ol.qty,
        bi.base_price
)
SELECT
    line_id,
    sku_id,
    ordered_at,
    base_price,
    applied_price,
    CASE
        WHEN applied_price < base_price THEN 'PROMO'
        ELSE 'BASE'
    END AS price_source,
    qty * applied_price AS line_total
FROM priced_lines
ORDER BY line_id;

-- TASK 06-08
WITH firmware_intervals AS (
    SELECT
        terminal_id,
        CASE
            WHEN op_type = 'FACTORY_RESET' THEN 'v1.0.0-factory'
            ELSE firmware_ver
        END AS firmware_ver,
        logged_at AS valid_from,
        LEAD(logged_at) OVER (
            PARTITION BY terminal_id
            ORDER BY logged_at
        ) AS valid_to
    FROM terminal_firmware_log
),
attributed_crashes AS (
    SELECT
        c.crash_id,
        c.terminal_id,
        COALESCE(fi.firmware_ver, 'unknown') AS active_firmware
    FROM terminal_crashes AS c
    LEFT JOIN firmware_intervals AS fi
        ON fi.terminal_id = c.terminal_id
       AND fi.valid_from <= c.crashed_at
       AND (fi.valid_to IS NULL OR c.crashed_at < fi.valid_to)
)
SELECT
    active_firmware,
    COUNT(*) AS crashes_cnt,
    COUNT(DISTINCT terminal_id) AS terminals_cnt
FROM attributed_crashes
GROUP BY active_firmware
ORDER BY crashes_cnt DESC, active_firmware ASC;


-- TASK 06-09
WITH april_slices AS (
    SELECT
        t.tenant_id,
        t.sub_status,
        t.seats_cnt,
        t.daily_seat_usd,
        t.valid_from,
        LEAST(COALESCE(t.valid_to, DATE '2026-05-01'), DATE '2026-05-01')
            - GREATEST(t.valid_from, DATE '2026-04-01') AS days_in_april
    FROM tenant_subscription_scd2 AS t
    WHERE t.valid_from < DATE '2026-05-01'
      AND (t.valid_to IS NULL OR t.valid_to > DATE '2026-04-01')
)
SELECT
    s.tenant_id,
    COALESCE(SUM(s.days_in_april) FILTER (WHERE s.sub_status = 'ACTIVE'), 0) AS active_days,
    COALESCE(SUM(s.days_in_april) FILTER (WHERE s.sub_status = 'PAUSED'), 0) AS paused_days,
    COUNT(*) FILTER (WHERE s.valid_from > DATE '2026-04-01') AS mid_month_changes,
    COALESCE(
        SUM(s.days_in_april * s.seats_cnt * s.daily_seat_usd)
            FILTER (WHERE s.sub_status = 'ACTIVE'),
        0.00
    ) AS april_bill_usd
FROM april_slices AS s
GROUP BY s.tenant_id
ORDER BY s.tenant_id;

-- TASK 06-10
SELECT
    a.app_id,
    a.client_id,
    a.applied_at,
    g.income_band,
    b.report_period AS bureau_period,
    b.pti_pct
FROM loan_applications AS a
LEFT JOIN payroll_grade_scd2 AS g
    ON g.client_id = a.client_id
   AND g.valid_from <= a.applied_at
   AND (g.valid_to IS NULL OR a.applied_at < g.valid_to)
LEFT JOIN LATERAL (
    SELECT
        r.report_period,
        r.pti_pct
    FROM bureau_credit_reports AS r
    WHERE r.client_id = a.client_id
      AND r.ingested_at <= a.applied_at
    ORDER BY
        r.report_period DESC,
        r.ingested_at DESC,
        r.report_id DESC
    LIMIT 1
) AS b ON TRUE
ORDER BY a.app_id;


-- TASK 06-11
WITH step_flags AS (
    SELECT
        supplier_id,
        deferral_days,
        credit_limit_rub,
        rebate_tier,
        valid_from,
        valid_to,
        CASE
            WHEN valid_from = LAG(valid_to) OVER w
             AND deferral_days = LAG(deferral_days) OVER w
             AND credit_limit_rub = LAG(credit_limit_rub) OVER w
             AND rebate_tier IS NOT DISTINCT FROM LAG(rebate_tier) OVER w
            THEN 0
            ELSE 1
        END AS is_new_group
    FROM dds_supplier_terms_scd2
    WINDOW w AS (PARTITION BY supplier_id ORDER BY valid_from)
),
grouped AS (
    SELECT
        supplier_id,
        deferral_days,
        credit_limit_rub,
        rebate_tier,
        valid_from,
        valid_to,
        SUM(is_new_group) OVER (
            PARTITION BY supplier_id
            ORDER BY valid_from
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS grp_id
    FROM step_flags
)
SELECT
    supplier_id,
    deferral_days,
    credit_limit_rub,
    rebate_tier,
    MIN(valid_from) AS valid_from,
    CASE
        WHEN BOOL_OR(valid_to IS NULL) THEN NULL
        ELSE MAX(valid_to)
    END AS valid_to,
    COUNT(*) AS collapsed_cnt
FROM grouped
GROUP BY
    supplier_id,
    grp_id,
    deferral_days,
    credit_limit_rub,
    rebate_tier
ORDER BY supplier_id, valid_from;

-- TASK 06-12
WITH calculated AS (
    SELECT
        s.usage_id,
        s.subscriber_id,
        s.zone_code,
        s.session_ts,
        ROUND(s.megabytes * b.rate_per_mb_usd, 2) AS billed_usd,
        ROUND(s.megabytes * a.rate_per_mb_usd, 2) AS actual_usd
    FROM roaming_sessions AS s
    CROSS JOIN LATERAL (
        SELECT r.rate_per_mb_usd
        FROM roaming_rate_revisions AS r
        WHERE r.zone_code = s.zone_code
          AND r.effective_from <= s.session_ts
          AND r.registered_at <= s.session_ts
        ORDER BY r.effective_from DESC, r.registered_at DESC, r.rev_id DESC
        LIMIT 1
    ) AS b
    CROSS JOIN LATERAL (
        SELECT r.rate_per_mb_usd
        FROM roaming_rate_revisions AS r
        WHERE r.zone_code = s.zone_code
          AND r.effective_from <= s.session_ts
        ORDER BY r.effective_from DESC, r.registered_at DESC, r.rev_id DESC
        LIMIT 1
    ) AS a
)
SELECT
    usage_id,
    subscriber_id,
    zone_code,
    session_ts,
    billed_usd,
    actual_usd,
    actual_usd - billed_usd AS delta_usd
FROM calculated
WHERE actual_usd <> billed_usd
ORDER BY usage_id;
