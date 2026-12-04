-- =============================================================================
-- Script: Setup STOCK_WATCH_DEV for local feature branch testing
-- Run this entire script on your SQL Server instance (sa or sysadmin account).
-- It will:
--   1. Create STOCK_WATCH_DEV database
--   2. Create all table structures (empty)
--   3. Copy config/reference data from STOCK_WATCH
--   4. Create all stored procedures and functions
-- =============================================================================

-- =====================================================================
-- STEP 1: Create the DEV database
-- =====================================================================
IF NOT EXISTS (SELECT 1 FROM sys.databases WHERE name = 'STOCK_WATCH_DEV')
BEGIN
    CREATE DATABASE [STOCK_WATCH_DEV];
    PRINT 'STOCK_WATCH_DEV database created.';
END
ELSE
    PRINT 'STOCK_WATCH_DEV already exists, skipping creation.';
GO

USE [STOCK_WATCH_DEV];
GO

-- =====================================================================
-- STEP 2: Create all tables
-- =====================================================================

-- USERS
IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'USERS')
CREATE TABLE [dbo].[USERS] (
    [USER_ID]       INT             NOT NULL,
    [USERNAME]      NVARCHAR(50)    COLLATE SQL_Latin1_General_CP1_CI_AS NOT NULL,
    [PASSWORD]      NVARCHAR(100)   COLLATE SQL_Latin1_General_CP1_CI_AS NOT NULL,
    [DISPLAY_NAME]  NVARCHAR(100)   COLLATE SQL_Latin1_General_CP1_CI_AS NOT NULL,
    [USER_EMAIL]    VARCHAR(100)    COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
    CONSTRAINT [PK_USERS] PRIMARY KEY CLUSTERED ([USER_ID] ASC)
);
GO

-- TOS_ACCT_SETTINGS
IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'TOS_ACCT_SETTINGS')
CREATE TABLE [dbo].[TOS_ACCT_SETTINGS] (
    [ACC_ID]                INT             NOT NULL,
    [ACCT_DESCRIPTION]      NVARCHAR(512)   COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
    [USER_ID]               INT             NOT NULL,
    [SCHWAB_CLIENT_ID]      VARCHAR(1024)   COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
    [SCHWAB_CLIENT_SECRET]  NVARCHAR(1024)  COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
    [REDIRECT_URL]          VARCHAR(512)    COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
    [ACCESS_TOKEN]          VARCHAR(1024)   COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
    [REFRESH_TOKEN]         NVARCHAR(1024)  COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
    [LAST_UPDATED_UTC]      DATETIME        NOT NULL DEFAULT (GETUTCDATE()),
    [LAST_REFTOKEN_UPDATE_UTC] DATETIME     NULL,
    CONSTRAINT [PK_TOS_ACCT_SETTINGS] PRIMARY KEY CLUSTERED ([ACC_ID] ASC)
);
GO

-- API_SETTINGS
IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'API_SETTINGS')
CREATE TABLE [dbo].[API_SETTINGS] (
    [API_ID]            INT             NOT NULL,
    [ACCESS_TOKEN]      VARCHAR(1024)   COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
    [REFRESH_TOKEN]     NVARCHAR(1024)  COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
    [LAST_UPDATED_UTC]  DATETIME        NOT NULL DEFAULT (GETUTCDATE()),
    [APP_ID]            INT             NULL,
    CONSTRAINT [PK_API_SETTINGS] PRIMARY KEY CLUSTERED ([API_ID] ASC)
);
GO

-- TELEGRAM_NOTIFICATION_SETTINGS
IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'TELEGRAM_NOTIFICATION_SETTINGS')
CREATE TABLE [dbo].[TELEGRAM_NOTIFICATION_SETTINGS] (
    [GROUP_CHAT_ID]     INT             IDENTITY(1,1) NOT NULL,
    [GROUP_CHAT_NAME]   NVARCHAR(250)   COLLATE SQL_Latin1_General_CP1_CI_AS NOT NULL,
    [TELEGRAM_GROUP_ID] VARCHAR(250)    COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
    [ADDED_DATE_UTC]    DATETIME        NOT NULL DEFAULT (GETUTCDATE()),
    CONSTRAINT [PK_TELEGRAM_NOTIFICATION_SETTINGS] PRIMARY KEY CLUSTERED ([GROUP_CHAT_ID] ASC)
);
GO

