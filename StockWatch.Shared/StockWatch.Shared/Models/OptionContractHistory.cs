namespace StockWatch.Shared.Models
{
    public class OptionContractHistory
    {
        public string OptionSymbol { get; set; } = "";
        public DateTime ExpirationDate { get; set; }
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
        public decimal AmtTraded { get; set; }
        public string PutCall { get; set; } = "";
        public DateTime CreateDateTimeUtc { get; set; }
        public DateTime CreateDateTimePST { get; set; }
        
        public decimal UnderlyingPrice { get; set; }
        public DateTime CreateDateTimeEst { get; set; }
        public string TradeDirection { get; set; }
        public string TradeType { get; set; } = "";
    }
}
