# Stockwatch.Dashboard — 部署与开机自启指南

## 一、发布（Publish）

在开发机上发布 Self-Contained 版本：

```powershell
dotnet publish "Stockwatch.Dashboard\Stockwatch.Dashboard\Stockwatch.Dashboard.csproj" `
    -c Release `
    -r win-x64 `
    --self-contained true `
    -o "D:\Stock.Dashboard\win-x64"
```

发布完成后，把 `appsettings.Local.json` 手动复制到发布目录。

---

## 二、部署方式选择

Dashboard 是 Blazor Server 应用，有两种部署方式：

| 方式 | 适用场景 | 复杂度 |
|---|---|---|
| **IIS**（推荐） | 服务器上已有 IIS，需要域名/HTTPS | 中等 |
| **Windows Service (Kestrel)** | 不想装 IIS，直接跑 | 简单 |

---

## 三、方式 A：Windows Service（推荐，最简单）

### 3.1 安装服务

以管理员身份在 PowerShell 执行：

```powershell
sc.exe create "StockWatchDashboard" `
    binPath="D:\Stock.Dashboard\win-x64\Stockwatch.Dashboard.exe" `
    start=delayed-auto `
    DisplayName="StockWatch Dashboard"

sc.exe start "StockWatchDashboard"
```

Dashboard 默认监听 `http://localhost:5000` 和 `https://localhost:5001`。

### 3.2 自定义端口

在发布目录的 `appsettings.Local.json` 里加：

```json
{
  "Urls": "http://0.0.0.0:8080",
  "ConnectionStrings": {
    "DefaultConnection": "Server=192.168.0.235;Database=STOCK_WATCH;..."
  }
}
```

`0.0.0.0` 表示监听所有网卡，局域网内其他机器可以通过 `http://服务器IP:8080` 访问。

### 3.3 更新部署

```powershell
sc.exe stop "StockWatchDashboard"
Start-Sleep -Seconds 3
# 覆盖发布文件
sc.exe start "StockWatchDashboard"
```

### 3.4 卸载服务

```powershell
sc.exe stop "StockWatchDashboard"
sc.exe delete "StockWatchDashboard"
```

---

## 四、方式 B：IIS 部署

### 4.1 前置条件

1. 安装 IIS（Windows 功能 → Internet Information Services）
2. 安装 **ASP.NET Core Hosting Bundle**（如果 publish 是 Framework-Dependent）
   - 下载地址：https://dotnet.microsoft.com/download/dotnet/8.0

### 4.2 配置 IIS 站点

1. 打开 IIS 管理器
2. 右键「Sites」→「Add Website」
3. 填写：
   - Site name：`StockWatchDashboard`
   - Physical path：`D:\Stock.Dashboard\win-x64`
   - Port：`8080`（或你想要的端口）
4. 应用程序池 → 找到刚建的池 → 高级设置 → `.NET CLR Version` 改为 **No Managed Code**
5. 确保应用程序池账号对发布目录有读写权限

### 4.3 开机自启

IIS 随 Windows 自动启动，网站跟着 IIS 启动，不需要额外配置。

---

## 五、防火墙开放端口

如果需要从其他机器访问，在服务器上开放端口：

```powershell
# 以 8080 端口为例
netsh advfirewall firewall add rule `
    name="StockWatch Dashboard" `
    dir=in `
    action=allow `
    protocol=TCP `
    localport=8080
```

---

## 六、常见问题

| 错误 | 原因 | 解决方法 |
|---|---|---|
| `StartService FAILED 1053` | 服务启动超时 | 直接运行 exe 看控制台输出 |
| 开机没有自动启动 | 创建时漏了 `start=delayed-auto` | 重新 delete + create |
| 页面打开显示 500 错误 | 数据库连接失败 | 检查 `appsettings.Local.json` 连接字符串 |
| 局域网其他机器无法访问 | 防火墙未开放端口 | 执行上面的 netsh 命令 |
| 登录后马上跳回登录页 | Cookie 配置问题 | 确认 HTTPS 配置正确，或在同一域名下访问 |

---

## 七、appsettings.Local.json 模板

```json
{
  "Logging": {
    "LogLevel": {
      "Default": "Information",
      "Microsoft.AspNetCore": "Warning"
    }
  },
  "AllowedHosts": "*",
  "Urls": "http://0.0.0.0:8080",
  "ConnectionStrings": {
    "DefaultConnection": "Server=192.168.0.235;Database=STOCK_WATCH;User Id=sa;Password=你的密码;TrustServerCertificate=True;"
  }
}
```

> ⚠️ 此文件包含敏感信息，永远不要提交到 Git。
