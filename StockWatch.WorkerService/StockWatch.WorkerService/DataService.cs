using Azure;
using Dapper;
using Microsoft.Data.SqlClient;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Logging;
using StockWatch.WorkerService.Models;
using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using static System.Runtime.InteropServices.JavaScript.JSType;

namespace StockWatch.WorkerService.Services
{
    public class DataService
    {
        private readonly ILogger<DataService> _logger;
        private readonly HttpClient _httpClient;
        private readonly IConfiguration _config;
        private readonly IPushNotificationService _pushService;
        private TickerConfig _adminConfig;
        private int _tokenIndex = 0;

        // Token operations always go to PROD DB (SqlConnectionString).
        // If DevSqlConnectionString is set, data writes are mirrored there,
        // but credentials/tokens are always read from and written back to PROD.
        private string ProdConnStr => _config.GetValue<string>("Config:SqlConnectionString");

        public DataService(ILogger<DataService> logger, IHttpClientFactory httpClientFactory, IConfiguration config, IPushNotificationService pushService)
        {
            _logger = logger;
            _httpClient = httpClientFactory.CreateClient();
            _config = config;
            _pushService = pushService;
        }

        private SqlConnection OpenProdConnection() => new SqlConnection(ProdConnStr);

        private async Task<List<ApiSetting>> GetAllTokens(SqlConnection conn)
        {
            // Always read tokens from PROD
            using var prodConn = OpenProdConnection();
            return (await prodConn.QueryAsync<ApiSetting>(
                "SELECT * FROM API_SETTINGS WHERE ACCESS_TOKEN IS NOT NULL"
            )).ToList();
        }
        public async Task RunFullCycle(CancellationToken ct)
        {
            try
            {
                string sqlConn = _config.GetValue<string>("Config:SqlConnectionString");

                using var conn = new SqlConnection(sqlConn);
                await conn.OpenAsync(ct);
                var tickerConfigs = (await conn.QueryAsync<TickerConfig>("SELECT * FROM WATCHED_TICKERS")).ToList();
                var apiPool = await GetAllTokens(conn); // reads from PROD
                if (!apiPool.Any())
                {
                    await _pushService.SendAsync("SYSTEM", "❌ 错误：API Token 池为空！");
                    return;
                }
                if (!tickerConfigs.Any())
                {
                    _logger.LogWarning("Watchlist is empty in database.");
                    return;
                }

                foreach (var config in tickerConfigs)
                {
                    if (ct.IsCancellationRequested) break;

                    var currentApi = apiPool[_tokenIndex % apiPool.Count];

                    string currentSymbol = config.TICKER.Trim().ToUpper();
                    try
                    {
                        _logger.LogInformation($">>> 正在抓取: {currentSymbol}");
                        var response = await SendRequestWithToken(currentSymbol, currentApi.ACCESS_TOKEN);

                        // 401 — refresh token, always using PROD connection
                        if (response.StatusCode == HttpStatusCode.Unauthorized)
                        {
                            _logger.LogWarning("Token 过期，正在尝试刷新...");
                            using var prodConn = OpenProdConnection();
                            bool refreshed = await ManualRefreshToken(prodConn, apiPool[_tokenIndex]);
                            if (refreshed)
                            {
                                currentApi.ACCESS_TOKEN = await GetTokenFromDb(prodConn, apiPool[_tokenIndex].API_ID);
                                response = await SendRequestWithToken(currentSymbol, currentApi.ACCESS_TOKEN);
                            }
                        }

                        if (response.IsSuccessStatusCode)
                        {
                            var data = await response.Content.ReadFromJsonAsync<OptionChainResponse>(cancellationToken: ct);

                            if (data?.status == "SUCCESS")
                            {
                                await ProcessAndSave(data, currentSymbol, conn, config);
                            }
                        }
                        else
                        {
                            _logger.LogError($"{currentSymbol} API 返回错误: {response.StatusCode}");
                            await _pushService.SendAsync("SYSTEM", $"{currentSymbol} API 返回错误: {response.StatusCode}");
                        }
                    }
                    catch (Exception ex)
                    {
                        _logger.LogError($"{currentSymbol} 处理过程中发生异常: {ex.Message}");
                        await _pushService.SendAsync("SYSTEM", $"{currentSymbol} 处理过程中发生异常: {ex.Message}");
                    }

                    await Task.Delay(10000, ct); // 柜子服务器虽然强，但也得保护 API 频率
                }
            }
            catch (Exception ex)
            {
                _logger.LogError($"[FATAL] 本轮抓取彻底失败: {ex.Message}");
                // 可以选择在这里给 Telegram 发个警报，告诉你服务器可能断网了
                await _pushService.SendAsync("SYSTEM", "抓取任务发生异常，请检查网络或 API 状态。");
            }
        }

