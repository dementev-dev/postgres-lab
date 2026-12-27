-- TASK 05-01
WITH step_flags AS (
    SELECT
        user_id,
        event_id,
        event_ts,
        event_type,
        CASE
            WHEN LAG(event_ts) OVER (
                PARTITION BY user_id
                ORDER BY event_ts, event_id
            ) IS NULL THEN 1
            WHEN event_ts - LAG(event_ts) OVER (
                PARTITION BY user_id
                ORDER BY event_ts, event_id
            ) > INTERVAL '30 minutes' THEN 1
            ELSE 0
        END AS is_new_session
    FROM web_clickstream
),
sessionized AS (
    SELECT
        user_id,
        event_ts,
        event_type,
        SUM(is_new_session) OVER (
            PARTITION BY user_id
            ORDER BY event_ts, event_id
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS session_num
    FROM step_flags
)
SELECT
    user_id,
    session_num,
    MIN(event_ts) AS session_start,
    MAX(event_ts) AS session_end,
    COUNT(*) AS events_cnt,
    CAST(
        EXTRACT(EPOCH FROM (MAX(event_ts) - MIN(event_ts)))
        AS BIGINT
    ) AS duration_sec,
    BOOL_OR(event_type = 'CHECKOUT') AS reached_checkout
FROM sessionized
GROUP BY user_id, session_num
ORDER BY user_id, session_num;

-- TASK 05-02
WITH daily_stats AS (
    SELECT
        courier_id,
        CAST(delivered_at AS DATE) AS work_date,
        COUNT(*) AS day_deliveries,
        SUM(fee_rub) AS day_fee_rub
    FROM courier_deliveries
    GROUP BY courier_id, CAST(delivered_at AS DATE)
),
islands AS (
    SELECT
        courier_id,
        work_date,
        day_deliveries,
        day_fee_rub,
        work_date - CAST(
            ROW_NUMBER() OVER (
                PARTITION BY courier_id
                ORDER BY work_date
            ) AS INT
        ) AS island_grp
    FROM daily_stats
)
SELECT
    courier_id,
    MIN(work_date) AS streak_start,
    MAX(work_date) AS streak_end,
    COUNT(*) AS streak_days,
    CAST(SUM(day_deliveries) AS BIGINT) AS deliveries_cnt,
    CAST(SUM(day_fee_rub) AS BIGINT) AS total_fee_rub
FROM islands
GROUP BY courier_id, island_grp
HAVING COUNT(*) >= 3
ORDER BY courier_id, streak_start;

-- TASK 05-03
WITH numbered_samples AS (
    SELECT
        slot_name,
        sampled_at,
        retained_wal_mb,
        retained_wal_mb > warn_limit_mb AS is_breach,
        ROW_NUMBER() OVER (
            PARTITION BY slot_name
            ORDER BY sampled_at
        ) AS sample_seq
    FROM replication_slot_samples
),
breach_islands AS (
    SELECT
        slot_name,
        sampled_at,
        retained_wal_mb,
        sample_seq - ROW_NUMBER() OVER (
            PARTITION BY slot_name
            ORDER BY sampled_at
        ) AS episode_grp
    FROM numbered_samples
    WHERE is_breach
)
SELECT
    slot_name,
    MIN(sampled_at) AS episode_start,
    MAX(sampled_at) AS episode_end,
    COUNT(*) AS breach_samples_cnt,
    MAX(retained_wal_mb) AS peak_wal_mb
FROM breach_islands
GROUP BY slot_name, episode_grp
ORDER BY slot_name, episode_start;

-- TASK 05-04
WITH ordered_pairs AS (
    SELECT
        register_code,
        receipt_seq,
        LEAD(receipt_seq) OVER (
            PARTITION BY register_code
            ORDER BY receipt_seq
        ) AS next_seq
    FROM stg_fiscal_receipts
)
SELECT
    register_code,
    receipt_seq + 1 AS gap_from,
    next_seq - 1 AS gap_to,
    next_seq - receipt_seq - 1 AS missing_cnt
FROM ordered_pairs
WHERE next_seq > receipt_seq + 1
ORDER BY register_code, gap_from;


-- TASK 05-05
WITH step_flags AS (
    SELECT
        device_id,
        event_ts,
        utm_source,
        purchase_rub,
        CASE
            WHEN LAG(event_ts) OVER (
                     PARTITION BY device_id
                     ORDER BY event_ts
                 ) IS NULL
              OR event_ts - LAG(event_ts) OVER (
                     PARTITION BY device_id
                     ORDER BY event_ts
                 ) > INTERVAL '20 minutes'
              OR utm_source IS NOT NULL
            THEN 1
            ELSE 0
        END AS is_new_session
    FROM mobile_app_events
),
numbered AS (
    SELECT
        device_id,
        event_ts,
        utm_source,
        purchase_rub,
        is_new_session,
        SUM(is_new_session) OVER (
            PARTITION BY device_id
            ORDER BY event_ts
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS session_num
    FROM step_flags
)
SELECT
    device_id,
    session_num,
    COALESCE(
        MAX(utm_source) FILTER (WHERE is_new_session = 1),
        'organic'
    ) AS session_source,
    MIN(event_ts) AS session_start,
    MAX(event_ts) AS session_end,
    COUNT(*) AS events_cnt,
    SUM(purchase_rub) AS session_revenue_rub
FROM numbered
GROUP BY device_id, session_num
ORDER BY device_id, session_num;

-- TASK 05-06
WITH running_bounds AS (
    SELECT
        ticket_id,
        cluster_name,
        window_start,
        window_end,
        MAX(window_end) OVER (
            PARTITION BY cluster_name
            ORDER BY window_start, window_end, ticket_id
            ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
        ) AS prev_max_end
    FROM cluster_maintenance_windows
),
island_ids AS (
    SELECT
        cluster_name,
        window_start,
        window_end,
        SUM(
            CASE
                WHEN prev_max_end IS NULL
                  OR window_start > prev_max_end
                THEN 1
                ELSE 0
            END
        ) OVER (
            PARTITION BY cluster_name
            ORDER BY window_start, window_end, ticket_id
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS island_id
    FROM running_bounds
)
SELECT
    cluster_name,
    MIN(window_start) AS merged_start,
    MAX(window_end) AS merged_end,
    COUNT(*) AS tickets_cnt,
    (
        EXTRACT(
            EPOCH FROM (MAX(window_end) - MIN(window_start))
        ) / 60
    )::INT AS total_minutes
FROM island_ids
GROUP BY cluster_name, island_id
ORDER BY cluster_name, merged_start;

-- TASK 05-07
WITH clean_events AS (
    SELECT
        operator_id,
        status_ts,
        status_code,
        status_code IN ('READY', 'IN_CALL') AS is_duty
    FROM operator_status_log
    WHERE status_code <> 'WS_PING'
),
tagged AS (
    SELECT
        operator_id,
        status_ts,
        status_code,
        is_duty,
        LEAD(status_ts) OVER (
            PARTITION BY operator_id
            ORDER BY status_ts
        ) AS next_clean_ts,
        CASE
            WHEN is_duty
             AND NOT COALESCE(
                     LAG(is_duty) OVER (
                         PARTITION BY operator_id
                         ORDER BY status_ts
                     ),
                     false
                 )
            THEN 1
            ELSE 0
        END AS is_duty_start
    FROM clean_events
),
duty_islands AS (
    SELECT
        operator_id,
        status_ts,
        status_code,
        next_clean_ts,
        SUM(is_duty_start) OVER (
            PARTITION BY operator_id
            ORDER BY status_ts
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS island_num
    FROM tagged
    WHERE is_duty
),
aggregated AS (
    SELECT
        operator_id,
        MIN(status_ts) AS duty_start,
        CASE
            WHEN COUNT(*) = COUNT(next_clean_ts)
            THEN MAX(next_clean_ts)
        END AS duty_end,
        COUNT(*) FILTER (
            WHERE status_code = 'IN_CALL'
        ) AS calls_handled
    FROM duty_islands
    GROUP BY operator_id, island_num
)
SELECT
    operator_id,
    duty_start,
    duty_end,
    ROUND(
        EXTRACT(EPOCH FROM (duty_end - duty_start)) / 60.0,
        1
    ) AS duty_minutes,
    calls_handled
FROM aggregated
ORDER BY operator_id, duty_start;

-- TASK 05-08
WITH seq_readings AS (
    SELECT
        truck_code,
        measured_at,
        temp_c,
        ROW_NUMBER() OVER (
            PARTITION BY truck_code
            ORDER BY measured_at
        ) AS seq_num
    FROM reefer_telemetry
),
hot_steps AS (
    SELECT
        truck_code,
        measured_at,
        temp_c,
        CASE
            WHEN LAG(measured_at) OVER (
                     PARTITION BY truck_code
                     ORDER BY measured_at
                 ) IS NULL
              OR seq_num - LAG(seq_num) OVER (
                     PARTITION BY truck_code
                     ORDER BY measured_at
                 ) > 2
              OR measured_at - LAG(measured_at) OVER (
                     PARTITION BY truck_code
                     ORDER BY measured_at
                 ) > INTERVAL '25 minutes'
            THEN 1
            ELSE 0
        END AS is_new_incident
    FROM seq_readings
    WHERE temp_c > -18.0
),
incidents AS (
    SELECT
        truck_code,
        measured_at,
        temp_c,
        SUM(is_new_incident) OVER (
            PARTITION BY truck_code
            ORDER BY measured_at
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS incident_num
    FROM hot_steps
)
SELECT
    truck_code,
    MIN(measured_at) AS incident_start,
    MAX(measured_at) AS incident_end,
    COUNT(*) AS hot_readings_cnt,
    MAX(temp_c) AS max_temp_c
FROM incidents
GROUP BY truck_code, incident_num
HAVING COUNT(*) >= 2
ORDER BY truck_code, incident_start;


-- TASK 05-09
WITH net_changes AS (
    SELECT
        e.channel_code,
        e.event_ts,
        SUM(e.delta)::BIGINT AS net_delta
    FROM (
        SELECT channel_code, joined_at AS event_ts, 1 AS delta
        FROM stream_view_sessions
        UNION ALL
        SELECT channel_code, left_at AS event_ts, -1 AS delta
        FROM stream_view_sessions
    ) AS e
    GROUP BY e.channel_code, e.event_ts
    HAVING SUM(e.delta) <> 0
),
state_intervals AS (
    SELECT
        channel_code,
        event_ts AS interval_start,
        LEAD(event_ts) OVER (
            PARTITION BY channel_code
            ORDER BY event_ts
        ) AS interval_end,
        SUM(net_delta) OVER (
            PARTITION BY channel_code
            ORDER BY event_ts
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        )::BIGINT AS concurrent_viewers
    FROM net_changes
),
ranked_states AS (
    SELECT
        channel_code,
        interval_start,
        interval_end,
        concurrent_viewers,
        MAX(concurrent_viewers) OVER (
            PARTITION BY channel_code
        ) AS peak_concurrent
    FROM state_intervals
    WHERE interval_end IS NOT NULL
),
peak_windows AS (
    SELECT
        channel_code,
        peak_concurrent,
        interval_start,
        interval_end,
        ROW_NUMBER() OVER (
            PARTITION BY channel_code
            ORDER BY interval_start
        ) AS peak_rn
    FROM ranked_states
    WHERE concurrent_viewers = peak_concurrent
)
SELECT
    channel_code,
    peak_concurrent,
    MAX(interval_start) FILTER (WHERE peak_rn = 1) AS first_peak_start,
    MAX(interval_end) FILTER (WHERE peak_rn = 1) AS first_peak_end,
    SUM(EXTRACT(EPOCH FROM (interval_end - interval_start)))::BIGINT AS total_peak_sec
FROM peak_windows
GROUP BY channel_code, peak_concurrent
ORDER BY channel_code;

-- TASK 05-10
WITH running_bounds AS (
    SELECT
        invoice_id,
        company_id,
        covered_from,
        covered_until,
        amount_usd,
        MAX(covered_until) OVER (
            PARTITION BY company_id
            ORDER BY covered_from, covered_until DESC, invoice_id
            ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
        ) AS prev_max_until
    FROM b2b_license_invoices
),
island_tags AS (
    SELECT
        company_id,
        covered_from,
        covered_until,
        amount_usd,
        SUM(
            CASE
                WHEN prev_max_until IS NULL
                  OR covered_from > prev_max_until + 7
                THEN 1
                ELSE 0
            END
        ) OVER (
            PARTITION BY company_id
            ORDER BY covered_from, covered_until DESC, invoice_id
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS tenure_num,
        SUM(
            CASE
                WHEN prev_max_until IS NULL
                  OR covered_from > prev_max_until
                THEN 1
                ELSE 0
            END
        ) OVER (
            PARTITION BY company_id
            ORDER BY covered_from, covered_until DESC, invoice_id
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS paid_island_id
    FROM running_bounds
),
paid_islands AS (
    SELECT
        company_id,
        tenure_num,
        paid_island_id,
        MIN(covered_from) AS island_start,
        MAX(covered_until) AS island_end,
        SUM(amount_usd) AS island_billed_usd
    FROM island_tags
    GROUP BY company_id, tenure_num, paid_island_id
)
SELECT
    company_id,
    tenure_num,
    MIN(island_start) AS tenure_start,
    MAX(island_end) AS tenure_end,
    SUM(island_end - island_start) AS paid_days,
    (MAX(island_end) - MIN(island_start))
        - SUM(island_end - island_start) AS grace_gap_days,
    SUM(island_billed_usd) AS total_billed_usd
FROM paid_islands
GROUP BY company_id, tenure_num
ORDER BY company_id, tenure_num;


-- TASK 05-11
WITH classified AS (
    SELECT
        h.station_code,
        h.beat_ts,
        ROW_NUMBER() OVER (
            PARTITION BY h.station_code
            ORDER BY h.beat_ts
        ) AS seq_num,
        MIN(h.beat_ts) FILTER (WHERE h.ping_status = 'OK') OVER (
            PARTITION BY h.station_code
            ORDER BY h.beat_ts
            ROWS BETWEEN 1 FOLLOWING AND UNBOUNDED FOLLOWING
        ) AS next_ok_ts,
        h.ping_status = 'TIMEOUT'
            AND NOT EXISTS (
                SELECT 1
                FROM station_maintenance_schedule m
                WHERE m.station_code = h.station_code
                  AND h.beat_ts >= m.maint_from
                  AND h.beat_ts < m.maint_to
            ) AS is_unplanned
    FROM station_heartbeats h
),
unplanned_streaks AS (
    SELECT
        station_code,
        beat_ts,
        next_ok_ts,
        seq_num - ROW_NUMBER() OVER (
            PARTITION BY station_code
            ORDER BY beat_ts
        ) AS streak_grp
    FROM classified
    WHERE is_unplanned
)
SELECT
    station_code,
    MIN(beat_ts) AS outage_start,
    MAX(beat_ts) AS outage_end,
    COUNT(*) AS failed_beats_cnt,
    MIN(next_ok_ts) AS recovered_at
FROM unplanned_streaks
GROUP BY station_code, streak_grp
HAVING COUNT(*) >= 3
ORDER BY station_code, outage_start;

-- TASK 05-12
WITH session_flags AS (
    SELECT
        visitor_id,
        event_ts,
        action_type,
        search_query,
        order_amount,
        CASE
            WHEN event_ts - LAG(event_ts) OVER (
                PARTITION BY visitor_id
                ORDER BY event_ts
            ) > INTERVAL '30 minutes'
            THEN 1
            ELSE 0
        END AS is_new_session
    FROM marketplace_events
),
sessionized AS (
    SELECT
        visitor_id,
        event_ts,
        action_type,
        search_query,
        order_amount,
        SUM(is_new_session) OVER (
            PARTITION BY visitor_id
            ORDER BY event_ts
        ) AS session_num
    FROM session_flags
),
session_bounds AS (
    SELECT
        visitor_id,
        event_ts,
        action_type,
        search_query,
        order_amount,
        session_num,
        MIN(event_ts) FILTER (WHERE action_type = 'SEARCH') OVER (
            PARTITION BY visitor_id, session_num
        ) AS first_search_ts,
        MAX(event_ts) FILTER (WHERE action_type = 'SEARCH') OVER (
            PARTITION BY visitor_id, session_num
        ) AS last_search_ts
    FROM sessionized
)
SELECT
    visitor_id,
    MIN(event_ts) AS session_start,
    MAX(event_ts) AS session_end,
    COUNT(*) FILTER (WHERE action_type = 'SEARCH') AS searches_cnt,
    MAX(search_query) FILTER (
        WHERE action_type = 'SEARCH' AND event_ts = first_search_ts
    ) AS first_query,
    MAX(search_query) FILTER (
        WHERE action_type = 'SEARCH' AND event_ts = last_search_ts
    ) AS last_query,
    COALESCE(
        SUM(order_amount) FILTER (
            WHERE action_type = 'ORDER' AND event_ts > first_search_ts
        ),
        0.00
    ) AS post_search_gmv
FROM session_bounds
GROUP BY visitor_id, session_num
HAVING COUNT(*) FILTER (WHERE action_type = 'SEARCH') > 0
   AND NOT (
       COUNT(*) >= 4
       AND COUNT(*) FILTER (WHERE action_type = 'SEARCH') = COUNT(*)
       AND MAX(event_ts) - MIN(event_ts) <= INTERVAL '10 seconds'
   )
ORDER BY visitor_id, session_start;
