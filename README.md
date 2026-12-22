# Bitcoin Pipeline Benchmark · Snowflake

Load one day of Binance BTCUSDT spot trades into Snowflake and query the closing price, volume-weighted average price (VWAP) and cumulative volume delta (CVD). Then add a second day without rebuilding the first.

Local Python prepares the files. Snowflake Tasks run the SQL loader, data quality checks and dbt models. The first run uses a single daily archive to keep trial compute usage small.

## 1. Prepare your computer and account

- Open a [Snowflake trial](https://signup.snowflake.com/) and sign in to Snowsight. Use an isolated account where you can use `ACCOUNTADMIN`, the role in [profiles.yml](profiles.yml).
- Install Git and Python 3 with pip. Allow space for a ZIP, its extracted CSV and a Parquet copy.
- In a terminal, clone the repository and create a virtual environment.

```sh
git clone https://github.com/saradfrz/bitcoin-pipeline-benchmark-snowflake.git
cd bitcoin-pipeline-benchmark-snowflake
python -m venv .venv
```

Activate it with `.venv\Scripts\Activate.ps1` in Windows PowerShell or `source .venv/bin/activate` in Bash. Use `py` or `python3` to create the environment if your system uses that command.

```sh
python -m pip install requests pyarrow
```

Keep this terminal in the repository root. Snowflake fetches the public `main` branch separately, so you can skip local dbt setup and GitHub credentials.

## 2. Connect Snowflake to the repository

In Snowsight, create a SQL file in **Projects → Workspaces → My Workspace**. Run the following once. Keep the warehouse name and the capitalization of `"Snowflake"` exactly as shown.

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

For a public fork, change both the allowed prefix here and the repository `ORIGIN` in installer 05 before running it. Push the desired files to your fork’s `main` branch.

## 3. Install the database and tasks

Run **all statements** from each file below in Snowsight, in order. Keep the role and warehouse from step 2 selected. Stop at the first error.

| File | What to check |
| --- | --- |
| [01_create_namespaces.sql](setup_init/01_create_namespaces.sql) | Database `BTC_TRADING`, four schemas and stages exist. |
| [02_create_bronze_layer.sql](setup_init/02_create_bronze_layer.sql) | The raw trades table exists. An empty stage is expected. |
| [03_create_silver_layer.sql](setup_init/03_create_silver_layer.sql) | The typed trades table exists. dbt builds the daily summary during processing. |
| [04_create_gold_layer.sql](setup_init/04_create_gold_layer.sql) | Four indicator tables exist. |
| [05_deploy_orchestration.sql](setup_init/05_deploy_orchestration.sql) | The final results list dbt project `BINANCE`, two quality procedures and both task graphs. |

The two root tasks should be suspended. You will start them manually. Leave the child tasks enabled.

## 4. Prepare one day locally

Find the archive for **two days ago in UTC** in the [Binance Spot directory](https://data.binance.vision/?prefix=data/spot/daily/trades/BTCUSDT/). This leaves yesterday for your first update. Use dates from January 2025 onward because the models expect microsecond timestamps.

In [local/download_files_locally.py](local/download_files_locally.py), replace the block from `folder =` through the downloader constructor. Keep the imports, `downloader.run()` and conversion loop. The code below selects one day automatically in the script’s `DD/MM/YYYY` format.

```python
from datetime import datetime, timedelta, timezone

day = datetime.now(timezone.utc).date() - timedelta(days=2)
folder = Path.home() / "btc-snowflake-data" / day.isoformat()
folder.mkdir(parents=True, exist_ok=True)
downloader = BinanceTradeDownloader(
    start_date=day.strftime("%d/%m/%Y"),
    end_date=day.strftime("%d/%m/%Y"),
    volume=str(folder),
)
```

Run from the repository root.

```sh
python local/download_files_locally.py
```

Check the printed output directory for one nonempty `BTCUSDT-trades-YYYY-MM-DD.parquet`. A separate folder per day keeps the conversion loop from reprocessing older CSVs.

## 5. Upload and validate

In Snowsight, choose **Add Data → Load files into a Stage**. Select **BTC_TRADING → BINANCE_BRONZE → LANDING_ZONE**. Upload only the Parquet file to the stage root and preserve its name.

If the file exceeds the [browser upload limit](https://docs.snowflake.com/en/user-guide/data-load-local-file-system-stage-ui), use a connected SnowSQL or Snowflake CLI session. Replace the example path with the absolute file path.

```sql
PUT 'file:///absolute/path/to/file.parquet'
  @BTC_TRADING.BINANCE_BRONZE.LANDING_ZONE AUTO_COMPRESS=FALSE;
```

Back in Snowsight, check the stage before processing.

```sql
LIST @BTC_TRADING.BINANCE_BRONZE.LANDING_ZONE;
CALL BTC_TRADING.ORCHESTRATION.DQ_LANDING_SCOPE('FULL');
```

Expect one file and the same date for `lo` and `hi`. If the dates differ, inspect the stage before continuing.

## 6. Build the tables

> **Warning** — FULL clears the pipeline tables after the landing check passes. It rebuilds the staged history through D−2, where D is the UTC date at the start of the landing check. D−1 may already be staged. A missing D−2 stops the job before reset. Use it only for a fresh installation or an intentional rebuild with all required files present.

```sql
EXECUTE TASK BTC_TRADING.ORCHESTRATION.BINANCE_BITCOIN_FULL;
```

The command submits the run. Refresh this query until all ten tasks in that run show `SUCCEEDED`, including the four Gold tasks. Keep the stage unchanged until processing finishes.

```sql
SELECT graph_run_group_id, name, state, scheduled_time, error_message
FROM TABLE(BTC_TRADING.INFORMATION_SCHEMA.TASK_HISTORY(RESULT_LIMIT => 1000))
WHERE database_name = 'BTC_TRADING' AND schema_name = 'ORCHESTRATION'
  AND scheduled_time <= CURRENT_TIMESTAMP()
ORDER BY scheduled_time DESC;
```

## 7. Verify the first day

```sql
SELECT s.data AS trade_date, s.quantidade_trades AS trade_count,
       s.preco_fechamento AS close_usdt, v.vwap_diario AS vwap_usdt,
       c.cvd_btc, a.sma_50d, b.sma_200d,
       CASE WHEN v.data IS NULL OR c.data IS NULL
              OR a.data IS NULL OR b.data IS NULL
            THEN 'MISSING GOLD ROW' ELSE 'ALL FOUR PRESENT' END AS gold_status
FROM btc_trading.binance_silver.btcusdt_daily_trade_summary s
LEFT JOIN btc_trading.binance_gold.mart_btcusdt_vwap v
  ON s.symbol = v.symbol AND s.data = v.data
LEFT JOIN btc_trading.binance_gold.mart_btcusdt_cvd c
  ON s.symbol = c.symbol AND s.data = c.data
LEFT JOIN btc_trading.binance_gold.mart_btcusdt_sma_50d a
  ON s.symbol = a.symbol AND s.data = a.data
LEFT JOIN btc_trading.binance_gold.mart_btcusdt_sma_200d b
  ON s.symbol = b.symbol AND s.data = b.data
WHERE s.symbol = 'BTCUSDT'
ORDER BY s.data DESC
LIMIT 10;
```

For one input day, expect **one row** with the requested date, a positive trade count, closing price, VWAP and CVD, and `ALL FOUR PRESENT`. VWAP weights prices by BTC volume. CVD accumulates aggressive buy volume minus aggressive sell volume in BTC.

Both moving averages should be `NULL` until you have 50 and 200 daily closes respectively. The status checks whether the Gold rows exist even during this warm-up period. If the query returns no rows, check the Silver summary first.

## Add the next day

1. Once yesterday’s archive is published, change `timedelta(days=2)` to `timedelta(days=1)` and repeat steps 4–5. Keep the first file staged. Skip preparation if yesterday is already staged. If several days were missed, stage the missing history and rerun FULL through D−2 before DELTA.
2. Run the command below once. DELTA requires yesterday’s file and copies only that date. Check the range with `CALL BTC_TRADING.ORCHESTRATION.DQ_LANDING_SCOPE('DELTA');`.
3. Check task history through `DELTA_PRUNE_366_DAYS`, then repeat the verification query. For two consecutive input days, expect two dates and unchanged trade counts for the first.

```sql
EXECUTE TASK BTC_TRADING.ORCHESTRATION.BINANCE_BITCOIN_DELTA;
```

DELTA uses COPY history and Silver filenames to skip processed inputs. It updates missing summaries and days with changed trade counts. After Gold succeeds, it removes matching files and rows older than the 366-day cutoff. Keep external archives for longer benchmarks.

## Troubleshooting and changes

| Symptom | Next step |
| --- | --- |
| Python cannot import the downloader | Run the command from the folder containing `src/` and `local/`. |
| No Parquet file | Check the requested UTC date in Binance. A missing archive may be skipped. |
| Installer 05 fails fetching Git | Compare the integration name, allowed URL, repository origin and branch with step 2. |
| A task fails | Read the earliest failure in that run. Check [quality rules](quality/) and [diagnostic SQL](debug_sql/) before retrying. Earlier tasks may have committed. |
| Replacing a file did nothing | A reused filename or unchanged trade count can hide corrections. Reconcile the trades before choosing a rebuild. |

For model changes, inspect [etl/](etl/), push to the configured branch and use [setup_redeploy/](setup_redeploy/) while both graphs are idle. To measure a run, set the time range in [pipeline_evaluation/](pipeline_evaluation/) to your run and record warehouse size, input days and elapsed time separately from local preparation.
