using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace StockWatch.WorkerService.Models
{
    public class OptionContract
    {
        public string symbol { get; set; }
        public string putCall { get; set; }
        public decimal strikePrice { get; set; }
        public decimal bid { get; set; }
        public decimal ask { get; set; }
        public decimal last { get; set; } 
        public int totalVolume { get; set; }
        public int openInterest { get; set; }
        public decimal volatility { get; set; }
        public decimal delta { get; set; }
        public decimal gamma { get; set; }
        public decimal theta { get; set; }
        public decimal vega { get; set; }
        public decimal rho { get; set; }
        public bool inTheMoney { get; set; }
        public string description { get; set; }
    }
}
