/* Tests the whole pipeline with the small sample, without SSIS.
   It runs: full load (Nov-Dec 2012), January, changed customers, February,
   February again, and a batch with broken rows. Every line should say PASS.

   WARNING: this empties the warehouse. Run a full load afterwards.
   Works with the sample data only, not the full Kaggle data. */
USE BankDW;
GO
SET NOCOUNT ON;
SET XACT_ABORT ON;

/* >>> Change this if your project is in another folder. <<< */
DECLARE @Root nvarchar(260) = N'C:\Projects\banking-dwh\';

IF (SELECT COUNT(*) FROM BankSource.dbo.customers) <> 50
    THROW 50020, 'This test needs the 50-customer sample. Nothing was changed.', 1;

DROP TABLE IF EXISTS #savedCustomers, #savedCards, #results, #stage, #runs, #months;

/* Remember the source values, so the test can put them back. */
SELECT customer_id, address, yearly_income, credit_score, modified_date INTO #savedCustomers FROM BankSource.dbo.customers;
SELECT card_id, credit_limit, modified_date INTO #savedCards FROM BankSource.dbo.cards;

CREATE TABLE #results (Id int IDENTITY, CheckName varchar(70), Found varchar(50), Expected varchar(50));
CREATE TABLE #stage (
    id varchar(50), date varchar(50), client_id varchar(50), card_id varchar(50), amount varchar(50),
    use_chip varchar(50), merchant_id varchar(50), merchant_city nvarchar(100),
    merchant_state nvarchar(100), zip varchar(50), mcc varchar(50), errors varchar(200));
CREATE TABLE #runs (RunNo int, LoadType varchar(11), ThroughMonth char(7), ChangeDate date);
INSERT INTO #runs VALUES (1, 'Full', '2012_12', NULL), (2, 'Incremental', '2013_01', NULL),
                         (3, 'Incremental', '2013_02', '20130201'), (4, 'Incremental', '2013_02', NULL);
CREATE TABLE #months (Month char(7));
INSERT INTO #months VALUES ('2012_11'), ('2012_12'), ('2013_01'), ('2013_02');

DECLARE @Run int = 1, @LoadType varchar(11), @Through char(7), @Change date, @Batch int,
        @Month char(7), @File nvarchar(260), @Path nvarchar(400), @Load bit, @sql nvarchar(max);

