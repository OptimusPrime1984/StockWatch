SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE OR ALTER PROCEDURE [dbo].[SP_GET_OPTIONHISTORY]
    @UnderlyingSymbol VARCHAR(20),
    @ExpirationDateFilter DATE
AS
BEGIN
    SET NOCOUNT ON;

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
      AND och.[EXPIRATION_DATE]   >= @ExpirationDateFilter
      AND och.[STRIKE_PRICE]      > 5
      AND ABS((och.[ASK] + och.[BID]) / 2.0 * och.[VOLUME_CHANGE] * 100.0) > 1000000
    ORDER BY och.[CREATE_DATETIME_UTC] ASC;
END
GO
