-- =============================================================================
-- Run this script on the STOCKWATCH_BACKUP2 database to create the archive table
-- and log table.
-- Target DB: STOCKWATCH_BACKUP2
--
-- ARCHIVE HISTORY:
--   2026-12-03  STOCK_WATCH.dbo.OPTION_CONTRACTS_HISTORY 中
--               CREATE_DATETIME_UTC 在 2026-03-01 ~ 2026-08-31 的所有数据
--               因 STOCK_WATCH 接近 10 GB Express 上限而转移至此库。
--               转移前行数约 3,369,346 行（3月~8月合计）。
-- =============================================================================

USE [STOCKWATCH_BACKUP2];
GO

-- 归档表（已手动建立，此处仅作文档记录）
-- CREATE TABLE [dbo].[OPTION_CONTRACTS_HISTORY_ARCHIVE] ( ... )

-- 运行日志表
IF NOT EXISTS (
    SELECT 1 FROM sys.tables WHERE name = 'ARCHIVE_RUN_LOG'
)
BEGIN
    CREATE TABLE [dbo].[ARCHIVE_RUN_LOG] (
        [LOG_ID]                BIGINT IDENTITY(1,1) PRIMARY KEY,
        [RUN_DATETIME_UTC]      DATETIME      NOT NULL DEFAULT (GETUTCDATE()),
        [UNDERLYING_SYMBOL]     VARCHAR(10)   NULL,
        [DATE_RANGE_FROM]       DATE          NULL,
        [DATE_RANGE_TO]         DATE          NULL,
        [ROWS_ARCHIVED]         INT           NOT NULL DEFAULT 0,
        [ROWS_DELETED]          INT           NOT NULL DEFAULT 0,
        [DRY_RUN]               BIT           NOT NULL DEFAULT 0,
        [STATUS]                VARCHAR(20)   NOT NULL,
        [NOTE]                  NVARCHAR(500) NULL,
        [ERROR_MESSAGE]         NVARCHAR(MAX) NULL
    );

    -- 插入一条手动记录，标记本次归档事件
    INSERT INTO [dbo].[ARCHIVE_RUN_LOG]
        (UNDERLYING_SYMBOL, DATE_RANGE_FROM, DATE_RANGE_TO, ROWS_ARCHIVED, ROWS_DELETED, DRY_RUN, STATUS, NOTE)
    VALUES
        (NULL, '2026-03-01', '2026-08-31', 3369346, 3369346, 0, 'SUCCESS',
         'STOCK_WATCH 接近 Express 10GB 上限，将 2026-03 ~ 2026-08 全部标的历史数据转移至 STOCKWATCH_BACKUP2。转移前 STOCK_WATCH 占用约 9.7GB。');

    PRINT 'ARCHIVE_RUN_LOG created and initial record inserted.';
END
GO
