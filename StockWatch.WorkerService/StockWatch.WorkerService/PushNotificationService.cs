using Dapper;
using Microsoft.Data.SqlClient;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Logging;
using StockWatch.WorkerService.Models;
using System.Net.Http;

namespace StockWatch.WorkerService.Services
{
    public interface IPushNotificationService
    {
        Task SendAsync(string symbol, string message, TickerConfig tickerConfig = null);
    }

    public class PushNotificationService : IPushNotificationService
    {
        private readonly HttpClient _httpClient;
        private readonly ILogger<PushNotificationService> _logger;
        private readonly IConfiguration _config;

        public PushNotificationService(HttpClient httpClient, ILogger<PushNotificationService> logger, IConfiguration config)
        {
            _httpClient = httpClient;
            _logger = logger;
            _config = config;
        }

        public async Task SendAsync(string symbol, string message, TickerConfig tickerConfig)
        {
            string token = null;
            string chatId = null;
            if (tickerConfig == null)
            {
                token = _config.GetValue<string>("Config:TelegramAdminToken");
                chatId = _config.GetValue<string>("Config:TelegramAdminChatId");                
            }

            try
            {
                // 1. 确定使用哪个 Token (Priority: DB -> Config)
                token = !string.IsNullOrEmpty(tickerConfig?.TELEGRAM_TOKEN)
                       ? tickerConfig.TELEGRAM_TOKEN
                       : _config.GetValue<string>("Config:TelegramAdminToken");

                // 2. 确定发往哪个群组 (Priority: DB -> Config)
                chatId = !string.IsNullOrEmpty(tickerConfig?.TELEGRAM_GROUP_ID)
                   ? tickerConfig.TELEGRAM_GROUP_ID
                   : _config.GetValue<string>("Config:TelegramAdminChatId");


                if (string.IsNullOrEmpty(token) || string.IsNullOrEmpty(chatId))
                {
                    _logger.LogError($"Missing Telegram configuration for {symbol}");
                    return;
                }

                // 使用 Markdown 让消息在 Android 上看起来更有条理
                string text = $"🚀 *Trade Alert: {symbol}*\n\n{message}\n\n⏰ _{DateTime.Now:HH:mm:ss}_";
                string url = $"https://api.telegram.org/bot{token}/sendMessage?chat_id={chatId}&text={Uri.EscapeDataString(text)}&parse_mode=Markdown";

                await _httpClient.GetAsync(url);
            }
            catch (Exception ex)
            {
                _logger.LogError($"[Telegram] 推送失败: {ex.Message}");
            }
        }
    }
}