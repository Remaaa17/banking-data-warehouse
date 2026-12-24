/* Silver: clean data with correct types, one row per business key.
   Each procedure handles the Bronze rows of one batch. It replaces rows that
   already exist, so running it twice gives the same result.
   WARNING: running this file again deletes all Silver data. */
USE BankDW;
GO
DROP TABLE IF EXISTS silver.Transactions;
DROP TABLE IF EXISTS silver.FraudLabels;
DROP TABLE IF EXISTS silver.Customers;
DROP TABLE IF EXISTS silver.Cards;
DROP TABLE IF EXISTS silver.MccCodes;
DROP TABLE IF EXISTS silver.ExchangeRates;
GO
CREATE TABLE silver.Transactions (
    TransactionId   bigint         NOT NULL CONSTRAINT PK_sTransactions PRIMARY KEY,
    TransactionTime datetime2(0)   NOT NULL,
    CustomerId      int            NOT NULL,
    CardId          int            NOT NULL,
    Amount          decimal(12, 2) NOT NULL,
    IsRefund        bit            NOT NULL,
    EntryMethod     varchar(20)    NOT NULL,
    MerchantId      int            NOT NULL,
    MerchantCity    nvarchar(100)  NOT NULL,
    MerchantState   nvarchar(100)  NOT NULL,
    ZipCode         varchar(10)    NOT NULL,
    MccCode         varchar(10)    NOT NULL,
    ErrorText       varchar(200)   NOT NULL,
    BatchId         int            NOT NULL,
    INDEX IX_sTransactions_Batch (BatchId)
);
CREATE TABLE silver.FraudLabels (
    TransactionId bigint NOT NULL CONSTRAINT PK_sFraudLabels PRIMARY KEY,
    IsFraud       bit    NOT NULL,
    BatchId       int    NOT NULL,
    INDEX IX_sFraudLabels_Batch (BatchId)
);
CREATE TABLE silver.Customers (
    CustomerId      int            NOT NULL CONSTRAINT PK_sCustomers PRIMARY KEY,
    BirthYear       smallint       NULL,
    Gender          varchar(20)    NULL,
    Address         nvarchar(200)  NULL,
    Latitude        decimal(9, 6)  NULL,
    Longitude       decimal(9, 6)  NULL,
    RetirementAge   smallint       NULL,
    PerCapitaIncome decimal(12, 2) NULL,
    YearlyIncome    decimal(12, 2) NULL,
    TotalDebt       decimal(12, 2) NULL,
    CreditScore     smallint       NULL,
    NumCreditCards  smallint       NULL,
    ModifiedDate    datetime2(0)   NOT NULL,
    BatchId         int            NOT NULL
);
/* No full card number and no CVV here. */
CREATE TABLE silver.Cards (
    CardId             int            NOT NULL CONSTRAINT PK_sCards PRIMARY KEY,
    CustomerId         int            NOT NULL,
    CardBrand          varchar(50)    NULL,
    CardType           varchar(50)    NULL,
    CardLastFour       char(4)        NULL,
    ExpiryMonth        date           NULL,
    HasChip            bit            NULL,
    NumCardsIssued     smallint       NULL,
    CreditLimit        decimal(12, 2) NULL,
    AccountOpenMonth   date           NULL,
    YearPinLastChanged smallint       NULL,
    IsOnDarkWeb        bit            NULL,
    ModifiedDate       datetime2(0)   NOT NULL,
    BatchId            int            NOT NULL
);
CREATE TABLE silver.MccCodes (
    MccCode     varchar(10)   NOT NULL CONSTRAINT PK_sMccCodes PRIMARY KEY,
    Description nvarchar(400) NOT NULL,
    BatchId     int           NOT NULL
);
CREATE TABLE silver.ExchangeRates (
    RateDate      date           NOT NULL,
    BaseCurrency  char(3)        NOT NULL,
    QuoteCurrency char(3)        NOT NULL,
    Rate          decimal(18, 8) NOT NULL,
    BatchId       int            NOT NULL,
    CONSTRAINT PK_sExchangeRates PRIMARY KEY (RateDate, BaseCurrency, QuoteCurrency)
);
GO
/* NULLIF(TRIM(x), '') is used before number conversions because SQL Server turns
   an empty text into 0, which would hide a missing value. */
