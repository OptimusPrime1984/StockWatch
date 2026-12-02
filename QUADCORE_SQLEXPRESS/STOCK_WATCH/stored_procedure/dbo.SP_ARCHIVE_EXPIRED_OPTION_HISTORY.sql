-- =============================================================================
-- Stored Procedure: dbo.SP_ARCHIVE_EXPIRED_OPTION_HISTORY
-- Database:         STOCK_WATCH
-- Purpose:          Archive expired option contract history to STOCKWATCH_BACKUP,
--                   then trim the source table in restartable batches.
--
-- Parameters:
--   @BatchSize        INT  - rows processed per transaction (default 1000)
--   @DryRun           BIT  - 1 = report candidate count only
--   @UnderlyingSymbol VARCHAR(10) - optional: limit to one symbol (NULL = all)
-- =============================================================================

USE [STOCK_WATCH]
GO

CREATE OR ALTER PROCEDURE [dbo].[SP_ARCHIVE_EXPIRED_OPTION_HISTORY]
    @BatchSize          INT             = 1000,
    @DryRun             BIT             = 0,
    @UnderlyingSymbol   VARCHAR(10)     = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @BatchSize IS NULL OR @BatchSize < 1
        THROW 50001, '@BatchSize must be greater than zero.', 1;

    DECLARE @LockResult      INT;
    DECLARE @CutoffDate      DATE = CONVERT(DATE, GETUTCDATE());
    DECLARE @RowsToArchive   INT = 0;
    DECLARE @RowsArchived    INT = 0;
    DECLARE @RowsDeleted     INT = 0;
    DECLARE @BatchRows       INT = 0;
    DECLARE @ErrorMsg        NVARCHAR(MAX);
    DECLARE @Status          VARCHAR(20);

    EXEC @LockResult = sys.sp_getapplock
        @Resource = N'SP_ARCHIVE_EXPIRED_OPTION_HISTORY',
        @LockMode = N'Exclusive',
        @LockOwner = N'Session',
        @LockTimeout = 0;

    IF @LockResult < 0
        THROW 50002, 'An option history archive is already running.', 1;

    BEGIN TRY
        IF NOT EXISTS (
            SELECT 1
            FROM STOCKWATCH_BACKUP.sys.tables AS t
            INNER JOIN STOCKWATCH_BACKUP.sys.schemas AS s ON s.schema_id = t.schema_id
            WHERE s.name = N'dbo' AND t.name = N'ARCHIVE_RUN_LOG'
        )
        BEGIN
            EXEC STOCKWATCH_BACKUP.sys.sp_executesql N'
                CREATE TABLE [dbo].[ARCHIVE_RUN_LOG] (
                    [LOG_ID]                BIGINT IDENTITY(1,1) PRIMARY KEY,
                    [RUN_DATETIME_UTC]      DATETIME     NOT NULL DEFAULT (GETUTCDATE()),
                    [UNDERLYING_SYMBOL]     VARCHAR(10)  NULL,
                    [ROWS_ARCHIVED]         INT          NOT NULL,
                    [ROWS_DELETED]          INT          NOT NULL,
                    [DRY_RUN]               BIT          NOT NULL,
                    [STATUS]                VARCHAR(20)  NOT NULL,
                    [ERROR_MESSAGE]         NVARCHAR(MAX) NULL
                );';
        END

        IF @DryRun = 1
        BEGIN
            SELECT @RowsToArchive = COUNT(1)
            FROM [dbo].[OPTION_CONTRACTS_HISTORY] AS src
            WHERE src.[EXPIRATION_DATE] < @CutoffDate
              AND (@UnderlyingSymbol IS NULL OR src.[UNDERLYING_SYMBOL] = @UnderlyingSymbol)
              AND NOT EXISTS (
                    SELECT 1
                    FROM [STOCKWATCH_BACKUP].[dbo].[OPTION_CONTRACTS_HISTORY_ARCHIVE] AS arc
                    WHERE arc.[HISTORY_ID] = src.[HISTORY_ID]
                  );

            INSERT INTO [STOCKWATCH_BACKUP].[dbo].[ARCHIVE_RUN_LOG]
                (UNDERLYING_SYMBOL, ROWS_ARCHIVED, ROWS_DELETED, DRY_RUN, STATUS)
            VALUES (@UnderlyingSymbol, @RowsToArchive, 0, 1, 'DRY_RUN');

            EXEC sys.sp_releaseapplock
                @Resource = N'SP_ARCHIVE_EXPIRED_OPTION_HISTORY',
                @LockOwner = N'Session';
            RETURN;
        END

        CREATE TABLE #ArchiveBatch
        (
            [HISTORY_ID] BIGINT NOT NULL PRIMARY KEY
        );

        WHILE 1 = 1
        BEGIN
            TRUNCATE TABLE #ArchiveBatch;
            BEGIN TRANSACTION;

            IF @UnderlyingSymbol IS NULL
            BEGIN
                INSERT INTO #ArchiveBatch ([HISTORY_ID])
                SELECT TOP (@BatchSize) src.[HISTORY_ID]
                FROM [dbo].[OPTION_CONTRACTS_HISTORY] AS src WITH (UPDLOCK, ROWLOCK)
                WHERE src.[EXPIRATION_DATE] < @CutoffDate
                ORDER BY src.[EXPIRATION_DATE], src.[HISTORY_ID];
            END
            ELSE
            BEGIN
                INSERT INTO #ArchiveBatch ([HISTORY_ID])
                SELECT TOP (@BatchSize) src.[HISTORY_ID]
                FROM [dbo].[OPTION_CONTRACTS_HISTORY] AS src WITH (UPDLOCK, ROWLOCK)
                WHERE src.[EXPIRATION_DATE] < @CutoffDate
                  AND src.[UNDERLYING_SYMBOL] = @UnderlyingSymbol
                ORDER BY src.[EXPIRATION_DATE], src.[STRIKE_PRICE], src.[HISTORY_ID];
            END

            SET @BatchRows = @@ROWCOUNT;

            IF @BatchRows = 0
            BEGIN
                COMMIT TRANSACTION;
                BREAK;
            END

            INSERT INTO [STOCKWATCH_BACKUP].[dbo].[OPTION_CONTRACTS_HISTORY_ARCHIVE]
            (
                HISTORY_ID, OPTION_SYMBOL, UNDERLYING_SYMBOL,
                BID, ASK, LAST_PRICE, TOTAL_VOLUME, OPEN_INTEREST,
                VOLATILITY, DELTA, STRIKE_PRICE, VOLUME_CHANGE,
                PUT_CALL, CREATE_DATETIME_UTC, UNDERLYING_PRICE, EXPIRATION_DATE,
                ARCHIVED_DATETIME_UTC
            )
            SELECT
                src.HISTORY_ID, src.OPTION_SYMBOL, src.UNDERLYING_SYMBOL,
                src.BID, src.ASK, src.LAST_PRICE, src.TOTAL_VOLUME, src.OPEN_INTEREST,
                src.VOLATILITY, src.DELTA, src.STRIKE_PRICE, src.VOLUME_CHANGE,
                src.PUT_CALL, src.CREATE_DATETIME_UTC, src.UNDERLYING_PRICE,
                src.EXPIRATION_DATE, GETUTCDATE()
            FROM [dbo].[OPTION_CONTRACTS_HISTORY] AS src
            INNER JOIN #ArchiveBatch AS batch ON batch.HISTORY_ID = src.HISTORY_ID
            WHERE NOT EXISTS (
                SELECT 1
                FROM [STOCKWATCH_BACKUP].[dbo].[OPTION_CONTRACTS_HISTORY_ARCHIVE] AS arc
                WHERE arc.HISTORY_ID = src.HISTORY_ID
            );

            SET @RowsArchived += @@ROWCOUNT;

            DELETE src
            FROM [dbo].[OPTION_CONTRACTS_HISTORY] AS src
            INNER JOIN #ArchiveBatch AS batch ON batch.HISTORY_ID = src.HISTORY_ID
            WHERE EXISTS (
                SELECT 1
                FROM [STOCKWATCH_BACKUP].[dbo].[OPTION_CONTRACTS_HISTORY_ARCHIVE] AS arc
                WHERE arc.HISTORY_ID = src.HISTORY_ID
            );

            SET @RowsDeleted += @@ROWCOUNT;
            COMMIT TRANSACTION;

            PRINT CONCAT('Committed archive batch: ', @BatchRows,
                         ' selected; ', @RowsArchived, ' archived and ',
                         @RowsDeleted, ' deleted so far.');
        END

        SET @Status = CASE
            WHEN @RowsArchived = 0 AND @RowsDeleted = 0 THEN 'NOTHING_TO_DO'
            ELSE 'SUCCESS'
        END;

        INSERT INTO [STOCKWATCH_BACKUP].[dbo].[ARCHIVE_RUN_LOG]
            (UNDERLYING_SYMBOL, ROWS_ARCHIVED, ROWS_DELETED, DRY_RUN, STATUS)
        VALUES (@UnderlyingSymbol, @RowsArchived, @RowsDeleted, 0, @Status);

        EXEC sys.sp_releaseapplock
            @Resource = N'SP_ARCHIVE_EXPIRED_OPTION_HISTORY',
            @LockOwner = N'Session';
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;

        SET @ErrorMsg = ERROR_MESSAGE();

        IF OBJECT_ID(N'STOCKWATCH_BACKUP.dbo.ARCHIVE_RUN_LOG', N'U') IS NOT NULL
        BEGIN
            INSERT INTO [STOCKWATCH_BACKUP].[dbo].[ARCHIVE_RUN_LOG]
                (UNDERLYING_SYMBOL, ROWS_ARCHIVED, ROWS_DELETED, DRY_RUN, STATUS, ERROR_MESSAGE)
            VALUES (@UnderlyingSymbol, @RowsArchived, @RowsDeleted, 0, 'ERROR', @ErrorMsg);
        END

        EXEC sys.sp_releaseapplock
            @Resource = N'SP_ARCHIVE_EXPIRED_OPTION_HISTORY',
            @LockOwner = N'Session';

        THROW;
    END CATCH
END
GO

PRINT 'SP_ARCHIVE_EXPIRED_OPTION_HISTORY created/updated successfully.';
GO
