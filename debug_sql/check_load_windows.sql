-- Run in a test workspace with both D-2 and D-1 staged. Read-only.
-- Inspect the task dates before triggering any reset or COPY.
EXECUTE IMMEDIATE $$
DECLARE
    history OBJECT;
    daily OBJECT;
    today_utc DATE DEFAULT CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP())::DATE;
    mismatch EXCEPTION (-20109, 'Unexpected FULL or DELTA date range.');
BEGIN
    CALL BTC_TRADING.ORCHESTRATION.DQ_LANDING_SCOPE('FULL') INTO :history;
    CALL BTC_TRADING.ORCHESTRATION.DQ_LANDING_SCOPE('DELTA') INTO :daily;
    IF (GET(history, 'hi')::DATE <> DATEADD(day, -2, today_utc)
        OR GET(history, 'load_lo')::DATE <> GET(history, 'lo')::DATE
        OR GET(daily, 'hi')::DATE <> DATEADD(day, -1, today_utc)
        OR GET(daily, 'load_lo')::DATE <> GET(daily, 'hi')::DATE) THEN
        RAISE mismatch;
    END IF;
    RETURN OBJECT_CONSTRUCT('full', history, 'delta', daily);
END;
$$;

-- After each graph, check that max_day is D-2 after FULL and D-1 after DELTA.
SELECT MIN(data) AS min_day, MAX(data) AS max_day, COUNT(*) AS summary_rows
FROM BTC_TRADING.BINANCE_SILVER.BTCUSDT_DAILY_TRADE_SUMMARY
WHERE symbol = 'BTCUSDT';
