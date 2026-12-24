/* Phase 1 check. Every line should say PASS. */
USE BankDW;
GO
SET NOCOUNT ON;

SELECT CheckName, Found, Expected,
       CASE WHEN Passed = 1 THEN 'PASS' ELSE 'FAIL' END AS Result
FROM (
    SELECT 1 AS SortOrder, 'Warehouse schemas' AS CheckName,
           COUNT(*) AS Found, '4' AS Expected,
           CASE WHEN COUNT(*) = 4 THEN 1 ELSE 0 END AS Passed
    FROM sys.schemas WHERE name IN (N'etl', N'bronze', N'silver', N'gold')
    UNION ALL
    SELECT 2, 'Control tables', COUNT(*), '5', CASE WHEN COUNT(*) = 5 THEN 1 ELSE 0 END
    FROM sys.tables WHERE schema_id = SCHEMA_ID(N'etl')
    UNION ALL
    SELECT 3, 'Bronze tables', COUNT(*), '6', CASE WHEN COUNT(*) = 6 THEN 1 ELSE 0 END
    FROM sys.tables WHERE schema_id = SCHEMA_ID(N'bronze')
    UNION ALL
    SELECT 4, 'Watermark rows', COUNT(*), '3', CASE WHEN COUNT(*) = 3 THEN 1 ELSE 0 END
    FROM etl.Watermark
    UNION ALL
    SELECT 5, 'Customers (sample or full data)', COUNT(*), '50 or 2000',
           CASE WHEN COUNT(*) IN (50, 2000) THEN 1 ELSE 0 END
    FROM BankSource.dbo.customers
    UNION ALL
    SELECT 6, 'Cards (sample or full data)', COUNT(*), '100 or 6146',
           CASE WHEN COUNT(*) IN (100, 6146) THEN 1 ELSE 0 END
    FROM BankSource.dbo.cards
    UNION ALL
    SELECT 7, 'Customers with zero or negative income', COUNT(*), 'below 1%',
           CASE WHEN COUNT(*) * 100 <= (SELECT COUNT(*) FROM BankSource.dbo.customers)
                THEN 1 ELSE 0 END
    FROM BankSource.dbo.customers WHERE yearly_income <= 0
) AS checks
ORDER BY SortOrder;
GO
