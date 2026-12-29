# Banking Data Warehouse

A SQL Server data warehouse for card transactions, customers and exchange rates. Data from CSV files, JSON files and a separate SQL Server database passes through **Bronze, Silver and Gold** layers into a star schema for Power BI, with both a **full** and an **incremental** load.

> The warehouse holds **2,554,758 transactions** (January 2018 to October 2019) from the Kaggle dataset, loaded by SSIS with one full and two incremental loads. A five-page Power BI report shows the results. See the [build plan](docs/plan.md).

## Dashboard

![Card spending](docs/dashboard/overview.jpg)

| Fraud and errors | Warehouse loads |
|---|---|
| ![Fraud and errors](docs/dashboard/fraud.jpg) | ![Warehouse loads](docs/dashboard/loads.jpg) |

![Risk and currency](docs/dashboard/risk.jpg)

| Page | What it answers |
|---|---|
| Card spending | How much is spent, where, and how |
| Customers | Customer segments, the share of the highest spenders, spend by age, unused cards |
| Risk and currency | Debt against income, high-risk customers, and the effect of the EGP exchange rate |
| Fraud and errors | Fraud by month, category and entry method, and why transactions fail |
| Warehouse loads | Every pipeline run and the months it added |

### Findings

The data is synthetic, so these describe the dataset and not real bank customers.

- Spending is flat: January to October was $49.69M in 2018 and $49.48M in 2019 (-0.4%).
- The top 20% of active customers make 39% of the spending.
- 129 of 2,000 customers are high risk, and they make 4.7% of the spending. High risk is a simple rule made for this report: debt of at least twice the yearly income, and a credit score below 670.
- The US dollar fell from 17.69 to 16.23 EGP between January 2018 and October 2019. This lowered the EGP value of the spending by about 29 million.
- 61% of failed transactions have only one reason: insufficient balance.
- 781 customers never appear in the 10 years of Kaggle transactions, so "no transactions" is a gap in the dataset, not customer behaviour.

The report reads views in the `report` schema. All 33 measures are in one `_Measures` table with folders. Amounts can be shown in another currency, converted at the rate of each day.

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
    G --> P[Power BI<br/>report]
```

| Layer | What happens |
|---|---|
| **Bronze** | Stores the data as text, with the batch, source file and load time |
| **Silver** | Converts types, removes duplicates, rejects invalid rows. Full card numbers and CVVs stop before this layer |
| **Gold** | Star schema with customer and card history (SCD Type 2) |

## How it works, step by step

**1. Prepare the files.** `split_data.py` splits the Kaggle files into one CSV and one JSON file per month, the way a bank system would deliver them.

**2. Run the SSIS pipeline.** The `Master` package loads the three layers in order and records whether the run succeeded or failed. This is the last incremental load, so the step that empties the warehouse was skipped:

<img src="docs/pipeline/ssis_master.png" width="420" alt="Master package after a successful run">

**3. Bronze to Silver to Gold.** Rows in each layer after the three loads:

![Rows in each layer](docs/pipeline/sql_layers.png)

- Fraud labels become a column of `FactTransaction`, so they have no Gold table.
- Merchant categories are loaded on every run, so Bronze has them three times and Silver keeps one of each.
- Exchange rates grow in Gold because missing days, such as weekends, use the last known rate.
- Customers, cards and categories have one extra row in Gold, for "Unknown".

**4. Log every run.** `s` is the run time in seconds:

![Pipeline runs](docs/pipeline/sql_runs.png)

**5. Check against the source.** Rows and amounts are equal in all 22 months:

![Comparison with the source file](docs/pipeline/sql_check.png)

**6. Report.** Power BI reads the views in the `report` schema.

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

## Results with the Kaggle data

Runs of the `Master` package in Visual Studio on a laptop with 16 GB of memory (29 December 2026):

| Run | New transactions | Total in Gold | Time |
|---|---|---|---|
| Full load, 2018 | 1,394,792 | 1,394,792 | 16 min |
| Incremental, January to June 2019 | 690,010 | 2,084,802 | 3 min 46 s |
| Incremental, July to October 2019 | 469,956 | 2,554,758 | 7 min 26 s |

The row count and total amount were calculated separately from the original CSV file and compared with Gold. **All 22 months are equal**, with a total of $109,102,373.25. No rows were rejected, and every transaction was matched to a customer, card, merchant and category.

## Test results with the sample data

Runs of the `Master` package with a small invented sample, which also test the history and repeated loads (24 and 29 December 2026):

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

3. In SSMS, run the files in the `sql` folder in order, from `01` to `09`.
4. Run `tests\01_check_setup.sql`, then `tests\02_test_pipeline.sql`. Every line should say **PASS**.

To run the SSIS pipeline, install the **SSIS Projects 2022+** extension and open `ssis\BankingDWH.sln`:

1. In *Project > BankingDWH Properties > Debugging*, set **StartObjectID** to `Master.dtsx`. Otherwise Visual Studio may run a child package by itself.
2. In `Project.params`, set `LoadType` (`Full` or `Incremental`) and `LoadThroughMonth` (for example `2013_01`).
3. Press **Start**. Run a full load first.

### Using the Kaggle data

1. Download the dataset from Kaggle and unzip its five files into `data\kaggle\raw`.
2. Split it into monthly files. The two month options are optional and keep only part of the data:

   ```
   python data_prep\split_data.py --raw data\kaggle\raw --out data\kaggle --from-month 2018_01 --to-month 2019_10
   ```

3. In `sql\02_load_bank_source.sql`, set the folder to `C:\Projects\banking-dwh\data\kaggle\source\` and run it.
4. In `Project.params`, set `LandingFolder` to `C:\Projects\banking-dwh\data\kaggle\landing`. Run a full load through `2018_12`, then incremental loads for 2019.

LocalDB allows 10 GB per database, which may be too small for all 13 million transactions. SQL Server Developer edition has no such limit.

To open the report, use Power BI Desktop with `powerbi\BankingDWH.pbip` and press **Refresh**.

Python tests: `python -m unittest discover -s data_prep`

## Project structure

| Folder | Contents |
|---|---|
| `data_prep` | Python scripts that create the sample and split the source into monthly files, with unit tests |
| `sql` | Databases, control tables, Bronze, Silver and Gold tables and load procedures |
| `ssis` | SSIS solution with six packages |
| `powerbi` | Power BI project (five report pages), in text files |
| `tests` | Setup check and pipeline test |
| `docs` | Build plan, dashboard pictures and the report's logo |

## About the data

The transactions, customers and cards come from the [Financial Transactions Dataset](https://www.kaggle.com/datasets/computingvictor/transactions-fraud-datasets) on Kaggle. It is synthetic and has about 13 million transactions; this warehouse holds the 2.55 million from 2018 and 2019. Exchange rates are real. The small sample used for the tests is invented by `make_sample.py`. "Marodine Finance" in the report is a made-up company. No real customers or cards are used, and the data files are not in this repository.
