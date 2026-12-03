-- =============================================================================
-- Table: dbo.OPTION_CHAIN_STAGING
-- Purpose: Temporary staging table for the full option chain returned by the
--          Schwab API for one ticker per cycle. Cleared after each ticker is
--          processed. Used to compare against OPTION_CONTRACTS_HISTORY to find
--          recommendation candidates near historical large movements.
-- =============================================================================

USE [STOCK_WATCH]
GO

IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'OPTION_CHAIN_STAGING')
BEGIN
    CREATE TABLE [dbo].[OPTION_CHAIN_STAGING] (
        [ID]                BIGINT          IDENTITY(1,1) NOT NULL,
        [OPTION_SYMBOL]     VARCHAR(50)     COLLATE SQL_Latin1_General_CP1_CI_AS NOT NULL,
        [UNDERLYING_SYMBOL] VARCHAR(10)     COLLATE SQL_Latin1_General_CP1_CI_AS NOT NULL,
        [PUT_CALL]          VARCHAR(10)     COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
        [STRIKE_PRICE]      DECIMAL(18,2)   NULL,
        [BID]               DECIMAL(18,2)   NULL,
        [ASK]               DECIMAL(18,2)   NULL,
        [LAST_PRICE]        DECIMAL(18,2)   NULL,
        [TOTAL_VOLUME]      INT             NULL,
        [OPEN_INTEREST]     INT             NULL,
        [VOLATILITY]        DECIMAL(18,3)   NULL,
        [DELTA]             DECIMAL(18,3)   NULL,
        [EXPIRATION_DATE]   DATE            NULL,
        [UNDERLYING_PRICE]  DECIMAL(18,2)   NULL,
        [STAGED_UTC]        DATETIME        NOT NULL DEFAULT (GETUTCDATE()),

        CONSTRAINT [PK_OPTION_CHAIN_STAGING] PRIMARY KEY CLUSTERED ([ID] ASC)
    );

    CREATE NONCLUSTERED INDEX [IX_STAGING_SYMBOL_EXPIRY]
        ON [dbo].[OPTION_CHAIN_STAGING] ([UNDERLYING_SYMBOL], [EXPIRATION_DATE]);

    PRINT 'OPTION_CHAIN_STAGING table created.';
END
ELSE
    PRINT 'OPTION_CHAIN_STAGING already exists, skipping.';
GO
