# Bitcoin Pipeline Benchmark on Snowflake

This project implements a full batch data platform on Snowflake. Starting with public Bitcoin trades from Binance, it loads raw records, builds typed and aggregated tables with dbt, checks daily coverage, and publishes four analytical marts. Two Snowflake task graphs handle the initial historical load and subsequent daily updates. The benchmark measures how long that work takes and how much warehouse compute it consumes.

In one recorded run, Bronze and Silver each held **1,107,431,071 trades**. The daily summary and each Gold mart held **312 daily rows**. You can exercise the same pipeline with just two days of data in a new Snowflake trial.

[Install on a new account](#install-on-a-new-snowflake-trial) · [Run daily updates](#run-daily-updates) · [Benchmark results](#benchmark-results)

## Source and architecture

Each input row is one execution on the Binance Spot BTCUSDT market. Price is expressed in USDT per BTC, quantity in BTC, and quote quantity in USDT. Each daily ZIP contains a headerless CSV with trade ID, price, quantity, quote quantity, timestamp, buyer-maker flag and best-match flag. Use published UTC dates **from 1 January 2025 onward** because the Silver model interprets timestamps as epoch microseconds. [Binance archive directory](https://data.binance.vision/?prefix=data/spot/daily/trades/BTCUSDT/) · [Source format](https://github.com/binance/binance-public-data#trades)

| Stage | Technology and design decision |
|---|---|
| Acquire | Local Python downloads one ZIP per UTC day with Requests. PyArrow reads the CSV in batches and writes Snappy-compressed Parquet. This keeps Binance access outside the warehouse and gives each load a reusable input file. |
| Land and ingest | A named internal stage holds the daily Parquet files. Snowflake SQL uses `COPY INTO` to populate Bronze, preserving the source values as strings alongside the filename and ingestion time. |
| Type trades | A dbt incremental model in `BINANCE_SILVER` converts IDs, decimals, booleans and timestamps. Its append path skips filenames already represented in Silver. This makes the source file the unit of incremental processing. |
| Aggregate once | A second Silver model merges one row per symbol and UTC date. It calculates OHLC, trade count, BTC and USDT volumes, and aggressive buy/sell volume. Timestamp and trade ID determine the opening and closing trade. All four marts reuse this daily table, avoiding four separate trade-level aggregations. |
| Publish and operate | Snowflake Tasks run SQL and the native dbt project on a named warehouse. A SQL procedure checks daily-summary coverage before four independent Gold builds. On daily runs, retention waits for all four to succeed. |

![Snowflake dbt lineage from Bronze trades through the Silver daily summary to the four Gold marts](img/snowflake-data-lineage.png)

| Gold table in `BTC_TRADING.BINANCE_GOLD` | What one row tells you about a UTC day |
|---|---|
| `MART_BTCUSDT_SMA_50D` | Closing price and mean of the last 50 daily closes, including that day. |
| `MART_BTCUSDT_SMA_200D` | Closing price and the corresponding 200-day mean. Both SMA models return NULL until the full window is available. |
| `MART_BTCUSDT_CVD` | Aggressive buy volume minus aggressive sell volume in BTC, plus its cumulative sum. When the buyer is the maker, the seller was the aggressor. |
| `MART_BTCUSDT_VWAP` | Total USDT traded divided by total BTC traded, giving the day's volume-weighted price. |

## Install on a new Snowflake trial

### 1. Open the account and get the code

Create a [Snowflake trial account](https://signup.snowflake.com/), activate it by email and sign in to Snowsight. The trial ends after 30 days or when its balance is exhausted. Start with two days to verify the installation before loading months of trades. [Trial terms and usage](https://docs.snowflake.com/en/user-guide/admin-trial-account)

On your computer, install Python 3 and Git, then run these commands from a terminal. Use `py` in place of `python` if you use the Windows Python launcher.

```sh
git clone https://github.com/saradfrz/bitcoin-pipeline-benchmark-snowflake.git
cd bitcoin-pipeline-benchmark-snowflake
python -m pip install requests pyarrow
```

The local checkout supplies the downloader and setup scripts. Snowflake fetches the SQL and dbt models independently from the public repository's `main` branch. You can run the published project without a GitHub token or a local dbt installation.

### 2. Create the warehouse and authorize the repository

In Snowsight, open **Projects → Workspaces → My Workspace → Add New → SQL File**. Select **ACCOUNTADMIN**, the role used by the supplied setup scripts and dbt profile. Run the following SQL. The quoted integration name `"Snowflake"` must match the case used by the deployment script. [Snowsight Workspaces](https://docs.snowflake.com/en/user-guide/ui-snowsight/workspaces) · [Snowflake Git setup](https://docs.snowflake.com/en/developer-guide/git/git-setting-up)

```sql
USE ROLE ACCOUNTADMIN;

CREATE WAREHOUSE IF NOT EXISTS SNOWFLAKE_LEARNING_WH
  WAREHOUSE_SIZE = 'XSMALL'
  AUTO_SUSPEND = 60
  AUTO_RESUME = TRUE
  INITIALLY_SUSPENDED = TRUE;

USE WAREHOUSE SNOWFLAKE_LEARNING_WH;

CREATE API INTEGRATION IF NOT EXISTS "Snowflake"
  API_PROVIDER = git_https_api
  API_ALLOWED_PREFIXES = ('https://github.com/saradfrz/bitcoin-pipeline-benchmark-snowflake')
  ENABLED = TRUE;
```

If deploying your own public fork, use its URL in both `API_ALLOWED_PREFIXES` and the `ORIGIN` in step 3. Push your project files to the fork's `main` branch before deploying.

### 3. Install the Snowflake objects

Open each linked SQL file, copy its entire contents into a Snowsight SQL file, select **ACCOUNTADMIN** and **SNOWFLAKE_LEARNING_WH**, and run all statements. Complete each file successfully before starting the next. The ordered installer is in `setup_init/`.

| Order | Run this file | Result |
|---|---|---|
| 1 | [01_create_namespaces.sql](setup_init/01_create_namespaces.sql) | Creates database `BTC_TRADING`, its four schemas, the data landing stage and the ETL script stage. |
| 2 | [02_create_bronze_layer.sql](setup_init/02_create_bronze_layer.sql) | Creates the raw trades table. An empty stage listing is expected at this point. |
| 3 | [03_create_silver_layer.sql](setup_init/03_create_silver_layer.sql) | Creates the typed trades table. dbt creates the daily summary on the first build. |
| 4 | [04_create_gold_layer.sql](setup_init/04_create_gold_layer.sql) | Creates the four mart tables. |
| 5 | [05_deploy_orchestration.sql](setup_init/05_deploy_orchestration.sql) | Fetches Git, deploys dbt project `BINANCE`, copies the Bronze loader, installs quality procedures and creates both task graphs. |

Check the final script's `SHOW` results. You should see dbt project `BINANCE`, procedures `DQ_LANDING_SCOPE` and `DQ_AFTER_SUMMARY`, and the FULL and DELTA tasks. The two root tasks should be suspended. They support manual execution and have no automatic schedule.

### 4. Download two daily archives

Edit [local/download_files_locally.py](local/download_files_locally.py). Set `folder` to a local data directory outside the checkout and replace the example date range. The downloader accepts **DD/MM/YYYY**, inclusive. For a reproducible two-day FULL run, use the following settings in the existing script.

```python
folder = Path.home() / "btc-snowflake-data"

downloader = BinanceTradeDownloader(
    start_date="01/02/2025",
    end_date="02/02/2025",
    volume=str(folder),
)
```

To try DELTA the following day, choose the two most recent consecutive published days ending yesterday UTC instead. Run the downloader **from the repository root** so it can import the module in `src/`.

```sh
python local/download_files_locally.py
```

The downloader creates `zipped/`, `unzipped/` and `parquet/` under your chosen folder. For the February example, check that `parquet/` contains both `BTCUSDT-trades-2025-02-01.parquet` and `BTCUSDT-trades-2025-02-02.parquet`. A 404 skips that date, so check the files before uploading.

### 5. Upload the Parquet files and check the landing range

In Snowsight, open **Add Data → Load files into a Stage**. Select database `BTC_TRADING`, schema `BINANCE_BRONZE` and stage `LANDING_ZONE`. Upload the two **Parquet** files directly to its root, keeping their original names. The browser accepts files up to 250 MB each. For a larger file, use a connected Snowflake CLI or SnowSQL session and run `PUT 'file:///absolute/path/to/file.parquet' @BTC_TRADING.BINANCE_BRONZE.LANDING_ZONE AUTO_COMPRESS=FALSE;` with the actual local path. [Stage uploads](https://docs.snowflake.com/en/user-guide/data-load-local-file-system-stage-ui)

```sql
LIST @BTC_TRADING.BINANCE_BRONZE.LANDING_ZONE;
CALL BTC_TRADING.ORCHESTRATION.DQ_LANDING_SCOPE();
```

For the February example, the procedure should return `lo = 2025-02-01` and `hi = 2025-02-02`. It requires one matching archive for each day between those bounds and rejects duplicate dates, gaps and malformed dates in matching filenames.

### 6. Run FULL and verify the output

On a fresh installation, start the historical graph once. **FULL resets existing pipeline tables and rebuilds from the files currently staged.** Wait for the graph to finish before changing landing files or starting another run.

```sql
EXECUTE TASK BTC_TRADING.ORCHESTRATION.BINANCE_BITCOIN_FULL;
```

The command returns before the work finishes. Run the following query again as the graph progresses. For a successful fresh run, expect ten successful FULL tasks, including all four Gold tasks. The error column identifies the failing step if the graph stops early.

```sql
SELECT name, state, scheduled_time, completed_time, error_message
FROM TABLE(BTC_TRADING.INFORMATION_SCHEMA.TASK_HISTORY(RESULT_LIMIT => 1000))
WHERE schema_name = 'ORCHESTRATION'
  AND (name = 'BINANCE_BITCOIN_FULL' OR STARTSWITH(name, 'FULL_'))
  AND scheduled_time <= CURRENT_TIMESTAMP()
ORDER BY scheduled_time DESC;
```

Check the result across all four marts. With the two-day input, expect two rows, positive trade counts, daily VWAP and CVD values, and NULLs for both moving averages during their warm-up periods.

```sql
USE DATABASE BTC_TRADING;
SELECT s.data AS trade_date, s.quantidade_trades AS trade_count,
       s.preco_fechamento AS close_usdt, v.vwap_diario AS vwap_usdt,
       c.delta_btc, c.cvd_btc, m50.sma_50d, m200.sma_200d
FROM BINANCE_SILVER.BTCUSDT_DAILY_TRADE_SUMMARY s
JOIN BINANCE_GOLD.MART_BTCUSDT_VWAP v USING (symbol, data)
JOIN BINANCE_GOLD.MART_BTCUSDT_CVD c USING (symbol, data)
JOIN BINANCE_GOLD.MART_BTCUSDT_SMA_50D m50 USING (symbol, data)
JOIN BINANCE_GOLD.MART_BTCUSDT_SMA_200D m200 USING (symbol, data)
ORDER BY trade_date DESC
LIMIT 10;
```

## Run daily updates

After Binance publishes the next archive, repeat steps 4–5 for the new date. DELTA expects one summary row per UTC day **from the earliest staged date through yesterday UTC**. An isolated historical sample is suitable for FULL. To run DELTA against that same installation, first supply all intervening days through yesterday.

```sql
EXECUTE TASK BTC_TRADING.ORCHESTRATION.BINANCE_BITCOIN_DELTA;
```

Monitor task history as in step 6, substituting `BINANCE_BITCOIN_DELTA` and `DELTA_` in the filter. Wait for `DELTA_PRUNE_366_DAYS` to succeed. The graph uses COPY load history for Bronze, appends unseen files to Silver, and recalculates daily summaries whose trade count differs from Silver. Gold models merge affected dates. Neither root accepts a custom backfill interval.

| Operational question | What to do |
|---|---|
| A summary day is missing | Verify that its Silver trades exist and the staged range is complete through yesterday. Run DELTA to rebuild the missing summary and update Gold. |
| A corrected file has the same name or a price changed without changing the trade count | File-level exclusion and count-based change detection can skip that correction. Reconcile the affected trades, then explicitly rebuild the affected layers. Use FULL only when landing contains the complete history you intend to rebuild. |
| A task failed halfway through | Inspect the first failed task and its error. Earlier tasks may already have committed. Correct the source or deployment issue and check the persisted data before replaying. |
| What gets pruned? | After Gold succeeds, DELTA removes matching stage files and BTCUSDT rows in Bronze, Silver and Gold dated strictly before UTC today minus 366 days. Keep source archives externally if you need to reproduce old SMA windows or the original cumulative CVD baseline. FULL does not prune. |
| How do I deploy a code change? | Push to the configured repository's `main`, wait for active graphs to finish, then run [the redeployment script](setup_redeploy/01_redeploy_orchestration.sql). It refreshes the dbt project, staged loader, procedures and graphs. |

## Benchmark results

The captured [row counts](img/snowflake-count-rows.png) show 1,107,431,071 Bronze rows, the same number of Silver trades and 312 rows per daily output. The [FULL](img/snowflake-full-pipeline.png) and [DELTA](img/snowflake-delta-pipeline.png) task histories each show ten successful tasks.

An earlier benchmark covering 310 days measured **31 min 22 s** and **0.704936 attributed compute credits** for one successful FULL run. Four successful FULL runs ranged from **24 min 45 s to 65 min 42 s**. Those measurements exclude local download, conversion and upload. Attributed compute excludes warehouse idle time, so it represents only part of the account's cost.

To measure your own run, record its UTC interval, warehouse size and number of staged days. Inspect the evaluation queries and adjust their time windows to match. [Data and row counts](pipeline_evaluation/data.sql) · [Warehouse and query costs](pipeline_evaluation/costs.sql)