        private async Task ProcessAndSave(OptionChainResponse data, string rootSymbol, SqlConnection conn, TickerConfig tickerConfig)
        {
            int threshold = _config.GetValue<int>("Config:VolumeThreshold", 500);
            double underlyingPrice = data.underlyingPrice;

            // 1. Write to PROD (primary connection, already open)
            using var trans = conn.BeginTransaction();
            try
            {
                await SaveMapToDb(data.callExpDateMap, rootSymbol, conn, trans, threshold, underlyingPrice, tickerConfig);
                await SaveMapToDb(data.putExpDateMap, rootSymbol, conn, trans, threshold, underlyingPrice, tickerConfig);
                await trans.CommitAsync();
            }
            catch (Exception ex)
            {
                await trans.RollbackAsync();
                _logger.LogError($"数据库写入失败 ({rootSymbol}): {ex.Message}");
                await _pushService.SendAsync("SYSTEM", $"数据库写入失败 ({rootSymbol}): {ex.Message}");
                return; // Don't attempt DEV write if PROD failed
            }

            // 2. Mirror to DEV if DevSqlConnectionString is configured (remove to disable)
            var devConnStr = _config.GetValue<string>("Config:DevSqlConnectionString");
            if (!string.IsNullOrWhiteSpace(devConnStr))
            {
                try
                {
                    using var devConn = new SqlConnection(devConnStr);
                    await devConn.OpenAsync();
                    using var devTrans = devConn.BeginTransaction();
                    await SaveMapToDb(data.callExpDateMap, rootSymbol, devConn, devTrans, threshold, underlyingPrice, tickerConfig);
                    await SaveMapToDb(data.putExpDateMap, rootSymbol, devConn, devTrans, threshold, underlyingPrice, tickerConfig);
                    await devTrans.CommitAsync();
                    _logger.LogInformation($"[DEV] Mirrored {rootSymbol} to DEV database.");
                }
                catch (Exception ex)
                {
                    // DEV failure must never affect PROD — just log it
                    _logger.LogWarning($"[DEV] Mirror write failed for {rootSymbol}: {ex.Message}");
                }
            }
        }

