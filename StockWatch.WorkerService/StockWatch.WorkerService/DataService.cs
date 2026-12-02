using Dapper;
using Microsoft.Data.SqlClient;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Logging;
using StockWatch.Shared.Models;
using System;
using System.Collections.Generic;
using System.Data;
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

        // Token operations always use SqlConnectionString (PROD).
        // If DevSqlConnectionString is configured, data writes are mirrored there too.
        private string ProdConnStr => _config.GetValue<string>("Config:SqlConnectionString");

        public DataService(ILogger<DataService> logger, IHttpClientFactory httpClientFactory, IConfiguration config, IPushNotificationService pushService)
        {
            _logger = logger;
            _httpClient = httpClientFactory.CreateClient();
            _config = config;
            _pushService = pushService;
        }

        private SqlConnection OpenProdConnection() => new SqlConnection(ProdConnStr);

        private async Task<List<TosAcctSettings>> GetAllTokens()
        {
            // Always read tokens from PROD
            using var prodConn = OpenProdConnection();
            return (await prodConn.QueryAsync<TosAcctSettings>(@"
                SELECT 
                    ACC_ID as AccId,
                    ACCT_DESCRIPTION as AcctDescription,
                    USER_ID as UserId,
                    SCHWAB_CLIENT_ID as SchwabClientId,
                    SCHWAB_CLIENT_SECRET as SchwabClientSecret,
                    ACCESS_TOKEN as AccessToken,
                    REFRESH_TOKEN as RefreshToken,
                    REDIRECT_URL as RedirectUrl,
                    LAST_UPDATED_UTC as LastUpdatedUtc
                FROM TOS_ACCT_SETTINGS 
                WHERE ACCESS_TOKEN IS NOT NULL"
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
                    _tokenIndex++;

                    string currentSymbol = config.TICKER.Trim().ToUpper();
                    try
                    {
                        _logger.LogInformation($">>> Fetching: {currentSymbol}");
                        var response = await SendRequestWithToken(currentSymbol, currentApi.AccessToken);

                        // 401 — refresh token, always using PROD connection
                        if (response.StatusCode == HttpStatusCode.Unauthorized)
                        {
                            _logger.LogWarning("Access token expired, attempting refresh...");
                            using var prodConn = OpenProdConnection();
                            bool refreshed = await ManualRefreshToken(prodConn, currentApi);
                            if (refreshed)
                            {
                                currentApi.AccessToken = await GetTokenFromDb(prodConn, currentApi.AccId);
                                response = await SendRequestWithToken(currentSymbol, currentApi.AccessToken);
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

                    await Task.Delay(5000, ct);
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

            // 1. Write to primary DB, get back large-movement contracts
            List<(string Symbol, int VolChange, DateTime ExpirationDate)> bigMovements = new();
            using var trans = conn.BeginTransaction();
            try
            {
                bigMovements.AddRange(await SaveMapToDb(data.callExpDateMap, rootSymbol, conn, trans, threshold, underlyingPrice, tickerConfig));
                bigMovements.AddRange(await SaveMapToDb(data.putExpDateMap, rootSymbol, conn, trans, threshold, underlyingPrice, tickerConfig));
                await trans.CommitAsync();
            }
            catch (Exception ex)
            {
                await trans.RollbackAsync();
                _logger.LogError($"DB write failed ({rootSymbol}): {ex.Message}");
                await _pushService.SendAsync("SYSTEM", $"DB write failed ({rootSymbol}): {ex.Message}");
                return;
            }

            // 2. Recommendation logic — only triggered by actual big movements this cycle
            if (bigMovements.Any())
            {
                await ProcessRecommendations(data, rootSymbol, bigMovements, conn, underlyingPrice);
            }

            // 3. Mirror to DEV if DevSqlConnectionString is configured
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

        // For each big movement detected this cycle, scan the full option chain
        // for cheap long-dated contracts near that expiration and upsert into RECOMMENDED_OPTIONS.
        private async Task ProcessRecommendations(
            OptionChainResponse data,
            string rootSymbol,
            List<(string Symbol, int VolChange, DateTime ExpirationDate)> bigMovements,
            SqlConnection conn,
            double underlyingPrice)
        {
            // Get the distinct expiration dates that had big movements
            var triggerDates = bigMovements
                .Select(m => m.ExpirationDate.Date)
                .Distinct()
                .ToList();

            // Flatten all contracts from this cycle's full option chain
            var allContracts = data.callExpDateMap
                .Concat(data.putExpDateMap)
                .SelectMany(dateEntry => dateEntry.Value
                    .SelectMany(strikeEntry => strikeEntry.Value
                        .Select(c => new
                        {
                            Contract = c,
                            ExpirationDateStr = dateEntry.Key.Split(':')[0]
                        })))
                .Where(x => DateTime.TryParse(x.ExpirationDateStr, out _))
                .Select(x => new
                {
                    x.Contract,
                    ExpirationDate = DateTime.Parse(x.ExpirationDateStr)
                })
                .ToList();

            foreach (var trigger in triggerDates)
            {
                // Find the big movement contract symbol for this date
                var relatedSymbol = bigMovements
                    .First(m => m.ExpirationDate.Date == trigger).Symbol;

                // Find cheap long-dated contracts near this trigger date
                var candidates = allContracts
                    .Where(x =>
                        Math.Abs((x.ExpirationDate.Date - trigger).TotalDays) <= 7
                        && (x.Contract.bid + x.Contract.ask) / 2m < 100m
                        && x.Contract.delta > 0.3m
                        && x.ExpirationDate > DateTime.UtcNow.Date.AddMonths(9)
                        && x.ExpirationDate < DateTime.UtcNow.Date.AddMonths(12))
                    .ToList();

                if (!candidates.Any()) continue;

                _logger.LogInformation($"[REC] {rootSymbol} trigger {trigger:yyyy-MM-dd}: {candidates.Count} recommendation candidates found.");

                foreach (var candidate in candidates)
                {
                    var c = candidate.Contract;
                    try
                    {
                        await conn.ExecuteAsync(@"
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
                                    UNDERLYING_PRICE = @up,
                                    RELATED_OPTION_SYMBOL = @related,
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
                                    @sp, 0, @pc,
                                    @up, @expDate,
                                    @related, GETUTCDATE()
                                );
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
                                pc = c.putCall,
                                up = underlyingPrice,
                                expDate = candidate.ExpirationDate,
                                related = relatedSymbol
                            });
                    }
                    catch (Exception ex)
                    {
                        _logger.LogWarning($"[REC] Failed to upsert recommendation {c.symbol}: {ex.Message}");
                    }
                }
            }
        }

        private async Task<List<(string Symbol, int VolChange, DateTime ExpirationDate)>> SaveMapToDb(
            Dictionary<string, Dictionary<string, List<OptionContract>>> map,
            string rootSymbol, SqlConnection conn, SqlTransaction trans,
            int threshold, double underlyingPrice, TickerConfig tickerConfig)
        {
            if (map == null) return new();

            var allContracts = map.SelectMany(d => d.Value.SelectMany(s => s.Value)).ToList();
            if (!allContracts.Any()) return new();

            var dt = new DataTable();
            dt.Columns.Add("os", typeof(string)); dt.Columns.Add("us", typeof(string));
            dt.Columns.Add("pc", typeof(string)); dt.Columns.Add("sp", typeof(decimal));
            dt.Columns.Add("vol", typeof(int));   dt.Columns.Add("oi", typeof(int));
            dt.Columns.Add("b", typeof(decimal)); dt.Columns.Add("a", typeof(decimal));
            dt.Columns.Add("lp", typeof(decimal));dt.Columns.Add("volat", typeof(decimal));
            dt.Columns.Add("d", typeof(decimal)); dt.Columns.Add("g", typeof(decimal));
            dt.Columns.Add("t", typeof(decimal)); dt.Columns.Add("v", typeof(decimal));
            dt.Columns.Add("rho", typeof(decimal));dt.Columns.Add("itm", typeof(bool));

            foreach (var c in allContracts)
            {
                dt.Rows.Add(c.symbol, rootSymbol, c.putCall, c.strikePrice, c.totalVolume, c.openInterest,
                            c.bid, c.ask, c.last, c.volatility, c.delta, c.gamma, c.theta, c.vega, c.rho, c.inTheMoney);
            }

            var sql = @"
        DECLARE @InputData TABLE (os VARCHAR(50), us VARCHAR(20), pc VARCHAR(10), sp DECIMAL(18,2), vol INT, oi INT, b DECIMAL(19,4), a DECIMAL(19,4), lp DECIMAL(19,4), volat DECIMAL(19,6), d DECIMAL(19,6), g DECIMAL(19,6), t DECIMAL(19,6), v DECIMAL(19,6), rho DECIMAL(19,6), itm BIT);
        INSERT INTO @InputData SELECT * FROM @tvp;

        DECLARE @OutputChanges TABLE (os VARCHAR(50), Change INT);

        UPDATE t WITH (ROWLOCK)
        SET 
            VOLUME_CHANGE = s.vol - ISNULL(t.TOTAL_VOLUME, 0),
            PREVIOUS_VOLUME = t.TOTAL_VOLUME,
            TOTAL_VOLUME = s.vol,
            OPEN_INTEREST = s.oi,
            BID = s.b, ASK = s.a, LAST_PRICE = s.lp,
            VOLATILITY = s.volat, DELTA = s.d, GAMMA = s.g,
            THETA = s.t, VEGA = s.v, RHO = s.rho,
            IN_THE_MONEY = CASE WHEN s.itm = 1 THEN 1 ELSE 0 END,
            LAST_UPDATED_UTC = GETUTCDATE()
        OUTPUT inserted.OPTION_SYMBOL, inserted.VOLUME_CHANGE INTO @OutputChanges
        FROM OPTION_CONTRACTS t
        INNER JOIN @InputData s ON t.OPTION_SYMBOL = s.os;

        INSERT INTO OPTION_CONTRACTS (
            OPTION_SYMBOL, UNDERLYING_SYMBOL, PUT_CALL, STRIKE_PRICE, 
            TOTAL_VOLUME, PREVIOUS_VOLUME, VOLUME_CHANGE, OPEN_INTEREST, 
            BID, ASK, LAST_PRICE, VOLATILITY, DELTA, GAMMA, THETA, VEGA, RHO, 
            IN_THE_MONEY, LAST_UPDATED_UTC
        )
        SELECT os, us, pc, sp, vol, 0, 0, oi, b, a, lp, volat, d, g, t, v, rho, CASE WHEN itm = 1 THEN 1 ELSE 0 END, GETUTCDATE()
        FROM @InputData s
        WHERE NOT EXISTS (SELECT 1 FROM OPTION_CONTRACTS t WHERE t.OPTION_SYMBOL = s.os);

        INSERT INTO WATCHED_OPTION_SYMBOL (OPTION_SYMBOL, ADDED_DATE_UTC)
        SELECT DISTINCT s.os, GETUTCDATE()
        FROM @InputData s
        JOIN @OutputChanges o ON s.os = o.os
        WHERE o.Change > 0 
          AND (CAST(o.Change AS DECIMAL(18,2)) * (s.b + s.a) / 2.0 * 100.0) >= CAST(@threshold AS DECIMAL(18,2))
          AND NOT EXISTS (SELECT 1 FROM WATCHED_OPTION_SYMBOL w WHERE w.OPTION_SYMBOL = s.os);

        INSERT INTO OPTION_CONTRACTS_HISTORY (
            OPTION_SYMBOL, UNDERLYING_SYMBOL, STRIKE_PRICE, BID, ASK, LAST_PRICE, 
            TOTAL_VOLUME, VOLUME_CHANGE, OPEN_INTEREST, VOLATILITY, DELTA, 
            PUT_CALL, UNDERLYING_PRICE, CREATE_DATETIME_UTC
        )
        SELECT s.os, s.us, s.sp, s.b, s.a, s.lp, s.vol, ISNULL(o.Change, 0), s.oi, s.volat, s.d, s.pc, @up, GETUTCDATE()
        FROM @InputData s
        LEFT JOIN @OutputChanges o ON s.os = o.os
        WHERE EXISTS (SELECT 1 FROM WATCHED_OPTION_SYMBOL w WHERE w.OPTION_SYMBOL = s.os);

        SELECT os AS Symbol, Change AS VolChange FROM @OutputChanges WHERE Change > 0;";

            var results = (await conn.QueryAsync<(string Symbol, int VolChange)>(sql,
                new { tvp = dt.AsTableValuedParameter("dbo.OptionUpdateType"), threshold, up = (decimal)underlyingPrice },
                trans)).ToDictionary(x => x.Symbol, x => x.VolChange);

            // Push alerts for large movements
            var pushTasks = new List<Task>();
            var bigMovements = new List<(string Symbol, int VolChange, DateTime ExpirationDate)>();

            foreach (var dateEntry in map)
            {
                var expirationDateStr = dateEntry.Key.Split(':')[0];
                DateTime.TryParse(expirationDateStr, out var expirationDate);

                foreach (var strikeEntry in dateEntry.Value)
                {
                    foreach (var c in strikeEntry.Value)
                    {
                        if (results.TryGetValue(c.symbol, out int vChange))
                        {
                            decimal dollarChangeDecimal = vChange * (c.bid + c.ask) / 2m * 100m;
                            double dollarChange = (double)dollarChangeDecimal;
                            if (dollarChange >= (double)threshold)
                            {
                                pushTasks.Add(SendAlert(c, vChange, dollarChange, rootSymbol, underlyingPrice, tickerConfig));
                                // Record this as a big movement trigger for recommendation logic
                                if (expirationDate != default)
                                    bigMovements.Add((c.symbol, vChange, expirationDate));
                            }
                        }
                    }
                }
            }

            await Task.WhenAll(pushTasks);
            return bigMovements;
        }

        private async Task SendAlert(OptionContract c, int volumeChange, double dollarChange, string rootSymbol, double underlyingPrice, TickerConfig tickerConfig)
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
        }

        private async Task<bool> ManualRefreshToken(SqlConnection conn, TosAcctSettings apiSetting)
        {
            var clientId = apiSetting.SchwabClientId;
            var clientSecret = apiSetting.SchwabClientSecret;

            var refreshToken = await conn.QueryFirstOrDefaultAsync<string>(
                "SELECT REFRESH_TOKEN FROM TOS_ACCT_SETTINGS WHERE ACC_ID = @id",
                new { id = apiSetting.AccId });

            if (string.IsNullOrEmpty(refreshToken)) return false;

            var authInfo = Convert.ToBase64String(Encoding.UTF8.GetBytes($"{clientId}:{clientSecret}"));
            var request = new HttpRequestMessage(HttpMethod.Post, "https://api.schwab.com/v1/oauth/token");
            request.Headers.Authorization = new AuthenticationHeaderValue("Basic", authInfo);
            request.Content = new FormUrlEncodedContent(new Dictionary<string, string>
            {
                { "grant_type", "refresh_token" },
                { "refresh_token", refreshToken }
            });

            var response = await _httpClient.SendAsync(request);
            if (response.IsSuccessStatusCode)
            {
                var tokens = await response.Content.ReadFromJsonAsync<SchwabTokenResponse>();
                await conn.ExecuteAsync(@"
                    UPDATE TOS_ACCT_SETTINGS 
                    SET ACCESS_TOKEN = @newAcc, 
                        REFRESH_TOKEN = @newRef, 
                        LAST_UPDATED_UTC = GETUTCDATE() 
                    WHERE ACC_ID = @id",
                    new { newAcc = tokens.access_token, newRef = tokens.refresh_token, id = apiSetting.AccId });
                _logger.LogInformation("Token refreshed successfully.");
                return true;
            }
            else
            {
                var errorBody = await response.Content.ReadAsStringAsync();
                _logger.LogError($"Token refresh failed: {response.StatusCode} — {errorBody}");
                return false;
            }
        }

        private async Task<string> GetTokenFromDb(SqlConnection conn, int apiId)
        {
            return await conn.QueryFirstOrDefaultAsync<string>(
                "SELECT ACCESS_TOKEN FROM TOS_ACCT_SETTINGS WHERE ACC_ID = @id",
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
