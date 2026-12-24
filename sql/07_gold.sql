/* Gold: star schema for Power BI.
   DimCustomer and DimCard keep history (SCD Type 2). A version is valid from
   ValidFrom up to, but not including, ValidTo.
   Key -1 is the "Unknown" row, so a transaction without a match is still counted.
   There are no foreign keys, because they would stop the full load from emptying
   the tables quickly. tests\02_test_pipeline.sql checks the links instead.
   WARNING: running this file again deletes all Gold data. */
USE BankDW;
GO
DROP TABLE IF EXISTS gold.FactTransaction;
DROP TABLE IF EXISTS gold.FactExchangeRate;
DROP TABLE IF EXISTS gold.DimCustomer;
DROP TABLE IF EXISTS gold.DimCard;
DROP TABLE IF EXISTS gold.DimMerchant;
DROP TABLE IF EXISTS gold.DimMCC;
DROP TABLE IF EXISTS gold.DimCurrency;
DROP TABLE IF EXISTS gold.DimDate;
GO
CREATE TABLE gold.DimDate (
    DateKey     int         NOT NULL CONSTRAINT PK_DimDate PRIMARY KEY,  -- 20130215
    FullDate    date        NOT NULL,
    Year        smallint    NOT NULL,
    Quarter     tinyint     NOT NULL,
    MonthNumber tinyint     NOT NULL,
    MonthName   varchar(10) NOT NULL,
    YearMonth   int         NOT NULL,                                    -- 201302
    DayOfMonth  tinyint     NOT NULL,
    DayOfWeek   tinyint     NOT NULL,                                    -- 1 = Monday
    DayName     varchar(10) NOT NULL,
    IsWeekend   bit         NOT NULL                                     -- Saturday, Sunday
);
CREATE TABLE gold.DimCurrency (
    CurrencyKey  int         NOT NULL CONSTRAINT PK_DimCurrency PRIMARY KEY,
    CurrencyCode char(3)     NOT NULL,
    CurrencyName varchar(30) NOT NULL
);
CREATE TABLE gold.DimMCC (
    MCCKey      int IDENTITY(1, 1) NOT NULL CONSTRAINT PK_DimMCC PRIMARY KEY,
    MccCode     varchar(10)   NOT NULL CONSTRAINT UQ_DimMCC UNIQUE,
    Description nvarchar(400) NOT NULL
);
CREATE TABLE gold.DimMerchant (
    MerchantKey   int IDENTITY(1, 1) NOT NULL CONSTRAINT PK_DimMerchant PRIMARY KEY,
    MerchantId    int           NOT NULL,
    MerchantCity  nvarchar(100) NOT NULL,
    MerchantState nvarchar(100) NOT NULL,
    ZipCode       varchar(10)   NOT NULL,
    CONSTRAINT UQ_DimMerchant UNIQUE (MerchantId, MerchantCity, MerchantState, ZipCode)
);
CREATE TABLE gold.DimCustomer (
    CustomerKey     int IDENTITY(1, 1) NOT NULL CONSTRAINT PK_DimCustomer PRIMARY KEY,
    CustomerId      int            NOT NULL,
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
    ValidFrom       date           NOT NULL,
    ValidTo         date           NOT NULL,
    IsCurrent       bit            NOT NULL,
    BatchId         int            NOT NULL,
    INDEX IX_DimCustomer_Id (CustomerId, ValidFrom)
);
CREATE TABLE gold.DimCard (
    CardKey            int IDENTITY(1, 1) NOT NULL CONSTRAINT PK_DimCard PRIMARY KEY,
    CardId             int            NOT NULL,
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
    ValidFrom          date           NOT NULL,
    ValidTo            date           NOT NULL,
    IsCurrent          bit            NOT NULL,
    BatchId            int            NOT NULL,
    INDEX IX_DimCard_Id (CardId, ValidFrom)
);
CREATE TABLE gold.FactExchangeRate (
    DateKey          int            NOT NULL,
    CurrencyKey      int            NOT NULL,
    RatePerUSD       decimal(18, 8) NOT NULL,  -- AmountUSD * RatePerUSD = amount in the currency
    IsCarriedForward bit            NOT NULL,  -- 1 = no rate that day, last known rate used
    CONSTRAINT PK_FactExchangeRate PRIMARY KEY (DateKey, CurrencyKey)
);
CREATE TABLE gold.FactTransaction (
    TransactionId bigint         NOT NULL,
    DateKey       int            NOT NULL,
    TimeOfDay     time(0)        NOT NULL,
    CustomerKey   int            NOT NULL,
    CardKey       int            NOT NULL,
    MerchantKey   int            NOT NULL,
    MCCKey        int            NOT NULL,
    EntryMethod   varchar(20)    NOT NULL,
    AmountUSD     decimal(12, 2) NOT NULL,
    IsRefund      bit            NOT NULL,
    HasError      bit            NOT NULL,
    ErrorText     varchar(200)   NOT NULL,
    FraudStatus   varchar(10)    NOT NULL,     -- Fraud, Not fraud, Unlabelled
    BatchId       int            NOT NULL
);
CREATE UNIQUE CLUSTERED INDEX UQ_FactTransaction ON gold.FactTransaction (TransactionId) WITH (DATA_COMPRESSION = PAGE);
CREATE INDEX IX_FactTransaction_Date ON gold.FactTransaction (DateKey) INCLUDE (AmountUSD);
GO
/* Fixed dimensions, filled once. Names use CHOOSE so they stay in English
   whatever the server language is. 1900-01-01 was a Monday. */
