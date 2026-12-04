-- Migration: Add IS_ACTIVE column to WATCHED_TICKERS
-- Default 1 so all existing tickers remain active after the migration.
ALTER TABLE [dbo].[WATCHED_TICKERS]
    ADD [IS_ACTIVE] [bit] NOT NULL
        CONSTRAINT [DF_WATCHED_TICKERS_IS_ACTIVE] DEFAULT (1);
GO

-- To deactivate a ticker without deleting it:
--   UPDATE [dbo].[WATCHED_TICKERS] SET IS_ACTIVE = 0 WHERE TICKER = 'AAPL';
