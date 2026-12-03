using Dapper;
using Microsoft.Data.SqlClient;
using StockWatch.Shared.Models;
using System.Diagnostics;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Web;

namespace StockWatch.Dashboard.Services
{
    public class PortfolioService
    {
        private readonly string _connectionString;

        public PortfolioService(IConfiguration config)
        {
            _connectionString = config.GetConnectionString("DefaultConnection")!;
        }


        // Get list for a specific user
        public async Task<List<MyOptionSymbol>> GetMyOptionsAsync(int userId)
        {
            using var conn = new SqlConnection(_connectionString);
            return (await conn.QueryAsync<MyOptionSymbol>(
                "SELECT USER_ID AS UserId, OPTION_SYMBOL AS OptionSymbol, TARGET_MARGIN AS TargetMargin, DATE_ADDED_UTC AS DateAddedUtc FROM [MY_TRADED_OPTION_SYMBOS] WHERE USER_ID = @UserId ORDER BY DATE_ADDED_UTC DESC",
                new { UserId = userId })).ToList();
        }

        // Add new record
        public async Task AddMyOptionAsync(MyOptionSymbol item)
        {
            using var conn = new SqlConnection(_connectionString);

            item.InputOs = item.OptionSymbol;
            item.OptionSymbol = StandardOptionSymbol(item.OptionSymbol);

            var sql = @"IF NOT EXISTS (SELECT 1 FROM [MY_TRADED_OPTION_SYMBOS] WHERE USER_ID=@UserId AND OPTION_SYMBOL=@OptionSymbol)
                INSERT INTO [MY_TRADED_OPTION_SYMBOS] (USER_ID, OPTION_SYMBOL, TARGET_MARGIN, DATE_ADDED_UTC, INPUT_OS) 
                VALUES (@UserId, @OptionSymbol, @TargetMargin, @DateAddedUtc,@inputOS)";
            await conn.ExecuteAsync(sql, item);

            // Add to watched symbols if not exists
            var watchSql = @"IF NOT EXISTS (SELECT 1 FROM [WATCHED_OPTION_SYMBOL] WHERE OPTION_SYMBOL = @OptionSymbol)
                            INSERT INTO [WATCHED_OPTION_SYMBOL] (OPTION_SYMBOL, ADDED_DATE_UTC) VALUES (@OptionSymbol, @DateAddedUtc)";
            await conn.ExecuteAsync(watchSql, new { OptionSymbol = item.OptionSymbol, DateAddedUtc = DateTime.UtcNow });

        }

        // Delete record
        public async Task DeleteMyOptionAsync(int userId, string symbol)
        {
            using var conn = new SqlConnection(_connectionString);
            await conn.ExecuteAsync("DELETE FROM [MY_TRADED_OPTION_SYMBOS] WHERE USER_ID=@UserId AND OPTION_SYMBOL=@OptionSymbol",
                new { UserId = userId, OptionSymbol = symbol });
        }

        // 录入新交易
        public async Task AddTransactionAsync(MyTransaction trans)
        {
            using var conn = new SqlConnection(_connectionString);

            // Standardize the option symbol
            trans.InputOs = trans.OptionSymbol;
            trans.OptionSymbol = StandardOptionSymbol(trans.OptionSymbol);

            var sql = @"INSERT INTO [MY_TRANSACTIONS] (USER_ID, OPTION_SYMBOL, INPUT_OS, ACTION, PRICE, QTY, COMMISSION, TRANSACTION_DATE_UTC)
                        VALUES (@UserId, @OptionSymbol, @InputOs, @Action, @Price, @Qty, @Commission, @TransactionDateUtc)";
            await conn.ExecuteAsync(sql, trans);

            // Add to watched symbols if not exists
            var watchSql = @"IF NOT EXISTS (SELECT 1 FROM [WATCHED_OPTION_SYMBOL] WHERE OPTION_SYMBOL = @Symbol)
                            INSERT INTO [WATCHED_OPTION_SYMBOL] (OPTION_SYMBOL, ADDED_DATE_UTC) VALUES (@Symbol, @AddedDate)";
            await conn.ExecuteAsync(watchSql, new { Symbol = trans.OptionSymbol, AddedDate = DateTime.UtcNow });

            // Add to MY_TRADED_OPTION_SYMBOS if not exists
            var tradedSql = @"IF NOT EXISTS (SELECT 1 FROM [MY_TRADED_OPTION_SYMBOS] WHERE USER_ID = @UserId AND OPTION_SYMBOL = @Symbol)
                             INSERT INTO [MY_TRADED_OPTION_SYMBOS] (USER_ID, OPTION_SYMBOL, DATE_ADDED_UTC) VALUES (@UserId, @Symbol, @AddedDate)";
            await conn.ExecuteAsync(tradedSql, new { UserId = trans.UserId, Symbol = trans.OptionSymbol, AddedDate = DateTime.UtcNow });
        }