INSERT INTO gold.DimDate
SELECT YEAR(d) * 10000 + MONTH(d) * 100 + DAY(d), d, YEAR(d), DATEPART(quarter, d), MONTH(d),
       CHOOSE(MONTH(d), 'January', 'February', 'March', 'April', 'May', 'June', 'July',
              'August', 'September', 'October', 'November', 'December'),
       YEAR(d) * 100 + MONTH(d), DAY(d), w,
       CHOOSE(w, 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'),
       CASE WHEN w >= 6 THEN 1 ELSE 0 END
FROM (
    SELECT TOP (DATEDIFF(day, '20100101', '20200101'))
           DATEADD(day, ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) - 1, CONVERT(date, '20100101')) AS d
    FROM sys.all_columns AS a CROSS JOIN sys.all_columns AS b
) AS days
CROSS APPLY (SELECT DATEDIFF(day, '19000101', d) % 7 + 1 AS w) AS weekday;

INSERT INTO gold.DimCurrency (CurrencyKey, CurrencyCode, CurrencyName)
VALUES (-1, 'N/A', 'Unknown'), (1, 'USD', 'US dollar'), (2, 'EUR', 'Euro'),
       (3, 'GBP', 'British pound'), (4, 'EGP', 'Egyptian pound');
GO
CREATE OR ALTER PROCEDURE gold.LoadDimMCC @BatchId int
AS
SET NOCOUNT ON;
SET XACT_ABORT ON;
DECLARE @Start datetime2(0) = SYSDATETIME(), @Written bigint;
BEGIN TRANSACTION;

IF NOT EXISTS (SELECT 1 FROM gold.DimMCC WHERE MCCKey = -1)
BEGIN
    SET IDENTITY_INSERT gold.DimMCC ON;
    INSERT INTO gold.DimMCC (MCCKey, MccCode, Description) VALUES (-1, 'Unknown', N'Unknown');
    SET IDENTITY_INSERT gold.DimMCC OFF;
END;

UPDATE d SET Description = s.Description
FROM gold.DimMCC AS d JOIN silver.MccCodes AS s ON s.MccCode = d.MccCode
WHERE d.Description <> s.Description;
SET @Written = @@ROWCOUNT;

INSERT INTO gold.DimMCC (MccCode, Description)
SELECT s.MccCode, s.Description FROM silver.MccCodes AS s
WHERE NOT EXISTS (SELECT 1 FROM gold.DimMCC AS d WHERE d.MccCode = s.MccCode);
SET @Written += @@ROWCOUNT;

COMMIT TRANSACTION;
EXEC etl.LogStep @BatchId, N'gold.LoadDimMCC', @Start, NULL, @Written;
GO
CREATE OR ALTER PROCEDURE gold.LoadDimMerchant @BatchId int
AS
SET NOCOUNT ON;
SET XACT_ABORT ON;
DECLARE @Start datetime2(0) = SYSDATETIME(), @Written bigint;
BEGIN TRANSACTION;