-- WATCHED_TICKERS
IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'WATCHED_TICKERS')
CREATE TABLE [dbo].[WATCHED_TICKERS] (
    [TICKER]            VARCHAR(250)    COLLATE SQL_Latin1_General_CP1_CI_AS NOT NULL,
    [TELEGRAM_GROUP_ID] VARCHAR(250)    COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
    [TELEGRAM_TOKEN]    VARCHAR(512)    COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
    [ADDED_DATE_UTC]    DATETIME        NOT NULL DEFAULT (GETUTCDATE()),
    [GROUP_ID]          INT             NULL,
    [RECOMMENDATION_ENABLED] BIT        NOT NULL DEFAULT (0),
    CONSTRAINT [PK_WATCHED_TICKERS] PRIMARY KEY CLUSTERED ([TICKER] ASC)
);
GO

-- WATCHED_OPTION_SYMBOL
IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'WATCHED_OPTION_SYMBOL')
CREATE TABLE [dbo].[WATCHED_OPTION_SYMBOL] (
    [OPTION_SYMBOL]     VARCHAR(250)    COLLATE SQL_Latin1_General_CP1_CI_AS NOT NULL,
    [ADDED_DATE_UTC]    DATETIME        NOT NULL DEFAULT (GETUTCDATE()),
    [IS_ACTIVE]         BIT             NULL,
    CONSTRAINT [PK_WATCHED_OPTION_SYMBOL] PRIMARY KEY CLUSTERED ([OPTION_SYMBOL] ASC)
        WITH (FILLFACTOR = 80)
);
GO

-- OPTION_EXPIRATION_MAP
IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'OPTION_EXPIRATION_MAP')
CREATE TABLE [dbo].[OPTION_EXPIRATION_MAP] (
    [OPTION_SYMBOL]     VARCHAR(250)    COLLATE SQL_Latin1_General_CP1_CI_AS NOT NULL,
    [EXPIRATION_DATE]   DATE            NOT NULL,
    [CREATED_DATE_UTC]  DATETIME        NULL DEFAULT (GETUTCDATE()),
    CONSTRAINT [PK_OPTION_EXPIRATION_MAP] PRIMARY KEY CLUSTERED ([OPTION_SYMBOL] ASC)
        WITH (FILLFACTOR = 80)
);
GO

-- OPTION_CONTRACTS
IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'OPTION_CONTRACTS')
CREATE TABLE [dbo].[OPTION_CONTRACTS] (
    [OPTION_SYMBOL]     VARCHAR(50)     COLLATE SQL_Latin1_General_CP1_CI_AS NOT NULL,
    [UNDERLYING_SYMBOL] VARCHAR(10)     COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
    [EXPIRATION_ID]     INT             NULL,
    [PUT_CALL]          VARCHAR(10)     COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
    [STRIKE_PRICE]      DECIMAL(18,2)   NULL,
    [BID]               DECIMAL(18,2)   NULL,
    [ASK]               DECIMAL(18,2)   NULL,
    [LAST_PRICE]        DECIMAL(18,2)   NULL,
    [TOTAL_VOLUME]      INT             NULL,
    [PREVIOUS_VOLUME]   INT             NULL,
    [VOLUME_CHANGE]     INT             NULL DEFAULT (0),
    [OPEN_INTEREST]     INT             NULL,
    [VOLATILITY]        DECIMAL(18,3)   NULL,
    [DELTA]             DECIMAL(18,3)   NULL,
    [GAMMA]             DECIMAL(18,3)   NULL,
    [THETA]             DECIMAL(18,3)   NULL,
    [VEGA]              DECIMAL(18,3)   NULL,
    [RHO]               DECIMAL(18,3)   NULL,
    [IN_THE_MONEY]      BIT             NULL,
    [LAST_UPDATED_UTC]  DATETIME        NULL DEFAULT (GETUTCDATE()),
    CONSTRAINT [PK_OPTION_CONTRACTS] PRIMARY KEY CLUSTERED ([OPTION_SYMBOL] ASC)
);
GO

