SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO

CREATE PROCEDURE [dbo].[GetDailyWhaleSentiment]
    @Threshold DECIMAL(18, 2) = 2000000.0 -- 默认 200 万美金
AS
BEGIN
    SET NOCOUNT ON;

    SELECT 
        [PUT_CALL] AS [Type], 
        COUNT(*) AS [TradeCount],
        CAST(SUM(([BID] + [ASK]) / 2 * 100 * [VOLUME_CHANGE]) / 1000000.0 AS DECIMAL(18, 2)) AS [TotalValue_Millions]
    FROM 
        [STOCK_WATCH].[dbo].[OPTION_CONTRACTS_HISTORY]
    WHERE 
        CAST([CREATED_AT] AS DATE) = CAST(GETDATE() AS DATE)
        AND [VOLUME_CHANGE] > 0
        AND (([BID] + [ASK]) / 2 * 100 * [VOLUME_CHANGE]) >= @Threshold
    GROUP BY 
        [PUT_CALL]
    ORDER BY 
        [TotalValue_Millions] DESC;
END;
GO
