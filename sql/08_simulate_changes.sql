/* The Kaggle customers and cards never change, so this procedure invents changes
   to show how the warehouse keeps history. Every tenth customer moves house and
   gets a new income and credit score; every tenth card gets a higher limit.

   Example, before loading the February 2013 files:
       EXEC BankSource.dbo.SimulateChanges @EffectiveDate = '2013-02-01'; */
USE BankSource;
GO
CREATE OR ALTER PROCEDURE dbo.SimulateChanges @EffectiveDate date
AS
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF @EffectiveDate <= (SELECT MAX(d) FROM (SELECT MAX(modified_date) AS d FROM dbo.customers
                                          UNION ALL SELECT MAX(modified_date) FROM dbo.cards) AS x)
    THROW 50010, 'Use a date later than the last change, or the incremental load will not see it.', 1;

BEGIN TRANSACTION;
UPDATE dbo.customers
SET address = CONCAT(customer_id, N' New Street'),
    yearly_income = yearly_income * 1.10,
    credit_score = CASE WHEN credit_score > 835 THEN 850 ELSE credit_score + 15 END,
    modified_date = @EffectiveDate
WHERE customer_id % 10 = 0;

UPDATE dbo.cards
SET credit_limit = credit_limit * 1.20 + 100, modified_date = @EffectiveDate
WHERE card_id % 10 = 0;
COMMIT TRANSACTION;
GO
