-- TASK 04-01
WITH snapshot_deltas AS (
    SELECT
        table_name,
        LAG(snap_date) OVER (
            PARTITION BY table_name
            ORDER BY snap_date
        ) AS prev_snap_date,
        snap_date,
        snap_date - LAG(snap_date) OVER (
            PARTITION BY table_name
            ORDER BY snap_date
        ) AS days_gap,
        size_gb::BIGINT - LAG(size_gb) OVER (
            PARTITION BY table_name
            ORDER BY snap_date
        ) AS size_delta_gb
    FROM table_size_snapshots
)
SELECT
    table_name,
    prev_snap_date,
    snap_date,
    days_gap,
    size_delta_gb,
    ROUND(size_delta_gb::NUMERIC / NULLIF(days_gap, 0), 2) AS daily_growth_gb
FROM snapshot_deltas
WHERE prev_snap_date IS NOT NULL
  AND ROUND(size_delta_gb::NUMERIC / NULLIF(days_gap, 0), 2) >= 15.00
ORDER BY table_name, snap_date;

-- TASK 04-02
SELECT
    account_id,
    op_id,
    operated_at,
    points_delta,
    SUM(points_delta) OVER (
        PARTITION BY account_id
        ORDER BY operated_at, op_id
        ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
    ) AS balance_after_op,
    SUM(points_delta) OVER (
        PARTITION BY account_id
        ORDER BY operated_at
        RANGE BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
    ) AS timestamp_close_balance
FROM loyalty_ledger
ORDER BY account_id, operated_at, op_id;

-- TASK 04-03
WITH delivered_probes AS (
    SELECT
        pop_code,
        checked_at,
        latency_ms,
        ROW_NUMBER() OVER (
            PARTITION BY pop_code
            ORDER BY checked_at
        ) AS delivered_num,
        AVG(latency_ms::NUMERIC) OVER (
            PARTITION BY pop_code
            ORDER BY checked_at
            ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
        ) AS raw_avg_3
    FROM edge_health_probes
    WHERE agent_ok
)
SELECT
    pop_code,
    checked_at,
    latency_ms,
    ROUND(raw_avg_3, 1) AS moving_avg_3_ms,
    COALESCE(
        delivered_num >= 3 AND latency_ms > 1.5 * raw_avg_3,
        false
    ) AS is_latency_spike
FROM delivered_probes
ORDER BY pop_code, checked_at;

-- TASK 04-04
WITH door_events AS (
    SELECT
        chamber_code,
        event_ts,
        event_type,
        LEAD(event_type) OVER (
            PARTITION BY chamber_code
            ORDER BY event_ts
        ) AS next_door_type,
        LEAD(event_ts) OVER (
            PARTITION BY chamber_code
            ORDER BY event_ts
        ) AS next_door_ts
    FROM chamber_sensor_log
    WHERE event_type IN ('DOOR_OPEN', 'DOOR_CLOSE')
)
SELECT
    chamber_code,
    event_ts AS opened_at,
    CASE
        WHEN next_door_type = 'DOOR_CLOSE' THEN next_door_ts
    END AS closed_at,
    CASE
        WHEN next_door_type = 'DOOR_CLOSE' THEN
            ROUND(EXTRACT(EPOCH FROM (next_door_ts - event_ts)) / 60.0, 1)
    END AS open_minutes,
    CASE
        WHEN next_door_type = 'DOOR_CLOSE' THEN 'CLOSED'
        WHEN next_door_type = 'DOOR_OPEN'  THEN 'LOST_CLOSE_SIGNAL'
        ELSE 'STILL_OPEN'
    END AS episode_status
FROM door_events
WHERE event_type = 'DOOR_OPEN'
ORDER BY chamber_code, opened_at;


-- TASK 04-05
WITH scored AS (
    SELECT
        attempt_id,
        card_hash,
        attempted_at,
        status,
        amount_rub,
        COALESCE(
            SUM(amount_rub) FILTER (WHERE status = 'APPROVED') OVER (
                PARTITION BY card_hash
                ORDER BY attempted_at
                RANGE BETWEEN INTERVAL '24 hours' PRECEDING
                          AND CURRENT ROW
                EXCLUDE CURRENT ROW
            ),
            0.00
        ) AS prior_24h_approved_rub
    FROM card_transfer_attempts
)
SELECT
    attempt_id,
    card_hash,
    attempted_at,
    status,
    amount_rub,
    prior_24h_approved_rub
