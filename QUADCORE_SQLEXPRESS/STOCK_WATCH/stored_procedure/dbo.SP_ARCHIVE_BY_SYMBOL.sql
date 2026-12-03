-- =============================================================================
-- Stored Procedure: dbo.SP_ARCHIVE_BY_SYMBOL
-- Database:         STOCK_WATCH
-- Purpose:          Archive ALL OPTION_CONTRACTS_HISTORY rows for a given
--                   underlying symbol to STOCKWATCH_BACKUP, then delete them
--                   from the source table. No expiry restriction — archives
--                   everything for the symbol regardless of expiration date.
--
-- Parameters:
--   @UnderlyingSymbol  VARCHAR(10)  - e.g. 'AMD'  (required)
--   @BatchSize         INT          - rows per transaction batch (default 2000)
--   @DryRun            BIT          - 1 = count only, no data moved (default 0)
--
-- Usage examples:
--   -- Dry run first to see how many rows would be moved
--   EXEC dbo.SP_ARCHIVE_BY_SYMBOL @UnderlyingSymbol = 'AMD', @DryRun = 1;
--
--   -- Full archive
--   EXEC dbo.SP_ARCHIVE_BY_SYMBOL @UnderlyingSymbol = 'AMD';
--
--   -- Smaller batches if the table is under heavy load
--   EXEC dbo.SP_ARCHIVE_BY_SYMBOL @UnderlyingSymbol = 'NVDA', @BatchSize = 500;
-- =============================================================================

USE [STOCK_WATCH]
GO

