/* Creates the two databases and the warehouse schemas.
   Safe to run again: it only creates what is missing. */
USE master;
GO
IF DB_ID(N'BankSource') IS NULL CREATE DATABASE BankSource;
GO
IF DB_ID(N'BankDW') IS NULL CREATE DATABASE BankDW;
GO
/* SIMPLE recovery keeps the log file small during large loads. */
ALTER DATABASE BankSource SET RECOVERY SIMPLE;
ALTER DATABASE BankDW SET RECOVERY SIMPLE;
GO
USE BankDW;
GO
IF SCHEMA_ID(N'etl')    IS NULL EXEC (N'CREATE SCHEMA etl');
IF SCHEMA_ID(N'bronze') IS NULL EXEC (N'CREATE SCHEMA bronze');
IF SCHEMA_ID(N'silver') IS NULL EXEC (N'CREATE SCHEMA silver');
IF SCHEMA_ID(N'gold')   IS NULL EXEC (N'CREATE SCHEMA gold');
GO
