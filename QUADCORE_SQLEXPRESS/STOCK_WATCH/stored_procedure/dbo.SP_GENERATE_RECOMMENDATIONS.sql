-- =============================================================================
-- Stored Procedure: dbo.SP_GENERATE_RECOMMENDATIONS
-- Purpose:
--   For a given underlying symbol, compare the current option chain in
--   OPTION_CHAIN_STAGING against large movements in OPTION_CONTRACTS_HISTORY
--   (past 30 days, AmtTraded > @Threshold).
--
--   For each historical large-movement expiration date, find staging contracts
--   whose expiration is within ±7 days AND meets recommendation criteria:
--     - (BID + ASK) / 2 < 100
--     - DELTA > 0.3
--     - EXPIRATION_DATE between today+@MinExpiryMonths and today+@MaxExpiryMonths
--
--   Directional bias filter:
--     For CALL candidates: (call_total - put_total) / (call_total + put_total) >= 0.3
--     For PUT  candidates: (put_total - call_total) / (call_total + put_total) >= 0.3
--     Candidates where the market is mixed (bias < 0.3) are excluded.
--
--   Upserts into RECOMMENDED_OPTIONS:
--     - Same OPTION_SYMBOL on same calendar day → UPDATE price fields
--     - Otherwise → INSERT new row
--
-- Parameters:
--   @UnderlyingSymbol  VARCHAR(10)  - ticker being processed (e.g. 'AMD')
--   @Threshold         DECIMAL      - dollar amount threshold for "large movement"
--   @MinExpiryMonths   INT          - months from today for the earliest expiry (default 6)
--   @MaxExpiryMonths   INT          - months from today for the latest expiry  (default 12)
-- =============================================================================

USE [STOCK_WATCH]
GO