        private async Task SaveMapToDb(Dictionary<string, Dictionary<string, List<OptionContract>>> map, string rootSymbol, SqlConnection conn, SqlTransaction trans, int threshold, double underlyingPrice, TickerConfig tickerConfig)
        {
            if (map == null) return;

            foreach (var dateEntry in map)
            {

                foreach (var strikeEntry in dateEntry.Value)
                {
                    foreach (var c in strikeEntry.Value)
                    {
                        // 1. Full Field MERGE and get VolumeChange
                        var volumeChange = await conn.QueryFirstOrDefaultAsync<int?>(@"
                    DECLARE @OutputTable TABLE (Change INT);
                    MERGE INTO OPTION_CONTRACTS AS target
                    USING (SELECT @os AS os) AS source ON (target.OPTION_SYMBOL = source.os)
                    WHEN MATCHED THEN
                        UPDATE SET 
                            VOLUME_CHANGE = @vol - ISNULL(target.TOTAL_VOLUME, 0),
                            PREVIOUS_VOLUME = target.TOTAL_VOLUME,
                            TOTAL_VOLUME = @vol, 
                            OPEN_INTEREST = @oi, -- 存入未平仓量
                            BID = @b, ASK = @a, LAST_PRICE = @lp,
                            VOLATILITY = @volat,
                            DELTA = @d, GAMMA = @g, THETA = @t, VEGA = @v, RHO = @rho,
                            IN_THE_MONEY = @itm,
                            LAST_UPDATED_UTC = GETUTCDATE()
                    WHEN NOT MATCHED THEN
                        INSERT (OPTION_SYMBOL, UNDERLYING_SYMBOL, PUT_CALL, STRIKE_PRICE, TOTAL_VOLUME, PREVIOUS_VOLUME, VOLUME_CHANGE, OPEN_INTEREST, BID, ASK, LAST_PRICE, VOLATILITY, DELTA, GAMMA, THETA, VEGA, RHO, IN_THE_MONEY, LAST_UPDATED_UTC)
                        VALUES (@os, @us, @pc, @sp, @vol, 0, 0, @oi, @b, @a, @lp, @volat, @d, @g, @t, @v, @rho, @itm, GETDATE())
                    OUTPUT inserted.VOLUME_CHANGE INTO @OutputTable;
                    SELECT Change FROM @OutputTable;",
                            new
                            {
                                os = c.symbol,
                                us = rootSymbol,
                                pc = c.putCall,
                                sp = c.strikePrice,
                                vol = c.totalVolume,
                                oi = c.openInterest,
                                b = c.bid,
                                a = c.ask,
                                lp = c.last, // 注意：JSON里叫 last
                                volat = c.volatility,
                                d = c.delta,
                                g = c.gamma,
                                t = c.theta,
                                v = c.vega,
                                rho = c.rho,
                                itm = c.inTheMoney ? 1 : 0
                            }, trans);

                        // if there is a big change, push it to telegram
                        //Option requires a minimun purchase of 100
                        var actualVolumeChange = volumeChange ?? 0;
                        var dollarChange = actualVolumeChange * (c.bid + c.ask) / 2 * 100;
                        if (dollarChange >= threshold && actualVolumeChange > 0)
                        {
                            // 格式化金额：如果是 12,500,000 -> $12.5M
                            string formattedDollar = dollarChange switch
                            {
                                >= 1_000_000_000 => $"${(dollarChange / 1_000_000_000):F2}B", // 十亿
                                >= 1_000_000 => $"${(dollarChange / 1_000_000):F2}M",     // 百万
                                >= 1_000 => $"${(dollarChange / 1_000):F1}K",         // 千
                                _ => $"${dollarChange:F0}"                            // 原样
                            };

                            string alertMsg = $"🚀 *OPTION MOVEMENT DETECTED*\n" +
                                                 $"------------------\n" +
                                                 $"Option Symbol: `{c.symbol}`\n" +
                                                 $"Type: `{c.putCall}`\n" +
                                                 $"Strike Price: `{c.strikePrice}`\n" +
                                                 $"Spot Price:`{underlyingPrice:F2}`\n" +
                                                 $"Amount: *{formattedDollar}*\n" +
                                                 $"Volume: {volumeChange:N0} \n" +
                                                 $"Open Interest: {c.openInterest:N0}\n" +
                                                 $"Delta: {c.delta} | 💰Traded Option Price: {c.last}\n" +
                                                 $"Eastern Time: {TimeZoneInfo.ConvertTimeFromUtc(DateTime.UtcNow, TimeZoneInfo.FindSystemTimeZoneById("Eastern Standard Time")):HH:mm:ss}";

                            await _pushService.SendAsync(rootSymbol, alertMsg, tickerConfig);

                            // 2. Promotion Logic (Upsert into WATCHED_OPTION_SYMBOL)
                            // Use rootSymbol (e.g., 'NVDA') to keep the watchlist clean
                            await conn.ExecuteAsync(@"
                                        IF NOT EXISTS (SELECT 1 FROM WATCHED_OPTION_SYMBOL WHERE [OPTION_SYMBOL] = @os)
                                        BEGIN
                                            INSERT INTO WATCHED_OPTION_SYMBOL (OPTION_SYMBOL, ADDED_DATE_UTC) 
                                            VALUES (@os, GETUTCDATE());
                                        END",
                                new { os = c.symbol }, trans);
                        }

                        // 1. 确保映射表中存在此合约的日期（简单高效的 UPSERT）
                        await conn.ExecuteAsync(@"
                                        IF EXISTS (SELECT 1 FROM WATCHED_OPTION_SYMBOL WHERE OPTION_SYMBOL = @os)
                                        AND NOT EXISTS (SELECT 1 FROM OPTION_EXPIRATION_MAP WHERE OPTION_SYMBOL = @os)
                                        BEGIN
                                            INSERT INTO OPTION_EXPIRATION_MAP (OPTION_SYMBOL, EXPIRATION_DATE) 
                                            VALUES (@os, @ed);
                                        END",
                                        new { os = c.symbol, ed = dateEntry.Key.Split(':')[0] }, trans);


                        // 3. Save to History ONLY if the ticker is in WATCHED_OPTION_SYMBOL
                        await conn.ExecuteAsync(@"
                                INSERT INTO OPTION_CONTRACTS_HISTORY (
                                    OPTION_SYMBOL, UNDERLYING_SYMBOL, STRIKE_PRICE, 
                                    BID, ASK, LAST_PRICE, TOTAL_VOLUME, 
                                    VOLUME_CHANGE, OPEN_INTEREST, VOLATILITY, DELTA, 
                                    PUT_CALL, UNDERLYING_PRICE,CREATE_DATETIME_UTC
                                )
                                SELECT @os, @us, @sp, @b, @a, @lp, @vol, @vChange, @oi, @volat, @d, @pc, @up,GETUTCDATE()
                                WHERE EXISTS (SELECT 1 FROM WATCHED_OPTION_SYMBOL WHERE OPTION_SYMBOL = @os)",
                                    new
                                    {
                                        os = c.symbol,
                                        us = rootSymbol,
                                        sp = c.strikePrice,
                                        b = c.bid,
                                        a = c.ask,
                                        lp = c.last,
                                        vol = c.totalVolume,
                                        vChange = actualVolumeChange,
                                        oi = c.openInterest,
                                        volat = c.volatility,
                                        d = c.delta,
                                        pc = c.putCall,
                                        up = underlyingPrice
                                    }, trans);

                        // 4. Recommendation logic:
                        //    If this contract meets cheap long-dated criteria AND the underlying
                        //    has a watched option whose expiry is within ±7 days of this contract,
                        //    upsert it into RECOMMENDED_OPTIONS.
                        //
                        //    Criteria:
                        //      - midpoint price (bid+ask)/2 < 100
                        //      - delta > 0.3
                        //      - expiration > today + 9 months
                        var midPrice = (c.bid + c.ask) / 2m;
                        var expirationDateStr = dateEntry.Key.Split(':')[0]; // "yyyy-MM-dd"
                        if (DateTime.TryParse(expirationDateStr, out var expirationDate)
                            && midPrice < 100m
                            && c.delta > 0.3m
                            && expirationDate > DateTime.UtcNow.Date.AddMonths(9))
                        {
                            await conn.ExecuteAsync(@"
                                -- Find a watched option for the same underlying whose expiry is within ±7 days
                                DECLARE @RelatedSymbol VARCHAR(50);
                                SELECT TOP 1 @RelatedSymbol = wos.OPTION_SYMBOL
                                FROM WATCHED_OPTION_SYMBOL wos
                                INNER JOIN OPTION_EXPIRATION_MAP oem ON oem.OPTION_SYMBOL = wos.OPTION_SYMBOL
                                WHERE LEFT(wos.OPTION_SYMBOL, LEN(@us)) = @us
                                  AND ABS(DATEDIFF(DAY, oem.EXPIRATION_DATE, @expDate)) <= 7
                                ORDER BY ABS(DATEDIFF(DAY, oem.EXPIRATION_DATE, @expDate));

                                IF @RelatedSymbol IS NOT NULL
                                BEGIN
                                    -- Upsert: update if already recommended today, insert otherwise
                                    IF EXISTS (
                                        SELECT 1 FROM RECOMMENDED_OPTIONS
                                        WHERE OPTION_SYMBOL = @os
                                          AND CAST(CREATE_DATETIME_UTC AS DATE) = CAST(GETUTCDATE() AS DATE)
                                    )
                                    BEGIN
                                        UPDATE RECOMMENDED_OPTIONS
                                        SET BID = @b, ASK = @a, LAST_PRICE = @lp,
                                            TOTAL_VOLUME = @vol, OPEN_INTEREST = @oi,
                                            VOLATILITY = @volat, DELTA = @d,
                                            VOLUME_CHANGE = @vChange,
                                            UNDERLYING_PRICE = @up,
                                            RELATED_OPTION_SYMBOL = @RelatedSymbol,
                                            CREATE_DATETIME_UTC = GETUTCDATE()
                                        WHERE OPTION_SYMBOL = @os
                                          AND CAST(CREATE_DATETIME_UTC AS DATE) = CAST(GETUTCDATE() AS DATE);
                                    END
                                    ELSE
                                    BEGIN
                                        INSERT INTO RECOMMENDED_OPTIONS (
                                            OPTION_SYMBOL, UNDERLYING_SYMBOL, BID, ASK, LAST_PRICE,
                                            TOTAL_VOLUME, OPEN_INTEREST, VOLATILITY, DELTA,
                                            STRIKE_PRICE, VOLUME_CHANGE, PUT_CALL,
                                            UNDERLYING_PRICE, EXPIRATION_DATE,
                                            RELATED_OPTION_SYMBOL, CREATE_DATETIME_UTC
                                        )
                                        VALUES (
                                            @os, @us, @b, @a, @lp,
                                            @vol, @oi, @volat, @d,
                                            @sp, @vChange, @pc,
                                            @up, @expDate,
                                            @RelatedSymbol, GETUTCDATE()
                                        );
                                    END
                                END",
                                new
                                {
                                    os = c.symbol,
                                    us = rootSymbol,
                                    b = c.bid,
                                    a = c.ask,
                                    lp = c.last,
                                    vol = c.totalVolume,
                                    oi = c.openInterest,
                                    volat = c.volatility,
                                    d = c.delta,
                                    sp = c.strikePrice,
                                    vChange = actualVolumeChange,
                                    pc = c.putCall,
                                    up = underlyingPrice,
                                    expDate = expirationDate
                                }, trans);
                        }

                    }
                }
            }
        }


