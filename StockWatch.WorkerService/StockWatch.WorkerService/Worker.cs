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
            catch { /* Ignore startup push failure */ }

            while (!stoppingToken.IsCancellationRequested)
            {
                DateTime estNow = GetEstTime();

                if (IsMarketOpen(estNow))
                {
                    _logger.LogInformation($"[{estNow:HH:mm:ss}] Initializing getting info from API...");
                    try
                    {
                        if (GetEstTime().Hour == 9 && GetEstTime().Minute == 30)
                        {
                            await _pushService.SendAsync("SYSTEM", $"[MARKET] Open - {GetEstTime():yyyy-MM-dd} monitoring started.");
                        }
                        await _dataService.RunFullCycle(stoppingToken);
                    }
                    catch (Exception ex)
                    {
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
                    _logger.LogInformation($"[{estNow:HH:mm:ss}] Market is closed, waiting for next market opening");
                }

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
            try
            {
                var estZone = TimeZoneInfo.FindSystemTimeZoneById("Eastern Standard Time");
                return TimeZoneInfo.ConvertTimeFromUtc(DateTime.UtcNow, estZone);
            }
            catch (TimeZoneNotFoundException)
            {
                var estZone = TimeZoneInfo.FindSystemTimeZoneById("America/New_York");
                return TimeZoneInfo.ConvertTimeFromUtc(DateTime.UtcNow, estZone);
            }
        }

        private bool IsMarketOpen(DateTime estTime)
        {
            if (estTime.DayOfWeek == DayOfWeek.Saturday || estTime.DayOfWeek == DayOfWeek.Sunday)
                return false;

            var time = estTime.TimeOfDay;
            var start = new TimeSpan(9, 30, 0);
            var end = new TimeSpan(16, 2, 0);
            return time >= start && time <= end;
        }

        private DateTime GetNextAnchorTime(DateTime estNow)
        {
            DateTime anchor = new DateTime(estNow.Year, estNow.Month, estNow.Day, 9, 30, 0);
            DateTime closeCapture = new DateTime(estNow.Year, estNow.Month, estNow.Day, 16, 1, 0);
            DateTime nextRun;

            if (estNow < anchor)
            {
                nextRun = anchor;
            }
            else if (estNow >= closeCapture)
            {
                nextRun = anchor.AddDays(1);
            }
            else
            {
                int interval;
                if (estNow.Hour == 9 || (estNow.Hour == 10 && estNow.Minute < 30) || estNow.Hour >= 15)
                    interval = 3;
                else
                    interval = 10;

                double minutesSinceStart = (estNow - anchor).TotalMinutes;
                int nextCount = (int)Math.Floor(minutesSinceStart / interval) + 1;
                nextRun = anchor.AddMinutes(nextCount * interval);

                if (nextRun.Hour >= 16 || nextRun > closeCapture)
                    nextRun = closeCapture;
            }

            while (nextRun.DayOfWeek == DayOfWeek.Saturday || nextRun.DayOfWeek == DayOfWeek.Sunday)
            {
                nextRun = nextRun.AddDays(1);
                nextRun = new DateTime(nextRun.Year, nextRun.Month, nextRun.Day, 9, 30, 0);
            }

            return nextRun;
        }
    }
}
