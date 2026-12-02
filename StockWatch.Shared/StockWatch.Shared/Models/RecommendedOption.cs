namespace StockWatch.Shared.Models
{
    public class RecommendedOption
    {
        public long Id { get; set; }
        public string OptionSymbol { get; set; } = "";
        public string UnderlyingSymbol { get; set; } = "";
        public decimal Bid { get; set; }
        public decimal Ask { get; set; }
        public decimal LastPrice { get; set; }
        public int TotalVolume { get; set; }
        public int OpenInterest { get; set; }
        public decimal Volatility { get; set; }
        public decimal Delta { get; set; }
        public decimal StrikePrice { get; set; }
        public int VolumeChange { get; set; }
        public string PutCall { get; set; } = "";
        public decimal UnderlyingPrice { get; set; }
        public DateTime ExpirationDate { get; set; }
        public string RelatedOptionSymbol { get; set; } = "";
        public DateTime CreateDateTimeUtc { get; set; }

        // Computed
        public decimal MidPrice => (Bid + Ask) / 2m;
    }
}
