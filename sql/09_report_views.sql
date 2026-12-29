/* Views for Power BI: friendly names, and only the columns the report needs.
   Customer addresses and full card details are left out. */
USE BankDW;
GO
IF SCHEMA_ID('report') IS NULL EXEC ('CREATE SCHEMA report');
GO
CREATE OR ALTER VIEW report.Calendar AS
SELECT DateKey, FullDate AS [Date], Year, CONCAT('Q', Quarter) AS Quarter,
       CONCAT(LEFT(MonthName, 3), ' ', Year) AS Month, YearMonth, DayName AS Weekday, DayOfWeek AS WeekdayNumber
FROM gold.DimDate
WHERE DateKey BETWEEN (SELECT MIN(DateKey) / 100 * 100 + 1 FROM gold.FactTransaction)
                  AND (SELECT MAX(DateKey) / 100 * 100 + 31 FROM gold.FactTransaction);
GO
CREATE OR ALTER VIEW report.Currency AS
SELECT CurrencyKey, CurrencyCode AS Currency, CurrencyName FROM gold.DimCurrency WHERE CurrencyKey > 0;
GO
CREATE OR ALTER VIEW report.Category AS
SELECT MCCKey, MccCode AS CategoryCode, Description AS Category FROM gold.DimMCC;
GO
CREATE OR ALTER VIEW report.Merchant AS
SELECT MerchantKey, MerchantId, MerchantCity AS City,
       CASE WHEN MerchantCity = N'Online' THEN N'Online'
            WHEN MerchantState = N'' THEN N'Unknown' ELSE MerchantState END AS State
FROM gold.DimMerchant;
GO
/* One row per version, so a transaction shows the customer as they were that day. */
CREATE OR ALTER VIEW report.Customer AS
SELECT CustomerKey, CustomerId, Gender, YearlyIncome, CreditScore,
       CASE WHEN CreditScore IS NULL THEN 'Unknown' WHEN CreditScore < 580 THEN 'Below 580'
            WHEN CreditScore < 670 THEN '580 to 669' WHEN CreditScore < 740 THEN '670 to 739'
            WHEN CreditScore < 800 THEN '740 to 799' ELSE '800 and above' END AS CreditScoreBand,
       CASE WHEN CreditScore IS NULL THEN 6 WHEN CreditScore < 580 THEN 1 WHEN CreditScore < 670 THEN 2
            WHEN CreditScore < 740 THEN 3 WHEN CreditScore < 800 THEN 4 ELSE 5 END AS CreditScoreOrder
FROM gold.DimCustomer;
GO
CREATE OR ALTER VIEW report.Card AS
SELECT CardKey, CardId, ISNULL(CardBrand, 'Unknown') AS CardBrand, ISNULL(CardType, 'Unknown') AS CardType
FROM gold.DimCard;
GO
CREATE OR ALTER VIEW report.ExchangeRate AS
SELECT r.DateKey, r.CurrencyKey, r.RatePerUSD
FROM gold.FactExchangeRate AS r
JOIN report.Calendar AS c ON c.DateKey = r.DateKey;
GO
CREATE OR ALTER VIEW report.Transactions AS
SELECT TransactionId, DateKey, CustomerKey, CardKey, MerchantKey, MCCKey, EntryMethod, AmountUSD,
       CASE WHEN ErrorText = '' THEN 'None' ELSE ErrorText END AS ErrorText, FraudStatus
FROM gold.FactTransaction;
GO
/* Customers with more than one version, for the history table. */
CREATE OR ALTER VIEW report.CustomerHistory AS
SELECT CustomerId, NULLIF(ValidFrom, '19000101') AS ValidFrom, NULLIF(ValidTo, '99991231') AS ValidTo,
       CASE WHEN IsCurrent = 1 THEN 'Yes' ELSE 'No' END AS IsCurrent, YearlyIncome, CreditScore
FROM gold.DimCustomer
WHERE CustomerId IN (SELECT CustomerId FROM gold.DimCustomer GROUP BY CustomerId HAVING COUNT(*) > 1);
GO
/* Pipeline runs since the last successful full load. */
CREATE OR ALTER VIEW report.Loads AS
SELECT b.BatchId, b.LoadType, b.Status, b.StartedAt,
       DATEDIFF(SECOND, b.StartedAt, b.FinishedAt) AS DurationSeconds,
       ISNULL(p.RowsWritten, 0) AS NewTransactions, ISNULL(p.RowsRejected, 0) AS RejectedRows
FROM etl.BatchLog AS b
LEFT JOIN etl.PackageLog AS p ON p.BatchId = b.BatchId AND p.PackageName = 'silver.LoadTransactions'
WHERE b.BatchId >= (SELECT MAX(BatchId) FROM etl.BatchLog WHERE LoadType = 'Full' AND Status = 'Succeeded');
GO
