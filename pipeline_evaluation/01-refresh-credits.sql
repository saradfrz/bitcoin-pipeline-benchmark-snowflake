WITH selected AS (
    SELECT
        column1 AS slot_no,
        column2 AS graph_id,
        column3 AS attempt_no,
        column4 AS original_credits
    FROM VALUES
        (1, '29ae3dff-f88f-49b0-9e06-6bd10f5302fe', 1, 0.86673212),
        (2, '01cf4914-7b48-4de1-900f-488f405eaf05', 1, 0.75943291),
        (3, 'dcbe8f08-da8e-4a9f-be37-2b6cd49c47be', 1, 0.76030121),
        (4, 'd8dd91c2-0f84-4f24-a16a-148b07f0000d', 1, 0.71920426),
        (5, '506c8e1f-a0ac-4110-9c41-a94b542ed1e3', 1, 0.71396623),
        (6, 'c460e996-9bd5-4eb1-a15b-d6d75b513308', 1, 0.72366520),
        (7, 'c094341b-88a8-44bb-b846-d0c803a6876d', 1, 0.71664937),
        (8, 'eddcd100-f591-4139-9fcf-565b3498524d', 1, 0.72787631)
),

tasks AS (
    SELECT DISTINCT
        s.slot_no,
        t.name,
        t.query_id,
        t.state,
        t.completed_time
    FROM selected AS s
    INNER JOIN snowflake.account_usage.task_history AS t
        ON s.graph_id = t.graph_run_group_id AND s.attempt_no = t.attempt_number
    WHERE t.database_name = 'BTC_TRADING' AND t.schema_name = 'ORCHESTRATION'
),

attributed AS (
    SELECT
        COALESCE(q.root_query_id, q.query_id) AS task_query_id,
        COUNT(*) AS attributed_queries,
        SUM(q.credits_attributed_compute) AS compute_credits,
        SUM(COALESCE(q.credits_used_query_acceleration, 0))
            AS acceleration_credits
    FROM snowflake.account_usage.query_attribution_history AS q
    WHERE
        q.start_time >= '2026-12-22 19:00:00 +00:00'::TIMESTAMP_TZ
        AND COALESCE(q.root_query_id, q.query_id) IN (
            SELECT tasks.query_id FROM tasks
        )
    GROUP BY task_query_id
),

per_run AS (
    SELECT
        s.slot_no,
        s.original_credits,
        COUNT(DISTINCT IFF(t.state = 'SUCCEEDED', t.name, NULL)) AS tasks_ok,
        COUNT(DISTINCT IFF(a.attributed_queries > 0, t.name, NULL))
            AS tasks_with_usage,
        SUM(a.attributed_queries) AS queries_seen,
        MAX(t.completed_time) AS finished,
        SUM(a.compute_credits) AS compute_credits,
        SUM(a.acceleration_credits) AS acceleration_credits
    FROM selected AS s
    LEFT JOIN tasks AS t ON s.slot_no = t.slot_no
    LEFT JOIN attributed AS a ON t.query_id = a.task_query_id
    GROUP BY s.slot_no, s.original_credits
)

SELECT
    COALESCE(TO_VARCHAR(slot_no), 'TOTAL') AS run_slot,
    SUM(tasks_ok) AS successful_tasks,
    SUM(tasks_with_usage) AS tasks_with_usage,
    SUM(queries_seen) AS queries_seen,
    SUM(original_credits) AS first_export_credits,
    ROUND(SUM(compute_credits), 8) AS compute_credits,
    ROUND(SUM(acceleration_credits), 8) AS acceleration_credits,
    ROUND(SUM(compute_credits + acceleration_credits), 8) AS refreshed_credits,
    ROUND(
        SUM(compute_credits + acceleration_credits) - SUM(original_credits), 8
    ) AS change_credits,
    CASE
        WHEN
            MIN(tasks_ok) < 10 OR MIN(tasks_with_usage) < 10
            THEN 'CHECK COVERAGE'
        WHEN
            CURRENT_TIMESTAMP() < DATEADD(HOUR, 8, MAX(finished))
            THEN 'RECHECK LATER'
        ELSE 'PAST 8H'
    END AS coverage
FROM per_run
GROUP BY ROLLUP (slot_no)
ORDER BY slot_no NULLS LAST;
