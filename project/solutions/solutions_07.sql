-- Эталонные решения модуля 07 (Опорные сетки, часовые пояса и распаковка JSONB)

-- TASK 07-01
WITH hour_grid AS (
    SELECT gs::TIMESTAMP AS hour_slot
    FROM generate_series(
        TIMESTAMP '2026-04-10 00:00:00',
        TIMESTAMP '2026-04-10 03:00:00',
        INTERVAL '1 hour'
    ) AS gs
),
hourly_server_errors AS (
    SELECT
        l.endpoint_id,
        DATE_TRUNC('hour', l.occurred_at) AS hour_slot,
        COUNT(*) AS server_errors_cnt,
        MAX(l.latency_ms) AS max_error_latency_ms
    FROM gateway_error_log AS l
    WHERE l.occurred_at >= TIMESTAMP '2026-04-10 00:00:00'
      AND l.occurred_at <  TIMESTAMP '2026-04-10 04:00:00'
      AND l.http_status >= 500
    GROUP BY l.endpoint_id, DATE_TRUNC('hour', l.occurred_at)
)
SELECT
    e.route_path,
    g.hour_slot,
    COALESCE(h.server_errors_cnt, 0) AS server_errors_cnt,
    COALESCE(h.max_error_latency_ms, 0) AS max_error_latency_ms
FROM monitored_endpoints AS e
CROSS JOIN hour_grid AS g
LEFT JOIN hourly_server_errors AS h
    ON h.endpoint_id = e.endpoint_id
   AND h.hour_slot = g.hour_slot
ORDER BY e.route_path, g.hour_slot;

-- TASK 07-02
SELECT
    c.cinema_title,
    (o.processed_at AT TIME ZONE c.tz_name)::DATE AS local_day,
    COUNT(*) FILTER (WHERE o.op_type = 'SALE') AS sold_tickets_cnt,
    COUNT(*) FILTER (WHERE o.op_type = 'REFUND') AS refunds_cnt,
    SUM(
        CASE
            WHEN o.op_type = 'SALE' THEN o.amount_rub
            ELSE -o.amount_rub
        END
    ) AS net_revenue_rub
FROM boxoffice_ops AS o
JOIN cinemas AS c
    ON c.cinema_id = o.cinema_id
GROUP BY
    c.cinema_id,
    c.cinema_title,
    (o.processed_at AT TIME ZONE c.tz_name)::DATE
ORDER BY local_day, c.cinema_id;

