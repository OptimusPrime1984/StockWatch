using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using StockWatch.WorkerService;
using StockWatch.WorkerService.Services;
using Serilog;
using System.Text;

// Fix Chinese character display in Windows console
Console.OutputEncoding = Encoding.UTF8;

// 获取 .exe 所在的真正目录
var baseDirectory = AppDomain.CurrentDomain.BaseDirectory;

Log.Logger = new LoggerConfiguration()
    .WriteTo.Console()
    .WriteTo.File(Path.Combine(baseDirectory, "logs/stockwatch.txt"), rollingInterval: RollingInterval.Day)
    .CreateLogger();

var builder = Host.CreateApplicationBuilder(args);
// 加载配置也要用绝对路径
builder.Configuration.SetBasePath(baseDirectory);
builder.Configuration.AddJsonFile("appsettings.local.json", optional: true, reloadOnChange: true);


builder.Services.AddWindowsService(options =>
{
    options.ServiceName = "StockWatchBot";
});
// 显式添加 local.json 支持
builder.Configuration.AddJsonFile("appsettings.local.json", optional: true, reloadOnChange: true);

builder.Services.AddHttpClient();
builder.Services.AddHttpClient<IPushNotificationService, PushNotificationService>();
builder.Services.AddSingleton<DataService>();
builder.Services.AddHostedService<Worker>();
builder.Logging.ClearProviders();
builder.Logging.AddSerilog(); // 使用 Serilog 代替默认 Logger

using IHost host = builder.Build();
await host.RunAsync();