CREATE OR ALTER PROCEDURE silver.LoadTransactions @BatchId int
AS
SET NOCOUNT ON;
SET XACT_ABORT ON;
DECLARE @Start datetime2(0) = SYSDATETIME(), @Read bigint, @Written bigint, @Rejected bigint;

SELECT t.*, b.SourceFile, b.id AS RawId,
       CONCAT_WS('|', b.id, b.date, b.client_id, b.card_id, b.amount, b.merchant_id) AS RawData,
       CASE WHEN t.TransactionId   IS NULL THEN 'Transaction id is missing or not a number'
            WHEN t.TransactionTime IS NULL THEN 'Date is missing or invalid'
            WHEN t.CustomerId      IS NULL THEN 'Customer id is missing or not a number'
            WHEN t.CardId          IS NULL THEN 'Card id is missing or not a number'
            WHEN t.Amount          IS NULL THEN 'Amount is missing or not a number'
            WHEN t.MerchantId      IS NULL THEN 'Merchant id is missing or not a number'
       END AS Reason
INTO #typed
FROM bronze.Transactions AS b
CROSS APPLY (
    SELECT
        TRY_CONVERT(bigint, NULLIF(TRIM(b.id), '')) AS TransactionId,
        TRY_CONVERT(datetime2(0), NULLIF(TRIM(b.date), ''), 120) AS TransactionTime,
        TRY_CONVERT(int, NULLIF(TRIM(b.client_id), '')) AS CustomerId,
        TRY_CONVERT(int, NULLIF(TRIM(b.card_id), '')) AS CardId,
        TRY_CONVERT(decimal(12, 2), NULLIF(REPLACE(REPLACE(TRIM(b.amount), '$', ''), ',', ''), '')) AS Amount,
        TRY_CONVERT(int, NULLIF(TRIM(b.merchant_id), '')) AS MerchantId,
        TRY_CONVERT(int, TRY_CONVERT(decimal(9, 1), NULLIF(TRIM(b.zip), ''))) AS ZipNumber,
        ISNULL(NULLIF(REPLACE(TRIM(b.use_chip), ' Transaction', ''), ''), 'Unknown') AS EntryMethod,
        CASE WHEN TRIM(b.merchant_city) = N'ONLINE' THEN N'Online'
             ELSE ISNULL(NULLIF(TRIM(b.merchant_city), N''), N'Unknown') END AS MerchantCity,
        ISNULL(TRIM(b.merchant_state), N'') AS MerchantState,
        ISNULL(NULLIF(TRIM(b.mcc), ''), 'Unknown') AS MccCode,
        ISNULL(TRIM(b.errors), '') AS ErrorText
) AS t
WHERE b.BatchId = @BatchId;
SET @Read = @@ROWCOUNT;

BEGIN TRANSACTION;

DELETE FROM etl.RejectedRows WHERE BatchId = @BatchId AND SourceName = 'Transactions';
INSERT INTO etl.RejectedRows (BatchId, SourceName, SourceFile, RowKey, Reason, RawData)
SELECT @BatchId, 'Transactions', SourceFile, RawId, Reason, RawData
FROM #typed WHERE Reason IS NOT NULL;
SET @Rejected = @@ROWCOUNT;

