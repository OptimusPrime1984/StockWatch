-- =============================================================================
-- SQL Server Agent Job: Weekly Archive of Expired Option History
-- Run this script once to create the job. Adjust schedule as needed.
-- Requires: SQL Server Agent is running on this instance.
-- =============================================================================

USE [msdb]
GO

BEGIN TRANSACTION

DECLARE @jobId BINARY(16);
DECLARE @jobName NVARCHAR(128) = N'StockWatch - Weekly Archive Expired Option History';

-- Drop job if it already exists (re-runnable setup script)
IF EXISTS (SELECT job_id FROM msdb.dbo.sysjobs WHERE name = @jobName)
    EXEC msdb.dbo.sp_delete_job @job_name = @jobName, @delete_unused_schedule = 1;

-- ---------------------------------------------------------------------------
-- 1. Create the job
-- ---------------------------------------------------------------------------
EXEC msdb.dbo.sp_add_job
    @job_name       = @jobName,
    @enabled        = 1,
    @description    = N'Archives expired rows from STOCK_WATCH.dbo.OPTION_CONTRACTS_HISTORY to STOCKWATCH_BACKUP and deletes them from the source table. Runs every Sunday at 02:00 AM.',
    @category_name  = N'[Uncategorized (Local)]',
    @owner_login_name = N'sa',         -- change to your preferred login
    @job_id         = @jobId OUTPUT;

-- ---------------------------------------------------------------------------
-- 2. Add job step
-- ---------------------------------------------------------------------------
EXEC msdb.dbo.sp_add_jobstep
    @job_id             = @jobId,
    @step_name          = N'Archive and trim OPTION_CONTRACTS_HISTORY',
    @step_id            = 1,
    @subsystem          = N'TSQL',
    @command            = N'EXEC [STOCK_WATCH].[dbo].[SP_ARCHIVE_EXPIRED_OPTION_HISTORY];',
    @database_name      = N'STOCK_WATCH',
    @on_success_action  = 1,   -- 1 = Quit with success
    @on_fail_action     = 2,   -- 2 = Quit with failure
    @retry_attempts     = 1,
    @retry_interval     = 10;  -- 10 minutes between retries

-- ---------------------------------------------------------------------------
-- 3. Add weekly schedule: every Sunday at 02:00 AM
-- ---------------------------------------------------------------------------
EXEC msdb.dbo.sp_add_jobschedule
    @job_id             = @jobId,
    @name               = N'Weekly Sunday 2AM',
    @enabled            = 1,
    @freq_type          = 8,       -- Weekly
    @freq_interval      = 1,       -- Sunday (bitmask: 1=Sun, 2=Mon, 4=Tue ... 64=Sat)
    @freq_subday_type   = 1,       -- At the specified time
    @freq_subday_interval = 0,
    @freq_recurrence_factor = 1,   -- Every 1 week
    @active_start_time  = 020000;  -- 02:00:00 AM

-- ---------------------------------------------------------------------------
-- 4. Assign job to local server
-- ---------------------------------------------------------------------------
EXEC msdb.dbo.sp_add_jobserver
    @job_id     = @jobId,
    @server_name = N'(local)';

COMMIT TRANSACTION

PRINT CONCAT('SQL Agent Job created: ', N'StockWatch - Weekly Archive Expired Option History');
GO