        private async Task<bool> ManualRefreshToken(SqlConnection conn, ApiSetting apiSetting)
        {
            var clientId = _config.GetValue<string>("Config:SchwabClientId");
            var clientSecret = _config.GetValue<string>("Config:SchwabClientSecret");

            // Fall back to reading credentials from TOS_ACCT_SETTINGS if not in config
            if (string.IsNullOrEmpty(clientId) || string.IsNullOrEmpty(clientSecret))
            {
                var tos = await conn.QueryFirstOrDefaultAsync<(string ClientId, string ClientSecret)>(
                    "SELECT TOP 1 SCHWAB_CLIENT_ID AS ClientId, SCHWAB_CLIENT_SECRET AS ClientSecret FROM TOS_ACCT_SETTINGS");
                clientId = tos.ClientId;
                clientSecret = tos.ClientSecret;
            }

            if (string.IsNullOrEmpty(clientId) || string.IsNullOrEmpty(clientSecret))
            {
                _logger.LogError("Schwab Client ID or Secret not found in config or database.");
                return false;
            }

            var refreshToken = await conn.QueryFirstOrDefaultAsync<string>(
                "SELECT [REFRESH_TOKEN] FROM API_SETTINGS WHERE API_ID = " + apiSetting.API_ID.ToString());

            if (string.IsNullOrEmpty(refreshToken)) return false;

            var authInfo = Convert.ToBase64String(Encoding.UTF8.GetBytes($"{clientId}:{clientSecret}"));
            var request = new HttpRequestMessage(HttpMethod.Post, "https://api.schwab.com/v1/oauth/token");
            request.Headers.Authorization = new AuthenticationHeaderValue("Basic", authInfo);
            request.Content = new FormUrlEncodedContent(new Dictionary<string, string> {
                { "grant_type", "refresh_token" },
                { "refresh_token", refreshToken }
            });

            var response = await _httpClient.SendAsync(request);
            if (response.IsSuccessStatusCode)
            {
                var tokens = await response.Content.ReadFromJsonAsync<SchwabTokenResponse>();
                await conn.ExecuteAsync(@"
    UPDATE API_SETTINGS 
    SET ACCESS_TOKEN = @newAcc, 
        REFRESH_TOKEN = @newRef, 
        LAST_UPDATED_UTC = GETUTCDATE() 
    WHERE API_ID = @id",
     new
     {
         newAcc = tokens.access_token,
         newRef = tokens.refresh_token,
         id = apiSetting.API_ID
     });
                return true;
            }
            return false;
        }
        private async Task<string> GetTokenFromDb(SqlConnection conn,int apiId)
        {
            return await conn.QueryFirstOrDefaultAsync<string>(
         "SELECT ACCESS_TOKEN FROM API_SETTINGS WHERE API_ID = @id",
        new { id = apiId });
        }
        private async Task<HttpResponseMessage> SendRequestWithToken(string symbol, string token)
        {
            var request = new HttpRequestMessage(HttpMethod.Get, $"https://api.schwab.com/marketdata/v1/chains?symbol={symbol}&fields=greeks");
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
            return await _httpClient.SendAsync(request);
        }
    }
}