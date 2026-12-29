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
/* One row per customer: activity, spend and credit risk in the loaded period.
   Segment     Top customers: spend and frequency at or above the median. Big tickets: high spend, less often.
               Small, often: low spend, high frequency. Light users: below the median in both.
               Stopped means no transaction in the last 30 days of the data.
   SpendGroup  active customers in five equal groups, from the highest spend to the lowest.
   RiskGroup   a simple rule for this report, not a bank standard: high risk is debt of at least
               twice the yearly income together with a credit score below 670. */
CREATE OR ALTER VIEW report.CustomerProfile AS
WITH Activity AS (
    SELECT c.CustomerId, COUNT(*) AS Transactions, SUM(f.AmountUSD) AS NetSpendUSD, MAX(f.DateKey) AS LastDateKey
    FROM gold.FactTransaction AS f
    JOIN gold.DimCustomer AS c ON c.CustomerKey = f.CustomerKey
    WHERE c.CustomerId >= 0
    GROUP BY c.CustomerId
), Ranked AS (
    SELECT *, NTILE(5) OVER (ORDER BY NetSpendUSD DESC, CustomerId) AS Fifth,
           PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY NetSpendUSD) OVER () AS MedianSpend,
           PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY Transactions) OVER () AS MedianTransactions
    FROM Activity
), Held AS (
    SELECT CustomerId, COUNT(*) AS CardsHeld FROM gold.DimCard WHERE IsCurrent = 1 AND CardId >= 0 GROUP BY CustomerId
), Used AS (
    SELECT d.CustomerId, COUNT(DISTINCT d.CardId) AS CardsUsed
    FROM (SELECT DISTINCT CardKey FROM gold.FactTransaction) AS f
    JOIN gold.DimCard AS d ON d.CardKey = f.CardKey
    WHERE d.CardId >= 0
    GROUP BY d.CustomerId
), LastDay AS (
    SELECT CONVERT(date, CONVERT(char(8), MAX(DateKey))) AS LastDate FROM gold.FactTransaction
)
SELECT c.CustomerId, c.Gender, g.AgeGroup, g.AgeOrder, c.YearlyIncome, c.TotalDebt, c.CreditScore,
       ISNULL(r.Transactions, 0) AS Transactions, ISNULL(r.NetSpendUSD, 0) AS NetSpendUSD,
       ISNULL(h.CardsHeld, 0) AS CardsHeld, ISNULL(u.CardsUsed, 0) AS CardsUsed,
       CASE WHEN r.CustomerId IS NULL THEN 'No transactions'
            WHEN DATEDIFF(DAY, CONVERT(date, CONVERT(char(8), r.LastDateKey)), l.LastDate) > 30 THEN 'Stopped'
            WHEN r.NetSpendUSD >= r.MedianSpend AND r.Transactions >= r.MedianTransactions THEN 'Top customers'
            WHEN r.NetSpendUSD >= r.MedianSpend THEN 'Big tickets'
            WHEN r.Transactions >= r.MedianTransactions THEN 'Small, often'
            ELSE 'Light users' END AS Segment,
       CASE r.Fifth WHEN 1 THEN 'Top 20%' WHEN 2 THEN '21 to 40%' WHEN 3 THEN '41 to 60%'
            WHEN 4 THEN '61 to 80%' WHEN 5 THEN 'Lowest 20%' ELSE 'No transactions' END AS SpendGroup,
       ISNULL(r.Fifth, 6) AS SpendGroupOrder,
       CASE x.Signs WHEN 2 THEN 'High' WHEN 1 THEN 'Medium' ELSE 'Low' END AS RiskGroup,
       3 - x.Signs AS RiskOrder
FROM gold.DimCustomer AS c
CROSS JOIN LastDay AS l
LEFT JOIN Ranked AS r ON r.CustomerId = c.CustomerId
LEFT JOIN Held AS h ON h.CustomerId = c.CustomerId
LEFT JOIN Used AS u ON u.CustomerId = c.CustomerId
CROSS APPLY (SELECT YEAR(l.LastDate) - c.BirthYear AS Age) AS a
CROSS APPLY (SELECT CASE WHEN a.Age < 30 THEN 'Under 30' WHEN a.Age < 45 THEN '30 to 44' WHEN a.Age < 60 THEN '45 to 59'
                         WHEN a.Age < 75 THEN '60 to 74' ELSE '75 and over' END AS AgeGroup,
                    CASE WHEN a.Age < 30 THEN 1 WHEN a.Age < 45 THEN 2 WHEN a.Age < 60 THEN 3
                         WHEN a.Age < 75 THEN 4 ELSE 5 END AS AgeOrder) AS g
CROSS APPLY (SELECT CASE WHEN c.TotalDebt >= 2 * c.YearlyIncome THEN 1 ELSE 0 END
                  + CASE WHEN c.CreditScore < 670 THEN 1 ELSE 0 END AS Signs) AS x
WHERE c.IsCurrent = 1 AND c.CustomerId >= 0;
GO
