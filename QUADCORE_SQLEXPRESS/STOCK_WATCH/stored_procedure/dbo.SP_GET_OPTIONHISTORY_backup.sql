SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO




----USE [STOCK_WATCH]
----GO

----EXEC [dbo].[SP_GET_OPTIONHISTORY] 
----    @UnderlyingSymbol = 'NVDA', 
----    @ExpirationDateFilter = '2026-05-01';

-- =============================================
-- Author:      KHuang
-- Create date: 2026-04-27
-- Description: 获取期权历史交易数据，包含时区转换及成交额过滤
-- =============================================
CREATE    PROCEDURE [dbo].[SP_GET_OPTIONHISTORY_backup]
    @UnderlyingSymbol VARCHAR(20),
    @ExpirationDateFilter DATE
AS
BEGIN
    SET NOCOUNT ON;

    WITH CTE AS (
        SELECT
            och.[OPTION_SYMBOL] AS OptionSymbol,
            CAST(
                '20' + SUBSTRING(och.OPTION_SYMBOL, 7, 2) + '-' +
                SUBSTRING(och.OPTION_SYMBOL, 9, 2) + '-' +
                SUBSTRING(och.OPTION_SYMBOL, 11, 2)
            AS DATE) AS EXPIRATION_DATE,
            [UNDERLYING_SYMBOL] AS UnderlyingSymbol,
            [BID],
            [ASK],
            [LAST_PRICE] AS LastPrice,
            [TOTAL_VOLUME] AS TotalVolume,
            [OPEN_INTEREST] AS OpenInterest,
            [VOLATILITY]/100 AS Volatility,
            [DELTA] AS Delta,
            [STRIKE_PRICE] AS StrikePrice,
            [VOLUME_CHANGE] AS VolumeChange,
            ABS((ask + bid) / 2 * VOLUME_CHANGE * 100) AS AmtTraded,
            [PUT_CALL] AS PutCall,
            [CREATE_DATETIME_UTC] AS CreateDateTimeUtc,
            [UNDERLYING_PRICE] AS UnderlyingPrice,
            CAST(
                [CREATE_DATETIME_UTC] AT TIME ZONE 'UTC'
                AT TIME ZONE 'Eastern Standard Time'
            AS DATETIME) AS CreateDateTimeEst,
            CAST(
                [CREATE_DATETIME_UTC] AT TIME ZONE 'UTC'
                AT TIME ZONE 'Pacific Standard Time'
            AS DATETIME) AS CreateDateTimePST,
            CASE WHEN VOLUME_CHANGE < 0 THEN '-' ELSE '+' END AS TradeDirection,
            CASE
            WHEN [LAST_PRICE] >= [ASK] AND [ASK] > 0 
                THEN 'BTO'        
            WHEN [LAST_PRICE] <= [BID] AND [BID] > 0 
                THEN 'STO'        
            WHEN [LAST_PRICE] > [BID] AND [LAST_PRICE] < [ASK] 
                THEN 'MID_PRICE'
            ELSE 'UNKNOWN'
            END AS TradeType
        FROM [STOCK_WATCH].[dbo].[OPTION_CONTRACTS_HISTORY] och  
        WHERE 
            [UNDERLYING_SYMBOL] = @UnderlyingSymbol
            AND [STRIKE_PRICE] > 5
    )
    SELECT 
        OptionSymbol,
        CONVERT(VARCHAR(10), EXPIRATION_DATE, 23) AS ExpirationDate,
        UnderlyingSymbol,
        BID,
        ASK,
        LastPrice,
        TotalVolume,
        OpenInterest,
        Volatility,
        Delta,
        StrikePrice,
        VolumeChange,
        AmtTraded,
        PutCall,
        CreateDateTimeUtc,
        UnderlyingPrice,
        CreateDateTimeEst,
        CreateDateTimePST,
        TradeDirection,
        TradeType
    FROM CTE
    WHERE 
        AmtTraded > 1000000
        AND EXPIRATION_DATE > @ExpirationDateFilter
    ORDER BY CreateDateTimeEst ASC;
END
GO
