using System;

namespace StockWatch.Shared.Models
{
    public class MyTransaction
    {
        // 对应数据库的 [TRANS_ID]
        public int TransId { get; set; }

        // 核心关联字段
        public int UserId { get; set; }

        // 合约代码，例如 .AAPL260320C200
        public string OptionSymbol { get; set; } = string.Empty;

        // 用户输入的原始合约代码
        public string InputOs { get; set; } = string.Empty;

        // 交易动作：BUY 或 SELL
        public string Action { get; set; } = "BUY";

        // 成交价格
        public double Price { get; set; }

        // 成交数量
        public int Qty { get; set; }

        // 手续费，默认设为 Schwab 的 0.65
        public double Commission { get; set; } = 0.65;

        // 交易时间（建议统一使用 UTC）
        public DateTime TransactionDateUtc { get; set; } = DateTime.UtcNow;
    }
}