        // Get transactions for a specific user
        public async Task<List<MyTransaction>> GetTransactionsAsync(int userId)
        {
            using var conn = new SqlConnection(_connectionString);
            return (await conn.QueryAsync<MyTransaction>(
                "SELECT [TRANSACTION_ID] AS TransId, USER_ID AS UserId, OPTION_SYMBOL AS OptionSymbol, INPUT_OS AS InputOs, ACTION, PRICE, QTY, COMMISSION, dbo.ConvertUtcToEastern(TRANSACTION_DATE_UTC) AS TransactionDateUtc FROM [MY_TRANSACTIONS] WHERE USER_ID = @UserId ORDER BY TRANSACTION_DATE_UTC DESC",
                new { UserId = userId })).ToList();
        }

        // Update transaction
        public async Task UpdateTransactionAsync(MyTransaction trans)
        {
            using var conn = new SqlConnection(_connectionString);
            trans.InputOs = trans.OptionSymbol;
            trans.OptionSymbol = StandardOptionSymbol(trans.OptionSymbol);

            var sql = @"UPDATE [MY_TRANSACTIONS] SET OPTION_SYMBOL = @OptionSymbol, INPUT_OS = @InputOs, ACTION = @Action, 
                        PRICE = @Price, QTY = @Qty, COMMISSION = @Commission WHERE TRANSACTION_ID = @TransId";
            await conn.ExecuteAsync(sql, trans);
        }

        // Delete transaction
        public async Task DeleteTransactionAsync(int transId)
        {
            using var conn = new SqlConnection(_connectionString);
            await conn.ExecuteAsync("DELETE FROM [MY_TRANSACTIONS] WHERE TRANSACTION_ID = @TransId", new { TransId = transId });
        }

        // Validate user login
        public async Task<User?> ValidateUserAsync(string username, string password)
        {
            using var conn = new SqlConnection(_connectionString);
            return await conn.QueryFirstOrDefaultAsync<User>(
                "SELECT USER_ID AS UserId, USERNAME AS Username, DISPLAY_NAME AS DisplayName FROM [USERS] WHERE USERNAME = @Username AND PASSWORD = @Password",
                new { Username = username, Password = password });
        }

        // Get watched option symbols
        public async Task<List<string>> GetWatchedSymbolsAsync()
        {
            using var conn = new SqlConnection(_connectionString);
            return (await conn.QueryAsync<string>(
                "SELECT DISTINCT [OPTION_SYMBOL] FROM [WATCHED_OPTION_SYMBOL]")).ToList();
        }

        //Convert the entered os into official ones
        public static string StandardOptionSymbol(string uiInput)
        {
            if (string.IsNullOrWhiteSpace(uiInput)) return string.Empty;

            // If already a standard TOS symbol (e.g. "AMD 260618C00300000"), return as-is
            if (Regex.IsMatch(uiInput.Trim(), @"^[A-Za-z]+\s*\d{6}[CP]\d{8}$"))
                return uiInput;


            // 1. 去掉前导的点号并转大写
            string clean = uiInput.TrimStart('.').Trim().ToUpper();

            // 2. 找到第一个数字的位置 (Ticker 的结束位置)
            int firstDigitIndex = -1;
            for (int i = 0; i < clean.Length; i++)
            {
                if (char.IsDigit(clean[i]))
                {
                    firstDigitIndex = i;
                    break;
                }
            }
            if (firstDigitIndex == -1) return clean;

            // 3. 提取 Ticker (例如 "AMD")
            string ticker = clean.Substring(0, firstDigitIndex);

            // 4. 提取日期 (YYMMDD) - 固定 6 位
            string remaining = clean.Substring(firstDigitIndex);
            if (remaining.Length < 7) return clean; // 长度不足以包含日期和类型
            string datePart = remaining.Substring(0, 6);

            // 5. 提取类型 (C 或 P) 并获取其后的行权价数字
            char type = remaining.Contains('C') ? 'C' : 'P';
            string strikeRaw = remaining.Substring(remaining.IndexOf(type) + 1);

            // 6. 格式化行权价 (关键步骤)
            // 把 "300" 转为 300000，然后左补零到 8 位 -> "00300000"
            if (!double.TryParse(strikeRaw, out double strikeValue)) return clean;
            string strikeFormatted = ((long)(strikeValue * 1000)).ToString().PadLeft(8, '0');

            // 7. 拼接成 OCC 标准格式 (21位)
            // Ticker(6位，右补空格) + 日期(6位) + 类型(1位) + 行权价(8位)
            string apiSymbol = ticker.PadRight(6, ' ') + datePart + type + strikeFormatted;

            return apiSymbol;
        }


