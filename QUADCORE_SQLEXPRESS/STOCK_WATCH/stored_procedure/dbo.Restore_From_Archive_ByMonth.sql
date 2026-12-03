-- =============================================================================
-- Script: Restore AMD + NVDA rows (November 2026) from archive
-- Source: STOCKWATCH_BACKUP.dbo.OPTION_CONTRACTS_HISTORY_ARCHIVE
-- Target: STOCK_WATCH.dbo.OPTION_CONTRACTS_HISTORY
--
-- 只恢复 CREATE_DATETIME_UTC 落在 2026-11 的记录，不影响其他月份数据。
-- 恢复后从 archive 表删除对应行（保持两边不重复）。
-- =============================================================================

USE [STOCK_WATCH];
GO

BEGIN TRANSACTION;

BEGIN TRY

    SET IDENTITY_INSERT [STOCK_WATCH].[dbo].[OPTION_CONTRACTS_HISTORY] ON;

    INSERT INTO [STOCK_WATCH].[dbo].[OPTION_CONTRACTS_HISTORY]
    (
        HISTORY_ID, OPTION_SYMBOL, UNDERLYING_SYMBOL,
        BID, ASK, LAST_PRICE, TOTAL_VOLUME, OPEN_INTEREST,
        VOLATILITY, DELTA, STRIKE_PRICE, VOLUME_CHANGE,
        PUT_CALL, CREATE_DATETIME_UTC, UNDERLYING_PRICE
    )
    SELECT
        arc.HISTORY_ID, arc.OPTION_SYMBOL, arc.UNDERLYING_SYMBOL,
        arc.BID, arc.ASK, arc.LAST_PRICE, arc.TOTAL_VOLUME, arc.OPEN_INTEREST,
        arc.VOLATILITY, arc.DELTA, arc.STRIKE_PRICE, arc.VOLUME_CHANGE,
        arc.PUT_CALL, arc.CREATE_DATETIME_UTC, arc.UNDERLYING_PRICE
    FROM [STOCKWATCH_BACKUP].[dbo].[OPTION_CONTRACTS_HISTORY_ARCHIVE] AS arc
    WHERE arc.UNDERLYING_SYMBOL IN ('AMD', 'NVDA')
      AND arc.CREATE_DATETIME_UTC >= '2026-11-01'
      AND arc.CREATE_DATETIME_UTC  < '2026-12-01'   -- 整个 11 月（UTC）
      AND NOT EXISTS (
            SELECT 1
            FROM [STOCK_WATCH].[dbo].[OPTION_CONTRACTS_HISTORY] AS live
            WHERE live.HISTORY_ID = arc.HISTORY_ID
          );

    DECLARE @Inserted INT = @@ROWCOUNT;
    SET IDENTITY_INSERT [STOCK_WATCH].[dbo].[OPTION_CONTRACTS_HISTORY] OFF;

    PRINT CONCAT('Rows inserted into OPTION_CONTRACTS_HISTORY: ', @Inserted);

    -- 从 archive 删除已恢复的行（避免两边重复）
    DELETE arc
    FROM [STOCKWATCH_BACKUP].[dbo].[OPTION_CONTRACTS_HISTORY_ARCHIVE] AS arc
    WHERE arc.UNDERLYING_SYMBOL IN ('AMD', 'NVDA')
      AND arc.CREATE_DATETIME_UTC >= '2026-11-01'
      AND arc.CREATE_DATETIME_UTC  < '2026-12-01'
      AND EXISTS (
            SELECT 1
            FROM [STOCK_WATCH].[dbo].[OPTION_CONTRACTS_HISTORY] AS live
            WHERE live.HISTORY_ID = arc.HISTORY_ID
          );

    DECLARE @Deleted INT = @@ROWCOUNT;
    PRINT CONCAT('Rows removed from archive: ', @Deleted);

    COMMIT TRANSACTION;
    PRINT 'Restore complete – transaction committed.';

END TRY
BEGIN CATCH
    ROLLBACK TRANSACTION;
    PRINT 'ERROR – transaction rolled back. Nothing was changed.';
    THROW;
END CATCH;
