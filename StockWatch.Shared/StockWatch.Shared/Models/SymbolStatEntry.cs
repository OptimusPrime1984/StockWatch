namespace StockWatch.Shared.Models
{
    public class SymbolStatEntry
    {
        public string Symbol { get; set; } = "";
        public int RowCount { get; set; }
        public DateTime Oldest { get; set; }
        public DateTime Newest { get; set; }
    }
}