-- OPTION_CONTRACTS_HISTORY
IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'OPTION_CONTRACTS_HISTORY')
BEGIN
    CREATE TABLE [dbo].[OPTION_CONTRACTS_HISTORY] (
        [HISTORY_ID]            BIGINT          IDENTITY(1,1) NOT NULL,
        [OPTION_SYMBOL]         VARCHAR(50)     COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
        [UNDERLYING_SYMBOL]     VARCHAR(10)     COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
        [BID]                   DECIMAL(18,2)   NULL,
        [ASK]                   DECIMAL(18,2)   NULL,
        [LAST_PRICE]            DECIMAL(18,2)   NULL,
        [TOTAL_VOLUME]          INT             NULL,
        [OPEN_INTEREST]         INT             NULL,
        [VOLATILITY]            DECIMAL(18,3)   NULL,
        [DELTA]                 DECIMAL(18,3)   NULL,
        [STRIKE_PRICE]          DECIMAL(18,2)   NULL,
        [VOLUME_CHANGE]         INT             NULL DEFAULT (0),
        [PUT_CALL]              VARCHAR(10)     COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
        [CREATE_DATETIME_UTC]   DATETIME        NULL DEFAULT (GETDATE()),
        [UNDERLYING_PRICE]      DECIMAL(18,2)   NULL,
        [EXPIRATION_DATE] AS (CONVERT([date], '20' + SUBSTRING([OPTION_SYMBOL], 7, 6), 112)) PERSISTED,
        CONSTRAINT [PK_OPTION_CONTRACTS_HISTORY] PRIMARY KEY CLUSTERED ([HISTORY_ID] ASC)
    );

    CREATE NONCLUSTERED INDEX [IX_OPTION_CONTRACTS_HISTORY_LOOKUP]
        ON [dbo].[OPTION_CONTRACTS_HISTORY] ([UNDERLYING_SYMBOL], [EXPIRATION_DATE], [STRIKE_PRICE])
        INCLUDE ([OPTION_SYMBOL],[BID],[ASK],[LAST_PRICE],[TOTAL_VOLUME],[OPEN_INTEREST],
                 [VOLATILITY],[DELTA],[VOLUME_CHANGE],[PUT_CALL],[CREATE_DATETIME_UTC],[UNDERLYING_PRICE]);

    CREATE NONCLUSTERED INDEX [IX_OPTION_CONTRACTS_HISTORY_ARCHIVE_EXPIRY]
        ON [dbo].[OPTION_CONTRACTS_HISTORY] ([EXPIRATION_DATE], [HISTORY_ID]);
END
GO

-- MY_TRADED_OPTION_SYMBOS
IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'MY_TRADED_OPTION_SYMBOS')
CREATE TABLE [dbo].[MY_TRADED_OPTION_SYMBOS] (
    [USER_ID]           INT             NOT NULL,
    [OPTION_SYMBOL]     VARCHAR(512)    COLLATE SQL_Latin1_General_CP1_CI_AS NOT NULL,
    [TARGET_MARGIN]     FLOAT           NULL,
    [DATE_ADDED_UTC]    DATETIME        NOT NULL DEFAULT (GETUTCDATE()),
    [INPUT_OS]          NVARCHAR(512)   COLLATE SQL_Latin1_General_CP1_CI_AS NULL
);
GO

-- MY_TRANSACTIONS
IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'MY_TRANSACTIONS')
CREATE TABLE [dbo].[MY_TRANSACTIONS] (
    [TRANSACTION_ID]        BIGINT          IDENTITY(1,1) NOT NULL,
    [USER_ID]               INT             NOT NULL,
    [OPTION_SYMBOL]         VARCHAR(512)    COLLATE SQL_Latin1_General_CP1_CI_AS NOT NULL,
    [INPUT_OS]              NVARCHAR(512)   COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
    [ACTION]                VARCHAR(10)     COLLATE SQL_Latin1_General_CP1_CI_AS NOT NULL,
    [PRICE]                 FLOAT           NOT NULL,
    [QTY]                   INT             NOT NULL,
    [COMMISSION]            FLOAT           NULL DEFAULT (0.65),
    [TRANSACTION_DATE_UTC]  DATETIME        NOT NULL DEFAULT (GETUTCDATE()),
    CONSTRAINT [PK_MY_TRANSACTIONS] PRIMARY KEY CLUSTERED ([TRANSACTION_ID] ASC)
);
GO

