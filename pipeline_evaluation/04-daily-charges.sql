SELECT
    usage_date,
    region,
    service_level,
    service_type,
    balance_source,
    currency,
    billing_type,
    is_adjustment,
    SUM(usage) AS credits,
    SUM(usage_in_currency) AS amount_in_currency
FROM snowflake.organization_usage.usage_in_currency_daily
WHERE
    account_locator = CURRENT_ACCOUNT()
    AND usage_date BETWEEN DATE '2026-12-22' AND DATE '2026-12-23'
    AND UPPER(rating_type) = 'COMPUTE'
    AND UPPER(service_type) IN (
        'WAREHOUSE_METERING', 'CLOUD_SERVICES', 'QUERY_ACCELERATION'
    )
GROUP BY 1, 2, 3, 4, 5, 6, 7, 8
ORDER BY 1, 4, 5;
