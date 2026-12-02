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

namespace StockWatch.WorkerService.Services
{
    public class DataService
    {
        private readonly ILogger<DataService> _logger;
        private readonly HttpClient _httpClient;
        private readonly IConfiguration _config;
        private readonly IPushNotificationService _pushService;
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

        private async Task<List<ApiSetting>> GetAllTokens()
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
                var apiPool = await GetAllTokens();
                if (!apiPool.Any())
                {
                    await _pushService.SendAsync("SYSTEM", "ERROR: API Token pool is empty.");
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
                        _logger.LogInformation($">>> Fetching: {currentSymbol}");
                        var response = await SendRequestWithToken(currentSymbol, currentApi.ACCESS_TOKEN);

                        // 401 — refresh token, always using PROD connection
                        if (response.StatusCode == HttpStatusCode.Unauthorized)
                        {
                            _logger.LogWarning("Access token expired, attempting refresh...");
                            using var prodConn = OpenProdConnection();
                            bool refreshed = await ManualRefreshToken(prodConn, apiPool[_tokenIndex % apiPool.Count]);
                            if (refreshed)
                            {
                                currentApi.ACCESS_TOKEN = await GetTokenFromDb(prodConn, apiPool[_tokenIndex % apiPool.Count].API_ID);
                                response = await SendRequestWithToken(currentSymbol, currentApi.ACCESS_TOKEN);
                            }
                            else
                            {
                                _logger.LogError("Token refresh failed. Skipping this cycle.");
                                await _pushService.SendAsync("SYSTEM", "Token refresh failed. Please re-authorize via OAuth Management.");
                                return;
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
                            _logger.LogError($"{currentSymbol} API error: {response.StatusCode}");
                            await _pushService.SendAsync("SYSTEM", $"{currentSymbol} API error: {response.StatusCode}");
                        }
                    }
                    catch (Exception ex)
                    {
                        _logger.LogError($"{currentSymbol} exception: {ex.Message}");
                        await _pushService.SendAsync("SYSTEM", $"{currentSymbol} exception: {ex.Message}");
                    }

                    await Task.Delay(10000, ct);
                }
            }
            catch (Exception ex)
            {
                _logger.LogError($"[FATAL] Cycle failed: {ex.Message}");
                await _pushService.SendAsync("SYSTEM", $"Worker cycle failed: {ex.Message}");
            }
        }

        private async Task ProcessAndSave(OptionChainResponse data, string rootSymbol, SqlConnection conn, TickerConfig tickerConfig)
        {
            int threshold = _config.GetValue<int>("Config:VolumeThreshold", 500);
            double underlyingPrice = data.underlyingPrice;

            // 1. Write to primary DB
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
                _logger.LogError($"DB write failed ({rootSymbol}): {ex.Message}");
                await _pushService.SendAsync("SYSTEM", $"DB write failed ({rootSymbol}): {ex.Message}");
                return;
            }

            // 2. Mirror to DEV if DevSqlConnectionString is configured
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
                        // 1. MERGE into OPTION_CONTRACTS and get volume change
                        var volumeChange = await conn.QueryFirstOrDefaultAsync<int?>(@"
                    DECLARE @OutputTable TABLE (Change INT);
                    MERGE INTO OPTION_CONTRACTS AS target
                    USING (SELECT @os AS os) AS source ON (target.OPTION_SYMBOL = source.os)
                    WHEN MATCHED THEN
                        UPDATE SET 
                            VOLUME_CHANGE = @vol - ISNULL(target.TOTAL_VOLUME, 0),
                            PREVIOUS_VOLUME = target.TOTAL_VOLUME,
                            TOTAL_VOLUME = @vol, 
                            OPEN_INTEREST = @oi,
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
                                lp = c.last,
                                volat = c.volatility,
                                d = c.delta,
                                g = c.gamma,
                                t = c.theta,
                                v = c.vega,
                                rho = c.rho,
                                itm = c.inTheMoney ? 1 : 0
                            }, trans);

                        var actualVolumeChange = volumeChange ?? 0;
                        var dollarChange = actualVolumeChange * (c.bid + c.ask) / 2 * 100;

                        // 2. Alert if large movement detected
                        if (dollarChange >= threshold && actualVolumeChange > 0)
                        {
                            string formattedDollar = dollarChange switch
                            {
                                >= 1_000_000_000 => $"${dollarChange / 1_000_000_000:F2}B",
                                >= 1_000_000     => $"${dollarChange / 1_000_000:F2}M",
                                >= 1_000         => $"${dollarChange / 1_000:F1}K",
                                _                => $"${dollarChange:F0}"
                            };

                            string alertMsg = $"🚀 *OPTION MOVEMENT DETECTED*\n" +
                                             $"------------------\n" +
                                             $"Option Symbol: `{c.symbol}`\n" +
                                             $"Type: `{c.putCall}`\n" +
                                             $"Strike Price: `{c.strikePrice}`\n" +
                                             $"Spot Price: `{underlyingPrice:F2}`\n" +
                                             $"Amount: *{formattedDollar}*\n" +
                                             $"Volume: {volumeChange:N0}\n" +
                                             $"Open Interest: {c.openInterest:N0}\n" +
                                             $"Delta: {c.delta} | Traded Price: {c.last}\n" +
                                             $"Eastern Time: {TimeZoneInfo.ConvertTimeFromUtc(DateTime.UtcNow, TimeZoneInfo.FindSystemTimeZoneById("Eastern Standard Time")):HH:mm:ss}";

                            await _pushService.SendAsync(rootSymbol, alertMsg, tickerConfig);

                            // Promote to WATCHED_OPTION_SYMBOL
                            await conn.ExecuteAsync(@"
                                IF NOT EXISTS (SELECT 1 FROM WATCHED_OPTION_SYMBOL WHERE [OPTION_SYMBOL] = @os)
                                BEGIN
                                    INSERT INTO WATCHED_OPTION_SYMBOL (OPTION_SYMBOL, ADDED_DATE_UTC) 
                                    VALUES (@os, GETUTCDATE());
                                END",
                                new { os = c.symbol }, trans);
                        }

                        // 3. Upsert OPTION_EXPIRATION_MAP for watched symbols
                        await conn.ExecuteAsync(@"
                            IF EXISTS (SELECT 1 FROM WATCHED_OPTION_SYMBOL WHERE OPTION_SYMBOL = @os)
                            AND NOT EXISTS (SELECT 1 FROM OPTION_EXPIRATION_MAP WHERE OPTION_SYMBOL = @os)
                            BEGIN
                                INSERT INTO OPTION_EXPIRATION_MAP (OPTION_SYMBOL, EXPIRATION_DATE) 
                                VALUES (@os, @ed);
                            END",
                            new { os = c.symbol, ed = dateEntry.Key.Split(':')[0] }, trans);

                        // 4. Save to history for watched symbols
                        await conn.ExecuteAsync(@"
                            INSERT INTO OPTION_CONTRACTS_HISTORY (
                                OPTION_SYMBOL, UNDERLYING_SYMBOL, STRIKE_PRICE, 
                                BID, ASK, LAST_PRICE, TOTAL_VOLUME, 
                                VOLUME_CHANGE, OPEN_INTEREST, VOLATILITY, DELTA, 
                                PUT_CALL, UNDERLYING_PRICE, CREATE_DATETIME_UTC
                            )
                            SELECT @os, @us, @sp, @b, @a, @lp, @vol, @vChange, @oi, @volat, @d, @pc, @up, GETUTCDATE()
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

                        // 5. Recommendation logic
                        var midPrice = (c.bid + c.ask) / 2m;
                        var expirationDateStr = dateEntry.Key.Split(':')[0];
                        if (DateTime.TryParse(expirationDateStr, out var expirationDate)
                            && midPrice < 100m
                            && c.delta > 0.3m
                            && expirationDate > DateTime.UtcNow.Date.AddMonths(9))
                        {
                            await conn.ExecuteAsync(@"
                                DECLARE @RelatedSymbol VARCHAR(50);
                                SELECT TOP 1 @RelatedSymbol = wos.OPTION_SYMBOL
                                FROM WATCHED_OPTION_SYMBOL wos
                                INNER JOIN OPTION_EXPIRATION_MAP oem ON oem.OPTION_SYMBOL = wos.OPTION_SYMBOL
                                WHERE LEFT(wos.OPTION_SYMBOL, LEN(@us)) = @us
                                  AND ABS(DATEDIFF(DAY, oem.EXPIRATION_DATE, @expDate)) <= 7
                                ORDER BY ABS(DATEDIFF(DAY, oem.EXPIRATION_DATE, @expDate));

                                IF @RelatedSymbol IS NOT NULL
                                BEGIN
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

            // Fall back to TOS_ACCT_SETTINGS if not in config
            if (string.IsNullOrEmpty(clientId) || string.IsNullOrEmpty(clientSecret))
            {
                var tos = await conn.QueryFirstOrDefaultAsync(
                    "SELECT TOP 1 SCHWAB_CLIENT_ID AS ClientId, SCHWAB_CLIENT_SECRET AS ClientSecret FROM TOS_ACCT_SETTINGS");
                clientId = (string)tos?.ClientId;
                clientSecret = (string)tos?.ClientSecret;
                _logger.LogInformation($"Loaded credentials from TOS_ACCT_SETTINGS: ClientId={(string.IsNullOrEmpty(clientId) ? "EMPTY" : clientId[..Math.Min(8, clientId.Length)] + "...")}");
            }

            if (string.IsNullOrEmpty(clientId) || string.IsNullOrEmpty(clientSecret))
            {
                _logger.LogError("Schwab Client ID or Secret not found in config or database.");
                return false;
            }

            var refreshToken = await conn.QueryFirstOrDefaultAsync<string>(
                "SELECT [REFRESH_TOKEN] FROM API_SETTINGS WHERE API_ID = @id",
                new { id = apiSetting.API_ID });

            if (string.IsNullOrEmpty(refreshToken))
            {
                _logger.LogError($"Refresh token not found for API_ID={apiSetting.API_ID}.");
                return false;
            }

            _logger.LogInformation($"Attempting token refresh for API_ID={apiSetting.API_ID}, ClientId={clientId[..Math.Min(8, clientId.Length)]}...");

            var authInfo = Convert.ToBase64String(Encoding.UTF8.GetBytes($"{clientId}:{clientSecret}"));
            var request = new HttpRequestMessage(HttpMethod.Post, "https://api.schwab.com/v1/oauth/token");
            request.Headers.Authorization = new AuthenticationHeaderValue("Basic", authInfo);
            request.Headers.Add("Accept-Encoding", "identity");
            request.Content = new FormUrlEncodedContent(new Dictionary<string, string>
            {
                { "grant_type", "refresh_token" },
                { "refresh_token", refreshToken }
            });

            _logger.LogInformation($"Refresh token (first 20 chars): {refreshToken[..Math.Min(20, refreshToken.Length)]}...");

            var response = await _httpClient.SendAsync(request, HttpCompletionOption.ResponseContentRead);
            if (response.IsSuccessStatusCode)
            {
                var tokens = await response.Content.ReadFromJsonAsync<SchwabTokenResponse>();
                await conn.ExecuteAsync(@"
                    UPDATE API_SETTINGS 
                    SET ACCESS_TOKEN = @newAcc, 
                        REFRESH_TOKEN = @newRef, 
                        LAST_UPDATED_UTC = GETUTCDATE() 
                    WHERE API_ID = @id",
                    new { newAcc = tokens.access_token, newRef = tokens.refresh_token, id = apiSetting.API_ID });
                _logger.LogInformation("Token refreshed successfully.");
                return true;
            }
            else
            {
                // Manually decompress in case HttpClient has automatic decompression enabled
                string errorBody;
                try
                {
                    var bytes = await response.Content.ReadAsByteArrayAsync();
                    errorBody = Encoding.UTF8.GetString(bytes);
                    if (errorBody.Any(c => c < 32 && c != '\n' && c != '\r' && c != '\t'))
                    {
                        // Still garbled — try GZip decompress
                        using var ms = new System.IO.MemoryStream(bytes);
                        using var gz = new System.IO.Compression.GZipStream(ms, System.IO.Compression.CompressionMode.Decompress);
                        using var reader = new System.IO.StreamReader(gz, Encoding.UTF8);
                        errorBody = await reader.ReadToEndAsync();
                    }
                }
                catch
                {
                    errorBody = "(could not decode response body)";
                }
                _logger.LogError($"Token refresh failed: {response.StatusCode} — {errorBody}");
                return false;
            }
        }

        private async Task<string> GetTokenFromDb(SqlConnection conn, int apiId)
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
