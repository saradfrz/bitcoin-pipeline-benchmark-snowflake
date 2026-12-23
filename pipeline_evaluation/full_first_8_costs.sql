-- Run as ONE statement in Snowsight with SNOWFLAKE_LEARNING_WH selected.
-- Dec 22, 2026. Eight 40-minute slots from 16:00 through 20:40 Brasilia.
-- The last slot closes at 21:20. Flag any root starting after midnight UTC.
-- Null means unknown. If you know the applicable contracted USD/credit,
-- replace NULL below with that number. Do not use the remaining trial balance.
WITH settings AS (
    SELECT '2026-12-22 19:00:00 +00:00'::TIMESTAMP_TZ AS first_slot,
           NULL::NUMBER(12,6) AS usd_per_credit
), slots AS (
    SELECT v.slot_no, DATEADD(minute, 40 * (v.slot_no - 1), s.first_slot) AS slot_start,
           s.usd_per_credit
    FROM settings s CROSS JOIN (VALUES (1),(2),(3),(4),(5),(6),(7),(8)) v(slot_no)
), graphs AS (
    SELECT g.graph_run_group_id, g.attempt_number, g.state, g.scheduled_time,
           g.query_start_time, g.completed_time, g.first_error_task_name,
           s.slot_no
    FROM SNOWFLAKE.ACCOUNT_USAGE.COMPLETE_TASK_GRAPHS g
    JOIN slots s ON g.scheduled_time >= s.slot_start
                AND g.scheduled_time < DATEADD(minute,40,s.slot_start)
    WHERE g.database_name = 'BTC_TRADING'
      AND g.schema_name = 'ORCHESTRATION'
      AND g.root_task_name = 'BINANCE_BITCOIN_FULL'
), tasks AS (
    SELECT DISTINCT t.graph_run_group_id, t.attempt_number, t.name, t.query_id, t.state
    FROM SNOWFLAKE.ACCOUNT_USAGE.TASK_HISTORY t
    JOIN graphs g ON g.graph_run_group_id = t.graph_run_group_id
                 AND g.attempt_number = t.attempt_number
    WHERE t.database_name = 'BTC_TRADING' AND t.schema_name = 'ORCHESTRATION'
), usage_by_task AS (
    -- Roll nested statements up to their root before joining to task history.
    SELECT COALESCE(q.root_query_id,q.query_id) AS task_query_id,
           COUNT(*) AS query_count,
           SUM(q.credits_attributed_compute) AS compute_credits,
           SUM(COALESCE(q.credits_used_query_acceleration,0)) AS acceleration_credits
    FROM SNOWFLAKE.ACCOUNT_USAGE.QUERY_ATTRIBUTION_HISTORY q
    WHERE q.start_time >= (SELECT first_slot FROM settings)
      AND COALESCE(q.root_query_id,q.query_id) IN (SELECT query_id FROM tasks)
    GROUP BY 1
), metrics AS (
    SELECT t.graph_run_group_id, t.attempt_number,
           COUNT(DISTINCT t.name) AS tasks_seen,
           COUNT(DISTINCT IFF(t.state='SUCCEEDED',t.name,NULL)) AS tasks_succeeded,
           COUNT(DISTINCT IFF(u.query_count > 0,t.name,NULL)) AS tasks_with_usage,
           SUM(u.query_count) AS attributed_queries,
           SUM(u.compute_credits) AS compute_credits,
           SUM(u.acceleration_credits) AS acceleration_credits
    FROM tasks t LEFT JOIN usage_by_task u ON u.task_query_id = t.query_id
    GROUP BY t.graph_run_group_id, t.attempt_number
)
SELECT s.slot_no,
       TO_CHAR(CONVERT_TIMEZONE('America/Sao_Paulo',s.slot_start),'HH24:MI') AS planned_brasilia,
       g.graph_run_group_id, g.attempt_number, g.state,
       CONVERT_TIMEZONE('UTC',g.query_start_time) AS started_utc,
       CONVERT_TIMEZONE('UTC',g.completed_time) AS ended_utc,
       DATEDIFF(millisecond,g.query_start_time,g.completed_time)/1000.0 AS elapsed_seconds,
       m.tasks_seen, m.tasks_succeeded, m.tasks_with_usage, m.attributed_queries,
       ROUND(m.compute_credits,8) AS compute_credits,
       ROUND(m.acceleration_credits,8) AS acceleration_credits,
       ROUND(m.compute_credits + m.acceleration_credits,8) AS attributed_credits,
       ROUND((m.compute_credits + m.acceleration_credits)*s.usd_per_credit,6) AS estimated_usd,
       CASE WHEN g.graph_run_group_id IS NULL THEN 'NO COMPLETED GRAPH FOUND'
            WHEN COUNT(g.graph_run_group_id) OVER (PARTITION BY s.slot_no) > 1 THEN 'CHECK MULTIPLE RUNS OR RETRIES'
            WHEN g.state <> 'SUCCEEDED' THEN 'CHECK GRAPH STATUS'
            WHEN g.query_start_time >= '2026-12-23 00:00:00 +00:00'::TIMESTAMP_TZ THEN 'CHECK UTC CUTOFF'
            WHEN COALESCE(m.tasks_succeeded,0) <> 10 THEN 'CHECK TASK HISTORY'
            ELSE 'OK' END AS run_check,
       CASE WHEN g.graph_run_group_id IS NULL THEN NULL
            WHEN m.compute_credits IS NULL THEN 'NO ATTRIBUTION VISIBLE'
            WHEN CURRENT_TIMESTAMP() < DATEADD(hour,8,g.completed_time) THEN 'MAY STILL BE ARRIVING'
            WHEN m.tasks_with_usage < m.tasks_seen THEN 'SOME TASKS WITHOUT ATTRIBUTION'
            ELSE 'USAGE VISIBLE' END AS billing_check,
       g.first_error_task_name
FROM slots s
LEFT JOIN graphs g ON g.slot_no=s.slot_no
LEFT JOIN metrics m ON m.graph_run_group_id=g.graph_run_group_id AND m.attempt_number=g.attempt_number
ORDER BY s.slot_no, g.scheduled_time, g.attempt_number;
