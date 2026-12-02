using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace StockWatch.WorkerService.Models
{
    public class ApiSetting
    {
        public int API_ID { get; set; }
        public string ACCESS_TOKEN { get; set; }
        public string REFRESH_TOKEN { get; set; }
        public DateTime LAST_UPDATED_UTC { get; set; }
    }
}
