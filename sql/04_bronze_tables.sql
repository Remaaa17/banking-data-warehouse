/* Bronze: data as received. Source columns are text, and nothing is corrected.
   Each row also records the batch, the file or system it came from, and the time.
   WARNING: running this again deletes all Bronze data. */
USE BankDW;
GO
DROP TABLE IF EXISTS bronze.Transactions;
DROP TABLE IF EXISTS bronze.FraudLabels;
DROP TABLE IF EXISTS bronze.Customers;
DROP TABLE IF EXISTS bronze.Cards;
DROP TABLE IF EXISTS bronze.MccCodes;
DROP TABLE IF EXISTS bronze.ExchangeRates;
GO
CREATE TABLE bronze.Transactions (
    id             varchar(50)   NULL,
    date           varchar(50)   NULL,
    client_id      varchar(50)   NULL,
    card_id        varchar(50)   NULL,
    amount         varchar(50)   NULL,
    use_chip       varchar(50)   NULL,
    merchant_id    varchar(50)   NULL,
    merchant_city  nvarchar(100) NULL,
    merchant_state nvarchar(100) NULL,
    zip            varchar(50)   NULL,
    mcc            varchar(50)   NULL,
    errors         varchar(200)  NULL,
    BatchId        int           NOT NULL,
    SourceFile     nvarchar(260) NOT NULL,
    LoadedAt       datetime2(0)  NOT NULL
        CONSTRAINT DF_bTransactions_Loaded DEFAULT (SYSDATETIME())
);
CREATE TABLE bronze.FraudLabels (
    transaction_id varchar(50)   NULL,
    is_fraud       varchar(50)   NULL,
    BatchId        int           NOT NULL,
    SourceFile     nvarchar(260) NOT NULL,
    LoadedAt       datetime2(0)  NOT NULL
        CONSTRAINT DF_bFraudLabels_Loaded DEFAULT (SYSDATETIME())
);
CREATE TABLE bronze.Customers (
    customer_id       varchar(50)   NULL,
    birth_year        varchar(50)   NULL,
    birth_month       varchar(50)   NULL,
    gender            varchar(50)   NULL,
    address           nvarchar(200) NULL,
    latitude          varchar(50)   NULL,
    longitude         varchar(50)   NULL,
    current_age       varchar(50)   NULL,
    retirement_age    varchar(50)   NULL,
    per_capita_income varchar(50)   NULL,
    yearly_income     varchar(50)   NULL,
    total_debt        varchar(50)   NULL,
    credit_score      varchar(50)   NULL,
    num_credit_cards  varchar(50)   NULL,
    modified_date     varchar(50)   NULL,
    BatchId           int           NOT NULL,
    SourceFile        nvarchar(260) NOT NULL,
    LoadedAt          datetime2(0)  NOT NULL
        CONSTRAINT DF_bCustomers_Loaded DEFAULT (SYSDATETIME())
);
/* card_number and cvv stop here: Silver keeps only the last four digits. */
CREATE TABLE bronze.Cards (
    card_id               varchar(50)   NULL,
    customer_id           varchar(50)   NULL,
    card_brand            varchar(50)   NULL,
    card_type             varchar(50)   NULL,
    card_number           varchar(50)   NULL,
    expires               varchar(50)   NULL,
    cvv                   varchar(50)   NULL,
    has_chip              varchar(50)   NULL,
    num_cards_issued      varchar(50)   NULL,
    credit_limit          varchar(50)   NULL,
    acct_open_date        varchar(50)   NULL,
    year_pin_last_changed varchar(50)   NULL,
    card_on_dark_web      varchar(50)   NULL,
    modified_date         varchar(50)   NULL,
    BatchId               int           NOT NULL,
    SourceFile            nvarchar(260) NOT NULL,
    LoadedAt              datetime2(0)  NOT NULL
        CONSTRAINT DF_bCards_Loaded DEFAULT (SYSDATETIME())
);
CREATE TABLE bronze.MccCodes (
    mcc_code    varchar(50)   NULL,
    description nvarchar(400) NULL,
    BatchId     int           NOT NULL,
    SourceFile  nvarchar(260) NOT NULL,
    LoadedAt    datetime2(0)  NOT NULL
        CONSTRAINT DF_bMccCodes_Loaded DEFAULT (SYSDATETIME())
);
CREATE TABLE bronze.ExchangeRates (
    date       varchar(50)   NULL,
    base       varchar(50)   NULL,
    quote      varchar(50)   NULL,
    rate       varchar(50)   NULL,
    BatchId    int           NOT NULL,
    SourceFile nvarchar(260) NOT NULL,
    LoadedAt   datetime2(0)  NOT NULL
        CONSTRAINT DF_bExchangeRates_Loaded DEFAULT (SYSDATETIME())
);
GO
/* Page compression saves disk space. Ordering by batch and file makes it quick to
   read one batch, and to remove one file before it is loaded again.
   Columnstore would compress more, but its inserts need so much memory that they
   wait for minutes on a laptop. */
CREATE CLUSTERED INDEX IX_bTransactions ON bronze.Transactions (BatchId, SourceFile) WITH (DATA_COMPRESSION = PAGE);
CREATE CLUSTERED INDEX IX_bFraudLabels ON bronze.FraudLabels (BatchId, SourceFile) WITH (DATA_COMPRESSION = PAGE);
CREATE INDEX IX_bTransactions_File ON bronze.Transactions (SourceFile);
CREATE INDEX IX_bFraudLabels_File ON bronze.FraudLabels (SourceFile);
GO
