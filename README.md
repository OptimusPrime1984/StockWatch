# StockWatch — 期权鲸鱼交易监控系统

## 项目简介

StockWatch 是一套自动监控美股期权市场大额交易（"鲸鱼"交易）的系统。系统通过 Schwab API 实时抓取期权链数据，检测异常大额成交，推送 Telegram 告警，并提供 Web Dashboard 进行历史查询和推荐分析。

---

## 项目结构

```
StockWatch/
├── QUADCORE_SQLEXPRESS/        # SQL Server 数据库脚本
│   └── STOCK_WATCH/
│       ├── table/              # 建表脚本
│       ├── stored_procedure/   # 存储过程
│       ├── functions/          # 函数
│       └── DEV_Setup/          # DEV 环境一键初始化脚本
│
├── StockWatch.WorkerService/   # 后台数据抓取服务（Windows Service）
│
├── Stockwatch.Dashboard/       # Blazor Server Web 管理界面
│
└── StockWatch.Shared/          # 共享 Model 类库
```

---

## 四个模块说明

### 1. QUADCORE_SQLEXPRESS（数据库）

**数据库：** `STOCK_WATCH`（生产）/ `STOCK_WATCH_DEV`（开发测试）

**主要表：**

| 表名 | 说明 |
|---|---|
| `OPTION_CONTRACTS` | 实时期权合约快照（每次抓取更新） |
| `OPTION_CONTRACTS_HISTORY` | 历史成交记录，仅记录已监控的合约 |
| `WATCHED_OPTION_SYMBOL` | 触发过大额交易告警的合约监控名单 |
| `OPTION_EXPIRATION_MAP` | 合约与到期日的映射表 |
| `WATCHED_TICKERS` | 需要抓取的正股列表（如 AMD、NVDA） |
| `TOS_ACCT_SETTINGS` | Schwab OAuth 账号设置（ClientId、Token） |
| `RECOMMENDED_OPTIONS` | 系统推荐的期权合约 |
| `TELEGRAM_NOTIFICATION_SETTINGS` | Telegram 推送群组配置 |

**关键存储过程：**

| SP 名称 | 说明 |
|---|---|
| `SP_GET_OPTIONHISTORY` | 查询期权历史，供 Dashboard HistoryView 使用 |
| `SP_GET_RECOMMENDATION_DETAILS` | 查询某推荐合约附近的鲸鱼交易明细 |
| `SP_ARCHIVE_EXPIRED_OPTION_HISTORY` | 将已过期的历史数据归档到 `STOCKWATCH_BACKUP` |

---

### 2. StockWatch.WorkerService（后台服务）

基于 .NET 8 Worker Service，部署为 Windows Service 在服务器上持续运行。

**主要流程（每次 cycle）：**

```
1. 从 WATCHED_TICKERS 读取监控列表
2. 从 TOS_ACCT_SETTINGS 读取 Schwab Access Token
3. 对每个 Ticker 调用 Schwab API 获取完整期权链
4. TVP 批量 MERGE 进 OPTION_CONTRACTS（更新价格和成交量）
5. 计算 volume change，对超过阈值的合约：
   - 写入 OPTION_CONTRACTS_HISTORY
   - 加入 WATCHED_OPTION_SYMBOL 监控名单
   - 发送 Telegram 告警
6. 若本次 cycle 检测到大笔交易，触发推荐逻辑：
   - 在同一 Underlying 的完整期权链中，找到期限相近（±7天）
   - 且满足条件的便宜合约（midPrice<100、delta>0.3、expiry>今天+9个月）
   - 写入 RECOMMENDED_OPTIONS
7. 将本次数据镜像写入 STOCK_WATCH_DEV（如配置了 DevSqlConnectionString）
```

**告警阈值：** `VolumeThreshold`，配置在 `appsettings.local.json`，单位为美元。

**Token 刷新：** Access Token 失效（401）时自动从 `TOS_ACCT_SETTINGS` 读取 Refresh Token，向 Schwab 换取新 Token 并写回数据库。Token 操作始终走生产数据库，不受 `DevSqlConnectionString` 影响。

**市场时段：** 仅在美东时间 09:30–16:02 运行抓取，盘中按 3–10 分钟间隔自适应调度。

---

### 3. Stockwatch.Dashboard（Web 界面）

基于 .NET 8 Blazor Server，提供以下页面：

| 页面 | 路由 | 功能 |
|---|---|---|
| History View | `/history-view` | 按 Ticker / 到期日 / 行权价 / CALL/PUT 过滤历史大额交易，含成交额图表 |
| Recommendations | `/recommendations` | 展示系统推荐合约，点击查看触发该推荐的鲸鱼交易明细，含 CALL/PUT 合计 |
| Watched Options | `/manage-options` | 管理手动监控的期权合约 |
| Transactions | `/transactions` | 记录个人交易，计算盈亏 |
| OAuth Management | `/oauth-management` | Schwab OAuth 授权流程管理，更新 Access/Refresh Token |

---

### 4. StockWatch.Shared（共享类库）

供 WorkerService 和 Dashboard 共用的 Model 类，包含：
- `OptionContractHistory` — 历史交易记录
- `RecommendedOption` — 推荐合约
- `TosAcctSettings` — Schwab 账号设置
- `TickerConfig` — 监控 Ticker 配置
- `OptionChainResponse` / `OptionContract` — Schwab API 响应模型

---

## 开发环境搭建（DEV）

1. 在 SQL Server 上运行 `QUADCORE_SQLEXPRESS/STOCK_WATCH/DEV_Setup/dbo.Setup_STOCK_WATCH_DEV.sql`，一键创建 `STOCK_WATCH_DEV` 并复制配置数据

2. 在 `StockWatch.WorkerService` 的 `appsettings.local.json` 中配置：
```json
{
  "Config": {
    "SqlConnectionString": "Server=...;Database=STOCK_WATCH;...",
    "DevSqlConnectionString": "Server=...;Database=STOCK_WATCH_DEV;...",
    "VolumeThreshold": 2000000,
    "IntervalMinutes": 15
  }
}
```

3. WorkerService 写入生产库的同时，自动镜像到 DEV 库，DEV Dashboard 读取 DEV 库进行测试

> **注意：** Token 操作（读取、刷新、写回）始终走生产库，DEV 不会消耗 Schwab Refresh Token

---

## 生产部署

WorkerService 部署为 Windows Service：
```powershell
sc.exe create StockWatchBot binPath="C:\path\to\StockWatch.WorkerService.exe"
sc.exe start StockWatchBot
```

Dashboard 部署为 IIS 或 Kestrel 服务。

---

## Git 分支结构

| 分支 | 说明 |
|---|---|
| `master` | 生产稳定版本 |
| `feature/adding-recommendation` | 推荐功能开发分支（新增 `RECOMMENDED_OPTIONS` 表、推荐逻辑、Dashboard Recommendations 页面） |

---

## 数据归档

过期的历史数据通过 `SP_ARCHIVE_EXPIRED_OPTION_HISTORY` 定期归档到 `STOCKWATCH_BACKUP.dbo.OPTION_CONTRACTS_HISTORY_ARCHIVE`。可通过 `@DryRun=1` 参数先预览数量再执行，支持按 `@UnderlyingSymbol` 单独恢复某个标的的数据。
