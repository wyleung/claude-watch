import Foundation

/// Claude against local models over some days or sessions (CW-1): turns, output, the rest of
/// the tokens, and cache reads apart, since they dominate. The local part's as-if cost is an
/// estimate on the reference model, never added to spend.
struct UsageSplit: Equatable {
    struct Side: Equatable {
        var turns = 0
        var output = 0
        /// Every token except cache reads: input, cache writes and output.
        var withoutCacheReads = 0
        var cacheReads = 0
        /// Some of it was stored before turns were counted: its count is unknown, not 0.
        var turnsMissing = false

        init() {}

        /// One stored row. Tokens without turns were stored before turns were counted.
        init(turns: Int, output: Int, withoutCacheReads: Int, cacheReads: Int) {
            self.turns = turns
            self.output = output
            self.withoutCacheReads = withoutCacheReads
            self.cacheReads = cacheReads
            turnsMissing = turns == 0 && withoutCacheReads + cacheReads > 0
        }

        var hasWork: Bool { withoutCacheReads + cacheReads > 0 }
        var turnsLabel: String { turnsMissing ? "–" : Formatters.formatTokenCount(turns) }
    }

    var claude = Side()
    var local = Side()
    var asIfCost = 0.0
    /// Some local work was priced before the table had the reference model: no estimate, not $0.
    var asIfMissing = false
    var asIfLabel: String { asIfMissing ? "n/a" : "~" + Formatters.formatCost(asIfCost) }

    init() {}

    init(days: [DailyUsage], reference: String) {
        for model in days.flatMap(\.modelBreakdowns) {
            let side = Side(
                turns: model.turns,
                output: model.outputTokens,
                withoutCacheReads: model.inputTokens + model.cacheCreationTokens + model.outputTokens,
                cacheReads: model.cacheReadTokens
            )
            if HostedPrices.isLocal(model.modelName) {
                local.add(side)
                addAsIf(model.asIfCosts[reference], for: side)
            } else {
                claude.add(side)
            }
        }
    }

    init(sessions: [SessionUsage], reference: String) {
        for s in sessions {
            let local = Side(
                turns: s.localTurns,
                output: s.localOutputTokens,
                withoutCacheReads: s.localInputTokens + s.localCacheCreationTokens + s.localOutputTokens,
                cacheReads: s.localCacheReadTokens
            )
            self.local.add(local)
            claude.add(Side(
                turns: s.turns - local.turns,
                output: s.outputTokens - local.output,
                withoutCacheReads: s.inputTokens + s.cacheCreationTokens + s.outputTokens - local.withoutCacheReads,
                cacheReads: s.cacheReadTokens - local.cacheReads
            ))
            addAsIf(s.asIfCosts[reference], for: local)
        }
    }

    private mutating func addAsIf(_ cost: Double?, for local: Side) {
        if let cost { asIfCost += cost } else if local.hasWork { asIfMissing = true }
    }

    /// The display name of a model in hosted.json, for "as if Sonnet 5.5".
    static func referenceName(_ model: String) -> String {
        HostedPrices.bundled.models.first { $0.model == model }?.name ?? model
    }
}

extension UsageSplit.Side {
    mutating func add(_ other: Self) {
        turns += other.turns
        output += other.output
        withoutCacheReads += other.withoutCacheReads
        cacheReads += other.cacheReads
        turnsMissing = turnsMissing || other.turnsMissing
    }
}
