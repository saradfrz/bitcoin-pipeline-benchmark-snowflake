SELECT
    credits_used_compute AS warehouse_compute,
    credits_attributed_compute_queries AS query_compute,
    credits_used_cloud_services AS cloud_services_before_adjustment,
    CONVERT_TIMEZONE('UTC', start_time) AS hour_start_utc,
    credits_used_compute - credits_attributed_compute_queries AS idle_credits,
    CASE
        WHEN start_time >= '2026-12-23 00:00:00 +00:00'::TIMESTAMP_TZ
            THEN 'PARTIAL OVERLAP WITH BENCHMARK'
        ELSE 'FULL HOUR IN WINDOW'
    END AS window_note
FROM snowflake.account_usage.warehouse_metering_history
WHERE
    warehouse_name = 'SNOWFLAKE_LEARNING_WH'
    AND start_time >= '2026-12-22 19:00:00 +00:00'::TIMESTAMP_TZ
    AND start_time < '2026-12-23 01:00:00 +00:00'::TIMESTAMP_TZ
ORDER BY hour_start_utc;