IF NOT EXISTS (SELECT 1 FROM gold.DimMerchant WHERE MerchantKey = -1)
BEGIN
    SET IDENTITY_INSERT gold.DimMerchant ON;
    INSERT INTO gold.DimMerchant (MerchantKey, MerchantId, MerchantCity, MerchantState, ZipCode)
    VALUES (-1, -1, N'Unknown', N'', '');
    SET IDENTITY_INSERT gold.DimMerchant OFF;
END;

INSERT INTO gold.DimMerchant (MerchantId, MerchantCity, MerchantState, ZipCode)
SELECT DISTINCT s.MerchantId, s.MerchantCity, s.MerchantState, s.ZipCode
FROM silver.Transactions AS s
WHERE s.BatchId = @BatchId
  AND NOT EXISTS (SELECT 1 FROM gold.DimMerchant AS d
                  WHERE d.MerchantId = s.MerchantId AND d.MerchantCity = s.MerchantCity
                    AND d.MerchantState = s.MerchantState AND d.ZipCode = s.ZipCode);
SET @Written = @@ROWCOUNT;

COMMIT TRANSACTION;
EXEC etl.LogStep @BatchId, N'gold.LoadDimMerchant', @Start, NULL, @Written;
GO
/* SCD Type 2: when a tracked value changes, the current version is closed on the
   change date and a new version starts. A new customer's first version starts in
   1900, so that older transactions still find it. */
CREATE OR ALTER PROCEDURE gold.LoadDimCustomer @BatchId int
AS
SET NOCOUNT ON;
SET XACT_ABORT ON;
DECLARE @Start datetime2(0) = SYSDATETIME(), @Written bigint;

/* EXCEPT compares all columns at once and treats two NULLs as equal. */
SELECT s.*, d.CustomerKey AS OldKey
INTO #changed
FROM silver.Customers AS s
LEFT JOIN gold.DimCustomer AS d ON d.CustomerId = s.CustomerId AND d.IsCurrent = 1
WHERE d.CustomerKey IS NULL
   OR EXISTS (
        SELECT s.BirthYear, s.Gender, s.Address, s.Latitude, s.Longitude, s.RetirementAge,
               s.PerCapitaIncome, s.YearlyIncome, s.TotalDebt, s.CreditScore, s.NumCreditCards
        EXCEPT
        SELECT d.BirthYear, d.Gender, d.Address, d.Latitude, d.Longitude, d.RetirementAge,
               d.PerCapitaIncome, d.YearlyIncome, d.TotalDebt, d.CreditScore, d.NumCreditCards);

BEGIN TRANSACTION;

IF NOT EXISTS (SELECT 1 FROM gold.DimCustomer WHERE CustomerKey = -1)
BEGIN
    SET IDENTITY_INSERT gold.DimCustomer ON;
    INSERT INTO gold.DimCustomer (CustomerKey, CustomerId, Gender, ValidFrom, ValidTo, IsCurrent, BatchId)
    VALUES (-1, -1, 'Unknown', '19000101', '99991231', 1, @BatchId);
    SET IDENTITY_INSERT gold.DimCustomer OFF;
END;

UPDATE d SET ValidTo = CONVERT(date, c.ModifiedDate), IsCurrent = 0
FROM gold.DimCustomer AS d JOIN #changed AS c ON c.OldKey = d.CustomerKey;

INSERT INTO gold.DimCustomer
    (CustomerId, BirthYear, Gender, Address, Latitude, Longitude, RetirementAge, PerCapitaIncome,
     YearlyIncome, TotalDebt, CreditScore, NumCreditCards, ValidFrom, ValidTo, IsCurrent, BatchId)
SELECT CustomerId, BirthYear, Gender, Address, Latitude, Longitude, RetirementAge, PerCapitaIncome,
       YearlyIncome, TotalDebt, CreditScore, NumCreditCards,
       CASE WHEN OldKey IS NULL THEN '19000101' ELSE CONVERT(date, ModifiedDate) END,
       '99991231', 1, @BatchId
FROM #changed;
SET @Written = @@ROWCOUNT;

COMMIT TRANSACTION;
EXEC etl.LogStep @BatchId, N'gold.LoadDimCustomer', @Start, NULL, @Written;
GO
CREATE OR ALTER PROCEDURE gold.LoadDimCard @BatchId int
AS
SET NOCOUNT ON;
SET XACT_ABORT ON;
DECLARE @Start datetime2(0) = SYSDATETIME(), @Written bigint;