BEGIN TRY
WHILE @Run <= 4
BEGIN
    SELECT @LoadType = LoadType, @Through = ThroughMonth, @Change = ChangeDate FROM #runs WHERE RunNo = @Run;
    IF @Change IS NOT NULL EXEC BankSource.dbo.SimulateChanges @EffectiveDate = @Change;

    EXEC etl.StartBatch @LoadType, @Batch OUTPUT;
    IF @LoadType = 'Full' EXEC etl.ResetForFullLoad;

    /* Bronze: monthly files */
    SET @Month = '';
    WHILE 1 = 1
    BEGIN
        SELECT @Month = MIN(Month) FROM #months WHERE Month > @Month;
        IF @Month IS NULL BREAK;

        SET @File = CONCAT(N'transactions_', @Month, N'.csv');
        EXEC etl.ShouldLoadFile 'Transactions', @File, @Through, @Load OUTPUT;
        IF @Load = 1
        BEGIN
            TRUNCATE TABLE #stage;
            /* These files always have Windows line endings. */
            SET @sql = N'BULK INSERT #stage FROM ''' + REPLACE(@Root, N'''', N'''''') + N'data\landing\transactions\' + @File
                     + N''' WITH (FORMAT = ''CSV'', FIRSTROW = 2, FIELDQUOTE = ''"'', ROWTERMINATOR = ''0x0d0a'', CODEPAGE = ''65001'', MAXERRORS = 0);';
            EXEC sys.sp_executesql @sql;
            EXEC etl.StartFile 'Transactions', @File;
            INSERT INTO bronze.Transactions (id, date, client_id, card_id, amount, use_chip, merchant_id,
                merchant_city, merchant_state, zip, mcc, errors, BatchId, SourceFile)
            SELECT id, date, client_id, card_id, amount, use_chip, merchant_id,
                merchant_city, merchant_state, zip, mcc, errors, @Batch, @File FROM #stage;
            EXEC etl.FinishFile 'Transactions', @File, @Batch;
        END;

        SET @File = CONCAT(N'fraud_labels_', @Month, N'.json');
        EXEC etl.ShouldLoadFile 'FraudLabels', @File, @Through, @Load OUTPUT;
        IF @Load = 1
        BEGIN
            EXEC etl.StartFile 'FraudLabels', @File;
            SET @Path = CONCAT(@Root, N'data\landing\fraud_labels\', @File);
            EXEC bronze.LoadJsonFile 'FraudLabels', @Path, @File, @Batch;
            EXEC etl.FinishFile 'FraudLabels', @File, @Batch;
        END;
    END;

    /* Bronze: other sources */
    SET @Path = CONCAT(@Root, N'data\landing\reference\mcc_codes.json');
    EXEC bronze.LoadJsonFile 'MccCodes', @Path, N'mcc_codes.json', @Batch;
    SET @Path = CONCAT(@Root, N'tests\test_rates.json');
    EXEC bronze.LoadJsonFile 'ExchangeRates', @Path, N'test_rates.json', @Batch;

    INSERT INTO bronze.Customers
    SELECT customer_id, birth_year, birth_month, gender, address, latitude, longitude, current_age,
           retirement_age, per_capita_income, yearly_income, total_debt, credit_score, num_credit_cards,
           CONVERT(varchar(19), modified_date, 120), @Batch, N'BankSource', SYSDATETIME()
    FROM BankSource.dbo.customers
    WHERE modified_date > (SELECT LastValue FROM etl.Watermark WHERE SourceName = 'Customers');
    INSERT INTO bronze.Cards
    SELECT card_id, customer_id, card_brand, card_type, card_number, expires, cvv, has_chip,
           num_cards_issued, credit_limit, acct_open_date, year_pin_last_changed, card_on_dark_web,
           CONVERT(varchar(19), modified_date, 120), @Batch, N'BankSource', SYSDATETIME()
    FROM BankSource.dbo.cards
    WHERE modified_date > (SELECT LastValue FROM etl.Watermark WHERE SourceName = 'Cards');

    /* Silver, then Gold */
    EXEC silver.LoadTransactions @Batch;
    EXEC silver.LoadFraudLabels @Batch;
    EXEC silver.LoadCustomers @Batch;
    EXEC silver.LoadCards @Batch;
    EXEC silver.LoadMccCodes @Batch;
    EXEC silver.LoadExchangeRates @Batch;
    EXEC gold.LoadDimMCC @Batch;
    EXEC gold.LoadDimMerchant @Batch;
    EXEC gold.LoadDimCustomer @Batch;
    EXEC gold.LoadDimCard @Batch;
    EXEC gold.LoadFactExchangeRate @Batch;
    EXEC gold.LoadFactTransaction @Batch;
    EXEC etl.FinishBatch @Batch, 'Succeeded';

    INSERT INTO #results (CheckName, Found, Expected)
    SELECT CONCAT('Run ', @Run, ' (', @LoadType, ' to ', @Through, '): fact rows'), COUNT(*),
           CHOOSE(@Run, '1447', '2199', '2909', '2909') FROM gold.FactTransaction;
    IF @Run = 4
        INSERT INTO #results (CheckName, Found, Expected)
        SELECT 'Repeated February loads no transactions', COUNT(*), '0' FROM bronze.Transactions WHERE BatchId = @Batch;
    SET @Run += 1;
END;

INSERT INTO #results (CheckName, Found, Expected)
SELECT 'Total amount: Silver equals Gold', (SELECT SUM(AmountUSD) FROM gold.FactTransaction), SUM(Amount) FROM silver.Transactions;
INSERT INTO #results (CheckName, Found, Expected)
SELECT 'Rows with a fraud label', COUNT(*), '1946' FROM gold.FactTransaction WHERE FraudStatus <> 'Unlabelled';
INSERT INTO #results (CheckName, Found, Expected)
SELECT 'Fact rows without a customer, card, merchant or MCC', COUNT(*), '0' FROM gold.FactTransaction
WHERE CustomerKey = -1 OR CardKey = -1 OR MerchantKey = -1 OR MCCKey = -1;
INSERT INTO #results (CheckName, Found, Expected)
SELECT 'Customers with two versions', COUNT(*), '5' FROM (
    SELECT CustomerId FROM gold.DimCustomer GROUP BY CustomerId HAVING COUNT(*) = 2) AS x;
INSERT INTO #results (CheckName, Found, Expected)
SELECT 'Cards with two versions', COUNT(*), '10' FROM (
    SELECT CardId FROM gold.DimCard GROUP BY CardId HAVING COUNT(*) = 2) AS x;
INSERT INTO #results (CheckName, Found, Expected)
SELECT 'Customers without exactly one current version', COUNT(*), '0' FROM (
    SELECT CustomerId FROM gold.DimCustomer GROUP BY CustomerId HAVING SUM(CONVERT(int, IsCurrent)) <> 1) AS x;
INSERT INTO #results (CheckName, Found, Expected)
SELECT 'Transactions linked to the wrong customer version', COUNT(*), '0'
FROM gold.FactTransaction AS f
JOIN gold.DimDate AS d ON d.DateKey = f.DateKey
JOIN gold.DimCustomer AS c ON c.CustomerKey = f.CustomerKey
WHERE d.FullDate < c.ValidFrom OR d.FullDate >= c.ValidTo;
INSERT INTO #results (CheckName, Found, Expected)
SELECT 'Saturday 5 Jan 2013 uses the last EGP rate', COUNT(*), '1'
FROM gold.FactExchangeRate AS s
JOIN gold.FactExchangeRate AS f ON f.CurrencyKey = s.CurrencyKey AND f.DateKey = 20130104 AND f.RatePerUSD = s.RatePerUSD
WHERE s.DateKey = 20130105 AND s.CurrencyKey = 4 AND s.IsCarriedForward = 1;
INSERT INTO #results (CheckName, Found, Expected)
SELECT 'Error text with a comma stays in one column', CASE WHEN COUNT(*) > 0 THEN 'yes' ELSE 'no' END, 'yes'
FROM gold.FactTransaction WHERE ErrorText = 'Bad PIN,Insufficient Balance';

/* Broken rows: two are rejected; the third appears twice and is kept once. */
EXEC etl.StartBatch 'Incremental', @Batch OUTPUT;
INSERT INTO bronze.Transactions (id, date, client_id, card_id, amount, use_chip, merchant_id, merchant_city, merchant_state, zip, mcc, errors, BatchId, SourceFile)
VALUES ('9000001', '2013-02-30 10:00:00', '1', '1', '$5.00', 'Swipe Transaction', '1', 'Miami', 'FL', '33101.0', '5411', '', @Batch, N'broken.csv'),
       ('9000002', '2013-02-20 10:00:00', '1', '1', 'abc',   'Swipe Transaction', '1', 'Miami', 'FL', '33101.0', '5411', '', @Batch, N'broken.csv'),
       ('9000003', '2013-02-20 10:00:00', '1', '1', '$5.00', 'Swipe Transaction', '1', 'Miami', 'FL', '33101.0', '5411', '', @Batch, N'broken.csv'),
       ('9000003', '2013-02-20 10:00:00', '1', '1', '$5.00', 'Swipe Transaction', '1', 'Miami', 'FL', '33101.0', '5411', '', @Batch, N'broken.csv');
EXEC silver.LoadTransactions @Batch;
EXEC etl.FinishBatch @Batch, 'Succeeded';
INSERT INTO #results (CheckName, Found, Expected)
SELECT 'Broken rows are rejected', COUNT(*), '2' FROM etl.RejectedRows WHERE BatchId = @Batch;
INSERT INTO #results (CheckName, Found, Expected)
SELECT 'Duplicate row is kept once', COUNT(*), '1' FROM silver.Transactions WHERE BatchId = @Batch;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK;
    INSERT INTO #results (CheckName, Found, Expected)
    VALUES ('STOPPED BY AN ERROR', LEFT(CONCAT(ERROR_PROCEDURE(), ' line ', ERROR_LINE()), 50), 'no error');
    PRINT ERROR_MESSAGE();
END CATCH;

/* Put the source database back as it was. */
UPDATE c SET address = o.address, yearly_income = o.yearly_income, credit_score = o.credit_score, modified_date = o.modified_date
FROM BankSource.dbo.customers AS c JOIN #savedCustomers AS o ON o.customer_id = c.customer_id;
UPDATE c SET credit_limit = o.credit_limit, modified_date = o.modified_date
FROM BankSource.dbo.cards AS c JOIN #savedCards AS o ON o.card_id = c.card_id;

SELECT CASE WHEN Found = Expected THEN 'PASS' ELSE 'FAIL' END AS Result, CheckName,
       Found, Expected
FROM #results ORDER BY Id;
DROP TABLE #savedCustomers, #savedCards, #results, #stage, #runs, #months;
GO