DELETE s FROM silver.Transactions AS s
WHERE EXISTS (SELECT 1 FROM #typed AS t WHERE t.TransactionId = s.TransactionId AND t.Reason IS NULL);

/* If an id appears twice, the row from the newest file is kept. */
INSERT INTO silver.Transactions
    (TransactionId, TransactionTime, CustomerId, CardId, Amount, IsRefund, EntryMethod,
     MerchantId, MerchantCity, MerchantState, ZipCode, MccCode, ErrorText, BatchId)
SELECT TransactionId, TransactionTime, CustomerId, CardId, Amount,
       CASE WHEN Amount < 0 THEN 1 ELSE 0 END, EntryMethod,
       MerchantId, MerchantCity, MerchantState,
       CASE WHEN ZipNumber IS NULL THEN '' ELSE RIGHT(CONCAT('00000', ZipNumber), 5) END,
       MccCode, ErrorText, @BatchId
FROM (
    SELECT *, ROW_NUMBER() OVER (PARTITION BY TransactionId ORDER BY SourceFile DESC) AS RowNo
    FROM #typed WHERE Reason IS NULL
) AS d
WHERE RowNo = 1;
SET @Written = @@ROWCOUNT;

COMMIT TRANSACTION;
EXEC etl.LogStep @BatchId, N'silver.LoadTransactions', @Start, @Read, @Written, @Rejected;
GO
CREATE OR ALTER PROCEDURE silver.LoadFraudLabels @BatchId int
AS
SET NOCOUNT ON;
SET XACT_ABORT ON;
DECLARE @Start datetime2(0) = SYSDATETIME(), @Read bigint, @Written bigint, @Rejected bigint;

SELECT TRY_CONVERT(bigint, NULLIF(TRIM(transaction_id), '')) AS TransactionId,
       CASE TRIM(is_fraud) WHEN 'Yes' THEN 1 WHEN 'No' THEN 0 END AS IsFraud,
       transaction_id AS RawId, is_fraud AS RawValue, SourceFile
INTO #typed
FROM bronze.FraudLabels WHERE BatchId = @BatchId;
SET @Read = @@ROWCOUNT;

BEGIN TRANSACTION;

DELETE FROM etl.RejectedRows WHERE BatchId = @BatchId AND SourceName = 'FraudLabels';
INSERT INTO etl.RejectedRows (BatchId, SourceName, SourceFile, RowKey, Reason, RawData)
SELECT @BatchId, 'FraudLabels', SourceFile, RawId,
       'Transaction id or label is not valid', CONCAT_WS('|', RawId, RawValue)
FROM #typed WHERE TransactionId IS NULL OR IsFraud IS NULL;
SET @Rejected = @@ROWCOUNT;

DELETE s FROM silver.FraudLabels AS s
WHERE EXISTS (SELECT 1 FROM #typed AS t WHERE t.TransactionId = s.TransactionId AND t.IsFraud IS NOT NULL);

INSERT INTO silver.FraudLabels (TransactionId, IsFraud, BatchId)
SELECT TransactionId, MAX(IsFraud), @BatchId
FROM #typed WHERE TransactionId IS NOT NULL AND IsFraud IS NOT NULL
GROUP BY TransactionId;
SET @Written = @@ROWCOUNT;

COMMIT TRANSACTION;
EXEC etl.LogStep @BatchId, N'silver.LoadFraudLabels', @Start, @Read, @Written, @Rejected;
GO
CREATE OR ALTER PROCEDURE silver.LoadCustomers @BatchId int
AS
SET NOCOUNT ON;
SET XACT_ABORT ON;
DECLARE @Start datetime2(0) = SYSDATETIME(), @Read bigint, @Written bigint, @Rejected bigint;

SELECT TRY_CONVERT(int, NULLIF(TRIM(customer_id), '')) AS CustomerId,
       TRY_CONVERT(smallint, NULLIF(TRIM(birth_year), '')) AS BirthYear,
       TRIM(gender) AS Gender, TRIM(address) AS Address,
       TRY_CONVERT(decimal(9, 6), latitude) AS Latitude,
       TRY_CONVERT(decimal(9, 6), longitude) AS Longitude,
       TRY_CONVERT(smallint, NULLIF(TRIM(retirement_age), '')) AS RetirementAge,
       TRY_CONVERT(decimal(12, 2), per_capita_income) AS PerCapitaIncome,
       TRY_CONVERT(decimal(12, 2), yearly_income) AS YearlyIncome,
       TRY_CONVERT(decimal(12, 2), total_debt) AS TotalDebt,
       TRY_CONVERT(smallint, NULLIF(TRIM(credit_score), '')) AS CreditScore,
       TRY_CONVERT(smallint, NULLIF(TRIM(num_credit_cards), '')) AS NumCreditCards,
       TRY_CONVERT(datetime2(0), NULLIF(TRIM(modified_date), ''), 120) AS ModifiedDate,
       customer_id AS RawId, SourceFile
INTO #typed
FROM bronze.Customers WHERE BatchId = @BatchId;
SET @Read = @@ROWCOUNT;

BEGIN TRANSACTION;

DELETE FROM etl.RejectedRows WHERE BatchId = @BatchId AND SourceName = 'Customers';
INSERT INTO etl.RejectedRows (BatchId, SourceName, SourceFile, RowKey, Reason)
SELECT @BatchId, 'Customers', SourceFile, RawId, 'Customer id or modified date is not valid'
FROM #typed WHERE CustomerId IS NULL OR ModifiedDate IS NULL;
SET @Rejected = @@ROWCOUNT;

DELETE s FROM silver.Customers AS s
WHERE EXISTS (SELECT 1 FROM #typed AS t WHERE t.CustomerId = s.CustomerId AND t.ModifiedDate IS NOT NULL);

INSERT INTO silver.Customers
    (CustomerId, BirthYear, Gender, Address, Latitude, Longitude, RetirementAge, PerCapitaIncome,
     YearlyIncome, TotalDebt, CreditScore, NumCreditCards, ModifiedDate, BatchId)
SELECT CustomerId, BirthYear, Gender, Address, Latitude, Longitude, RetirementAge, PerCapitaIncome,
       YearlyIncome, TotalDebt, CreditScore, NumCreditCards, ModifiedDate, @BatchId
FROM (
    SELECT *, ROW_NUMBER() OVER (PARTITION BY CustomerId ORDER BY ModifiedDate DESC) AS RowNo
    FROM #typed WHERE CustomerId IS NOT NULL AND ModifiedDate IS NOT NULL
) AS d
WHERE RowNo = 1;
SET @Written = @@ROWCOUNT;

COMMIT TRANSACTION;
EXEC etl.LogStep @BatchId, N'silver.LoadCustomers', @Start, @Read, @Written, @Rejected;
GO
CREATE OR ALTER PROCEDURE silver.LoadCards @BatchId int
AS
SET NOCOUNT ON;
SET XACT_ABORT ON;
DECLARE @Start datetime2(0) = SYSDATETIME(), @Read bigint, @Written bigint, @Rejected bigint;

/* Source months look like 09/2002. They become the first day of that month. */
SELECT TRY_CONVERT(int, NULLIF(TRIM(card_id), '')) AS CardId,
       TRY_CONVERT(int, NULLIF(TRIM(customer_id), '')) AS CustomerId,
       TRIM(card_brand) AS CardBrand, TRIM(card_type) AS CardType,
       RIGHT(TRIM(card_number), 4) AS CardLastFour,
       TRY_CONVERT(date, CONCAT(RIGHT(TRIM(expires), 4), LEFT(TRIM(expires), 2), '01'), 112) AS ExpiryMonth,
       CASE TRIM(has_chip) WHEN 'YES' THEN 1 WHEN 'NO' THEN 0 END AS HasChip,
       TRY_CONVERT(smallint, NULLIF(TRIM(num_cards_issued), '')) AS NumCardsIssued,
       TRY_CONVERT(decimal(12, 2), credit_limit) AS CreditLimit,
       TRY_CONVERT(date, CONCAT(RIGHT(TRIM(acct_open_date), 4), LEFT(TRIM(acct_open_date), 2), '01'), 112) AS AccountOpenMonth,
       TRY_CONVERT(smallint, NULLIF(TRIM(year_pin_last_changed), '')) AS YearPinLastChanged,
       CASE TRIM(card_on_dark_web) WHEN 'Yes' THEN 1 WHEN 'No' THEN 0 END AS IsOnDarkWeb,
       TRY_CONVERT(datetime2(0), NULLIF(TRIM(modified_date), ''), 120) AS ModifiedDate,
       card_id AS RawId, SourceFile
INTO #typed
FROM bronze.Cards WHERE BatchId = @BatchId;
SET @Read = @@ROWCOUNT;

BEGIN TRANSACTION;

DELETE FROM etl.RejectedRows WHERE BatchId = @BatchId AND SourceName = 'Cards';
INSERT INTO etl.RejectedRows (BatchId, SourceName, SourceFile, RowKey, Reason)
SELECT @BatchId, 'Cards', SourceFile, RawId, 'Card id, customer id or modified date is not valid'
FROM #typed WHERE CardId IS NULL OR CustomerId IS NULL OR ModifiedDate IS NULL;
SET @Rejected = @@ROWCOUNT;

DELETE s FROM silver.Cards AS s
WHERE EXISTS (SELECT 1 FROM #typed AS t
              WHERE t.CardId = s.CardId AND t.CustomerId IS NOT NULL AND t.ModifiedDate IS NOT NULL);

INSERT INTO silver.Cards
    (CardId, CustomerId, CardBrand, CardType, CardLastFour, ExpiryMonth, HasChip, NumCardsIssued,
     CreditLimit, AccountOpenMonth, YearPinLastChanged, IsOnDarkWeb, ModifiedDate, BatchId)
SELECT CardId, CustomerId, CardBrand, CardType, CardLastFour, ExpiryMonth, HasChip, NumCardsIssued,
       CreditLimit, AccountOpenMonth, YearPinLastChanged, IsOnDarkWeb, ModifiedDate, @BatchId
FROM (
    SELECT *, ROW_NUMBER() OVER (PARTITION BY CardId ORDER BY ModifiedDate DESC) AS RowNo
    FROM #typed WHERE CardId IS NOT NULL AND CustomerId IS NOT NULL AND ModifiedDate IS NOT NULL
) AS d
WHERE RowNo = 1;
SET @Written = @@ROWCOUNT;

COMMIT TRANSACTION;
EXEC etl.LogStep @BatchId, N'silver.LoadCards', @Start, @Read, @Written, @Rejected;
GO
CREATE OR ALTER PROCEDURE silver.LoadMccCodes @BatchId int
AS
SET NOCOUNT ON;
SET XACT_ABORT ON;
DECLARE @Start datetime2(0) = SYSDATETIME(), @Read bigint, @Written bigint;

SELECT TRIM(mcc_code) AS MccCode, MAX(TRIM(description)) AS Description
INTO #typed
FROM bronze.MccCodes
WHERE BatchId = @BatchId AND NULLIF(TRIM(mcc_code), '') IS NOT NULL AND description IS NOT NULL
GROUP BY TRIM(mcc_code);
SET @Read = @@ROWCOUNT;

BEGIN TRANSACTION;
DELETE s FROM silver.MccCodes AS s
WHERE EXISTS (SELECT 1 FROM #typed AS t WHERE t.MccCode = s.MccCode);
INSERT INTO silver.MccCodes (MccCode, Description, BatchId)
SELECT MccCode, Description, @BatchId FROM #typed;
SET @Written = @@ROWCOUNT;
COMMIT TRANSACTION;
EXEC etl.LogStep @BatchId, N'silver.LoadMccCodes', @Start, @Read, @Written;
GO
CREATE OR ALTER PROCEDURE silver.LoadExchangeRates @BatchId int
AS
SET NOCOUNT ON;
SET XACT_ABORT ON;
DECLARE @Start datetime2(0) = SYSDATETIME(), @Read bigint, @Written bigint, @Rejected bigint;

/* Going through float also accepts values written like 4.2E-05. */
SELECT TRY_CONVERT(date, NULLIF(TRIM(date), ''), 23) AS RateDate,
       UPPER(TRIM(base)) AS BaseCurrency, UPPER(TRIM(quote)) AS QuoteCurrency,
       TRY_CONVERT(decimal(18, 8), TRY_CONVERT(float, NULLIF(TRIM(rate), ''))) AS Rate,
       CONCAT_WS('|', date, base, quote, rate) AS RawData, SourceFile
INTO #typed
FROM bronze.ExchangeRates WHERE BatchId = @BatchId;
SET @Read = @@ROWCOUNT;

BEGIN TRANSACTION;

DELETE FROM etl.RejectedRows WHERE BatchId = @BatchId AND SourceName = 'ExchangeRates';
INSERT INTO etl.RejectedRows (BatchId, SourceName, SourceFile, Reason, RawData)
SELECT @BatchId, 'ExchangeRates', SourceFile, 'Date, currency or rate is not valid', RawData
FROM #typed
WHERE RateDate IS NULL OR Rate IS NULL OR Rate <= 0
   OR ISNULL(LEN(BaseCurrency), 0) <> 3 OR ISNULL(LEN(QuoteCurrency), 0) <> 3;
SET @Rejected = @@ROWCOUNT;

DELETE FROM #typed
WHERE RateDate IS NULL OR Rate IS NULL OR Rate <= 0
   OR ISNULL(LEN(BaseCurrency), 0) <> 3 OR ISNULL(LEN(QuoteCurrency), 0) <> 3;

DELETE s FROM silver.ExchangeRates AS s
WHERE EXISTS (SELECT 1 FROM #typed AS t
              WHERE t.RateDate = s.RateDate AND t.BaseCurrency = s.BaseCurrency
                AND t.QuoteCurrency = s.QuoteCurrency);

INSERT INTO silver.ExchangeRates (RateDate, BaseCurrency, QuoteCurrency, Rate, BatchId)
SELECT RateDate, BaseCurrency, QuoteCurrency, MAX(Rate), @BatchId
FROM #typed GROUP BY RateDate, BaseCurrency, QuoteCurrency;
SET @Written = @@ROWCOUNT;

COMMIT TRANSACTION;
EXEC etl.LogStep @BatchId, N'silver.LoadExchangeRates', @Start, @Read, @Written, @Rejected;
GO
