# Banking Data Warehouse: Build Plan

**Goal:** an SSIS pipeline that loads banking data through Bronze, Silver and Gold, with a full and an incremental load, ready for Power BI.

**Architecture:** SSIS controls the flow and moves data into Bronze. T-SQL procedures build Silver and Gold. Control tables in the `etl` schema make every load repeatable.

**Tools:** Visual Studio with the SSIS Projects 2022+ extension, SQL Server 2022 Developer edition, SSMS, Python 3.9 or later (no extra packages).

## Rules for every phase

- Two databases: `BankSource` and `BankDW`. `BankDW` has the schemas `bronze`, `silver`, `gold` and `etl`.
- Object names use PascalCase, for example `bronze.Transactions`.
- Full load: files up to 2012-12. Incremental load: files from 2013-01.
- Bronze source columns are text. Card number and CVV never leave Bronze.
- Every Bronze row has `BatchId`, `SourceFile` and `LoadedAt`.
- Changes in `BankSource` use business dates (for example 2013-02-01), not today's date. Otherwise no 2013 transaction could match the changed customer.
- A phase is finished only when its check passes.
- Development uses `(localdb)\MSSQLLocalDB`, which comes with Visual Studio. The full SQL Server is needed for the complete dataset and for scheduled runs.
- No columnstore indexes: their inserts wait for memory on a laptop.

## Phase 1: Foundation

- [x] `data_prep/split_data.py`: split transactions and labels into monthly files
- [x] `data_prep/make_sample.py`: small invented dataset with the same file format
- [x] `sql/01` to `sql/04`: databases, source tables, control tables, Bronze tables
- [x] **Check:** `tests/01_check_setup.sql` shows PASS on every line (24 December 2026, on LocalDB)

## Phase 2: Bronze in SSIS

- [x] `sql/05`: procedures `etl.StartBatch`, `etl.FinishBatch`, `etl.ResetForFullLoad` and file control
- [x] Project parameters: `LoadType`, `LoadThroughMonth`, server name, landing folder
- [x] `Bronze_Files.dtsx`: loop over files that are not in `etl.FileLog`. For each file, delete its old rows, load it, then log it
- [x] `Bronze_BankSource.dtsx`: customers and cards where `modified_date` is later than the watermark
- [x] `Bronze_ExchangeRates.dtsx`: an Execute Process Task downloads the JSON from the Frankfurter API with curl; SQL loads it
- [x] **Check:** Bronze row counts equal file row counts; loading the same month again adds 0 rows

## Phase 3: Silver

- [x] `sql/06`: procedures for transactions, labels, customers, cards, merchant codes and exchange rates
- [x] `Silver.dtsx` runs them for the current batch
- [ ] **Check:** Bronze rows = Silver rows + rejected rows + duplicates; a broken test file lands in `etl.RejectedRows`

## Phase 4: Gold

- [x] `sql/07`: `gold.DimDate`, `DimCurrency`, `DimMCC`, `DimMerchant`. All except DimDate have an Unknown row (key -1); transactions with a bad date are rejected in Silver
- [x] `sql/07`: `gold.DimCustomer` and `gold.DimCard` as SCD Type 2. The first version is valid from 1900-01-01 so older transactions still match
- [x] `sql/07`: `gold.FactExchangeRate` (gaps filled with the last known rate) and `gold.FactTransaction`
- [x] `sql/08_simulate_changes.sql` with an effective date setting
- [x] **Check:** `tests/02_test_pipeline.sql` shows PASS on all 16 lines (24 December 2026, sample data, on LocalDB). It covers: total amount in Silver = Gold; each changed customer has two versions and one is current

## Phase 5: Full pipeline

- [x] `Master.dtsx` runs all packages from the `LoadType` parameter
- [ ] Test a failed SSIS run: error handling writes to `etl.BatchLog`; watermarks move only after success
- [x] **Check:** full load, then two incremental months, then the last month again with 0 new rows

## Phase 6: Portfolio finish

- [x] README screenshots and architecture diagram
- [ ] Data dictionary
- [ ] SQL Server Agent job for a scheduled run
- [x] `sql/09`: views for Power BI
- [x] Power BI project with three designed pages
- [x] Load the data into the report and check its numbers against Gold (29 December 2026)
- [x] Kaggle data for 2018 and 2019: 2,554,758 transactions, all 22 months equal to the source file (29 December 2026)

## Cases to test

1. An error text that contains a comma, such as "Bad PIN,Insufficient Balance", stays in one column.
2. A transaction with no fraud label shows "Unlabelled", never "No".
3. A run that fails halfway is repeated and leaves no duplicates.
4. A weekend transaction still gets an EGP rate. The API has no EGP rate on weekends.
5. Monthly files arriving in the wrong order still all load.