-- RECOMMENDED_OPTION_SYMBOL (old table)
IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'RECOMMENDED_OPTION_SYMBOL')
CREATE TABLE [dbo].[RECOMMENDED_OPTION_SYMBOL] (
    [OPTION_SYMBOL]         VARCHAR(250)    COLLATE SQL_Latin1_General_CP1_CI_AS NOT NULL,
    [BASED_ON_OPTION_SYMBOL] VARCHAR(250)   COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
    [CRITERIA_DESC]         VARCHAR(100)    COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
    [ADDED_DATE_UTC]        DATETIME        NOT NULL DEFAULT (GETUTCDATE())
);
GO

-- RECOMMENDED_OPTIONS (new table for this feature branch)
IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'RECOMMENDED_OPTIONS')
BEGIN
    CREATE TABLE [dbo].[RECOMMENDED_OPTIONS] (
        [ID]                    BIGINT          IDENTITY(1,1) NOT NULL,
        [OPTION_SYMBOL]         VARCHAR(50)     COLLATE SQL_Latin1_General_CP1_CI_AS NOT NULL,
        [UNDERLYING_SYMBOL]     VARCHAR(10)     COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
        [BID]                   DECIMAL(18,2)   NULL,
        [ASK]                   DECIMAL(18,2)   NULL,
        [LAST_PRICE]            DECIMAL(18,2)   NULL,
        [TOTAL_VOLUME]          INT             NULL,
        [OPEN_INTEREST]         INT             NULL,
        [VOLATILITY]            DECIMAL(18,3)   NULL,
        [DELTA]                 DECIMAL(18,3)   NULL,
        [STRIKE_PRICE]          DECIMAL(18,2)   NULL,
        [VOLUME_CHANGE]         INT             NULL,
        [PUT_CALL]              VARCHAR(10)     COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
        [UNDERLYING_PRICE]      DECIMAL(18,2)   NULL,
        [EXPIRATION_DATE]       DATE            NULL,
        [RELATED_OPTION_SYMBOL] VARCHAR(50)     COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
        [CREATE_DATETIME_UTC]   DATETIME        NOT NULL DEFAULT (GETUTCDATE()),
        CONSTRAINT [PK_RECOMMENDED_OPTIONS] PRIMARY KEY CLUSTERED ([ID] ASC)
    );

    CREATE NONCLUSTERED INDEX [IX_RECOMMENDED_OPTIONS_SYMBOL]
        ON [dbo].[RECOMMENDED_OPTIONS] ([UNDERLYING_SYMBOL], [EXPIRATION_DATE]);
END
GO

PRINT 'All tables created successfully.';
GO

-- =====================================================================
-- STEP 3: Copy config/reference data from STOCK_WATCH
-- =====================================================================

-- USERS (login accounts)
INSERT INTO [STOCK_WATCH_DEV].[dbo].[USERS]
SELECT * FROM [STOCK_WATCH].[dbo].[USERS]
WHERE NOT EXISTS (
    SELECT 1 FROM [STOCK_WATCH_DEV].[dbo].[USERS] t WHERE t.[USER_ID] = [STOCK_WATCH].[dbo].[USERS].[USER_ID]
);
PRINT CONCAT('USERS copied: ', @@ROWCOUNT, ' rows');
GO