SELECT s.*, d.CardKey AS OldKey
INTO #changed
FROM silver.Cards AS s
LEFT JOIN gold.DimCard AS d ON d.CardId = s.CardId AND d.IsCurrent = 1
WHERE d.CardKey IS NULL
   OR EXISTS (
        SELECT s.CustomerId, s.CardBrand, s.CardType, s.CardLastFour, s.ExpiryMonth, s.HasChip,
               s.NumCardsIssued, s.CreditLimit, s.AccountOpenMonth, s.YearPinLastChanged, s.IsOnDarkWeb
        EXCEPT
        SELECT d.CustomerId, d.CardBrand, d.CardType, d.CardLastFour, d.ExpiryMonth, d.HasChip,
               d.NumCardsIssued, d.CreditLimit, d.AccountOpenMonth, d.YearPinLastChanged, d.IsOnDarkWeb);

BEGIN TRANSACTION;

IF NOT EXISTS (SELECT 1 FROM gold.DimCard WHERE CardKey = -1)
BEGIN
    SET IDENTITY_INSERT gold.DimCard ON;
    INSERT INTO gold.DimCard (CardKey, CardId, CustomerId, CardBrand, CardType, ValidFrom, ValidTo, IsCurrent, BatchId)
    VALUES (-1, -1, -1, 'Unknown', 'Unknown', '19000101', '99991231', 1, @BatchId);
    SET IDENTITY_INSERT gold.DimCard OFF;
END;

UPDATE d SET ValidTo = CONVERT(date, c.ModifiedDate), IsCurrent = 0
FROM gold.DimCard AS d JOIN #changed AS c ON c.OldKey = d.CardKey;

INSERT INTO gold.DimCard
    (CardId, CustomerId, CardBrand, CardType, CardLastFour, ExpiryMonth, HasChip, NumCardsIssued,
     CreditLimit, AccountOpenMonth, YearPinLastChanged, IsOnDarkWeb, ValidFrom, ValidTo, IsCurrent, BatchId)
SELECT CardId, CustomerId, CardBrand, CardType, CardLastFour, ExpiryMonth, HasChip, NumCardsIssued,
       CreditLimit, AccountOpenMonth, YearPinLastChanged, IsOnDarkWeb,
       CASE WHEN OldKey IS NULL THEN '19000101' ELSE CONVERT(date, ModifiedDate) END,
       '99991231', 1, @BatchId
FROM #changed;
SET @Written = @@ROWCOUNT;

COMMIT TRANSACTION;
EXEC etl.LogStep @BatchId, N'gold.LoadDimCard', @Start, NULL, @Written;
GO
/* One row per day and currency up to the last day with data. Rebuilt each time
   because it is small. Days without a rate use the last known one. */
CREATE OR ALTER PROCEDURE gold.LoadFactExchangeRate @BatchId int
AS
SET NOCOUNT ON;
SET XACT_ABORT ON;
DECLARE @Start datetime2(0) = SYSDATETIME(), @Written bigint, @LastDate date;

SELECT @LastDate = MAX(d) FROM (
    SELECT MAX(RateDate) AS d FROM silver.ExchangeRates
    UNION ALL
    SELECT CONVERT(date, MAX(TransactionTime)) FROM silver.Transactions) AS x;

BEGIN TRANSACTION;
TRUNCATE TABLE gold.FactExchangeRate;
INSERT INTO gold.FactExchangeRate (DateKey, CurrencyKey, RatePerUSD, IsCarriedForward)
SELECT dd.DateKey, c.CurrencyKey, r.Rate, CASE WHEN r.RateDate < dd.FullDate THEN 1 ELSE 0 END
FROM gold.DimDate AS dd
CROSS JOIN gold.DimCurrency AS c
CROSS APPLY (
    SELECT TOP (1) e.Rate, e.RateDate
    FROM silver.ExchangeRates AS e
    WHERE e.BaseCurrency = 'USD' AND e.QuoteCurrency = c.CurrencyCode AND e.RateDate <= dd.FullDate
    ORDER BY e.RateDate DESC
) AS r
WHERE dd.FullDate <= @LastDate AND c.CurrencyCode NOT IN ('N/A', 'USD')
UNION ALL
SELECT dd.DateKey, 1, 1, 0 FROM gold.DimDate AS dd WHERE dd.FullDate <= @LastDate;
SET @Written = @@ROWCOUNT;
COMMIT TRANSACTION;
EXEC etl.LogStep @BatchId, N'gold.LoadFactExchangeRate', @Start, NULL, @Written;
GO
/* Rebuilds the fact rows this batch affects: new transactions, transactions whose
   fraud label arrived now, and transactions after a customer or card change that
   was loaded late. */
