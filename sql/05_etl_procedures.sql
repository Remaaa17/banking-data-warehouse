/* Load control: start and finish a run, decide which files to load, and load the
   JSON sources into Bronze. SSIS calls these procedures. */
USE BankDW;
GO
/* Starts a run. Anything left over from a failed run is loaded again, because its
   files are removed from the file log here and its watermarks were never moved. */
CREATE OR ALTER PROCEDURE etl.StartBatch
    @LoadType varchar(11),
    @BatchId  int OUTPUT
AS
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF @LoadType = 'Incremental'
   AND NOT EXISTS (SELECT 1 FROM etl.BatchLog WHERE LoadType = 'Full' AND Status = 'Succeeded')
    THROW 50001, 'Run a full load before the first incremental load.', 1;

BEGIN TRANSACTION;

UPDATE etl.BatchLog
SET Status = 'Failed', FinishedAt = SYSDATETIME(), ErrorMessage = N'Stopped before it finished.'
WHERE Status = 'Running';

DELETE f
FROM etl.FileLog AS f
JOIN etl.BatchLog AS b ON b.BatchId = f.BatchId
WHERE b.Status = 'Failed';

INSERT INTO etl.BatchLog (LoadType) VALUES (@LoadType);
SET @BatchId = CONVERT(int, SCOPE_IDENTITY());

COMMIT TRANSACTION;
GO
/* Ends a run. Watermarks move forward only when the whole run succeeded. */
CREATE OR ALTER PROCEDURE etl.FinishBatch
    @BatchId      int,
    @Status       varchar(10),
    @ErrorMessage nvarchar(4000) = NULL
AS
SET NOCOUNT ON;
SET XACT_ABORT ON;

BEGIN TRANSACTION;

UPDATE etl.BatchLog
SET Status = @Status, FinishedAt = SYSDATETIME(), ErrorMessage = @ErrorMessage
WHERE BatchId = @BatchId;

IF @Status = 'Succeeded'
    UPDATE w
    SET LastValue = m.MaxValue, UpdatedAt = SYSDATETIME()
    FROM etl.Watermark AS w
    JOIN (
        SELECT 'Customers' AS SourceName, MAX(TRY_CONVERT(datetime2(0), modified_date, 120)) AS MaxValue
        FROM bronze.Customers WHERE BatchId = @BatchId
        UNION ALL
        SELECT 'Cards', MAX(TRY_CONVERT(datetime2(0), modified_date, 120))
        FROM bronze.Cards WHERE BatchId = @BatchId
        UNION ALL
        SELECT 'ExchangeRates', MAX(TRY_CONVERT(datetime2(0), date, 120))
        FROM bronze.ExchangeRates WHERE BatchId = @BatchId
    ) AS m ON m.SourceName = w.SourceName
    WHERE m.MaxValue > w.LastValue;

COMMIT TRANSACTION;
GO
/* One log line per loading step. */
CREATE OR ALTER PROCEDURE etl.LogStep
    @BatchId      int,
    @StepName     nvarchar(128),
    @StartedAt    datetime2(0),
    @RowsRead     bigint,
    @RowsWritten  bigint,
    @RowsRejected bigint = 0
AS
SET NOCOUNT ON;
INSERT INTO etl.PackageLog
    (BatchId, PackageName, Status, RowsRead, RowsWritten, RowsRejected, StartedAt, FinishedAt)
VALUES
    (@BatchId, @StepName, 'Succeeded', @RowsRead, @RowsWritten, @RowsRejected, @StartedAt, SYSDATETIME());
GO
/* Full load only: empties every layer and sets the watermarks back to the start. */
CREATE OR ALTER PROCEDURE etl.ResetForFullLoad
AS
SET NOCOUNT ON;
SET XACT_ABORT ON;

BEGIN TRANSACTION;

TRUNCATE TABLE gold.FactTransaction;
TRUNCATE TABLE gold.FactExchangeRate;
TRUNCATE TABLE gold.DimCustomer;
TRUNCATE TABLE gold.DimCard;
TRUNCATE TABLE gold.DimMerchant;
TRUNCATE TABLE gold.DimMCC;

TRUNCATE TABLE silver.Transactions;
TRUNCATE TABLE silver.FraudLabels;
TRUNCATE TABLE silver.Customers;
TRUNCATE TABLE silver.Cards;
TRUNCATE TABLE silver.MccCodes;
TRUNCATE TABLE silver.ExchangeRates;

TRUNCATE TABLE bronze.Transactions;
TRUNCATE TABLE bronze.FraudLabels;
TRUNCATE TABLE bronze.Customers;
TRUNCATE TABLE bronze.Cards;
TRUNCATE TABLE bronze.MccCodes;
TRUNCATE TABLE bronze.ExchangeRates;

TRUNCATE TABLE etl.RejectedRows;
TRUNCATE TABLE etl.FileLog;

UPDATE etl.Watermark
SET LastValue = CASE SourceName WHEN 'ExchangeRates' THEN '2009-12-31' ELSE '1900-01-01' END,
    UpdatedAt = SYSDATETIME();

COMMIT TRANSACTION;
GO
/* Says whether a monthly file should be loaded now. File names end in YYYY_MM.
   @ThroughMonth is the last month to load, for example '2012_12'. */
