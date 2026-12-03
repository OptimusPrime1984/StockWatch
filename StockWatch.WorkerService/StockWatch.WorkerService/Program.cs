using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using StockWatch.WorkerService;
using StockWatch.WorkerService.Services;
using Serilog;
using System.Text;

// Fix Chinese character display in Windows console (only when running interactively)
try { Console.OutputEncoding = Encoding.UTF8; } catch { }

var baseDirectory = AppDomain.CurrentDomain.BaseDirectory;

Log.Logger = new LoggerConfiguration()
    .WriteTo.Console()
    .WriteTo.File(Path.Combine(baseDirectory, "logs/stockwatch.txt"), rollingInterval: RollingInterval.Day)
    .CreateLogger();

var builder = Host.CreateApplicationBuilder(args);
builder.Configuration.SetBasePath(baseDirectory);
builder.Configuration.AddJsonFile("appsettings.local.json", optional: true, reloadOnChange: true);

builder.Services.AddWindowsService(options =>
{
    options.ServiceName = "StockWatchBot";
});

builder.Services.AddHttpClient();
builder.Services.AddHttpClient<IPushNotificationService, PushNotificationService>();
builder.Services.AddSingleton<DataService>();
builder.Services.AddHostedService<Worker>();
builder.Logging.ClearProviders();
builder.Logging.AddSerilog();

using IHost host = builder.Build();
await host.RunAsync();
