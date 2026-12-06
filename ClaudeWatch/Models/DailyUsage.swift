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
    /// at Sonnet rates as spend. A recount may lower such a day, which a rebuild otherwise never
    /// does: its logs are all still on disk, since local models first ran on 2026-11-30.
    var hasLocalRowsCountedPerLine: Bool {
        modelBreakdowns.contains { HostedPrices.isLocal($0.modelName) && $0.turns == 0 }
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
