-- ============================================================
-- Power BI: CALL/PUT Volume vs Next Day Open Direction
-- Row-level flat output — one row per trading day
--
-- 在 Power BI 的 SQL Server 连接里直接贴这段 SQL 即可
-- 时间范围改 @DateFrom / @DateTo 两个变量
-- ============================================================

DECLARE @UnderlyingSymbol   VARCHAR(10) = 'AMD';
DECLARE @DominanceThreshold FLOAT       = 0.6;
DECLARE @DateFrom           DATE        = '2026-11-01';
DECLARE @DateTo             DATE        = '2026-11-30';

DECLARE @UtcFrom DATETIME = DATEADD(HOUR, 5,  CAST(@DateFrom AS DATETIME));
DECLARE @UtcTo   DATETIME = DATEADD(HOUR, 29, CAST(@DateTo   AS DATETIME));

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
DailyVolume AS (
    SELECT
        TradeDate,
        SUM(CASE WHEN PUT_CALL = 'CALL' THEN ABS(VOLUME_CHANGE) ELSE 0 END) AS CallVolume,
        SUM(CASE WHEN PUT_CALL = 'PUT'  THEN ABS(VOLUME_CHANGE) ELSE 0 END) AS PutVolume,
        COUNT(*) AS TotalTrades
    FROM #Raw
    GROUP BY TradeDate
)
SELECT
    v.TradeDate,
    @UnderlyingSymbol                                               AS Symbol,
    v.CallVolume,
    v.PutVolume,
    v.CallVolume + v.PutVolume                                      AS TotalVolume,
    ROUND(
        CAST(v.CallVolume AS FLOAT) / NULLIF(v.CallVolume + v.PutVolume, 0) * 100
    , 1)                                                            AS CallPct,
    CASE
        WHEN CAST(v.CallVolume AS FLOAT) / NULLIF(v.CallVolume + v.PutVolume, 0) >= @DominanceThreshold
            THEN 'CALL_DOMINANT'
        WHEN CAST(v.CallVolume AS FLOAT) / NULLIF(v.CallVolume + v.PutVolume, 0) <= (1 - @DominanceThreshold)
            THEN 'PUT_DOMINANT'
        ELSE 'NEUTRAL'
    END                                                             AS Signal,
    v.TotalTrades,
    b.ClosePrice,
    b_next.OpenPrice                                                AS NextDayOpenPrice,
    ROUND(b_next.OpenPrice - b.ClosePrice, 2)                       AS PriceDiff,
    ROUND((b_next.OpenPrice - b.ClosePrice) / NULLIF(b.ClosePrice, 0) * 100, 2) AS PriceDiffPct,
    CASE
        WHEN b_next.OpenPrice > b.ClosePrice THEN 1
        WHEN b_next.OpenPrice < b.ClosePrice THEN -1
        ELSE 0
    END                                                             AS NextDayDirectionInt,  -- 1=UP, -1=DOWN, 0=FLAT
    CASE
        WHEN b_next.OpenPrice > b.ClosePrice THEN 'UP'
        WHEN b_next.OpenPrice < b.ClosePrice THEN 'DOWN'
        ELSE 'FLAT'
    END                                                             AS NextDayDirection
FROM DailyVolume v
INNER JOIN DailyBoundary b      ON b.TradeDate = v.TradeDate
INNER JOIN DailyBoundary b_next ON b_next.TradeDate = (
    SELECT MIN(TradeDate) FROM DailyBoundary WHERE TradeDate > v.TradeDate
)
WHERE b.ClosePrice     IS NOT NULL
  AND b_next.OpenPrice IS NOT NULL
ORDER BY v.TradeDate;

DROP TABLE IF EXISTS #Raw;