FROM scored
WHERE prior_24h_approved_rub + amount_rub > 100000.00
ORDER BY card_hash, attempted_at;

-- TASK 04-06
WITH normal_days AS (
    SELECT
        inverter_code,
        prod_date,
        yield_kwh,
        COUNT(*) OVER w AS history_days,
        AVG(yield_kwh) OVER w AS baseline_prev5_kwh
    FROM inverter_daily_yield
    WHERE NOT grid_curtailed
    WINDOW w AS (
        PARTITION BY inverter_code
        ORDER BY prod_date
        ROWS BETWEEN 5 PRECEDING AND 1 PRECEDING
    )
)
SELECT
    inverter_code,
    prod_date,
    history_days,
    yield_kwh,
    ROUND(baseline_prev5_kwh, 2) AS baseline_kwh,
    ROUND(
        yield_kwh * 100.0 / NULLIF(baseline_prev5_kwh, 0),
        1
    ) AS pct_of_baseline
FROM normal_days
WHERE history_days >= 3
  AND yield_kwh < 0.7 * baseline_prev5_kwh
ORDER BY inverter_code, prod_date;

-- TASK 04-07
SELECT
    ticker,
    order_id,
    bid_price,
    lots,
    SUM(lots) OVER (
        PARTITION BY ticker
        ORDER BY bid_price DESC
        GROUPS BETWEEN CURRENT ROW AND CURRENT ROW
    ) AS level_lots,
    SUM(lots) OVER (
        PARTITION BY ticker
        ORDER BY bid_price DESC
        GROUPS BETWEEN 2 PRECEDING AND CURRENT ROW
    ) AS top3_step_lots
FROM orderbook_bids
ORDER BY ticker, bid_price DESC, order_id;

-- TASK 04-08
WITH tagged AS (
    SELECT
        env_name,
        flag_key,
        polled_at,
        rollout_pct,
        kill_switch,
        LAG(rollout_pct) OVER w AS prev_rollout_pct,
        LAG(kill_switch) OVER w AS prev_kill_switch
    FROM flag_config_polls
    WINDOW w AS (
        PARTITION BY env_name, flag_key
        ORDER BY polled_at
    )
),
changes AS (
    SELECT
        env_name,
        flag_key,
        polled_at AS effective_from,
        rollout_pct,
        kill_switch
    FROM tagged
    WHERE prev_kill_switch IS NULL
       OR rollout_pct IS DISTINCT FROM prev_rollout_pct
       OR kill_switch IS DISTINCT FROM prev_kill_switch
)
SELECT
    env_name,
    flag_key,
    effective_from,
    LEAD(effective_from) OVER (
        PARTITION BY env_name, flag_key
        ORDER BY effective_from
    ) AS effective_to,
    rollout_pct,
    kill_switch
FROM changes
ORDER BY env_name, flag_key, effective_from;


-- TASK 04-09
WITH rate_groups AS (
    SELECT
        currency,
        clearing_date,
        published_rate,
        payout_amount,
        COUNT(published_rate) OVER (
            PARTITION BY currency
            ORDER BY clearing_date
        ) AS rate_grp
    FROM fx_clearing_days
),
filled AS (
    SELECT
        currency,
        clearing_date,
        published_rate,
        payout_amount,
        MAX(published_rate) OVER (
            PARTITION BY currency, rate_grp
        ) AS effective_rate
    FROM rate_groups
)
SELECT
    currency,
    clearing_date,
    published_rate,
    effective_rate,
    effective_rate - LAG(effective_rate) OVER (
        PARTITION BY currency
        ORDER BY clearing_date
    ) AS rate_step_diff,
    ROUND(payout_amount * effective_rate, 2) AS payout_base_rub
FROM filled
ORDER BY currency, clearing_date;