CREATE OR ALTER PROCEDURE gold.LoadFactTransaction @BatchId int
AS
SET NOCOUNT ON;
SET XACT_ABORT ON;
DECLARE @Start datetime2(0) = SYSDATETIME(), @Read bigint, @Written bigint;

SELECT TransactionId INTO #affected FROM silver.Transactions WHERE BatchId = @BatchId
UNION
SELECT l.TransactionId FROM silver.FraudLabels AS l
JOIN silver.Transactions AS t ON t.TransactionId = l.TransactionId
WHERE l.BatchId = @BatchId
UNION
SELECT t.TransactionId FROM silver.Transactions AS t
JOIN gold.DimCustomer AS c ON c.CustomerId = t.CustomerId
WHERE c.BatchId = @BatchId AND c.ValidFrom > '19000101' AND t.TransactionTime >= c.ValidFrom
UNION
SELECT t.TransactionId FROM silver.Transactions AS t
JOIN gold.DimCard AS c ON c.CardId = t.CardId
WHERE c.BatchId = @BatchId AND c.ValidFrom > '19000101' AND t.TransactionTime >= c.ValidFrom;
SET @Read = @@ROWCOUNT;
CREATE UNIQUE CLUSTERED INDEX IX_affected ON #affected (TransactionId);

BEGIN TRANSACTION;

DELETE f FROM gold.FactTransaction AS f
WHERE EXISTS (SELECT 1 FROM #affected AS a WHERE a.TransactionId = f.TransactionId);

INSERT INTO gold.FactTransaction
    (TransactionId, DateKey, TimeOfDay, CustomerKey, CardKey, MerchantKey, MCCKey, EntryMethod,
     AmountUSD, IsRefund, HasError, ErrorText, FraudStatus, BatchId)
SELECT t.TransactionId,
       YEAR(t.TransactionTime) * 10000 + MONTH(t.TransactionTime) * 100 + DAY(t.TransactionTime),
       CONVERT(time(0), t.TransactionTime),
       ISNULL(cu.CustomerKey, -1), ISNULL(ca.CardKey, -1),
       ISNULL(me.MerchantKey, -1), ISNULL(mc.MCCKey, -1),
       t.EntryMethod, t.Amount, t.IsRefund,
       CASE WHEN t.ErrorText = '' THEN 0 ELSE 1 END, t.ErrorText,
       CASE l.IsFraud WHEN 1 THEN 'Fraud' WHEN 0 THEN 'Not fraud' ELSE 'Unlabelled' END,
       @BatchId
FROM #affected AS a
JOIN silver.Transactions AS t ON t.TransactionId = a.TransactionId
LEFT JOIN silver.FraudLabels AS l ON l.TransactionId = t.TransactionId
LEFT JOIN gold.DimCustomer AS cu ON cu.CustomerId = t.CustomerId
     AND t.TransactionTime >= cu.ValidFrom AND t.TransactionTime < cu.ValidTo
LEFT JOIN gold.DimCard AS ca ON ca.CardId = t.CardId
     AND t.TransactionTime >= ca.ValidFrom AND t.TransactionTime < ca.ValidTo
LEFT JOIN gold.DimMerchant AS me ON me.MerchantId = t.MerchantId AND me.MerchantCity = t.MerchantCity
     AND me.MerchantState = t.MerchantState AND me.ZipCode = t.ZipCode
LEFT JOIN gold.DimMCC AS mc ON mc.MccCode = t.MccCode;
SET @Written = @@ROWCOUNT;

COMMIT TRANSACTION;
EXEC etl.LogStep @BatchId, N'gold.LoadFactTransaction', @Start, @Read, @Written;
GO
