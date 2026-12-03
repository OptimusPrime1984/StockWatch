-- =============================================================================
-- Stored Procedure: dbo.SP_GET_RECOMMENDATION_DETAILS
-- Purpose: For a given recommended option, return the whale-movement history
--          rows that triggered it.
--
--          Logic:
--            1. Look up the RELATED_OPTION_SYMBOL from RECOMMENDED_OPTIONS for
--               the given option symbol.
--            2. Find its expiration date from OPTION_CONTRACTS_HISTORY.
--            3. Return all history rows for the same underlying whose expiration
--               is within ±7 days of that trigger expiration, with AmtTraded
--               above the threshold — these are the whale trades that led to
--               the recommendation.
--
-- Parameters:
--   @OptionSymbol      VARCHAR(50)  - the recommended option symbol (e.g. 'AMD 270117C00120000')
--   @UnderlyingSymbol  VARCHAR(10)  - underlying ticker (e.g. 'AMD')
-- =============================================================================
USE [STOCK_WATCH]
GO

CREATE OR ALTER PROCEDURE [dbo].[SP_GET_RECOMMENDATION_DETAILS]
    @OptionSymbol       VARCHAR(50),
    @UnderlyingSymbol   VARCHAR(10)
AS
BEGIN
    SET NOCOUNT ON;

    -- 1. Get the related (trigger) option symbol for this recommendation
    DECLARE @RelatedSymbol VARCHAR(50);
    SELECT TOP 1 @RelatedSymbol = [RELATED_OPTION_SYMBOL]
    FROM [dbo].[RECOMMENDED_OPTIONS]
    WHERE [OPTION_SYMBOL] = @OptionSymbol
    ORDER BY [CREATE_DATETIME_UTC] DESC;

    IF @RelatedSymbol IS NULL
    BEGIN
        -- Fallback: return nothing if no related symbol found
        SELECT TOP 0
            NULL AS OptionSymbol, NULL AS ExpirationDate, NULL AS UnderlyingSymbol,
            NULL AS BID, NULL AS ASK, NULL AS LastPrice, NULL AS TotalVolume,
            NULL AS OpenInterest, NULL AS Volatility, NULL AS Delta,
            NULL AS StrikePrice, NULL AS VolumeChange, NULL AS AmtTraded,
            NULL AS PutCall, NULL AS CreateDateTimeUtc, NULL AS UnderlyingPrice,
            NULL AS CreateDateTimeEst, NULL AS CreateDateTimePST,
            NULL AS TradeDirection, NULL AS TradeType
        FROM [dbo].[OPTION_CONTRACTS_HISTORY];
        RETURN;
    END

    -- 2. Get the trigger expiration date from history
    DECLARE @TriggerExpiry DATE;
    SELECT TOP 1 @TriggerExpiry = [EXPIRATION_DATE]
    FROM [dbo].[OPTION_CONTRACTS_HISTORY]
    WHERE [OPTION_SYMBOL] = @RelatedSymbol
    ORDER BY [CREATE_DATETIME_UTC] DESC;

    IF @TriggerExpiry IS NULL
    BEGIN
        -- Try OPTION_CONTRACTS table as fallback
        SELECT TOP 1 @TriggerExpiry = CAST(
            '20' + SUBSTRING(@RelatedSymbol, 7, 2) + '-' +
            SUBSTRING(@RelatedSymbol, 9, 2) + '-' +
            SUBSTRING(@RelatedSymbol, 11, 2) AS DATE);
    END

    -- 3. Return all large whale movements near the trigger expiration date
    SELECT
        och.[OPTION_SYMBOL]     AS OptionSymbol,
        och.[EXPIRATION_DATE]   AS ExpirationDate,
        och.[UNDERLYING_SYMBOL] AS UnderlyingSymbol,
        och.[BID],
        och.[ASK],
        och.[LAST_PRICE]        AS LastPrice,
        och.[TOTAL_VOLUME]      AS TotalVolume,
        och.[OPEN_INTEREST]     AS OpenInterest,
        och.[VOLATILITY] / 100.0 AS Volatility,
        och.[DELTA]             AS Delta,
        och.[STRIKE_PRICE]      AS StrikePrice,
        och.[VOLUME_CHANGE]     AS VolumeChange,
        ABS((och.[ASK] + och.[BID]) / 2.0 * och.[VOLUME_CHANGE] * 100.0) AS AmtTraded,
        och.[PUT_CALL]          AS PutCall,
        och.[CREATE_DATETIME_UTC]  AS CreateDateTimeUtc,
        och.[UNDERLYING_PRICE]  AS UnderlyingPrice,
        CAST(och.[CREATE_DATETIME_UTC] AT TIME ZONE 'UTC' AT TIME ZONE 'Eastern Standard Time' AS DATETIME) AS CreateDateTimeEst,
        CAST(och.[CREATE_DATETIME_UTC] AT TIME ZONE 'UTC' AT TIME ZONE 'Pacific Standard Time' AS DATETIME) AS CreateDateTimePST,
        CASE WHEN och.[VOLUME_CHANGE] < 0 THEN '-' ELSE '+' END AS TradeDirection,
        CASE
            WHEN och.[LAST_PRICE] >= och.[ASK] AND och.[ASK] > 0 THEN 'BTO'
            WHEN och.[LAST_PRICE] <= och.[BID] AND och.[BID] > 0 THEN 'STO'
            WHEN och.[LAST_PRICE] > och.[BID] AND och.[LAST_PRICE] < och.[ASK] THEN 'MID_PRICE'
            ELSE 'UNKNOWN'
        END AS TradeType
    FROM [STOCK_WATCH].[dbo].[OPTION_CONTRACTS_HISTORY] och WITH (NOLOCK)
    WHERE och.[UNDERLYING_SYMBOL] = @UnderlyingSymbol
      AND ABS(DATEDIFF(DAY, och.[EXPIRATION_DATE], @TriggerExpiry)) <= 7
      AND och.[STRIKE_PRICE] > 5
      AND ABS((och.[ASK] + och.[BID]) / 2.0 * och.[VOLUME_CHANGE] * 100.0) > 1000000
    ORDER BY och.[PUT_CALL] DESC,
             och.[CREATE_DATETIME_UTC] ASC;
END
GO

PRINT 'SP_GET_RECOMMENDATION_DETAILS created/updated successfully.';
GO