        //A function to update the API Tokens
        public async Task<(bool Success, string ErrorMessage)> RetrieveTOSTokenAsync(string urlInput, TosAcctSettings tosAcctSettings)
        {
            string clientId = tosAcctSettings.SchwabClientId;
            string clientSecret = tosAcctSettings.SchwabClientSecret;
            string redirectUri = tosAcctSettings.RedirectUrl;
            string rawUrl = urlInput.Trim();

            if (string.IsNullOrEmpty(rawUrl))
            {
                return (false, "URL is empty");
            }

            try
            {
                // 1. Extract code from URL
                Uri uri = new Uri(rawUrl);
                var queryParams = HttpUtility.ParseQueryString(uri.Query);
                string code = queryParams["code"];

                if (string.IsNullOrEmpty(code))
                {
                    return (false, "No authorization code found in URL. Please get a new authorization URL.");
                }

                // 2. Exchange code for token with Schwab
                using var client = new HttpClient();
                var authHeader = Convert.ToBase64String(Encoding.UTF8.GetBytes($"{clientId}:{clientSecret}"));
                client.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Basic", authHeader);

                var values = new Dictionary<string, string>
                {
                    { "grant_type", "authorization_code" },
                    { "code", code },
                    { "redirect_uri", redirectUri }
                };

                var response = await client.PostAsync("https://api.schwabapi.com/v1/oauth/token", new FormUrlEncodedContent(values));
                var jsonResponse = await response.Content.ReadAsStringAsync();

                if (response.IsSuccessStatusCode)
                {
                    using var doc = JsonDocument.Parse(jsonResponse);
                    var root = doc.RootElement;

                    string accessToken = root.GetProperty("access_token").GetString();
                    string refreshToken = root.GetProperty("refresh_token").GetString();

                    // Update database
                    using var conn = new SqlConnection(_connectionString);
                    var sql = @"UPDATE [TOS_ACCT_SETTINGS] 
                               SET ACCESS_TOKEN = @AccessToken, 
                                   REFRESH_TOKEN = @RefreshToken, 
                                   LAST_REFTOKEN_UPDATE_UTC = @LastUpdated 
                               WHERE ACC_ID = @AccId";

                    await conn.ExecuteAsync(sql, new
                    {
                        AccessToken = accessToken,
                        RefreshToken = refreshToken,
                        LastUpdated = DateTime.UtcNow,
                        AccId = tosAcctSettings.AccId
                    });

                    return (true, string.Empty);
                }
                else
                {
                    return (false, $"Schwab API error: {jsonResponse}");
                }
            }
            catch (UriFormatException)
            {
                return (false, "Invalid URL format. Please paste the complete URL from the browser.");
            }
            catch (HttpRequestException ex)
            {
                return (false, $"Network error: {ex.Message}");
            }
            catch (JsonException)
            {
                return (false, "Failed to parse response from Schwab API.");
            }
            catch (Exception ex)
            {
                return (false, $"Unexpected error: {ex.Message}");
            }
        }

        // Get TOS account settings for a user
        public async Task<TosAcctSettings?> GetTosAcctSettingsAsync(int userId)
        {
            using var conn = new SqlConnection(_connectionString);
            return await conn.QueryFirstOrDefaultAsync<TosAcctSettings>(
                "SELECT ACC_ID AS AccId, ACCT_DESCRIPTION AS AcctDescription, USER_ID AS UserId, SCHWAB_CLIENT_ID AS SchwabClientId, SCHWAB_CLIENT_SECRET AS SchwabClientSecret, ACCESS_TOKEN AS AccessToken, REFRESH_TOKEN AS RefreshToken, REDIRECT_URL AS RedirectUrl, LAST_REFTOKEN_UPDATE_UTC AS LastUpdatedUtc FROM [TOS_ACCT_SETTINGS] WHERE USER_ID = @UserId",
                new { UserId = userId });
        }

