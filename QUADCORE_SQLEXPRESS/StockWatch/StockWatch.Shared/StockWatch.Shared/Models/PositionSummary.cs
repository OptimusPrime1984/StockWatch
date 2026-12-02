namespace StockWatch.Shared.Models
{
    public class PositionSummary
    {
        public string OptionSymbol { get; set; } = string.Empty;

        // 净持仓数量（买入总和 - 卖出总和）
        public int CurrentQty { get; set; }

        // 加权平均成本
        public double AvgCost { get; set; }

        // 从 [OPTION_CONTRACTS_HISTORY] 关联到的最新价格
        public double LastPrice { get; set; }

        // 计算属性：当前仓位的总市值 (期权每张代表100股)
        public double MarketValue => CurrentQty * LastPrice * 100;

        // 计算属性：总成本
        public double TotalCost => CurrentQty * AvgCost * 100;

        // 计算属性：未实现盈亏 (Unrealized P/L)
        public double UnrealizedPnL => (LastPrice - AvgCost) * CurrentQty * 100;

        // 计算属性：盈亏百分比
        public double ReturnPercentage => AvgCost > 0 ? (LastPrice - AvgCost) / AvgCost : 0;
    }
}