CREATE OR ALTER PROCEDURE etl.ShouldLoadFile
    @SourceName   varchar(30),
    @FileName     nvarchar(260),
    @ThroughMonth char(7),
    @ShouldLoad   bit OUTPUT
AS
SET NOCOUNT ON;

DECLARE @Month nvarchar(7) = RIGHT(LEFT(@FileName, LEN(@FileName) - CHARINDEX(N'.', REVERSE(@FileName))), 7);

IF @Month NOT LIKE N'[12][0-9][0-9][0-9][_][01][0-9]'
    THROW 50002, 'The file name does not end in YYYY_MM.', 1;

SET @ShouldLoad = CASE
    WHEN @Month > @ThroughMonth THEN 0
    WHEN EXISTS (SELECT 1 FROM etl.FileLog
                 WHERE SourceName = @SourceName AND FileName = @FileName) THEN 0
    ELSE 1 END;
GO
/* Removes rows left by an earlier, failed attempt at the same file. */
CREATE OR ALTER PROCEDURE etl.StartFile
    @SourceName varchar(30),
    @FileName   nvarchar(260)
AS
SET NOCOUNT ON;
IF @SourceName = 'Transactions' DELETE FROM bronze.Transactions WHERE SourceFile = @FileName;
ELSE IF @SourceName = 'FraudLabels' DELETE FROM bronze.FraudLabels WHERE SourceFile = @FileName;
ELSE THROW 50003, 'Unknown file source.', 1;
GO
/* Records a loaded file, so that later runs skip it. */
CREATE OR ALTER PROCEDURE etl.FinishFile
    @SourceName varchar(30),
    @FileName   nvarchar(260),
    @BatchId    int
AS
SET NOCOUNT ON;
DECLARE @Rows bigint = CASE @SourceName
    WHEN 'Transactions' THEN (SELECT COUNT_BIG(*) FROM bronze.Transactions WHERE SourceFile = @FileName)
    WHEN 'FraudLabels'  THEN (SELECT COUNT_BIG(*) FROM bronze.FraudLabels  WHERE SourceFile = @FileName) END;
INSERT INTO etl.FileLog (SourceName, FileName, BatchId, RowsLoaded)
VALUES (@SourceName, @FileName, @BatchId, @Rows);
GO
/* Returns the exchange rate dates that are still missing: from the day after the
   last loaded date to the end of @ThroughMonth, and never later than today. */
CREATE OR ALTER PROCEDURE etl.GetRateWindow
    @ThroughMonth char(7)
AS
SET NOCOUNT ON;
DECLARE @From date = (SELECT DATEADD(DAY, 1, LastValue) FROM etl.Watermark WHERE SourceName = 'ExchangeRates');
DECLARE @To date = EOMONTH(CONVERT(date, REPLACE(@ThroughMonth, '_', '-') + '-01', 23));
IF @To > CONVERT(date, SYSDATETIME()) SET @To = CONVERT(date, SYSDATETIME());

SELECT CONVERT(varchar(10), @From, 23) AS FromDate,
       CONVERT(varchar(10), @To, 23) AS ToDate,
       CONVERT(bit, CASE WHEN @From <= @To THEN 1 ELSE 0 END) AS HasDates;
GO
/* Reads one JSON file into Bronze. @SourceName: FraudLabels, MccCodes or ExchangeRates. */
CREATE OR ALTER PROCEDURE bronze.LoadJsonFile
    @SourceName varchar(30),
    @FilePath   nvarchar(400),
    @FileName   nvarchar(260),
    @BatchId    int
AS
SET NOCOUNT ON;
SET XACT_ABORT ON;

/* OPENROWSET needs a fixed path, so this one statement is built as text. */
DECLARE @json nvarchar(max);
DECLARE @sql nvarchar(max) =
    N'SELECT @out = CONVERT(nvarchar(max), BulkColumn) FROM OPENROWSET(BULK N'''
    + REPLACE(@FilePath, N'''', N'''''') + N''', SINGLE_CLOB) AS f;';
EXEC sys.sp_executesql @sql, N'@out nvarchar(max) OUTPUT', @out = @json OUTPUT;

IF ISJSON(@json) = 0 OR @json IS NULL
    THROW 50004, 'The file is not valid JSON.', 1;

IF @SourceName = 'FraudLabels'
    INSERT INTO bronze.FraudLabels (transaction_id, is_fraud, BatchId, SourceFile)
    SELECT transaction_id, is_fraud, @BatchId, @FileName
    FROM OPENJSON(@json) WITH (transaction_id varchar(50), is_fraud varchar(50));
ELSE IF @SourceName = 'MccCodes'
    INSERT INTO bronze.MccCodes (mcc_code, description, BatchId, SourceFile)
    SELECT [key], LEFT([value], 400), @BatchId, @FileName
    FROM OPENJSON(@json);
ELSE IF @SourceName = 'ExchangeRates'
    INSERT INTO bronze.ExchangeRates (date, base, quote, rate, BatchId, SourceFile)
    SELECT date, base, quote, rate, @BatchId, @FileName
    FROM OPENJSON(@json) WITH (date varchar(50), base varchar(50), quote varchar(50), rate varchar(50));
ELSE
    THROW 50003, 'Unknown JSON source.', 1;
GO