        // Get distinct underlying symbols from history
        public async Task<List<string>> GetUnderlyingSymbolsAsync()
        {
            using var conn = new SqlConnection(_connectionString);
            return (await conn.QueryAsync<string>(
                "SELECT DISTINCT [UNDERLYING_SYMBOL] FROM [STOCK_WATCH].[dbo].[OPTION_CONTRACTS_HISTORY] ORDER BY UNDERLYING_SYMBOL")).ToList();
        }

        // Get option contracts history for History View
        public async Task<List<OptionContractHistory>> GetOptionContractsHistoryAsync(string underlyingSymbol = "AMD", string expirationDateFilter = null)
        {
            using var conn = new SqlConnection(_connectionString);
            return (await conn.QueryAsync<OptionContractHistory>(
                "SP_GET_OPTIONHISTORY",
                new { UnderlyingSymbol = underlyingSymbol, ExpirationDateFilter = expirationDateFilter },
                commandType: System.Data.CommandType.StoredProcedure)).ToList();
        }

        // Get recommended options, optionally filtered by underlying symbol
        public async Task<List<RecommendedOption>> GetRecommendedOptionsAsync(string underlyingSymbol = null)
        {
            using var conn = new SqlConnection(_connectionString);
            var sql = @"
                SELECT
                    [ID]                    AS Id,
                    [OPTION_SYMBOL]         AS OptionSymbol,
                    [UNDERLYING_SYMBOL]     AS UnderlyingSymbol,
                    [BID],
                    [ASK],
                    [LAST_PRICE]            AS LastPrice,
                    [TOTAL_VOLUME]          AS TotalVolume,
                    [OPEN_INTEREST]         AS OpenInterest,
                    [VOLATILITY]            AS Volatility,
                    [DELTA]                 AS Delta,
                    [STRIKE_PRICE]          AS StrikePrice,
                    [VOLUME_CHANGE]         AS VolumeChange,
                    [PUT_CALL]              AS PutCall,
                    [UNDERLYING_PRICE]      AS UnderlyingPrice,
                    [EXPIRATION_DATE]       AS ExpirationDate,
                    [RELATED_OPTION_SYMBOL] AS RelatedOptionSymbol,
                    [CREATE_DATETIME_UTC]   AS CreateDateTimeUtc
                FROM [RECOMMENDED_OPTIONS]
                WHERE (@UnderlyingSymbol IS NULL OR [UNDERLYING_SYMBOL] = @UnderlyingSymbol)
                ORDER BY [CREATE_DATETIME_UTC] DESC";

            return (await conn.QueryAsync<RecommendedOption>(sql,
                new { UnderlyingSymbol = (object)underlyingSymbol ?? DBNull.Value })).ToList();
        }

        // Get whale-movement history rows that triggered this recommendation
        public async Task<List<OptionContractHistory>> GetRecommendationDetailsAsync(string optionSymbol, string underlyingSymbol)
        {
            using var conn = new SqlConnection(_connectionString);
            return (await conn.QueryAsync<OptionContractHistory>(
                "SP_GET_RECOMMENDATION_DETAILS",
                new { OptionSymbol = optionSymbol, UnderlyingSymbol = underlyingSymbol },
                commandType: System.Data.CommandType.StoredProcedure)).ToList();
        }

        // Get distinct underlying symbols from RECOMMENDED_OPTIONS
        public async Task<List<string>> GetRecommendedUnderlyingSymbolsAsync()
        {
            using var conn = new SqlConnection(_connectionString);
            return (await conn.QueryAsync<string>(
                "SELECT DISTINCT [UNDERLYING_SYMBOL] FROM [RECOMMENDED_OPTIONS] ORDER BY [UNDERLYING_SYMBOL]")).ToList();
        }

        // =====================================================================
        // Maintenance methods
        // =====================================================================

