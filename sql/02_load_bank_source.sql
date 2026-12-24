/* Builds BankSource, the database that plays the role of the bank's own system,
   and fills it from data\source\users.csv and cards.csv.

   WARNING: running this again deletes and reloads the customers and cards.

   modified_date is a business date. The first load uses 2010-01-01; later
   changes must use a later date so the incremental load can find them. */
USE BankSource;
GO
SET NOCOUNT ON;
SET XACT_ABORT ON;

/* >>> Change this if your project is in another folder. <<< */
DECLARE @SourceFolder nvarchar(260) = N'C:\Projects\banking-dwh\data\source\';

DROP TABLE IF EXISTS #users, #cards;

CREATE TABLE #users (
    id varchar(20), current_age varchar(20), retirement_age varchar(20),
    birth_year varchar(20), birth_month varchar(20), gender varchar(20),
    address nvarchar(200), latitude varchar(20), longitude varchar(20),
    per_capita_income varchar(20), yearly_income varchar(20), total_debt varchar(20),
    credit_score varchar(20), num_credit_cards varchar(20)
);
CREATE TABLE #cards (
    id varchar(20), client_id varchar(20), card_brand varchar(30), card_type varchar(30),
    card_number varchar(20), expires varchar(10), cvv varchar(10), has_chip varchar(10),
    num_cards_issued varchar(20), credit_limit varchar(20), acct_open_date varchar(10),
    year_pin_last_changed varchar(20), card_on_dark_web varchar(10)
);

/* ROWTERMINATOR 0x0a works for both Windows and Linux line endings here,
   because a leftover carriage return is removed from the last column below. */
DECLARE @options nvarchar(400) =
    N' WITH (FORMAT = ''CSV'', FIRSTROW = 2, FIELDQUOTE = ''"'', ROWTERMINATOR = ''0x0a'',
             CODEPAGE = ''65001'', MAXERRORS = 0, TABLOCK);';
DECLARE @sql nvarchar(max) =
    N'BULK INSERT #users FROM ''' + REPLACE(@SourceFolder, N'''', N'''''') + N'users.csv''' + @options +
    N'BULK INSERT #cards FROM ''' + REPLACE(@SourceFolder, N'''', N'''''') + N'cards.csv''' + @options;
EXEC sys.sp_executesql @sql;

BEGIN TRANSACTION;

DROP TABLE IF EXISTS dbo.cards;
DROP TABLE IF EXISTS dbo.customers;

CREATE TABLE dbo.customers (
    customer_id        int           NOT NULL CONSTRAINT PK_customers PRIMARY KEY,
    birth_year         smallint      NOT NULL,
    birth_month        tinyint       NOT NULL,
    gender             varchar(20)   NOT NULL,
    address            nvarchar(200) NOT NULL,
    latitude           decimal(9, 6) NULL,
    longitude          decimal(9, 6) NULL,
    current_age        smallint      NOT NULL,
    retirement_age     smallint      NOT NULL,
    per_capita_income  decimal(12, 2) NOT NULL,
    yearly_income      decimal(12, 2) NOT NULL,
    total_debt         decimal(12, 2) NOT NULL,
    credit_score       smallint      NOT NULL,
    num_credit_cards   smallint      NOT NULL,
    modified_date      datetime2(0)  NOT NULL
        CONSTRAINT DF_customers_modified DEFAULT ('2010-01-01')
);

CREATE TABLE dbo.cards (
    card_id                int            NOT NULL CONSTRAINT PK_cards PRIMARY KEY,
    customer_id            int            NOT NULL
        CONSTRAINT FK_cards_customers REFERENCES dbo.customers (customer_id),
    card_brand             varchar(30)    NOT NULL,
    card_type              varchar(30)    NOT NULL,
    card_number            varchar(20)    NOT NULL,  -- synthetic data
    expires                char(7)        NOT NULL,  -- MM/YYYY
    cvv                    varchar(4)     NOT NULL,  -- synthetic data
    has_chip               varchar(3)     NOT NULL,
    num_cards_issued       smallint       NOT NULL,
    credit_limit           decimal(12, 2) NOT NULL,
    acct_open_date         char(7)        NOT NULL,  -- MM/YYYY
    year_pin_last_changed  smallint       NOT NULL,
    card_on_dark_web       varchar(3)     NOT NULL,
    modified_date          datetime2(0)   NOT NULL
        CONSTRAINT DF_cards_modified DEFAULT ('2010-01-01')
);

INSERT INTO dbo.customers (
    customer_id, birth_year, birth_month, gender, address, latitude, longitude,
    current_age, retirement_age, per_capita_income, yearly_income, total_debt,
    credit_score, num_credit_cards)
SELECT
    id, birth_year, birth_month, gender, address, latitude, longitude,
    current_age, retirement_age,
    CAST(REPLACE(per_capita_income, '$', '') AS decimal(12, 2)),
    CAST(REPLACE(yearly_income, '$', '') AS decimal(12, 2)),
    CAST(REPLACE(total_debt, '$', '') AS decimal(12, 2)),
    credit_score, REPLACE(num_credit_cards, CHAR(13), '')
FROM #users;

INSERT INTO dbo.cards (
    card_id, customer_id, card_brand, card_type, card_number, expires, cvv,
    has_chip, num_cards_issued, credit_limit, acct_open_date,
    year_pin_last_changed, card_on_dark_web)
SELECT
    id, client_id, card_brand, card_type, card_number, expires, cvv,
    has_chip, num_cards_issued,
    CAST(REPLACE(credit_limit, '$', '') AS decimal(12, 2)),
    acct_open_date, year_pin_last_changed, REPLACE(card_on_dark_web, CHAR(13), '')
FROM #cards;

CREATE INDEX IX_customers_modified ON dbo.customers (modified_date);
CREATE INDEX IX_cards_modified ON dbo.cards (modified_date);

COMMIT TRANSACTION;

DROP TABLE #users, #cards;

SELECT 'customers' AS table_name, COUNT(*) AS row_count FROM dbo.customers
UNION ALL
SELECT 'cards', COUNT(*) FROM dbo.cards;
GO