CREATE OR ALTER PROCEDURE [dbo].[SP_GENERATE_RECOMMENDATIONS]
    @UnderlyingSymbol   VARCHAR(10),
    @Threshold          DECIMAL(18,2) = 1000000,
    @MinExpiryMonths    INT           = 6,
    @MaxExpiryMonths    INT           = 12
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Today      DATE = CAST(GETUTCDATE() AS DATE);
    DECLARE @MinExpiry  DATE = DATEADD(MONTH, @MinExpiryMonths, @Today);
    DECLARE @MaxExpiry  DATE = DATEADD(MONTH, @MaxExpiryMonths, @Today);
    DECLARE @LookBack   DATE = DATEADD(DAY,  -30, @Today);
    DECLARE @BiasMin    DECIMAL(5,2) = 0.3;

    -- -------------------------------------------------------------------------
    -- 1. Get distinct expiration dates that had large movements in the past 30
    --    days for this underlying (from OPTION_CONTRACTS_HISTORY).
    -- -------------------------------------------------------------------------
    CREATE TABLE #TriggerDates (
        EXPIRATION_DATE         DATE        NOT NULL,
        RELATED_OPTION_SYMBOL   VARCHAR(50) NOT NULL,
        PRIMARY KEY (EXPIRATION_DATE, RELATED_OPTION_SYMBOL)
    );

    INSERT INTO #TriggerDates (EXPIRATION_DATE, RELATED_OPTION_SYMBOL)
    SELECT DISTINCT
        h.[EXPIRATION_DATE],
        h.[OPTION_SYMBOL]
    FROM [dbo].[OPTION_CONTRACTS_HISTORY] h
    WHERE h.[UNDERLYING_SYMBOL] = @UnderlyingSymbol
      AND h.[CREATE_DATETIME_UTC] >= @LookBack
      AND ABS((h.[ASK] + h.[BID]) / 2.0 * h.[VOLUME_CHANGE] * 100.0) >= @Threshold
      AND h.[VOLUME_CHANGE] > 0;

    IF NOT EXISTS (SELECT 1 FROM #TriggerDates)
    BEGIN
        DROP TABLE #TriggerDates;
        RETURN;
    END

    -- -------------------------------------------------------------------------
    -- 2. For each trigger expiration date, calculate CALL and PUT totals
    --    from OPTION_CONTRACTS_HISTORY (past 30 days) to determine bias.
    -- -------------------------------------------------------------------------
    CREATE TABLE #TriggerBias (
        EXPIRATION_DATE DATE        NOT NULL PRIMARY KEY,
        CALL_TOTAL      DECIMAL(18,2) NOT NULL DEFAULT 0,
        PUT_TOTAL       DECIMAL(18,2) NOT NULL DEFAULT 0,
        BIAS            DECIMAL(5,4)  NOT NULL DEFAULT 0
        -- BIAS = (dominant - other) / (dominant + other), range 0..1
        -- positive = call dominant, negative = put dominant
    );

    INSERT INTO #TriggerBias (EXPIRATION_DATE, CALL_TOTAL, PUT_TOTAL, BIAS)
    SELECT
        td.EXPIRATION_DATE,
        ISNULL(SUM(CASE WHEN h.[PUT_CALL] = 'CALL'
                        THEN ABS((h.[ASK] + h.[BID]) / 2.0 * h.[VOLUME_CHANGE] * 100.0)
                        ELSE 0 END), 0) AS CALL_TOTAL,
        ISNULL(SUM(CASE WHEN h.[PUT_CALL] = 'PUT'
                        THEN ABS((h.[ASK] + h.[BID]) / 2.0 * h.[VOLUME_CHANGE] * 100.0)
                        ELSE 0 END), 0) AS PUT_TOTAL,
        CASE
            WHEN SUM(ABS((h.[ASK] + h.[BID]) / 2.0 * h.[VOLUME_CHANGE] * 100.0)) = 0 THEN 0
            ELSE (
                SUM(CASE WHEN h.[PUT_CALL] = 'CALL'
                         THEN ABS((h.[ASK] + h.[BID]) / 2.0 * h.[VOLUME_CHANGE] * 100.0)
                         ELSE -ABS((h.[ASK] + h.[BID]) / 2.0 * h.[VOLUME_CHANGE] * 100.0)
                         END)
                /
                SUM(ABS((h.[ASK] + h.[BID]) / 2.0 * h.[VOLUME_CHANGE] * 100.0))
            )
        END AS BIAS
    FROM #TriggerDates td
    INNER JOIN [dbo].[OPTION_CONTRACTS_HISTORY] h
        ON h.[UNDERLYING_SYMBOL] = @UnderlyingSymbol
        AND ABS(DATEDIFF(DAY, h.[EXPIRATION_DATE], td.EXPIRATION_DATE)) <= 7
        AND h.[CREATE_DATETIME_UTC] >= @LookBack
        AND ABS((h.[ASK] + h.[BID]) / 2.0 * h.[VOLUME_CHANGE] * 100.0) >= @Threshold
        AND h.[VOLUME_CHANGE] > 0
    GROUP BY td.EXPIRATION_DATE;

    -- -------------------------------------------------------------------------
    -- 3. Find staging contracts near a trigger date, filtered by:
    --    - recommendation criteria
    --    - directional bias: CALL candidate needs BIAS >= +0.3
    --                        PUT  candidate needs BIAS <= -0.3
    -- Use CTE to deduplicate staging rows before MERGE (one row per OPTION_SYMBOL)
    -- to avoid "MERGE matched more than one source row" error.
    -- -------------------------------------------------------------------------
    ;WITH CandidateCTE AS (
        SELECT DISTINCT
            s.[OPTION_SYMBOL],
            s.[UNDERLYING_SYMBOL],
            s.[BID],
            s.[ASK],
            s.[LAST_PRICE],
            s.[TOTAL_VOLUME],
            s.[OPEN_INTEREST],
            s.[VOLATILITY],
            s.[DELTA],
            s.[STRIKE_PRICE],
            s.[TOTAL_VOLUME] - ISNULL(oc.[TOTAL_VOLUME], s.[TOTAL_VOLUME]) AS VOLUME_CHANGE,
            s.[PUT_CALL],
            s.[UNDERLYING_PRICE],
            s.[EXPIRATION_DATE],
            (
                SELECT TOP 1 t2.RELATED_OPTION_SYMBOL
                FROM #TriggerDates t2
                WHERE ABS(DATEDIFF(DAY, t2.EXPIRATION_DATE, s.EXPIRATION_DATE)) <= 7
                ORDER BY ABS(DATEDIFF(DAY, t2.EXPIRATION_DATE, s.EXPIRATION_DATE))
            ) AS RELATED_OPTION_SYMBOL,
            ROW_NUMBER() OVER (PARTITION BY s.[OPTION_SYMBOL] ORDER BY s.[EXPIRATION_DATE]) AS rn
        FROM [dbo].[OPTION_CHAIN_STAGING] s
        INNER JOIN #TriggerDates t
            ON ABS(DATEDIFF(DAY, t.EXPIRATION_DATE, s.EXPIRATION_DATE)) <= 7
        INNER JOIN #TriggerBias b
            ON b.EXPIRATION_DATE = t.EXPIRATION_DATE
        LEFT JOIN [dbo].[OPTION_CONTRACTS] oc
            ON oc.[OPTION_SYMBOL] = s.[OPTION_SYMBOL]
        WHERE s.[UNDERLYING_SYMBOL] = @UnderlyingSymbol
          AND (s.[BID] + s.[ASK]) / 2.0 < 100
          AND s.[DELTA] > 0.3
          AND s.[EXPIRATION_DATE] > @MinExpiry
          AND s.[EXPIRATION_DATE] < @MaxExpiry
          AND (
                (s.[PUT_CALL] = 'CALL' AND b.BIAS >=  @BiasMin)
             OR (s.[PUT_CALL] = 'PUT'  AND b.BIAS <= -@BiasMin)
              )
    )
    MERGE [dbo].[RECOMMENDED_OPTIONS] AS target
    USING (
        SELECT OPTION_SYMBOL, UNDERLYING_SYMBOL, BID, ASK, LAST_PRICE,
               TOTAL_VOLUME, OPEN_INTEREST, VOLATILITY, DELTA, STRIKE_PRICE,
               VOLUME_CHANGE, PUT_CALL, UNDERLYING_PRICE, EXPIRATION_DATE,
               RELATED_OPTION_SYMBOL
        FROM CandidateCTE
        WHERE rn = 1   -- keep only the first row per OPTION_SYMBOL
    ) AS src
    ON (
        target.[OPTION_SYMBOL] = src.[OPTION_SYMBOL]
        AND CAST(target.[CREATE_DATETIME_UTC] AS DATE) = @Today
    )
    WHEN MATCHED THEN
        UPDATE SET
            target.[BID]                    = src.[BID],
            target.[ASK]                    = src.[ASK],
            target.[LAST_PRICE]             = src.[LAST_PRICE],
            target.[TOTAL_VOLUME]           = src.[TOTAL_VOLUME],
            target.[OPEN_INTEREST]          = src.[OPEN_INTEREST],
            target.[VOLATILITY]             = src.[VOLATILITY],
            target.[DELTA]                  = src.[DELTA],
            target.[VOLUME_CHANGE]          = src.[VOLUME_CHANGE],
            target.[UNDERLYING_PRICE]       = src.[UNDERLYING_PRICE],
            target.[RELATED_OPTION_SYMBOL]  = src.[RELATED_OPTION_SYMBOL],
            target.[CREATE_DATETIME_UTC]    = GETUTCDATE()
    WHEN NOT MATCHED THEN
        INSERT (
            OPTION_SYMBOL, UNDERLYING_SYMBOL, BID, ASK, LAST_PRICE,
            TOTAL_VOLUME, OPEN_INTEREST, VOLATILITY, DELTA,
            STRIKE_PRICE, VOLUME_CHANGE, PUT_CALL,
            UNDERLYING_PRICE, EXPIRATION_DATE,
            RELATED_OPTION_SYMBOL, CREATE_DATETIME_UTC
        )
        VALUES (
            src.OPTION_SYMBOL, src.UNDERLYING_SYMBOL, src.BID, src.ASK, src.LAST_PRICE,
            src.TOTAL_VOLUME, src.OPEN_INTEREST, src.VOLATILITY, src.DELTA,
            src.STRIKE_PRICE, src.VOLUME_CHANGE, src.PUT_CALL,
            src.UNDERLYING_PRICE, src.EXPIRATION_DATE,
            src.RELATED_OPTION_SYMBOL, GETUTCDATE()
        );

    DECLARE @Affected INT = @@ROWCOUNT;

    -- -------------------------------------------------------------------------
    -- 4. Clean up
    -- -------------------------------------------------------------------------
    DELETE FROM [dbo].[OPTION_CHAIN_STAGING]
    WHERE [UNDERLYING_SYMBOL] = @UnderlyingSymbol;

    DROP TABLE #TriggerBias;
    DROP TABLE #TriggerDates;

    PRINT CONCAT('SP_GENERATE_RECOMMENDATIONS: ', @UnderlyingSymbol,
                 ' — ', @Affected, ' recommendations upserted.');
END
GO

PRINT 'SP_GENERATE_RECOMMENDATIONS created/updated successfully.';
GO