        // Get row counts per symbol for the history table
        public async Task<List<(string Symbol, int RowCount, DateTime Oldest, DateTime Newest)>> GetHistorySymbolStatsAsync()
        {
            using var conn = new SqlConnection(_connectionString);
            var rows = await conn.QueryAsync(@"
                SELECT
                    UNDERLYING_SYMBOL               AS Symbol,
                    COUNT(*)                        AS RowCount,
                    MIN(CREATE_DATETIME_UTC)        AS Oldest,
                    MAX(CREATE_DATETIME_UTC)        AS Newest
                FROM OPTION_CONTRACTS_HISTORY
                GROUP BY UNDERLYING_SYMBOL
                ORDER BY RowCount DESC");
            return rows.Select(r => (
                (string)r.Symbol,
                (int)r.RowCount,
                (DateTime)r.Oldest,
                (DateTime)r.Newest
            )).ToList();
        }

        // Archive expired options (SP_ARCHIVE_EXPIRED_OPTION_HISTORY)
        public async Task<string> ArchiveExpiredAsync(string underlyingSymbol, bool dryRun)
        {
            using var conn = new SqlConnection(_connectionString);
            var param = new
            {
                DryRun = dryRun ? 1 : 0,
                UnderlyingSymbol = string.IsNullOrEmpty(underlyingSymbol) ? (object)DBNull.Value : underlyingSymbol
            };
            await conn.ExecuteAsync("SP_ARCHIVE_EXPIRED_OPTION_HISTORY", param,
                commandType: System.Data.CommandType.StoredProcedure,
                commandTimeout: 300);

            // Return the latest log entry
            return await conn.QueryFirstOrDefaultAsync<string>(@"
                SELECT TOP 1
                    CONCAT(STATUS, ' — Archived: ', ROWS_ARCHIVED, ', Deleted: ', ROWS_DELETED,
                           CASE WHEN ERROR_MESSAGE IS NOT NULL THEN ' | Error: ' + ERROR_MESSAGE ELSE '' END)
                FROM STOCKWATCH_BACKUP.dbo.ARCHIVE_RUN_LOG
                ORDER BY RUN_DATETIME_UTC DESC") ?? "Done";
        }

        // Archive all data for a specific symbol (SP_ARCHIVE_BY_SYMBOL)
        public async Task<string> ArchiveBySymbolAsync(string underlyingSymbol, bool dryRun)
        {
            if (string.IsNullOrEmpty(underlyingSymbol))
                return "Please select a symbol.";

            using var conn = new SqlConnection(_connectionString);
            await conn.ExecuteAsync("SP_ARCHIVE_BY_SYMBOL",
                new { UnderlyingSymbol = underlyingSymbol, DryRun = dryRun ? 1 : 0 },
                commandType: System.Data.CommandType.StoredProcedure,
                commandTimeout: 300);

            return await conn.QueryFirstOrDefaultAsync<string>(@"
                SELECT TOP 1
                    CONCAT(STATUS, ' — Archived: ', ROWS_ARCHIVED, ', Deleted: ', ROWS_DELETED,
                           CASE WHEN ERROR_MESSAGE IS NOT NULL THEN ' | Error: ' + ERROR_MESSAGE ELSE '' END)
                FROM STOCKWATCH_BACKUP.dbo.ARCHIVE_RUN_LOG
                WHERE UNDERLYING_SYMBOL = @s
                ORDER BY RUN_DATETIME_UTC DESC",
                new { s = underlyingSymbol }) ?? "Done";
        }

        // Truncate RECOMMENDED_OPTIONS
        public async Task TruncateRecommendationsAsync()
        {
            using var conn = new SqlConnection(_connectionString);
            await conn.ExecuteAsync("TRUNCATE TABLE [RECOMMENDED_OPTIONS]");
        }

        // Clear OPTION_CHAIN_STAGING (cleanup if WorkerService crashed mid-cycle)
        public async Task ClearStagingAsync()
        {
            using var conn = new SqlConnection(_connectionString);
            await conn.ExecuteAsync("DELETE FROM [OPTION_CHAIN_STAGING]");
        }

        // Get archive log (last 30 entries)
        public async Task<List<ArchiveLogEntry>> GetArchiveLogAsync()
        {
            using var conn = new SqlConnection(_connectionString);
            return (await conn.QueryAsync<ArchiveLogEntry>(@"
                SELECT TOP 30
                    LOG_ID              AS LogId,
                    RUN_DATETIME_UTC    AS RunAt,
                    UNDERLYING_SYMBOL   AS Symbol,
                    ROWS_ARCHIVED       AS Archived,
                    ROWS_DELETED        AS Deleted,
                    DRY_RUN             AS IsDryRun,
                    STATUS              AS Status,
                    ERROR_MESSAGE       AS Error
                FROM STOCKWATCH_BACKUP.dbo.ARCHIVE_RUN_LOG
                ORDER BY RUN_DATETIME_UTC DESC")).ToList();
        }
    }
}