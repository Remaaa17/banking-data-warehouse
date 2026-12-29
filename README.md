# Banking Data Warehouse

A SQL Server data warehouse for card transactions, customers and exchange rates. Data from CSV files, JSON files and a separate SQL Server database passes through **Bronze, Silver and Gold** layers into a star schema for Power BI, with both a **full** and an **incremental** load.

> **Project status: in progress.** The SSIS pipeline works from start to finish with sample data and live exchange rates, for both full and incremental loads. Next are the full Kaggle dataset and the Power BI report. See the [build plan](docs/plan.md).

## Architecture

```mermaid
flowchart LR
    A[Monthly CSV files<br/>transactions] --> B
    C[Monthly JSON files<br/>fraud labels] --> B
    D[BankSource database<br/>customers and cards] --> B
    E[Merchant codes<br/>JSON] --> B
    F[Exchange rates<br/>live API] --> B
    B[Bronze<br/>data as received] --> S[Silver<br/>clean and typed]
    S --> G[Gold<br/>star schema]
    S -. bad rows .-> R[Rejected rows<br/>with a reason]
    G -.-> P[Power BI<br/>planned]
```

| Layer | What happens |
|---|---|
| **Bronze** | Stores the data as text, with the batch, source file and load time |
| **Silver** | Converts types, removes duplicates, rejects invalid rows. Full card numbers and CVVs stop before this layer |
| **Gold** | Star schema with customer and card history (SCD Type 2) |

## SSIS packages

| Package | What it does |
|---|---|
| `Master` | Starts a batch, empties the warehouse on a full load, runs the other packages, and records success or failure |
| `Bronze_Files` | Loops over the monthly CSV and JSON files and loads only the new ones |
| `Bronze_BankSource` | Loads customers and cards changed since the last run |
| `Bronze_ExchangeRates` | Downloads the missing dates from the [Frankfurter API](https://frankfurter.dev) and loads them |
| `Silver`, `Gold` | Run the T-SQL procedures for each layer |

## Star schema

```mermaid
erDiagram
    DimDate ||--o{ FactTransaction : DateKey
    DimCustomer ||--o{ FactTransaction : CustomerKey
    DimCard ||--o{ FactTransaction : CardKey
    DimMerchant ||--o{ FactTransaction : MerchantKey
    DimMCC ||--o{ FactTransaction : MCCKey
    DimDate ||--o{ FactExchangeRate : DateKey
    DimCurrency ||--o{ FactExchangeRate : CurrencyKey
```

## Highlights

- **Incremental loads:** a file log and watermarks make sure only new files and changed records are processed.
- **Safe reruns:** a failed run is repeated without creating duplicates, and loading the same month twice adds nothing.
- **History:** when a customer or card changes, a new version starts and older transactions keep the old one.
- **Data quality:** invalid rows are stored with the reason they were rejected. Transactions without a fraud label show as "Unlabelled", not as "Not fraud".
- **Missing rates:** weekends without an exchange rate use the last known one, and those rows are marked.

## Test results

Runs of the `Master` package in Visual Studio with the sample data (24 and 29 December 2026):

| Run | New transactions | Total in Gold |
|---|---|---|
| Full load, to December 2012 | 1,447 | 1,447 |
| Incremental, January 2013 | 752 | 2,199 |
| Incremental, February 2013, after 5 customers and 10 cards changed | 710 | 2,909 |
| February again | 0 | 2,909 |

Afterwards the total amount in Silver and Gold was equal (387,982.02), and exactly those 5 customers and 10 cards had two versions. The incremental runs took 7 to 13 seconds.

`tests/02_test_pipeline.sql` runs a full load, two incremental loads, a repeated load and a batch of broken rows. All 16 checks pass on SQL Server 2025 LocalDB with the sample data. For example:

| Check | Result |
|---|---|
| Full load (Nov and Dec 2012) | 1,447 transactions |
| After the January and February loads | 2,909, every transaction in the sample |
| Loading February again | 0 added |
| Total amount in Silver and Gold | Equal |
| Customers and cards with two versions | 5 and 10, as expected |
| Broken rows | 2 rejected, a duplicate kept once |

## Run it yourself (Windows)

You need **SSMS**, **Python 3.9 or later**, and SQL Server 2022 or later. The free **LocalDB** that comes with Visual Studio's *Data storage and processing* workload is enough for the sample: connect to `(localdb)\MSSQLLocalDB`.

1. Clone the project to `C:\Projects\banking-dwh`. For another folder, change the path at the top of `sql\02_load_bank_source.sql` and `tests\02_test_pipeline.sql`.
2. Create the sample data:

   ```
   cd C:\Projects\banking-dwh
   python data_prep\make_sample.py
   python data_prep\split_data.py
   ```

3. In SSMS, run the files in the `sql` folder in order, from `01` to `08`.
4. Run `tests\01_check_setup.sql`, then `tests\02_test_pipeline.sql`. Every line should say **PASS**.

To run the SSIS pipeline, install the **SSIS Projects 2022+** extension and open `ssis\BankingDWH.sln`:

1. In *Project > BankingDWH Properties > Debugging*, set **StartObjectID** to `Master.dtsx`. Otherwise Visual Studio may run a child package by itself.
2. In `Project.params`, set `LoadType` (`Full` or `Incremental`) and `LoadThroughMonth` (for example `2013_01`).
3. Press **Start**. Run a full load first.

Python tests: `python -m unittest discover -s data_prep`

## Project structure

| Folder | Contents |
|---|---|
| `data_prep` | Python scripts that create the sample and split the source into monthly files, with unit tests |
| `sql` | Databases, control tables, Bronze, Silver and Gold tables and load procedures |
| `ssis` | SSIS solution with six packages |
| `tests` | Setup check and pipeline test |
| `docs` | Build plan |

## About the data

The project is designed for the [Financial Transactions Dataset](https://www.kaggle.com/datasets/computingvictor/transactions-fraud-datasets) on Kaggle, which is synthetic and has about 13 million transactions. Results so far use a small sample invented by `make_sample.py`, and `tests/02_test_pipeline.sql` uses invented exchange rates. The SSIS pipeline downloads real ones. No real customers or cards are used.
