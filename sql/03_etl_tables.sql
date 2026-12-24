/* Control tables: what ran, which files were loaded, and how far each source got.
   WARNING: running this again deletes the load history. */
USE BankDW;
GO
DROP TABLE IF EXISTS etl.RejectedRows;
DROP TABLE IF EXISTS etl.FileLog;
DROP TABLE IF EXISTS etl.PackageLog;
DROP TABLE IF EXISTS etl.Watermark;
DROP TABLE IF EXISTS etl.BatchLog;
GO
/* One row per run of the pipeline. */
CREATE TABLE etl.BatchLog (
    BatchId      int IDENTITY(1, 1) NOT NULL CONSTRAINT PK_BatchLog PRIMARY KEY,
    LoadType     varchar(11)    NOT NULL
        CONSTRAINT CK_BatchLog_LoadType CHECK (LoadType IN ('Full', 'Incremental')),
    Status       varchar(10)    NOT NULL CONSTRAINT DF_BatchLog_Status DEFAULT ('Running')
        CONSTRAINT CK_BatchLog_Status CHECK (Status IN ('Running', 'Succeeded', 'Failed')),
    StartedAt    datetime2(0)   NOT NULL CONSTRAINT DF_BatchLog_Started DEFAULT (SYSDATETIME()),
    FinishedAt   datetime2(0)   NULL,
    ErrorMessage nvarchar(4000) NULL
);
/* One row per package in a run. */
CREATE TABLE etl.PackageLog (
    PackageLogId int IDENTITY(1, 1) NOT NULL CONSTRAINT PK_PackageLog PRIMARY KEY,
    BatchId      int            NOT NULL
        CONSTRAINT FK_PackageLog_Batch REFERENCES etl.BatchLog (BatchId),
    PackageName  nvarchar(128)  NOT NULL,
    Status       varchar(10)    NOT NULL CONSTRAINT DF_PackageLog_Status DEFAULT ('Running')
        CONSTRAINT CK_PackageLog_Status CHECK (Status IN ('Running', 'Succeeded', 'Failed')),
    RowsRead     bigint         NULL,
    RowsWritten  bigint         NULL,
    RowsRejected bigint         NULL,
    StartedAt    datetime2(0)   NOT NULL CONSTRAINT DF_PackageLog_Started DEFAULT (SYSDATETIME()),
    FinishedAt   datetime2(0)   NULL,
    ErrorMessage nvarchar(4000) NULL
);
/* A file listed here is already loaded, so the incremental load skips it. */
CREATE TABLE etl.FileLog (
    SourceName varchar(30)   NOT NULL,
    FileName   nvarchar(260) NOT NULL,
    BatchId    int           NOT NULL
        CONSTRAINT FK_FileLog_Batch REFERENCES etl.BatchLog (BatchId),
    RowsLoaded bigint        NOT NULL,
    LoadedAt   datetime2(0)  NOT NULL CONSTRAINT DF_FileLog_Loaded DEFAULT (SYSDATETIME()),
    CONSTRAINT PK_FileLog PRIMARY KEY (SourceName, FileName)
);
/* The last date loaded from each source that is read by date. */
CREATE TABLE etl.Watermark (
    SourceName varchar(30)  NOT NULL CONSTRAINT PK_Watermark PRIMARY KEY,
    LastValue  datetime2(0) NOT NULL,
    UpdatedAt  datetime2(0) NOT NULL CONSTRAINT DF_Watermark_Updated DEFAULT (SYSDATETIME())
);
/* Rows that failed a Silver check, with the reason. */
CREATE TABLE etl.RejectedRows (
    RejectedRowId bigint IDENTITY(1, 1) NOT NULL CONSTRAINT PK_RejectedRows PRIMARY KEY,
    BatchId       int           NOT NULL
        CONSTRAINT FK_RejectedRows_Batch REFERENCES etl.BatchLog (BatchId),
    SourceName    varchar(30)   NOT NULL,
    SourceFile    nvarchar(260) NULL,
    RowKey        nvarchar(100) NULL,
    Reason        nvarchar(400) NOT NULL,
    RawData       nvarchar(max) NULL,
    RejectedAt    datetime2(0)  NOT NULL CONSTRAINT DF_RejectedRows_At DEFAULT (SYSDATETIME())
);
GO
/* Starting points are early enough that the first load takes everything. */
INSERT INTO etl.Watermark (SourceName, LastValue)
VALUES ('Customers', '1900-01-01'), ('Cards', '1900-01-01'), ('ExchangeRates', '2009-12-31');
GO
