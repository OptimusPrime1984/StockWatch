using Microsoft.AspNetCore.Authentication.Cookies;
using Stockwatch.Dashboard.Components;
using StockWatch.Dashboard.Services;
using Serilog;

var builder = WebApplication.CreateBuilder(args);

// 1. Load configuration from appsettings.local.json (if exists)
builder.Configuration.AddJsonFile("appsettings.local.json", optional: true, reloadOnChange: true);

// 2.配置 Serilog 写入相对路径的 .txt
Log.Logger = new LoggerConfiguration()
    .MinimumLevel.Information()
    .WriteTo.Console()
    .WriteTo.File("Logs/log-.txt",
        rollingInterval: RollingInterval.Day, // 每天自动生成新文件，如 log-20260309.txt
        outputTemplate: "{Timestamp:yyyy-MM-dd HH:mm:ss.fff zzz} [{Level:u3}] {Message:lj}{NewLine}{Exception}")
    .CreateLogger();
builder.Host.UseSerilog();
// 2. Add Authentication Services (Cookie-based)
builder.Services.AddAuthentication(CookieAuthenticationDefaults.AuthenticationScheme)
    .AddCookie(options =>
    {
        options.LoginPath = "/login";             // Redirect to here if not logged in
        options.LogoutPath = "/api/auth/signout";
        options.ExpireTimeSpan = TimeSpan.FromDays(30); // Remember login for 30 days
        options.Cookie.Name = "StockWatch_Auth";
    });

// 3. Add Blazor and Authorization
builder.Services.AddCascadingAuthenticationState();
builder.Services.AddAuthorization();
builder.Services.AddControllers(); // Required for AuthController API

// 4. Add Razor Components with Interactive Server Mode
builder.Services.AddRazorComponents()
    .AddInteractiveServerComponents();

// 5. Register your Portfolio Service (handles Database)
builder.Services.AddScoped<PortfolioService>();

var app = builder.Build();

// 6. Configure the HTTP request pipeline.
if (!app.Environment.IsDevelopment())
{
    app.UseExceptionHandler("/Error", createScopeForErrors: true);
    app.UseHsts();
}

app.UseHttpsRedirection();
app.UseStaticFiles();
app.UseAntiforgery();

// 7. Enable Authentication & Authorization
app.UseAuthentication();
app.UseAuthorization();

// 8. Map Endpoints
app.MapControllers(); // Maps the /api/auth routes
app.MapRazorComponents<App>()
    .AddInteractiveServerRenderMode();

app.Run();