# StockWatch.WorkerService — 部署与开机自启指南

## 一、发布（Publish）

在开发机上（Visual Studio 或命令行）发布 Self-Contained 版本：

```powershell
dotnet publish "StockWatch.WorkerService\StockWatch.WorkerService.csproj" `
    -c Release `
    -r win-x64 `
    --self-contained true `
    -o "D:\Stock.Watcher\win-x64"
```

发布完成后，把 `appsettings.local.json` 手动复制到发布目录（此文件在 `.gitignore` 里不会自动发布）。

---

## 二、首次安装为 Windows Service

在**服务器**上以管理员身份打开 PowerShell，执行：

```powershell
sc.exe create "StockWatchBot" `
    binPath="D:\Stock.Watcher\win-x64\StockWatch.WorkerService.exe" `
    start=delayed-auto `
    DisplayName="StockWatch Worker Bot"
```

参数说明：
- `start=delayed-auto` — 开机自动启动（延迟启动，等网络和 SQL Server 就绪后再运行，比 `auto` 更稳定）
- `DisplayName` — 在服务管理器里显示的名称

启动服务：

```powershell
sc.exe start "StockWatchBot"
```

验证服务状态：

```powershell
sc.exe query "StockWatchBot"
```

---

## 三、更新部署

每次发布新版本后：

```powershell
# 1. 停止服务
sc.exe stop "StockWatchBot"

# 2. 等待服务完全停止（可选）
Start-Sleep -Seconds 3

# 3. 覆盖发布文件（重新 publish 到同一目录）

# 4. 重新启动服务
sc.exe start "StockWatchBot"
```

> ⚠️ 不需要重新 `create`，只需要 stop → 覆盖文件 → start。

---

## 四、卸载服务

```powershell
sc.exe stop "StockWatchBot"
sc.exe delete "StockWatchBot"
```

---

## 五、查看日志

日志文件在发布目录的 `logs/` 文件夹下：

```
D:\Stock.Watcher\win-x64\logs\stockwatch-20261201.txt
```

每天自动生成一个新文件（按日期命名）。

---

## 六、常见问题

| 错误 | 原因 | 解决方法 |
|---|---|---|
| `StartService FAILED 1053` | 服务启动超时，程序崩溃 | 查看 `logs/` 或直接运行 exe 看控制台输出 |
| `StartService FAILED 1062` | 服务尚未启动就执行 stop | 忽略，直接执行 delete 和 create |
| 开机没有自动启动 | 创建时漏了 `start=delayed-auto` | 重新 delete + create，加上 start 参数 |
| 服务启动后马上停止 | `appsettings.local.json` 缺失或连接字符串错误 | 确认配置文件存在，且数据库连接字符串正确 |
| log 文件没有更新 | 程序在 Serilog 初始化之前崩溃 | 在 `logs/` 目录找最新文件；或直接跑 exe 看控制台 |

---

## 七、appsettings.local.json 模板

```json
{
  "Logging": {
    "LogLevel": {
      "Default": "Information",
      "Microsoft.Hosting.Lifetime": "Information"
    }
  },
  "Config": {
    "SqlConnectionString": "Server=192.168.0.235;Database=STOCK_WATCH;User Id=sa;Password=你的密码;TrustServerCertificate=True;",
    "DevSqlConnectionString": "",
    "TelegramAdminToken": "你的TelegramBotToken",
    "TelegramAdminChatId": "你的ChatId",
    "VolumeThreshold": 2000000,
    "IntervalMinutes": 15
  }
}
```

> ⚠️ 此文件包含敏感信息，永远不要提交到 Git。
