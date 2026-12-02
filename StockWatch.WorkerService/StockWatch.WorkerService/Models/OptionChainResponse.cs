using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Text.Json.Serialization;
using System.Threading.Tasks;

namespace StockWatch.WorkerService.Models
{
    public class OptionChainResponse
    {
        [JsonPropertyName("symbol")]
        public string symbol { get; set; }

        [JsonPropertyName("underlyingPrice")]
        public double underlyingPrice { get; set; }

        [JsonPropertyName("volatility")]
        public double volatility { get; set; } // 确保这里是 double

        [JsonPropertyName("interestRate")]
        public double interestRate { get; set; }

        [JsonPropertyName("status")]
        public string status { get; set; }

        [JsonPropertyName("callExpDateMap")]
        public Dictionary<string, Dictionary<string, List<OptionContract>>> callExpDateMap { get; set; }

        [JsonPropertyName("putExpDateMap")]
        public Dictionary<string, Dictionary<string, List<OptionContract>>> putExpDateMap { get; set; }
    }
}
