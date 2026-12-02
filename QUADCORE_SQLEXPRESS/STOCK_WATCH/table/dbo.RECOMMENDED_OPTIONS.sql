-- =============================================================================
-- Table: dbo.RECOMMENDED_OPTIONS
-- Database: STOCK_WATCH
-- Purpose:  Stores cheap long-dated options near a large-movement expiry.
--           RELATED_OPTION_SYMBOL links back to the whale-movement contract
--           that triggered the recommendation.
-- =============================================================================

USE [STOCK_WATCH]
GO

IF NOT EXISTS (
    SELECT 1 FROM sys.tables WHERE name = 'RECOMMENDED_OPTIONS'
)
BEGIN
    CREATE TABLE [dbo].[RECOMMENDED_OPTIONS] (
        [ID]                    BIGINT IDENTITY(1,1) NOT NULL,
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
        ON [dbo].[RECOMMENDED_OPTIONS] ([UNDERLYING_SYMBOL] ASC, [EXPIRATION_DATE] ASC);

    PRINT 'RECOMMENDED_OPTIONS table created.';
END
ELSE
BEGIN
    PRINT 'RECOMMENDED_OPTIONS already exists, skipping.';
END
GO