-- TASK 04-10
WITH metrics AS (
    SELECT
        cluster_code,
        snap_ts,
        free_gpus,
        MAX(free_gpus) OVER (
            PARTITION BY cluster_code
            ORDER BY snap_ts
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS running_peak_free,
        free_gpus - LAG(free_gpus) OVER (
            PARTITION BY cluster_code
            ORDER BY snap_ts
        ) AS step_delta_gpus
    FROM gpu_pool_snapshots
),
ranked AS (
    SELECT
        cluster_code,
        snap_ts AS worst_snap_ts,
        running_peak_free,
        free_gpus,
        step_delta_gpus,
        ROUND(
            (running_peak_free - free_gpus) * 100.0
            / NULLIF(running_peak_free, 0),
            1
        ) AS drawdown_pct,
        ROW_NUMBER() OVER (
            PARTITION BY cluster_code
            ORDER BY
                (running_peak_free - free_gpus)::NUMERIC
                / NULLIF(running_peak_free, 0) DESC,
                snap_ts ASC
        ) AS rn
    FROM metrics
    WHERE running_peak_free > free_gpus
)
SELECT
    cluster_code,
    worst_snap_ts,
    running_peak_free,
    free_gpus,
    step_delta_gpus,
    drawdown_pct
FROM ranked
WHERE rn = 1
ORDER BY cluster_code;

-- TASK 04-11
WITH windowed AS (
    SELECT
        line_code,
        sample_ts,
        LAG(sample_ts) OVER (
            PARTITION BY line_code
            ORDER BY sample_ts
        ) AS prev_sample_ts,
        SUM(parcels_processed) OVER (
            PARTITION BY line_code
            ORDER BY sample_ts
            RANGE BETWEEN INTERVAL '15 minutes' PRECEDING
                AND CURRENT ROW
        ) AS parcels_15m,
        SUM(jam_count) OVER (
            PARTITION BY line_code
            ORDER BY sample_ts
            ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
        ) AS jams_last3_samples
    FROM conveyor_telemetry
),
flagged AS (
    SELECT
        line_code,
        prev_sample_ts,
        sample_ts,
        parcels_15m,
        jams_last3_samples,
        (parcels_15m >= 500 OR jams_last3_samples >= 4) AS is_overloaded,
        LAG(parcels_15m >= 500 OR jams_last3_samples >= 4) OVER (
            PARTITION BY line_code
            ORDER BY sample_ts
        ) AS prev_is_overloaded
    FROM windowed
)
SELECT
    line_code,
    prev_sample_ts,
    sample_ts,
    parcels_15m,
    jams_last3_samples
FROM flagged
WHERE is_overloaded
  AND prev_is_overloaded
ORDER BY line_code, sample_ts;

-- TASK 04-12
WITH annotated AS (
    SELECT
        vehicle_plate,
        fueled_at,
        odometer_km,
        liters,
        is_full_tank,
        LAG(odometer_km) OVER (
            PARTITION BY vehicle_plate
            ORDER BY fueled_at
        ) AS prev_odometer,
        COUNT(*) FILTER (WHERE is_full_tank) OVER (
            PARTITION BY vehicle_plate
            ORDER BY fueled_at
            ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
        ) AS cycle_id
    FROM fleet_refuels
),
per_bucket AS (
    SELECT
        vehicle_plate,
        cycle_id,
        MAX(fueled_at) FILTER (WHERE is_full_tank) AS full_at,
        MAX(odometer_km) FILTER (WHERE is_full_tank) AS full_odometer,
        SUM(liters) AS cycle_liters,
        COALESCE(BOOL_OR(odometer_km <= prev_odometer), FALSE)
            AS has_odometer_glitch
    FROM annotated
    GROUP BY vehicle_plate, cycle_id
    HAVING BOOL_OR(is_full_tank)
),
cycles AS (
    SELECT
        vehicle_plate,
        cycle_id,
        LAG(full_at) OVER (
            PARTITION BY vehicle_plate
            ORDER BY cycle_id
        ) AS cycle_start_at,
        full_at AS cycle_end_at,
        full_odometer - LAG(full_odometer) OVER (
            PARTITION BY vehicle_plate
            ORDER BY cycle_id
        ) AS distance_km,
        cycle_liters,
        has_odometer_glitch
    FROM per_bucket
)
SELECT
    vehicle_plate,
    cycle_start_at,
    cycle_end_at,
    distance_km,
    cycle_liters,
    has_odometer_glitch,
    CASE
        WHEN NOT has_odometer_glitch AND distance_km > 0
            THEN ROUND(cycle_liters * 100.0 / distance_km, 2)
    END AS liters_per_100km
FROM cycles
WHERE cycle_id >= 1
ORDER BY vehicle_plate, cycle_end_at;