-- TOS_ACCT_SETTINGS (Schwab credentials)
INSERT INTO [STOCK_WATCH_DEV].[dbo].[TOS_ACCT_SETTINGS]
SELECT * FROM [STOCK_WATCH].[dbo].[TOS_ACCT_SETTINGS]
WHERE NOT EXISTS (
    SELECT 1 FROM [STOCK_WATCH_DEV].[dbo].[TOS_ACCT_SETTINGS] t WHERE t.[ACC_ID] = [STOCK_WATCH].[dbo].[TOS_ACCT_SETTINGS].[ACC_ID]
);
PRINT CONCAT('TOS_ACCT_SETTINGS copied: ', @@ROWCOUNT, ' rows');
GO

-- API_SETTINGS (access/refresh tokens)
INSERT INTO [STOCK_WATCH_DEV].[dbo].[API_SETTINGS]
SELECT * FROM [STOCK_WATCH].[dbo].[API_SETTINGS]
WHERE NOT EXISTS (
    SELECT 1 FROM [STOCK_WATCH_DEV].[dbo].[API_SETTINGS] t WHERE t.[API_ID] = [STOCK_WATCH].[dbo].[API_SETTINGS].[API_ID]
);
PRINT CONCAT('API_SETTINGS copied: ', @@ROWCOUNT, ' rows');
GO

-- TELEGRAM_NOTIFICATION_SETTINGS
SET IDENTITY_INSERT [STOCK_WATCH_DEV].[dbo].[TELEGRAM_NOTIFICATION_SETTINGS] ON;
INSERT INTO [STOCK_WATCH_DEV].[dbo].[TELEGRAM_NOTIFICATION_SETTINGS]
    ([GROUP_CHAT_ID], [GROUP_CHAT_NAME], [TELEGRAM_GROUP_ID], [ADDED_DATE_UTC])
SELECT [GROUP_CHAT_ID], [GROUP_CHAT_NAME], [TELEGRAM_GROUP_ID], [ADDED_DATE_UTC]
FROM [STOCK_WATCH].[dbo].[TELEGRAM_NOTIFICATION_SETTINGS]
WHERE NOT EXISTS (
    SELECT 1 FROM [STOCK_WATCH_DEV].[dbo].[TELEGRAM_NOTIFICATION_SETTINGS] t
    WHERE t.[GROUP_CHAT_ID] = [STOCK_WATCH].[dbo].[TELEGRAM_NOTIFICATION_SETTINGS].[GROUP_CHAT_ID]
);
SET IDENTITY_INSERT [STOCK_WATCH_DEV].[dbo].[TELEGRAM_NOTIFICATION_SETTINGS] OFF;
PRINT CONCAT('TELEGRAM_NOTIFICATION_SETTINGS copied: ', @@ROWCOUNT, ' rows');
GO

-- WATCHED_TICKERS
INSERT INTO [STOCK_WATCH_DEV].[dbo].[WATCHED_TICKERS]
SELECT * FROM [STOCK_WATCH].[dbo].[WATCHED_TICKERS]
WHERE NOT EXISTS (
    SELECT 1 FROM [STOCK_WATCH_DEV].[dbo].[WATCHED_TICKERS] t WHERE t.[TICKER] = [STOCK_WATCH].[dbo].[WATCHED_TICKERS].[TICKER]
);
PRINT CONCAT('WATCHED_TICKERS copied: ', @@ROWCOUNT, ' rows');
GO

-- WATCHED_OPTION_SYMBOL
INSERT INTO [STOCK_WATCH_DEV].[dbo].[WATCHED_OPTION_SYMBOL]
SELECT * FROM [STOCK_WATCH].[dbo].[WATCHED_OPTION_SYMBOL]
WHERE NOT EXISTS (
    SELECT 1 FROM [STOCK_WATCH_DEV].[dbo].[WATCHED_OPTION_SYMBOL] t WHERE t.[OPTION_SYMBOL] = [STOCK_WATCH].[dbo].[WATCHED_OPTION_SYMBOL].[OPTION_SYMBOL]
);
PRINT CONCAT('WATCHED_OPTION_SYMBOL copied: ', @@ROWCOUNT, ' rows');
GO

