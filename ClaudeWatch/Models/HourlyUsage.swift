import Foundation
import SwiftData

/// Per-hour token totals for one day, aggregated during ingest.
///
/// The hourly chart used to re-parse every `.jsonl` under `~/.claude` each time a day was opened.
/// That cost a full-corpus scan per click, and it left the chart permanently blank for any day
/// whose transcripts Claude Code had since cleaned up — contradicting the daily totals shown
/// directly above it. Aggregating at ingest keeps the breakdown for as long as the day row lives.
@Model
final class HourlyUsage {
    var hour: Int
    var inputTokens: Int
    var outputTokens: Int
    var cacheCreationTokens: Int
    var cacheReadTokens: Int

    var dailyUsage: DailyUsage?

    init(hour: Int, inputTokens: Int, outputTokens: Int,
         cacheCreationTokens: Int, cacheReadTokens: Int) {
        self.hour = hour
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheCreationTokens = cacheCreationTokens
        self.cacheReadTokens = cacheReadTokens
    }

    var totalTokens: Int {
        inputTokens + outputTokens + cacheCreationTokens + cacheReadTokens
    }
}
