-- =============================================================================
-- Stored Procedure: dbo.SP_GET_RECOMMENDATION_DETAILS
-- Purpose: For a given recommended option, return the whale-movement history
--          rows whose expiration date is within ±7 days of that recommendation,
--          for the same underlying symbol.
--          Returns all CALL rows, then all PUT rows, each sorted by CreateDateTimeUtc.
--          Also returns CALL sum and PUT sum of AmtTraded.
-- Parameters:
--   @UnderlyingSymbol  VARCHAR(10)  - e.g. 'AMD'
--   @ExpirationDate    DATE         - expiration date of the recommended option
-- =============================================================================
USE [STOCK_WATCH]
GO

CREATE OR ALTER PROCEDURE [dbo].[SP_GET_RECOMMENDATION_DETAILS]
    @UnderlyingSymbol   VARCHAR(10),
    @ExpirationDate     DATE
AS
BEGIN
    SET NOCOUNT ON;

    -- History rows within ±7 days of the recommendation's expiration date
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
      AND ABS(DATEDIFF(DAY, och.[EXPIRATION_DATE], @ExpirationDate)) <= 7
      AND och.[STRIKE_PRICE] > 5
      AND ABS((och.[ASK] + och.[BID]) / 2.0 * och.[VOLUME_CHANGE] * 100.0) > 1000000
    ORDER BY och.[PUT_CALL] DESC,  -- CALL first, PUT second
             och.[CREATE_DATETIME_UTC] ASC;
END
GO

PRINT 'SP_GET_RECOMMENDATION_DETAILS created/updated successfully.';
GO