-- OPTION_EXPIRATION_MAP
INSERT INTO [STOCK_WATCH_DEV].[dbo].[OPTION_EXPIRATION_MAP]
SELECT * FROM [STOCK_WATCH].[dbo].[OPTION_EXPIRATION_MAP]
WHERE NOT EXISTS (
    SELECT 1 FROM [STOCK_WATCH_DEV].[dbo].[OPTION_EXPIRATION_MAP] t WHERE t.[OPTION_SYMBOL] = [STOCK_WATCH].[dbo].[OPTION_EXPIRATION_MAP].[OPTION_SYMBOL]
);
PRINT CONCAT('OPTION_EXPIRATION_MAP copied: ', @@ROWCOUNT, ' rows');
GO

PRINT 'All reference data copied successfully.';
GO

-- =====================================================================
-- STEP 4: Create stored procedures and functions
-- =====================================================================

USE [STOCK_WATCH_DEV];
GO

-- Function: ConvertUtcToEastern
CREATE OR ALTER FUNCTION [dbo].[ConvertUtcToEastern] (@utcDate DATETIME)
RETURNS DATETIME
AS
BEGIN
    RETURN CAST(@utcDate AT TIME ZONE 'UTC' AT TIME ZONE 'Eastern Standard Time' AS DATETIME);
END
GO

-- SP: SP_GET_OPTIONHISTORY
CREATE OR ALTER PROCEDURE [dbo].[SP_GET_OPTIONHISTORY]
    @UnderlyingSymbol VARCHAR(20),
    @ExpirationDateFilter DATE
AS
BEGIN
    SET NOCOUNT ON;
    SELECT
        och.[OPTION_SYMBOL]     AS OptionSymbol,
        och.[EXPIRATION_DATE]   AS ExpirationDate,
        och.[UNDERLYING_SYMBOL] AS UnderlyingSymbol,
        och.[BID], och.[ASK],
        och.[LAST_PRICE]        AS LastPrice,
        och.[TOTAL_VOLUME]      AS TotalVolume,
        och.[OPEN_INTEREST]     AS OpenInterest,
        och.[VOLATILITY] / 100.0 AS Volatility,
        och.[DELTA]             AS Delta,
        och.[STRIKE_PRICE]      AS StrikePrice,
        och.[VOLUME_CHANGE]     AS VolumeChange,
        ABS((och.[ASK] + och.[BID]) / 2.0 * och.[VOLUME_CHANGE] * 100.0) AS AmtTraded,
        och.[PUT_CALL]          AS PutCall,
        och.[CREATE_DATETIME_UTC]  AS CreateDateTimeUtc,
        och.[UNDERLYING_PRICE]  AS UnderlyingPrice,
        CAST(och.[CREATE_DATETIME_UTC] AT TIME ZONE 'UTC' AT TIME ZONE 'Eastern Standard Time' AS DATETIME) AS CreateDateTimeEst,
        CAST(och.[CREATE_DATETIME_UTC] AT TIME ZONE 'UTC' AT TIME ZONE 'Pacific Standard Time' AS DATETIME) AS CreateDateTimePST,
        CASE WHEN och.[VOLUME_CHANGE] < 0 THEN '-' ELSE '+' END AS TradeDirection,
        CASE
            WHEN och.[LAST_PRICE] >= och.[ASK] AND och.[ASK] > 0 THEN 'BTO'
            WHEN och.[LAST_PRICE] <= och.[BID] AND och.[BID] > 0 THEN 'STO'
            WHEN och.[LAST_PRICE] > och.[BID] AND och.[LAST_PRICE] < och.[ASK] THEN 'MID_PRICE'
            ELSE 'UNKNOWN'
        END AS TradeType
    FROM [dbo].[OPTION_CONTRACTS_HISTORY] och WITH (NOLOCK)
    WHERE och.[UNDERLYING_SYMBOL] = @UnderlyingSymbol
      AND och.[EXPIRATION_DATE]   > @ExpirationDateFilter
      AND och.[STRIKE_PRICE]      > 5
      AND ABS((och.[ASK] + och.[BID]) / 2.0 * och.[VOLUME_CHANGE] * 100.0) > 1000000
    ORDER BY och.[CREATE_DATETIME_UTC] ASC;
END
GO