CREATE OR ALTER PROCEDURE [dbo].[SP_ARCHIVE_BY_SYMBOL]
    @UnderlyingSymbol   VARCHAR(10),
    @BatchSize          INT = 2000,
    @DryRun             BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @UnderlyingSymbol IS NULL OR LEN(LTRIM(RTRIM(@UnderlyingSymbol))) = 0
        THROW 50010, '@UnderlyingSymbol is required.', 1;

    IF @BatchSize IS NULL OR @BatchSize < 1
        THROW 50011, '@BatchSize must be greater than zero.', 1;

    -- Ensure archive log table exists
    IF NOT EXISTS (
        SELECT 1 FROM STOCKWATCH_BACKUP.sys.tables AS t
        INNER JOIN STOCKWATCH_BACKUP.sys.schemas AS s ON s.schema_id = t.schema_id
        WHERE s.name = N'dbo' AND t.name = N'ARCHIVE_RUN_LOG'
    )
    BEGIN
        EXEC STOCKWATCH_BACKUP.sys.sp_executesql N'
            CREATE TABLE [dbo].[ARCHIVE_RUN_LOG] (
                [LOG_ID]            BIGINT IDENTITY(1,1) PRIMARY KEY,
                [RUN_DATETIME_UTC]  DATETIME      NOT NULL DEFAULT (GETUTCDATE()),
                [UNDERLYING_SYMBOL] VARCHAR(10)   NULL,
                [ROWS_ARCHIVED]     INT           NOT NULL,
                [ROWS_DELETED]      INT           NOT NULL,
                [DRY_RUN]           BIT           NOT NULL,
                [STATUS]            VARCHAR(20)   NOT NULL,
                [ERROR_MESSAGE]     NVARCHAR(MAX) NULL
            );';
    END

    DECLARE @RowsToArchive  INT;
    DECLARE @RowsArchived   INT = 0;
    DECLARE @RowsDeleted    INT = 0;
    DECLARE @BatchRows      INT;
    DECLARE @ErrorMsg       NVARCHAR(MAX);
    DECLARE @Status         VARCHAR(20);

    SELECT @RowsToArchive = COUNT(1)
    FROM [dbo].[OPTION_CONTRACTS_HISTORY]
    WHERE [UNDERLYING_SYMBOL] = @UnderlyingSymbol
      AND NOT EXISTS (
            SELECT 1 FROM [STOCKWATCH_BACKUP].[dbo].[OPTION_CONTRACTS_HISTORY_ARCHIVE] arc
            WHERE arc.[HISTORY_ID] = [OPTION_CONTRACTS_HISTORY].[HISTORY_ID]
          );

    PRINT CONCAT('Rows to archive for ', @UnderlyingSymbol, ': ', @RowsToArchive);

    IF @DryRun = 1
    BEGIN
        INSERT INTO [STOCKWATCH_BACKUP].[dbo].[ARCHIVE_RUN_LOG]
            (UNDERLYING_SYMBOL, ROWS_ARCHIVED, ROWS_DELETED, DRY_RUN, STATUS)
        VALUES (@UnderlyingSymbol, @RowsToArchive, 0, 1, 'DRY_RUN');
        PRINT 'DRY RUN — no data moved.';
        RETURN;
    END

    IF @RowsToArchive = 0
    BEGIN
        INSERT INTO [STOCKWATCH_BACKUP].[dbo].[ARCHIVE_RUN_LOG]
            (UNDERLYING_SYMBOL, ROWS_ARCHIVED, ROWS_DELETED, DRY_RUN, STATUS)
        VALUES (@UnderlyingSymbol, 0, 0, 0, 'NOTHING_TO_DO');
        PRINT 'Nothing to archive.';
        RETURN;
    END

    CREATE TABLE #Batch ([HISTORY_ID] BIGINT NOT NULL PRIMARY KEY);

    BEGIN TRY
        WHILE 1 = 1
        BEGIN
            TRUNCATE TABLE #Batch;
            BEGIN TRANSACTION;

            INSERT INTO #Batch ([HISTORY_ID])
            SELECT TOP (@BatchSize) src.[HISTORY_ID]
            FROM [dbo].[OPTION_CONTRACTS_HISTORY] src WITH (UPDLOCK, ROWLOCK)
            WHERE src.[UNDERLYING_SYMBOL] = @UnderlyingSymbol
            ORDER BY src.[HISTORY_ID];

            SET @BatchRows = @@ROWCOUNT;
            IF @BatchRows = 0
            BEGIN
                COMMIT TRANSACTION;
                BREAK;
            END

            -- Copy to archive (skip already-archived rows)
            INSERT INTO [STOCKWATCH_BACKUP].[dbo].[OPTION_CONTRACTS_HISTORY_ARCHIVE]
            (
                HISTORY_ID, OPTION_SYMBOL, UNDERLYING_SYMBOL,
                BID, ASK, LAST_PRICE, TOTAL_VOLUME, OPEN_INTEREST,
                VOLATILITY, DELTA, STRIKE_PRICE, VOLUME_CHANGE,
                PUT_CALL, CREATE_DATETIME_UTC, UNDERLYING_PRICE,
                EXPIRATION_DATE, ARCHIVED_DATETIME_UTC
            )
            SELECT
                src.HISTORY_ID, src.OPTION_SYMBOL, src.UNDERLYING_SYMBOL,
                src.BID, src.ASK, src.LAST_PRICE, src.TOTAL_VOLUME, src.OPEN_INTEREST,
                src.VOLATILITY, src.DELTA, src.STRIKE_PRICE, src.VOLUME_CHANGE,
                src.PUT_CALL, src.CREATE_DATETIME_UTC, src.UNDERLYING_PRICE,
                src.EXPIRATION_DATE, GETUTCDATE()
            FROM [dbo].[OPTION_CONTRACTS_HISTORY] src
            INNER JOIN #Batch b ON b.HISTORY_ID = src.HISTORY_ID
            WHERE NOT EXISTS (
                SELECT 1 FROM [STOCKWATCH_BACKUP].[dbo].[OPTION_CONTRACTS_HISTORY_ARCHIVE] arc
                WHERE arc.HISTORY_ID = src.HISTORY_ID
            );

            SET @RowsArchived += @@ROWCOUNT;

            DELETE src
            FROM [dbo].[OPTION_CONTRACTS_HISTORY] src
            INNER JOIN #Batch b ON b.HISTORY_ID = src.HISTORY_ID
            WHERE EXISTS (
                SELECT 1 FROM [STOCKWATCH_BACKUP].[dbo].[OPTION_CONTRACTS_HISTORY_ARCHIVE] arc
                WHERE arc.HISTORY_ID = src.HISTORY_ID
            );

            SET @RowsDeleted += @@ROWCOUNT;
            COMMIT TRANSACTION;

            PRINT CONCAT('Batch done: ', @RowsArchived, ' archived, ', @RowsDeleted, ' deleted so far.');
        END

        SET @Status = CASE WHEN @RowsArchived = 0 THEN 'NOTHING_TO_DO' ELSE 'SUCCESS' END;
        INSERT INTO [STOCKWATCH_BACKUP].[dbo].[ARCHIVE_RUN_LOG]
            (UNDERLYING_SYMBOL, ROWS_ARCHIVED, ROWS_DELETED, DRY_RUN, STATUS)
        VALUES (@UnderlyingSymbol, @RowsArchived, @RowsDeleted, 0, @Status);

        PRINT CONCAT('Done. Archived: ', @RowsArchived, ', Deleted: ', @RowsDeleted);
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        SET @ErrorMsg = ERROR_MESSAGE();

        INSERT INTO [STOCKWATCH_BACKUP].[dbo].[ARCHIVE_RUN_LOG]
            (UNDERLYING_SYMBOL, ROWS_ARCHIVED, ROWS_DELETED, DRY_RUN, STATUS, ERROR_MESSAGE)
        VALUES (@UnderlyingSymbol, @RowsArchived, @RowsDeleted, 0, 'ERROR', @ErrorMsg);

        THROW;
    END CATCH
END
GO

PRINT 'SP_ARCHIVE_BY_SYMBOL created/updated successfully.';
GO
