-- ============================================================
-- Assumption Test: 前一天 CALL 成交量远高于 PUT → 次日开盘价高于前一天收盘价
--
-- 逻辑：
--   ClosePrice  = 当天 16:01 EST 那次抓取的 UNDERLYING_PRICE（最后一笔）
--   OpenPrice   = 次日 09:30 EST 那次抓取的 UNDERLYING_PRICE（第一笔）
--   CallVolume  = 当天所有 CALL 鲸鱼交易的 VOLUME_CHANGE 总和
--   PutVolume   = 当天所有 PUT  鲸鱼交易的 VOLUME_CHANGE 总和
--   CallDominance = CallVolume / (CallVolume + PutVolume)
--
-- 参数：
--   @UnderlyingSymbol  VARCHAR(10)
--   @DominanceThreshold FLOAT  -- CALL 占比超过此值视为"CALL 远高于 PUT"，建议 0.6
-- ============================================================

DECLARE @UnderlyingSymbol    VARCHAR(10) = 'AMD';
DECLARE @DominanceThreshold  FLOAT       = 0.6;   -- CALL 占 60%+ 视为看涨信号
DECLARE @DateFrom            DATE        = '2026-11-01';  -- ← 分析起始日（EST）
DECLARE @DateTo              DATE        = '2026-11-30';  -- ← 分析结束日（EST）

-- UTC 范围：EST 00:00 = UTC 05:00，多加一天保证覆盖完整
DECLARE @UtcFrom DATETIME = DATEADD(HOUR, 5, CAST(@DateFrom AS DATETIME));
DECLARE @UtcTo   DATETIME = DATEADD(HOUR, 29, CAST(@DateTo AS DATETIME));  -- 结束日 EST 23:59

-- ----------------------------------------------------------------
-- 只扫一次表，原始数据进临时表
-- ----------------------------------------------------------------
DROP TABLE IF EXISTS #Raw;

SELECT
    CREATE_DATETIME_UTC,
    CAST(CREATE_DATETIME_UTC AS DATE) AS TradeDate,
    UNDERLYING_PRICE,
    PUT_CALL,
    VOLUME_CHANGE
INTO #Raw
FROM OPTION_CONTRACTS_HISTORY WITH (NOLOCK)
WHERE UNDERLYING_SYMBOL = @UnderlyingSymbol
  AND CREATE_DATETIME_UTC >= @UtcFrom
  AND CREATE_DATETIME_UTC <  @UtcTo
  AND UNDERLYING_PRICE > 0;

-- ----------------------------------------------------------------
-- Step 1: 每天的 ClosePrice 和 OpenPrice（从临时表算，不再碰主表）
-- ----------------------------------------------------------------
WITH DailyBoundary AS (
    SELECT
        TradeDate,
        MAX(CASE WHEN rn_last  = 1 THEN UNDERLYING_PRICE END) AS ClosePrice,
        MAX(CASE WHEN rn_first = 1 THEN UNDERLYING_PRICE END) AS OpenPrice
    FROM (
        SELECT
            TradeDate,
            UNDERLYING_PRICE,
            ROW_NUMBER() OVER (PARTITION BY TradeDate ORDER BY CREATE_DATETIME_UTC DESC) AS rn_last,
            ROW_NUMBER() OVER (PARTITION BY TradeDate ORDER BY CREATE_DATETIME_UTC ASC)  AS rn_first
        FROM #Raw
    ) x
    GROUP BY TradeDate
),

-- ----------------------------------------------------------------
-- Step 2: 每天的 CALL / PUT 鲸鱼成交量
-- ----------------------------------------------------------------
DailyVolume AS (
    SELECT
        TradeDate,
        SUM(CASE WHEN PUT_CALL = 'CALL' THEN ABS(VOLUME_CHANGE) ELSE 0 END) AS CallVolume,
        SUM(CASE WHEN PUT_CALL = 'PUT'  THEN ABS(VOLUME_CHANGE) ELSE 0 END) AS PutVolume,
        COUNT(*)                                                             AS TotalTrades
    FROM #Raw
    GROUP BY TradeDate
),

