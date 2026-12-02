using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;
using StockWatch.WorkerService.Services;

namespace StockWatch.WorkerService
{
    public class Worker : BackgroundService
    {
        private readonly ILogger<Worker> _logger;
        private readonly DataService _dataService;
        private readonly IConfiguration _config;
        private readonly IPushNotificationService _pushService;
        public Worker(ILogger<Worker> logger, DataService dataService, IConfiguration config, IPushNotificationService pushService)
        {
            _logger = logger;
            _dataService = dataService;
            _config = config;
            _pushService = pushService;
        }

        protected override async Task ExecuteAsync(CancellationToken stoppingToken)
        {
            try
            {
                var estNow = GetEstTime();
                string startMsg = $"[SYSTEM] Service Initialized\n" +
                          $"Date: {estNow:yyyy-MM-dd}\n" +
                          $"Next Sync: {GetNextAnchorTime(estNow):HH:mm:ss} EST";
                await _pushService.SendAsync("SYSTEM", startMsg);
            }
            catch { /* Ignore startup push failure */}

            while (!stoppingToken.IsCancellationRequested)
            {
                DateTime estNow = GetEstTime();
                
                // 1. 判断是否在交易时段 (9:31 - 16:15)
                if (IsMarketOpen(estNow))
                {
                    _logger.LogInformation($"[{estNow:HH:mm:ss}] Initializing getting info from API...");
                    // Daily First Call Notification (at 09:30)
                    try
                    {
                        // Daily First Call Notification (at 09:30)
                        if (GetEstTime().Hour == 9 && GetEstTime().Minute == 30)
                        {
                            await _pushService.SendAsync("SYSTEM", $"[MARKET] Open - {GetEstTime():yyyy-MM-dd} monitoring started.");
                        }
                        await _dataService.RunFullCycle(stoppingToken);
                    }
                    catch (Exception ex)
                    {
                        // Failure Notification
                        string errorMsg = $"[ERROR] Service Interrupted\n" +
                                         $"Reason: {ex.Message}\n" +
                                         $"Time: {GetEstTime():HH:mm:ss} EST\n" +
                                         $"Status: Retrying in next cycle...";

                        await _pushService.SendAsync("ERROR", errorMsg);
                        _logger.LogError(ex, "Task failed.");
                    }
                }
                else
                {
                    _logger.LogInformation($"[{estNow:HH:mm:ss}] Market is closed, wait for next market opening");
                }

                // 2. 【核心：计算下一次对齐的等待时间】
                DateTime nextRun = GetNextAnchorTime(GetEstTime());
                TimeSpan delay = nextRun - GetEstTime();

                if (delay.TotalSeconds > 0)
                {
                    _logger.LogInformation($"Next API fetching time: {nextRun:HH:mm:ss} (wait {delay.TotalMinutes:F1} minutes)");
                    await Task.Delay(delay, stoppingToken);
                }
            }
        }
        private DateTime GetEstTime()
        {
            // Windows 服务器使用 "Eastern Standard Time"
            // Linux 容器或 Mac 通常使用 "America/New_York"
            try
            {
                var estZone = TimeZoneInfo.FindSystemTimeZoneById("Eastern Standard Time");
                return TimeZoneInfo.ConvertTimeFromUtc(DateTime.UtcNow, estZone);
            }
            catch (TimeZoneNotFoundException)
            {
                // 备用：适配非 Windows 环境
                var estZone = TimeZoneInfo.FindSystemTimeZoneById("America/New_York");
                return TimeZoneInfo.ConvertTimeFromUtc(DateTime.UtcNow, estZone);
            }
        }
        private bool IsMarketOpen(DateTime estTime)
        {
            return true;
            if (estTime.DayOfWeek == DayOfWeek.Saturday || estTime.DayOfWeek == DayOfWeek.Sunday)
                return false;

            var time = estTime.TimeOfDay;
            var start = new TimeSpan(9, 30, 0);
            var end = new TimeSpan(16, 2, 0); // 允许运行到 16:02，确保 16:01 的任务能跑完
            return time >= start && time <= end;
        }
        private DateTime GetNextAnchorTime(DateTime estNow)
        {
            // 基础锚点：今天美东 09:30
            DateTime anchor = new DateTime(estNow.Year, estNow.Month, estNow.Day, 9, 30, 0);
            DateTime closeCapture = new DateTime(estNow.Year, estNow.Month, estNow.Day, 16, 1, 0);

            DateTime nextRun;

            if (estNow < anchor)
            {
                // 还没到今天开盘
                nextRun = anchor;
            }
            else if (estNow >= closeCapture)
            {
                // 已经完成了今天的收盘抓取，指向明天开盘
                nextRun = anchor.AddDays(1);
            }
            else
            {
                // 交易时段内逻辑
                int interval;
                if (estNow.Hour == 9 || (estNow.Hour == 10 && estNow.Minute < 30) || estNow.Hour >= 15)
                {
                    interval = 10; // 开盘一小时和尾盘：10分钟步长
                }
                else
                {
                    interval = 15; // 盘中：15分钟步长
                }

                // 计算下一个步长点
                double minutesSinceStart = (estNow - anchor).TotalMinutes;
                int nextCount = (int)Math.Floor(minutesSinceStart / interval) + 1;
                nextRun = anchor.AddMinutes(nextCount * interval);

                // 特殊处理：如果算出来的点超过了 16:00，强制对齐到 16:01 的收盘终点
                if (nextRun.Hour >= 16 || nextRun > closeCapture)
                {
                    nextRun = closeCapture;
                }
            }

            // 跳过周末逻辑
            while (nextRun.DayOfWeek == DayOfWeek.Saturday || nextRun.DayOfWeek == DayOfWeek.Sunday)
            {
                nextRun = nextRun.AddDays(1);
                nextRun = new DateTime(nextRun.Year, nextRun.Month, nextRun.Day, 9, 30, 0);
            }

            return nextRun;
        }
    }
}