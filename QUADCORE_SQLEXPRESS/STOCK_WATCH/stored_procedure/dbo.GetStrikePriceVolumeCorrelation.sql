-- ============================================================
-- Strike Price vs Volume Correlation for a Given Day
--
-- 参数：
--   @UnderlyingSymbol  VARCHAR(10)  -- 正股代码，如 'AMD', 'NVDA'
--   @TradeDate         DATE         -- 要分析的日期（美东时间，EST）
--
-- 每笔交易是一个独立数据点，不做 SUM 汇总。
-- CALL 和 PUT 分开计算 r(StrikePrice, VolumeChange)。
-- ============================================================

DECLARE @UnderlyingSymbol VARCHAR(10) = 'AMD';        -- ← 改这里
DECLARE @TradeDate        DATE        = '2026-12-02'; -- ← 改这里（美东时间）

-- EST → UTC 范围，让查询走索引，避免全表扫描
-- EST 当天 00:00 = UTC 05:00，EST 当天 23:59 = UTC 次日 04:59
-- 夏令时（EDT, UTC-4）时 @UtcStart 改为 +4小时即可
DECLARE @UtcStart DATETIME = DATEADD(HOUR, 5,  CAST(@TradeDate AS DATETIME));
DECLARE @UtcEnd   DATETIME = DATEADD(HOUR, 29, CAST(@TradeDate AS DATETIME)); -- +1天+5小时

-- ----------------------------------------------------------------
-- 只扫一次表，原始数据放进临时表
-- ----------------------------------------------------------------
DROP TABLE IF EXISTS #RawTrades;

SELECT
    HISTORY_ID,
    STRIKE_PRICE,
    PUT_CALL,
    ABS(VOLUME_CHANGE)                              AS Volume,
    ABS((ASK + BID) / 2.0 * VOLUME_CHANGE * 100.0) AS AmtTraded,
    CAST(
        CREATE_DATETIME_UTC AT TIME ZONE 'UTC'
                            AT TIME ZONE 'Eastern Standard Time'
    AS DATETIME)                                    AS CreateDateTimeEst,
    UNDERLYING_PRICE
INTO #RawTrades
FROM OPTION_CONTRACTS_HISTORY WITH (NOLOCK)
WHERE UNDERLYING_SYMBOL = @UnderlyingSymbol
  AND CREATE_DATETIME_UTC >= @UtcStart
  AND CREATE_DATETIME_UTC <  @UtcEnd
  AND STRIKE_PRICE > 0;

-- ----------------------------------------------------------------
-- 结果集 1：每笔交易明细（原始数据点）
-- ----------------------------------------------------------------
SELECT
    HISTORY_ID,
    CreateDateTimeEst,
    PUT_CALL,
    STRIKE_PRICE,
    Volume          AS VolumeChange,
    CAST(AmtTraded AS DECIMAL(18,0)) AS AmtTraded,
    UNDERLYING_PRICE
FROM #RawTrades
ORDER BY CreateDateTimeEst, PUT_CALL, STRIKE_PRICE;

-- ----------------------------------------------------------------
-- 结果集 2：Pearson r(StrikePrice, Volume)，CALL 和 PUT 分开
-- 每笔交易是一个独立数据点
-- ----------------------------------------------------------------
WITH CallData AS (
    SELECT
        CAST(STRIKE_PRICE AS FLOAT) AS x,
        CAST(Volume        AS FLOAT) AS y
    FROM #RawTrades
    WHERE PUT_CALL = 'CALL'
),
PutData AS (
    SELECT
        CAST(STRIKE_PRICE AS FLOAT) AS x,
        CAST(Volume        AS FLOAT) AS y
    FROM #RawTrades
    WHERE PUT_CALL = 'PUT'
),
CallStats AS (
    SELECT
        COUNT(*)    AS n,
        AVG(x)      AS mean_x,
        AVG(y)      AS mean_y,
        STDEV(x)    AS std_x,
        STDEV(y)    AS std_y
    FROM CallData
),
PutStats AS (
    SELECT
        COUNT(*)    AS n,
        AVG(x)      AS mean_x,
        AVG(y)      AS mean_y,
        STDEV(x)    AS std_x,
        STDEV(y)    AS std_y
    FROM PutData
),
CallCorr AS (
    SELECT
        s.n,
        AVG((d.x - s.mean_x) * (d.y - s.mean_y)) AS cov
    FROM CallData d CROSS JOIN CallStats s
    GROUP BY s.n, s.mean_x, s.mean_y
),
PutCorr AS (
    SELECT
        s.n,
        AVG((d.x - s.mean_x) * (d.y - s.mean_y)) AS cov
    FROM PutData d CROSS JOIN PutStats s
    GROUP BY s.n, s.mean_x, s.mean_y
)
SELECT
    -- CALL
    cc.n                                                            AS CALL_TradeCount,
    CASE WHEN cs.std_x = 0 OR cs.std_y = 0 THEN NULL
         ELSE ROUND(cc.cov / (cs.std_x * cs.std_y), 4)
    END                                                             AS CALL_r,
    CASE WHEN cs.std_x = 0 OR cs.std_y = 0 THEN 'N/A'
         WHEN ABS(cc.cov / NULLIF(cs.std_x * cs.std_y, 0)) > 0.7  THEN 'Strong'
         WHEN ABS(cc.cov / NULLIF(cs.std_x * cs.std_y, 0)) > 0.4  THEN 'Moderate'
         ELSE 'Weak'
    END                                                             AS CALL_Strength,
    -- PUT
    pc.n                                                            AS PUT_TradeCount,
    CASE WHEN ps.std_x = 0 OR ps.std_y = 0 THEN NULL
         ELSE ROUND(pc.cov / (ps.std_x * ps.std_y), 4)
    END                                                             AS PUT_r,
    CASE WHEN ps.std_x = 0 OR ps.std_y = 0 THEN 'N/A'
         WHEN ABS(pc.cov / NULLIF(ps.std_x * ps.std_y, 0)) > 0.7  THEN 'Strong'
         WHEN ABS(pc.cov / NULLIF(ps.std_x * ps.std_y, 0)) > 0.4  THEN 'Moderate'
         ELSE 'Weak'
    END                                                             AS PUT_Strength
FROM CallCorr cc
CROSS JOIN CallStats cs
CROSS JOIN PutCorr  pc
CROSS JOIN PutStats ps;

DROP TABLE IF EXISTS #RawTrades;
