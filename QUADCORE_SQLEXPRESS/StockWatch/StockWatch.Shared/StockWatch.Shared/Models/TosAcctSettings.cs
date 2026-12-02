using System;

namespace StockWatch.Shared.Models
{
    public class TosAcctSettings
    {
        public int AccId { get; set; }
        public string AcctDescription { get; set; } = string.Empty;
        public int UserId { get; set; }
        public string SchwabClientId { get; set; } = string.Empty;
        public string SchwabClientSecret { get; set; } = string.Empty;
        public string AccessToken { get; set; } = string.Empty;
        public string RefreshToken { get; set; } = string.Empty;

        public string RedirectUrl { get; set; } = string.Empty;
        public DateTime LastUpdatedUtc { get; set; } = DateTime.UtcNow;
    }
}
