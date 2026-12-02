using System;

namespace StockWatch.Shared.Models
{
    public class MyOptionSymbol
    {
        // 对应 [USER_ID]
        public int UserId { get; set; }

        // 对应 [OPTION_SYMBOL]
        public string OptionSymbol { get; set; } = string.Empty;

        // 对应 [TARGET_MARGIN]，允许为 Null
        public double? TargetMargin { get; set; }

        public string InputOs { get; set; } = string.Empty;

        // 对应 [DATE_ADDED_UTC]
        public DateTime DateAddedUtc { get; set; } = DateTime.UtcNow;
    }
}