-- SP: SP_GET_RECOMMENDATION_DETAILS
CREATE OR ALTER PROCEDURE [dbo].[SP_GET_RECOMMENDATION_DETAILS]
    @UnderlyingSymbol   VARCHAR(10),
    @ExpirationDate     DATE
AS
BEGIN
    SET NOCOUNT ON;
    SELECT
        och.[OPTION_SYMBOL]     AS OptionSymbol,
        och.[EXPIRATION_DATE]   AS ExpirationDate,
        och.[UNDERLYING_SYMBOL] AS UnderlyingSymbol,
        och.[BID], och.[ASK],
        och.[LAST_PRICE]        AS LastPrice,
        och.[TOTAL_VOLUME]      AS TotalVolume,
        och.[OPEN_INTEREST]     AS OpenInterest,
        och.[VOLATILITY] / 100.0 AS Volatility,
        och.[DELTA]             AS Delta,
        och.[STRIKE_PRICE]      AS StrikePrice,
        och.[VOLUME_CHANGE]     AS VolumeChange,
        ABS((och.[ASK] + och.[BID]) / 2.0 * och.[VOLUME_CHANGE] * 100.0) AS AmtTraded,
        och.[PUT_CALL]          AS PutCall,
        och.[CREATE_DATETIME_UTC]  AS CreateDateTimeUtc,
        och.[UNDERLYING_PRICE]  AS UnderlyingPrice,
        CAST(och.[CREATE_DATETIME_UTC] AT TIME ZONE 'UTC' AT TIME ZONE 'Eastern Standard Time' AS DATETIME) AS CreateDateTimeEst,
        CAST(och.[CREATE_DATETIME_UTC] AT TIME ZONE 'UTC' AT TIME ZONE 'Pacific Standard Time' AS DATETIME) AS CreateDateTimePST,
        CASE WHEN och.[VOLUME_CHANGE] < 0 THEN '-' ELSE '+' END AS TradeDirection,
        CASE
            WHEN och.[LAST_PRICE] >= och.[ASK] AND och.[ASK] > 0 THEN 'BTO'
            WHEN och.[LAST_PRICE] <= och.[BID] AND och.[BID] > 0 THEN 'STO'
            WHEN och.[LAST_PRICE] > och.[BID] AND och.[LAST_PRICE] < och.[ASK] THEN 'MID_PRICE'
            ELSE 'UNKNOWN'
        END AS TradeType
    FROM [dbo].[OPTION_CONTRACTS_HISTORY] och WITH (NOLOCK)
    WHERE och.[UNDERLYING_SYMBOL] = @UnderlyingSymbol
      AND ABS(DATEDIFF(DAY, och.[EXPIRATION_DATE], @ExpirationDate)) <= 7
      AND och.[STRIKE_PRICE] > 5
      AND ABS((och.[ASK] + och.[BID]) / 2.0 * och.[VOLUME_CHANGE] * 100.0) > 1000000
    ORDER BY och.[PUT_CALL] DESC,
             och.[CREATE_DATETIME_UTC] ASC;
END
GO

-- Table-Valued Parameter type required by WorkerService TVP batch processing
IF NOT EXISTS (SELECT 1 FROM sys.types WHERE name = 'OptionUpdateType' AND is_table_type = 1)
BEGIN
    CREATE TYPE [dbo].[OptionUpdateType] AS TABLE (
        os      VARCHAR(50),
        us      VARCHAR(20),
        pc      VARCHAR(10),
        sp      DECIMAL(18,2),
        vol     INT,
        oi      INT,
        b       DECIMAL(19,4),
        a       DECIMAL(19,4),
        lp      DECIMAL(19,4),
        volat   DECIMAL(19,6),
        d       DECIMAL(19,6),
        g       DECIMAL(19,6),
        t       DECIMAL(19,6),
        v       DECIMAL(19,6),
        rho     DECIMAL(19,6),
        itm     BIT
    );
    PRINT 'OptionUpdateType TVP type created.';
END
GO

PRINT 'All stored procedures and functions created successfully.';
PRINT '========================================================';
PRINT 'STOCK_WATCH_DEV setup complete!';
PRINT 'Update your appsettings.local.json to point to STOCK_WATCH_DEV.';
PRINT '========================================================';
GO