-- TASK 07-03
SELECT
    w.webhook_id,
    w.raw_event ->> 'tx_id' AS tx_id,
    w.raw_event #>> '{payment,status}' AS payment_status,
    COALESCE(
        NULLIF(w.raw_event #>> '{card,issuer_country}', ''),
        'UNKNOWN'
    ) AS issuer_country,
    ((w.raw_event #>> '{payment,amount_minor}')::NUMERIC / 100)::NUMERIC(12, 2) AS amount_rub
FROM stg_acquiring_webhooks AS w
WHERE w.raw_event #>> '{payment,status}' IN ('captured', 'declined')
ORDER BY w.webhook_id;

-- TASK 07-04
SELECT
    r.receipt_id,
    r.store_code,
    COUNT(item.val) AS lines_cnt,
    r.header_paid,
    COALESCE(
        SUM(
            (item.val ->> 'qty')::INT
            * (item.val ->> 'unit_price')::NUMERIC(10, 2)
        ),
        0.00
    )::NUMERIC(10, 2) AS lines_total,
    (
        r.header_paid
        - COALESCE(
            SUM(
                (item.val ->> 'qty')::INT
                * (item.val ->> 'unit_price')::NUMERIC(10, 2)
            ),
            0.00
        )
    )::NUMERIC(10, 2) AS diff_amount
FROM stg_pos_receipts AS r
LEFT JOIN LATERAL jsonb_array_elements(r.receipt_json -> 'lines') AS item(val)
    ON TRUE
GROUP BY r.receipt_id, r.store_code, r.header_paid
ORDER BY r.receipt_id;

-- TASK 07-05
WITH calendar AS (
    SELECT gs::DATE AS report_day
    FROM generate_series(
        DATE '2026-03-11',
        DATE '2026-03-15',
        INTERVAL '1 day'
    ) AS gs
)
SELECT
    h.hub_code,
    cal.report_day,
    COUNT(c.contract_id) AS active_contracts_cnt,
    COALESCE(SUM(c.booked_seats), 0) AS occupied_seats,
    COALESCE(
        ROUND(
            COALESCE(SUM(c.booked_seats), 0) * 100.0
            / NULLIF(h.capacity_seats, 0),
            1
        ),
        0.0
    ) AS utilization_pct
FROM coworking_hubs AS h
CROSS JOIN calendar AS cal
LEFT JOIN resident_contracts AS c
    ON c.hub_id = h.hub_id
   AND c.contract_state = 'ACTIVE'
   AND c.valid_from <= cal.report_day
   AND (c.valid_to IS NULL OR c.valid_to >= cal.report_day)
GROUP BY h.hub_id, h.hub_code, h.capacity_seats, cal.report_day
ORDER BY h.hub_code, cal.report_day;

-- TASK 07-06
WITH shift_grid AS (
    SELECT
        v.venue_id,
        v.venue_name,
        gs::DATE AS shift_date,
        (
            (gs::DATE + make_interval(hours => v.rollover_hour))
            AT TIME ZONE v.tz_name
        ) AS shift_start_utc,
        (
            ((gs::DATE + 1) + make_interval(hours => v.rollover_hour))
            AT TIME ZONE v.tz_name
        ) AS shift_end_utc
    FROM hospitality_venues AS v
    CROSS JOIN generate_series(
        DATE '2026-06-05',
        DATE '2026-06-06',
        INTERVAL '1 day'
    ) AS gs
)
SELECT
    g.venue_id,
    g.venue_name,
    g.shift_date,
    COUNT(c.check_id) AS paid_checks_cnt,
    COALESCE(SUM(c.bill_amount), 0.00)::NUMERIC(10, 2) AS bill_revenue,
    COALESCE(SUM(c.tips_amount), 0.00)::NUMERIC(10, 2) AS tips_total
FROM shift_grid AS g
LEFT JOIN venue_checks AS c
    ON c.venue_id = g.venue_id
   AND c.check_status = 'PAID'
   AND c.closed_at >= g.shift_start_utc
   AND c.closed_at < g.shift_end_utc
GROUP BY g.venue_id, g.venue_name, g.shift_date
ORDER BY g.venue_id, g.shift_date;

-- TASK 07-07
WITH unpacked AS (
    SELECT
        b.kafka_offset,
        r.elem ->> 'meter_id' AS meter_id,
        r.elem ->> 'slot_hour' AS slot_hour,
        CASE
            WHEN (r.elem ->> 'volume_m3') ~ '^[0-9]+(\.[0-9]+)?$'
                THEN (r.elem ->> 'volume_m3')::NUMERIC(12, 2)
        END AS clean_volume_m3
    FROM stg_meter_kafka_batches AS b
    CROSS JOIN LATERAL jsonb_array_elements(b.batch_json -> 'readings') AS r(elem)
),
ranked AS (
    SELECT
        u.meter_id,
        u.clean_volume_m3,
        CASE
            WHEN u.clean_volume_m3 IS NOT NULL THEN
                ROW_NUMBER() OVER (
                    PARTITION BY u.meter_id, u.slot_hour, (u.clean_volume_m3 IS NOT NULL)
                    ORDER BY u.kafka_offset DESC
                )
        END AS valid_rn
    FROM unpacked AS u
)
SELECT
    r.meter_id,
    COUNT(*) FILTER (WHERE r.valid_rn = 1) AS accepted_slots_cnt,
    COUNT(*) FILTER (WHERE r.clean_volume_m3 IS NULL) AS quarantined_rows_cnt,
    COALESCE(
        SUM(r.clean_volume_m3) FILTER (WHERE r.valid_rn = 1),
        0.00
    )::NUMERIC(12, 2) AS total_volume_m3
FROM ranked AS r
GROUP BY r.meter_id
ORDER BY r.meter_id;

-- TASK 07-08
WITH opening_balance AS (
    SELECT DISTINCT ON (s.warehouse_code, s.sku)
        s.warehouse_code,
        s.sku,
        s.closing_qty
    FROM tracked_sku_matrix AS m
    JOIN wms_closing_snapshots AS s
        ON s.warehouse_code = m.warehouse_code
       AND s.sku = m.sku
    WHERE s.snap_date < DATE '2026-02-10'
    ORDER BY s.warehouse_code, s.sku, s.snap_date DESC
),
daily_grid AS (
    SELECT
        m.warehouse_code,
        m.sku,
        g.d::DATE AS report_date,
        (s.snap_date IS NOT NULL) AS is_movement_day,
        CASE
            WHEN s.snap_date IS NOT NULL THEN s.closing_qty
            WHEN g.d::DATE = DATE '2026-02-10' THEN COALESCE(ob.closing_qty, 0)
        END AS anchor_qty
    FROM tracked_sku_matrix AS m
    CROSS JOIN generate_series(
        TIMESTAMP '2026-02-10',
        TIMESTAMP '2026-02-14',
        INTERVAL '1 day'
    ) AS g(d)
    LEFT JOIN opening_balance AS ob
        ON ob.warehouse_code = m.warehouse_code
       AND ob.sku = m.sku
    LEFT JOIN wms_closing_snapshots AS s
        ON s.warehouse_code = m.warehouse_code
       AND s.sku = m.sku
       AND s.snap_date = g.d::DATE
),
grouped_grid AS (
    SELECT
        dg.warehouse_code,
        dg.sku,
        dg.report_date,
        dg.is_movement_day,
        dg.anchor_qty,
        COUNT(dg.anchor_qty) OVER (
            PARTITION BY dg.warehouse_code, dg.sku
            ORDER BY dg.report_date
        ) AS locf_grp
    FROM daily_grid AS dg
)
SELECT
    gg.warehouse_code,
    gg.sku,
    gg.report_date,
    MAX(gg.anchor_qty) OVER (
        PARTITION BY gg.warehouse_code, gg.sku, gg.locf_grp
    ) AS eod_qty,
    gg.is_movement_day
FROM grouped_grid AS gg
ORDER BY gg.warehouse_code, gg.sku, gg.report_date;

-- TASK 07-09
WITH ticket_local AS (
    SELECT
        t.ticket_id,
        t.center_code,
        t.sla_limit_min,
        t.opened_at AT TIME ZONE c.tz_name AS opened_local,
        t.first_response_at AT TIME ZONE c.tz_name AS response_local
    FROM support_tickets AS t
    JOIN support_centers AS c
        ON c.center_code = t.center_code
),
ticket_days AS (
    SELECT
        tl.ticket_id,
        tl.center_code,
        tl.sla_limit_min,
        GREATEST(tl.opened_local, g.day_ts + INTERVAL '9 hours') AS seg_start,
        LEAST(tl.response_local, g.day_ts + INTERVAL '18 hours') AS seg_end,
        (
            EXTRACT(ISODOW FROM g.day_ts) BETWEEN 1 AND 5
            AND h.holiday_date IS NULL
        ) AS is_workday
    FROM ticket_local AS tl
    CROSS JOIN LATERAL generate_series(
        DATE_TRUNC('day', tl.opened_local),
        DATE_TRUNC('day', tl.response_local),
        INTERVAL '1 day'
    ) AS g(day_ts)
    LEFT JOIN center_holidays AS h
        ON h.center_code = tl.center_code
       AND h.holiday_date = g.day_ts::DATE
),
ticket_agg AS (
    SELECT
        td.ticket_id,
        td.center_code,
        td.sla_limit_min,
        COALESCE(
            SUM(
                (EXTRACT(EPOCH FROM (td.seg_end - td.seg_start)) / 60)::INT
            ) FILTER (
                WHERE td.is_workday AND td.seg_end > td.seg_start
            ),
            0
        )::INT AS business_minutes
    FROM ticket_days AS td
    GROUP BY td.ticket_id, td.center_code, td.sla_limit_min
)
SELECT
    ta.ticket_id,
    ta.center_code,
    ta.business_minutes,
    ta.sla_limit_min,
    (ta.business_minutes > ta.sla_limit_min) AS sla_breached
FROM ticket_agg AS ta
ORDER BY ta.ticket_id;

-- TASK 07-10
WITH orders AS (
    SELECT DISTINCT e.order_id
    FROM stg_cart_events AS e
),
item_events AS (
    SELECT
        e.order_id,
        e.event_ts,
        e.event_id,
        it.item ->> 'sku' AS sku,
        (it.item ->> 'qty')::INT AS qty,
        (it.item ->> 'unit_price')::NUMERIC(12, 2) AS unit_price
    FROM stg_cart_events AS e
    CROSS JOIN LATERAL jsonb_array_elements(
        CASE
            WHEN jsonb_typeof(e.payload -> 'items') = 'array'
                THEN e.payload -> 'items'
            ELSE '[]'::JSONB
        END
    ) AS it(item)
    WHERE e.event_kind = 'CART_CREATED'

    UNION ALL

    SELECT
        e.order_id,
        e.event_ts,
        e.event_id,
        e.payload ->> 'sku' AS sku,
        CASE
            WHEN e.event_kind = 'ITEM_REMOVED' THEN 0
            ELSE (e.payload ->> 'qty')::INT
        END AS qty,
        CASE
            WHEN e.event_kind = 'ITEM_REMOVED' THEN 0.00::NUMERIC(12, 2)
            ELSE (e.payload ->> 'unit_price')::NUMERIC(12, 2)
        END AS unit_price
    FROM stg_cart_events AS e
    WHERE e.event_kind IN ('ITEM_UPSERTED', 'ITEM_REMOVED')
),
latest_sku_state AS (
    SELECT
        ie.order_id,
        ie.sku,
        ie.qty,
        ie.unit_price,
        ROW_NUMBER() OVER (
            PARTITION BY ie.order_id, ie.sku
            ORDER BY ie.event_ts DESC, ie.event_id DESC
        ) AS rn
    FROM item_events AS ie
)
SELECT
    o.order_id,
    COUNT(s.sku) AS active_skus_cnt,
    COALESCE(SUM(s.qty), 0) AS total_units_qty,
    COALESCE(SUM(s.qty * s.unit_price), 0.00)::NUMERIC(12, 2) AS final_cart_amount
FROM orders AS o
LEFT JOIN latest_sku_state AS s
    ON s.order_id = o.order_id
   AND s.rn = 1
   AND s.qty > 0
GROUP BY o.order_id
ORDER BY o.order_id;

-- TASK 07-11
WITH account_days AS (
    SELECT
        a.account_id,
        a.account_name,
        (DATE '2026-04-10' + offs.n) AS local_billing_day,
        ((DATE '2026-04-10' + offs.n)::TIMESTAMP AT TIME ZONE a.billing_tz) AS day_start_ts,
        ((DATE '2026-04-10' + offs.n + 1)::TIMESTAMP AT TIME ZONE a.billing_tz) AS day_end_ts
    FROM cloud_accounts AS a
    CROSS JOIN generate_series(0, 2) AS offs(n)
),
sessions_norm AS (
    SELECT
        s.account_id,
        s.started_at,
        COALESCE(s.stopped_at, TIMESTAMPTZ '2026-04-13 12:00:00+00') AS effective_stop_ts,
        s.hourly_rate_usd
    FROM gpu_sessions AS s
)
SELECT
    g.account_id,
    g.account_name,
    g.local_billing_day,
    ROUND(
        COALESCE(
            SUM(
                EXTRACT(
                    EPOCH FROM (
                        LEAST(sn.effective_stop_ts, g.day_end_ts)
                        - GREATEST(sn.started_at, g.day_start_ts)
                    )
                ) / 3600.0
            ) FILTER (WHERE sn.account_id IS NOT NULL),
            0
        ),
        2
    )::NUMERIC(10, 2) AS gpu_hours,
    ROUND(
        COALESCE(
            SUM(
                (
                    EXTRACT(
                        EPOCH FROM (
                            LEAST(sn.effective_stop_ts, g.day_end_ts)
                            - GREATEST(sn.started_at, g.day_start_ts)
                        )
                    ) / 3600.0
                ) * sn.hourly_rate_usd
            ) FILTER (WHERE sn.account_id IS NOT NULL),
            0
        ),
        2
    )::NUMERIC(12, 2) AS daily_charge_usd
FROM account_days AS g
LEFT JOIN sessions_norm AS sn
    ON sn.account_id = g.account_id
   AND sn.effective_stop_ts > sn.started_at
   AND sn.started_at < g.day_end_ts
   AND sn.effective_stop_ts > g.day_start_ts
GROUP BY
    g.account_id,
    g.account_name,
    g.local_billing_day
ORDER BY
    g.account_id,
    g.local_billing_day;

-- TASK 07-12
WITH valid_cdc AS (
    SELECT
        w.seq_id,
        w.lsn,
        w.envelope ->> 'op' AS op,
        w.envelope -> 'before' AS before_obj,
        w.envelope -> 'after' AS after_obj,
        ROW_NUMBER() OVER (
            PARTITION BY w.lsn
            ORDER BY w.seq_id
        ) AS lsn_rn
    FROM stg_debezium_wallets AS w
    WHERE w.envelope IS NOT NULL
),
parsed_events AS (
    SELECT
        COALESCE(
            (v.after_obj ->> 'wallet_id')::INT,
            (v.before_obj ->> 'wallet_id')::INT
        ) AS wallet_id,
        v.lsn,
        v.op,
        CASE
            WHEN v.op IN ('r', 'c') THEN (v.after_obj ->> 'balance_cents')::BIGINT
            WHEN v.op = 'u' THEN
                (v.after_obj ->> 'balance_cents')::BIGINT
                - (v.before_obj ->> 'balance_cents')::BIGINT
            WHEN v.op = 'd' THEN -(v.before_obj ->> 'balance_cents')::BIGINT
        END AS delta_cents,
        CASE
            WHEN v.op = 'd' THEN 'DELETED'
            ELSE v.after_obj ->> 'state'
        END AS event_state
    FROM valid_cdc AS v
    WHERE v.lsn_rn = 1
),
ranked_wallet_events AS (
    SELECT
        pe.wallet_id,
        pe.lsn,
        pe.op,
        pe.delta_cents,
        pe.event_state,
        ROW_NUMBER() OVER (
            PARTITION BY pe.wallet_id
            ORDER BY pe.lsn DESC
        ) AS latest_rn
    FROM parsed_events AS pe
)
SELECT
    r.wallet_id,
    COUNT(*) AS cdc_events_cnt,
    COUNT(*) FILTER (
        WHERE r.op = 'u' AND ABS(r.delta_cents) >= 100000
    ) AS large_jumps_cnt,
    ROUND(SUM(r.delta_cents) / 100.0, 2)::NUMERIC(12, 2) AS net_flow_usd,
    MAX(r.event_state) FILTER (WHERE r.latest_rn = 1) AS latest_state
FROM ranked_wallet_events AS r
GROUP BY r.wallet_id
ORDER BY r.wallet_id;
