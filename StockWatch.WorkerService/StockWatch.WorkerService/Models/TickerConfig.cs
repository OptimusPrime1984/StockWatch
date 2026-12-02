using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace StockWatch.WorkerService.Models
{
    public class TickerConfig
    {
        public string TICKER { get; set; }
        public string TELEGRAM_GROUP_ID { get; set; }
        public string TELEGRAM_TOKEN { get; set; }
    }
}
