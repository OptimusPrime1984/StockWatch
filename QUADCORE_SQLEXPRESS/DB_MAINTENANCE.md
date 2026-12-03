# STOCK_WATCH 数据库维护手册

> 💡 **快速操作**：常用的归档和清理操作可以直接在 Dashboard 的 [Maintenance 页面](/maintenance) 完成，无需手动跑 SQL。
> 本文档记录完整的 SQL 脚本，供需要更精细控制或排查问题时使用。

## 目录
1. [数据归档](#1-数据归档)
2. [数据恢复](#2-数据恢复)
3. [索引维护](#3-索引维护)
4. [统计信息更新](#4-统计信息更新)
5. [数据库收缩](#5-数据库收缩)
6. [定期维护计划建议](#6-定期维护计划建议)
7. [常用查询](#7-常用查询)

---

## 1. 数据归档

主表 `OPTION_CONTRACTS_HISTORY` 是增长最快的表，需要定期归档到 `STOCKWATCH_BACKUP` 数据库。

### 1a. 归档过期合约（按到期日）

归档 `EXPIRATION_DATE < 今天` 的所有历史数据。

```sql
-- 先 Dry Run 查看数量
EXEC [STOCK_WATCH].[dbo].[SP_ARCHIVE_EXPIRED_OPTION_HISTORY]
    @DryRun = 1;

-- 归档所有过期合约
EXEC [STOCK_WATCH].[dbo].[SP_ARCHIVE_EXPIRED_OPTION_HISTORY];

-- 只归档某个 symbol 的过期合约
EXEC [STOCK_WATCH].[dbo].[SP_ARCHIVE_EXPIRED_OPTION_HISTORY]
    @UnderlyingSymbol = 'AMD';
```

### 1b. 归档某个 underlying 的全部数据（不限到期日）

把指定 underlying 的所有历史数据整体搬到备份库，释放主表空间。

```sql
-- Dry Run
EXEC [STOCK_WATCH].[dbo].[SP_ARCHIVE_BY_SYMBOL]
    @UnderlyingSymbol = 'AMD',
    @DryRun = 1;

-- 执行归档
EXEC [STOCK_WATCH].[dbo].[SP_ARCHIVE_BY_SYMBOL]
    @UnderlyingSymbol = 'AMD';

-- 小批量（表压力大时）
EXEC [STOCK_WATCH].[dbo].[SP_ARCHIVE_BY_SYMBOL]
    @UnderlyingSymbol = 'NVDA',
    @BatchSize = 500;
```

### 查看归档日志

```sql
SELECT TOP 20 *
FROM [STOCKWATCH_BACKUP].[dbo].[ARCHIVE_RUN_LOG]
ORDER BY RUN_DATETIME_UTC DESC;
```

---

## 2. 数据恢复

如果误归档了，可以把备份库的数据恢复回主表。

### 恢复某个 symbol 的数据

```sql
USE [STOCK_WATCH];

-- 先查看有多少行可以恢复
SELECT COUNT(*) AS Rows_In_Archive
FROM [STOCKWATCH_BACKUP].[dbo].[OPTION_CONTRACTS_HISTORY_ARCHIVE]
WHERE [UNDERLYING_SYMBOL] = 'AMD';

-- 执行恢复（以 AMD 为例）
BEGIN TRANSACTION;
BEGIN TRY
    SET IDENTITY_INSERT [STOCK_WATCH].[dbo].[OPTION_CONTRACTS_HISTORY] ON;

    INSERT INTO [STOCK_WATCH].[dbo].[OPTION_CONTRACTS_HISTORY]
    (HISTORY_ID, OPTION_SYMBOL, UNDERLYING_SYMBOL, BID, ASK, LAST_PRICE,
     TOTAL_VOLUME, OPEN_INTEREST, VOLATILITY, DELTA, STRIKE_PRICE,
     VOLUME_CHANGE, PUT_CALL, CREATE_DATETIME_UTC, UNDERLYING_PRICE)
    SELECT
        HISTORY_ID, OPTION_SYMBOL, UNDERLYING_SYMBOL, BID, ASK, LAST_PRICE,
        TOTAL_VOLUME, OPEN_INTEREST, VOLATILITY, DELTA, STRIKE_PRICE,
        VOLUME_CHANGE, PUT_CALL, CREATE_DATETIME_UTC, UNDERLYING_PRICE
    FROM [STOCKWATCH_BACKUP].[dbo].[OPTION_CONTRACTS_HISTORY_ARCHIVE]
    WHERE [UNDERLYING_SYMBOL] = 'AMD'
      AND NOT EXISTS (
            SELECT 1 FROM [STOCK_WATCH].[dbo].[OPTION_CONTRACTS_HISTORY] live
            WHERE live.[HISTORY_ID] = [OPTION_CONTRACTS_HISTORY_ARCHIVE].[HISTORY_ID]
          );

    DECLARE @Inserted INT = @@ROWCOUNT;
    SET IDENTITY_INSERT [STOCK_WATCH].[dbo].[OPTION_CONTRACTS_HISTORY] OFF;

    -- 从备份库删除已恢复的行
    DELETE arc
    FROM [STOCKWATCH_BACKUP].[dbo].[OPTION_CONTRACTS_HISTORY_ARCHIVE] arc
    WHERE arc.[UNDERLYING_SYMBOL] = 'AMD'
      AND EXISTS (
            SELECT 1 FROM [STOCK_WATCH].[dbo].[OPTION_CONTRACTS_HISTORY] live
            WHERE live.[HISTORY_ID] = arc.[HISTORY_ID]
          );

    PRINT CONCAT('Restored: ', @Inserted, ' rows');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    ROLLBACK TRANSACTION;
    THROW;
END CATCH;
```

---

## 3. 索引维护

### 查看索引碎片情况

```sql
SELECT
    OBJECT_NAME(ips.object_id)          AS TableName,
    i.name                              AS IndexName,
    ips.index_type_desc,
    ROUND(ips.avg_fragmentation_in_percent, 1) AS Fragmentation_Pct,
    ips.page_count
FROM sys.dm_db_index_physical_stats(
    DB_ID('STOCK_WATCH'), NULL, NULL, NULL, 'LIMITED') ips
INNER JOIN sys.indexes i
    ON i.object_id = ips.object_id AND i.index_id = ips.index_id
WHERE ips.page_count > 100
ORDER BY ips.avg_fragmentation_in_percent DESC;
```

### 重建或重组索引

- 碎片 **5%–30%**：重组（`REORGANIZE`，在线，不锁表）
- 碎片 **> 30%**：重建（`REBUILD`，更彻底）

```sql
-- 重组（轻量，不影响读写）
ALTER INDEX [IX_OPTION_CONTRACTS_HISTORY_LOOKUP]
    ON [dbo].[OPTION_CONTRACTS_HISTORY] REORGANIZE;

-- 重建（更彻底，会短暂锁定）
ALTER INDEX [IX_OPTION_CONTRACTS_HISTORY_LOOKUP]
    ON [dbo].[OPTION_CONTRACTS_HISTORY]
    REBUILD WITH (ONLINE = OFF);

-- 重建所有索引（谨慎，大表耗时长）
ALTER INDEX ALL ON [dbo].[OPTION_CONTRACTS_HISTORY]
    REBUILD WITH (ONLINE = OFF);
```

### STOCKWATCH_BACKUP 的归档表索引

```sql
USE [STOCKWATCH_BACKUP];

ALTER INDEX ALL ON [dbo].[OPTION_CONTRACTS_HISTORY_ARCHIVE]
    REBUILD WITH (ONLINE = OFF);
```

---

## 4. 统计信息更新

索引重建后统计信息会自动更新。如果只做了 REORGANIZE，需要手动更新：

```sql
USE [STOCK_WATCH];

-- 更新单表统计信息
UPDATE STATISTICS [dbo].[OPTION_CONTRACTS_HISTORY];
UPDATE STATISTICS [dbo].[OPTION_CONTRACTS];

-- 更新所有表（全库，耗时较长）
EXEC sp_updatestats;
```

---

## 5. 数据库收缩

> ⚠️ **注意：** 收缩数据库会导致严重的索引碎片，收缩后必须重建索引。
> 只在归档大量数据之后才需要收缩，日常不建议。

```sql
USE [STOCK_WATCH];

-- 查看当前数据库大小
SELECT
    name,
    size * 8 / 1024 AS SizeMB,
    FILEPROPERTY(name, 'SpaceUsed') * 8 / 1024 AS UsedMB
FROM sys.database_files;

-- 收缩数据文件（释放已归档数据的空间）
DBCC SHRINKFILE (STOCK_WATCH, 1);  -- 1 = 目标大小 MB，调整为合适值

-- 收缩完后立即重建索引
ALTER INDEX ALL ON [dbo].[OPTION_CONTRACTS_HISTORY]
    REBUILD WITH (ONLINE = OFF);
```

---

## 6. 定期维护计划建议

| 频率 | 操作 |
|---|---|
| 每天（盘后）| `SP_ARCHIVE_EXPIRED_OPTION_HISTORY` — 归档当日到期合约 |
| 每周 | `UPDATE STATISTICS` — 更新统计信息 |
| 每月 | 检查索引碎片，碎片 >30% 的执行 `REBUILD` |
| 按需 | `SP_ARCHIVE_BY_SYMBOL` — 对不再关注的 symbol 整体归档 |
| 按需（大量归档后）| `SHRINKFILE` + `REBUILD ALL` |

### 用 SQL Server Agent 自动化每日归档

```sql
-- 在 SQL Server Agent 新建 Job，步骤如下：
EXEC [STOCK_WATCH].[dbo].[SP_ARCHIVE_EXPIRED_OPTION_HISTORY]
    @BatchSize = 2000,
    @DryRun = 0;
```

参考：`dbo.SP_ARCHIVE_EXPIRED_OPTION_HISTORY_AgentJob.sql`（已有脚本）

---

## 7. 常用查询

### 查看主表各 symbol 行数和空间

```sql
SELECT
    [UNDERLYING_SYMBOL],
    COUNT(*)                AS RowCount,
    MIN([CREATE_DATETIME_UTC]) AS Oldest,
    MAX([CREATE_DATETIME_UTC]) AS Newest
FROM [STOCK_WATCH].[dbo].[OPTION_CONTRACTS_HISTORY]
GROUP BY [UNDERLYING_SYMBOL]
ORDER BY RowCount DESC;
```

### 查看表占用空间

```sql
SELECT
    t.name AS TableName,
    p.rows AS RowCount,
    SUM(a.total_pages) * 8 / 1024 AS TotalMB,
    SUM(a.used_pages)  * 8 / 1024 AS UsedMB
FROM sys.tables t
INNER JOIN sys.indexes i ON t.object_id = i.object_id
INNER JOIN sys.partitions p ON i.object_id = p.object_id AND i.index_id = p.index_id
INNER JOIN sys.allocation_units a ON p.partition_id = a.container_id
WHERE t.name IN (
    'OPTION_CONTRACTS_HISTORY',
    'OPTION_CONTRACTS',
    'OPTION_CHAIN_STAGING',
    'RECOMMENDED_OPTIONS'
)
GROUP BY t.name, p.rows
ORDER BY TotalMB DESC;
```

### 查看备份库归档数据量

```sql
SELECT
    [UNDERLYING_SYMBOL],
    COUNT(*)                    AS ArchivedRows,
    MIN([EXPIRATION_DATE])      AS EarliestExpiry,
    MAX([EXPIRATION_DATE])      AS LatestExpiry,
    MIN([ARCHIVED_DATETIME_UTC]) AS ArchivedFrom,
    MAX([ARCHIVED_DATETIME_UTC]) AS ArchivedTo
FROM [STOCKWATCH_BACKUP].[dbo].[OPTION_CONTRACTS_HISTORY_ARCHIVE]
GROUP BY [UNDERLYING_SYMBOL]
ORDER BY ArchivedRows DESC;
```

### 清空 RECOMMENDED_OPTIONS（重置推荐）

```sql
TRUNCATE TABLE [STOCK_WATCH].[dbo].[RECOMMENDED_OPTIONS];
```

### 清空 OPTION_CHAIN_STAGING（如果异常中断留有残留）

```sql
DELETE FROM [STOCK_WATCH].[dbo].[OPTION_CHAIN_STAGING];
```
