namespace StockWatch.Shared.Models
{
    public class ArchiveLogEntry
    {
        public long LogId { get; set; }
        public DateTime RunAt { get; set; }
        public string? Symbol { get; set; }
        public int Archived { get; set; }
        public int Deleted { get; set; }
        public bool IsDryRun { get; set; }
        public string Status { get; set; } = "";
        public string? Error { get; set; }
    }
}
