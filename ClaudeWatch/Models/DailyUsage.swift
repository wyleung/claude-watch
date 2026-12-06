import Foundation
import SwiftData

@Model
final class DailyUsage {
    #Unique<DailyUsage>([\.date])

    var date: String
    var inputTokens: Int
    var outputTokens: Int
    var cacheCreationTokens: Int
    var cacheReadTokens: Int
    var totalTokens: Int
    var totalCost: Double
    var lastUpdated: Date

    @Relationship(deleteRule: .cascade, inverse: \ModelUsage.dailyUsage)
    var modelBreakdowns: [ModelUsage]

    @Relationship(deleteRule: .cascade, inverse: \SessionUsage.dailyUsage)
    var sessions: [SessionUsage]

    @Relationship(deleteRule: .cascade, inverse: \HourlyUsage.dailyUsage)
    var hourlyBreakdowns: [HourlyUsage]

    /// Written before CW-1, when a local model's message counted once per line and was priced
    /// at Sonnet rates as spend.
    var hasLocalRowsCountedPerLine: Bool {
        modelBreakdowns.contains { HostedPrices.isLocal($0.modelName) && $0.turns == 0 }
    }

    /// Whether a rebuild may replace this day with a recount that comes out lower. A rebuild
    /// never lowers a day, since its logs may be partly gone and the store is then the only
    /// record. The one exception is a day whose local rows were counted per line, and only when
    /// its Claude part recounts at least as large as stored: then the logs hold all of Claude's
    /// work, and what the recount takes away is the over-count alone.
    func mayBeLowered(byRecountWithClaudeTokens claudeTokens: Int) -> Bool {
        let storedClaude = modelBreakdowns.filter { !HostedPrices.isLocal($0.modelName) }
            .reduce(0) { $0 + $1.inputTokens + $1.outputTokens + $1.cacheCreationTokens + $1.cacheReadTokens }
        return hasLocalRowsCountedPerLine && claudeTokens >= storedClaude
    }

    init(date: String, inputTokens: Int, outputTokens: Int,
         cacheCreationTokens: Int, cacheReadTokens: Int,
         totalTokens: Int, totalCost: Double) {
        self.date = date
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheCreationTokens = cacheCreationTokens
        self.cacheReadTokens = cacheReadTokens
        self.totalTokens = totalTokens
        self.totalCost = totalCost
        self.lastUpdated = Date()
        self.modelBreakdowns = []
        self.sessions = []
        self.hourlyBreakdowns = []
    }
}
