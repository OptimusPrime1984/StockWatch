-- =============================================================================
-- Run this script on the STOCKWATCH_BACKUP database to create the archive table.
-- Target DB: STOCKWATCH_BACKUP
-- =============================================================================

USE [STOCKWATCH_BACKUP]
GO

IF NOT EXISTS (
    SELECT 1 FROM sys.tables WHERE name = 'OPTION_CONTRACTS_HISTORY_ARCHIVE'
)
BEGIN
    CREATE TABLE [dbo].[OPTION_CONTRACTS_HISTORY_ARCHIVE] (
        -- Original columns from STOCK_WATCH.dbo.OPTION_CONTRACTS_HISTORY
        [HISTORY_ID]            [bigint]        NOT NULL,
        [OPTION_SYMBOL]         [varchar](50)   COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
        [UNDERLYING_SYMBOL]     [varchar](10)   COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
        [BID]                   [decimal](18,2) NULL,
        [ASK]                   [decimal](18,2) NULL,
        [LAST_PRICE]            [decimal](18,2) NULL,
        [TOTAL_VOLUME]          [int]           NULL,
        [OPEN_INTEREST]         [int]           NULL,
        [VOLATILITY]            [decimal](18,3) NULL,
        [DELTA]                 [decimal](18,3) NULL,
        [STRIKE_PRICE]          [decimal](18,2) NULL,
        [VOLUME_CHANGE]         [int]           NULL,
        [PUT_CALL]              [varchar](10)   COLLATE SQL_Latin1_General_CP1_CI_AS NULL,
        [CREATE_DATETIME_UTC]   [datetime]      NULL,
        [UNDERLYING_PRICE]      [decimal](18,2) NULL,
        [EXPIRATION_DATE]       [date]          NULL,   -- stored as plain date (not computed) in archive

        -- Archive metadata
        [ARCHIVED_DATETIME_UTC] [datetime]      NOT NULL DEFAULT (GETUTCDATE()),

        CONSTRAINT [PK_OPTION_CONTRACTS_HISTORY_ARCHIVE] PRIMARY KEY CLUSTERED ([HISTORY_ID] ASC)
            WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF,
                  ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON) ON [PRIMARY]
    ) ON [PRIMARY];

    -- Index for querying by symbol + expiration (most common lookup pattern)
    CREATE NONCLUSTERED INDEX [IX_ARCHIVE_SYMBOL_EXPIRY]
        ON [dbo].[OPTION_CONTRACTS_HISTORY_ARCHIVE] ([UNDERLYING_SYMBOL] ASC, [EXPIRATION_DATE] ASC)
        INCLUDE ([OPTION_SYMBOL], [BID], [ASK], [LAST_PRICE], [TOTAL_VOLUME],
                 [OPEN_INTEREST], [VOLATILITY], [DELTA], [VOLUME_CHANGE],
                 [PUT_CALL], [CREATE_DATETIME_UTC], [UNDERLYING_PRICE]);

    -- Index for querying by archive batch date
    CREATE NONCLUSTERED INDEX [IX_ARCHIVE_ARCHIVED_DATE]
        ON [dbo].[OPTION_CONTRACTS_HISTORY_ARCHIVE] ([ARCHIVED_DATETIME_UTC] ASC);

    PRINT 'OPTION_CONTRACTS_HISTORY_ARCHIVE table created successfully in STOCKWATCH_BACKUP.';
END
ELSE
BEGIN
    PRINT 'OPTION_CONTRACTS_HISTORY_ARCHIVE already exists, skipping creation.';
END
GO