-- ----------------------------------------------------------------
-- Step 3: 把当天的 Close 和 次日的 Open 拼在一起，结果存入临时表
-- ----------------------------------------------------------------
DROP TABLE IF EXISTS #Combined;

SELECT
    v.TradeDate,
    v.CallVolume,
    v.PutVolume,
    v.TotalTrades,
    CAST(v.CallVolume AS FLOAT) / NULLIF(v.CallVolume + v.PutVolume, 0) AS CallDominance,
    b.ClosePrice,
    b_next.OpenPrice                                                     AS NextDayOpenPrice
INTO #Combined
FROM DailyVolume v
INNER JOIN DailyBoundary b      ON b.TradeDate = v.TradeDate
INNER JOIN DailyBoundary b_next ON b_next.TradeDate = (
    SELECT MIN(TradeDate)
    FROM DailyBoundary
    WHERE TradeDate > v.TradeDate
)
WHERE b.ClosePrice      IS NOT NULL
  AND b_next.OpenPrice  IS NOT NULL;

-- ----------------------------------------------------------------
-- 结果集 1：每天明细
-- ----------------------------------------------------------------
SELECT
    TradeDate,
    CallVolume,
    PutVolume,
    TotalTrades,
    ROUND(CallDominance * 100, 1)                                   AS CallPct,
    CASE WHEN CallDominance >= @DominanceThreshold THEN 'CALL_DOMINANT'
         WHEN CallDominance <= (1 - @DominanceThreshold) THEN 'PUT_DOMINANT'
         ELSE 'NEUTRAL'
    END                                                             AS Signal,
    ClosePrice,
    NextDayOpenPrice,
    ROUND(NextDayOpenPrice - ClosePrice, 2)                         AS PriceDiff,
    CASE WHEN NextDayOpenPrice > ClosePrice THEN 'UP'
         WHEN NextDayOpenPrice < ClosePrice THEN 'DOWN'
         ELSE 'FLAT'
    END                                                             AS NextDayDirection
FROM #Combined
ORDER BY TradeDate;

-- ----------------------------------------------------------------
-- 结果集 2：Assumption 验证摘要
-- ----------------------------------------------------------------
SELECT
    CASE WHEN CallDominance >= @DominanceThreshold THEN 'CALL_DOMINANT'
         WHEN CallDominance <= (1 - @DominanceThreshold) THEN 'PUT_DOMINANT'
         ELSE 'NEUTRAL'
    END                                                             AS Signal,
    COUNT(*)                                                        AS TotalDays,
    SUM(CASE WHEN NextDayOpenPrice > ClosePrice THEN 1 ELSE 0 END)  AS OpenedHigher,
    SUM(CASE WHEN NextDayOpenPrice < ClosePrice THEN 1 ELSE 0 END)  AS OpenedLower,
    SUM(CASE WHEN NextDayOpenPrice = ClosePrice THEN 1 ELSE 0 END)  AS OpenedFlat,
    ROUND(100.0 * SUM(CASE WHEN NextDayOpenPrice > ClosePrice THEN 1 ELSE 0 END)
        / NULLIF(COUNT(*), 0), 1)                                   AS UpPct,
    ROUND(AVG(NextDayOpenPrice - ClosePrice), 2)                    AS AvgPriceDiff
FROM #Combined
GROUP BY
    CASE WHEN CallDominance >= @DominanceThreshold THEN 'CALL_DOMINANT'
         WHEN CallDominance <= (1 - @DominanceThreshold) THEN 'PUT_DOMINANT'
         ELSE 'NEUTRAL'
    END
ORDER BY Signal;

DROP TABLE IF EXISTS #Combined;
