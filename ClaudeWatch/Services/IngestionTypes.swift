import Foundation

/// Value types exchanged between the `@MainActor` DB layer (`PollingService`) and the
/// parsing actor (`ConversationService`) during incremental ingestion. All are `Sendable`
/// so they cross the actor boundary without data races.

/// A file's ingest position, mirrored from `ParsedFileCursor` for transport.
struct FileCursor: Sendable {
    var byteOffset: Int
    var lastSize: Int
    var lastModified: Date
}

/// Running per-model token totals for a day (cost is derived separately).
struct ModelTokenTotals: Sendable {
    var inputTokens = 0
    var outputTokens = 0
    var cacheCreationTokens = 0
    /// Subset of `cacheCreationTokens` written with a 1-hour TTL (billed at a higher rate).
    var cacheCreation1hTokens = 0
    var cacheReadTokens = 0
    /// Messages, each message.id once.
    var turns = 0
    /// What a local model's work would have cost on each hosted model, keyed by model id. Summed
    /// per request at ingest, since a long prompt changes the rate of the whole request.
    var asIf: [String: Double] = [:]
}

/// Running token totals for one hour of one day.
struct HourTokenTotals: Sendable {
    var inputTokens = 0
    var outputTokens = 0
    var cacheCreationTokens = 0
    var cacheReadTokens = 0
}

/// Running totals for one session within one day.
///
/// Keyed per-day rather than per-session-overall: a session that runs past midnight contributes to
/// both days, which is how the daily rows are built and what the day detail view expects to show.
struct SessionTokenTotals: Sendable {
    var projectPath: String?
    /// The folder under ~/.claude/projects the session's logs are in, subagents' included.
    var projectFolder: String?
    /// ISO-8601 timestamp of the newest entry seen. Same-format timestamps order correctly as
    /// strings, so this avoids re-parsing dates just to keep a maximum.
    var lastActivity: String = ""
    var perModel: [String: ModelTokenTotals] = [:]
}

/// The store's cumulative state, fed into an ingest pass so newly-read bytes fold into it.
///
/// Bundled rather than passed as separate dictionaries because they all have to describe the same
/// set of days consistently — splitting them into parallel parameters made it easy to seed one and
/// forget another, which silently double-counts or drops a day.
struct IngestState: Sendable {
    var cursors: [String: FileCursor] = [:]
    var dayModels: [String: [String: ModelTokenTotals]] = [:]
    var dayHours: [String: [Int: HourTokenTotals]] = [:]
    /// Deliberately *not* seeded from the store. Session rows keep only aggregate tokens, not the
    /// per-model split needed to re-price them, so sessions accumulate as deltas instead — costs
    /// are linear in token counts, which makes adding a pass's contribution exact.
    var daySessions: [String: [String: SessionTokenTotals]] = [:]
    var seenKeys: Set<String> = []
}

/// A fully-priced per-model aggregate for a day, ready to persist as a `ModelUsage` row.
struct ModelAggregate: Sendable {
    var modelName: String
    var inputTokens: Int
    var outputTokens: Int
    var cacheCreationTokens: Int
    /// Subset of `cacheCreationTokens` written with a 1-hour TTL.
    var cacheCreation1hTokens: Int
    var cacheReadTokens: Int
    /// Real spend: zero for a local model.
    var cost: Double
    var turns: Int
    var asIfCosts: [String: Double]

    var totalTokens: Int {
        inputTokens + outputTokens + cacheCreationTokens + cacheReadTokens
    }
}

/// Cumulative token totals for one hour, ready to persist as an `HourlyUsage` row.
struct HourAggregate: Sendable {
    var hour: Int
    var inputTokens: Int
    var outputTokens: Int
    var cacheCreationTokens: Int
    var cacheReadTokens: Int
}

/// One session's contribution from a single ingest pass, ready to fold into a `SessionUsage` row.
struct SessionAggregate: Sendable {
    var sessionId: String
    var projectPath: String?
    var projectFolder: String?
    var lastActivity: String
    var inputTokens: Int
    var outputTokens: Int
    var cacheCreationTokens: Int
    var cacheReadTokens: Int
    var cost: Double
    var modelsUsed: [String]
    var turns: Int
    /// The part of the above that ran on local models.
    var local: LocalPart
    var asIfCosts: [String: Double]

    var totalTokens: Int {
        inputTokens + outputTokens + cacheCreationTokens + cacheReadTokens
    }
}

/// A session's tokens on local models, kept apart so Claude's part is the rest.
struct LocalPart: Sendable, Equatable {
    var turns = 0
    var inputTokens = 0
    var outputTokens = 0
    var cacheCreationTokens = 0
    var cacheReadTokens = 0
}

/// A newly-seen dedup key plus the day it belongs to (for pruning).
struct SeenKeyRecord: Sendable {
    let key: String
    let day: String
}

/// The outcome of one incremental ingest pass.
struct IngestResult: Sendable {
    /// Full, recomputed per-model aggregates for every day that gained new entries.
    /// Keyed by `yyyy-MM-dd`. Days with no new data are absent (left untouched in the DB).
    var changedDayAggregates: [String: [ModelAggregate]]

    /// Full, recomputed per-hour totals for every changed day. Replaces the day's stored hours.
    var changedDayHours: [String: [HourAggregate]]

    /// Per-session contributions from this pass only, for every changed day. Added to whatever is
    /// already stored (or replacing it outright on a rebuild, where the pass sees everything).
    var changedDaySessions: [String: [SessionAggregate]]

    /// New cursor positions for files that were read this pass, keyed by absolute path.
    var updatedCursors: [String: FileCursor]

    /// Absolute paths of every log file present on disk this pass. Lets the caller
    /// garbage-collect cursors for files that have since been deleted/cleaned up.
    var presentPaths: Set<String>

    /// Dedup keys discovered this pass that must be persisted.
    var newSeenKeys: [SeenKeyRecord]

    /// Session names (`custom-title` lines) read this pass, the newest per session.
    var sessionTitles: [String: String] = [:]

    /// True if a tracked file shrank (truncation/rewrite): the caller must recompute day totals
    /// from scratch, since a file's prior contribution cannot be cheaply subtracted.
    var needsFullRebuild: Bool

    /// True if the log directory could not be enumerated at all. The rest of this result is
    /// meaningless in that case and the caller must abort the pass without pruning anything —
    /// an empty `presentPaths` would otherwise be read as "every log file is gone".
    var enumerationFailed: Bool

    static func failedEnumeration() -> IngestResult {
        IngestResult(
            changedDayAggregates: [:],
            changedDayHours: [:],
            changedDaySessions: [:],
            updatedCursors: [:],
            presentPaths: [],
            newSeenKeys: [],
            needsFullRebuild: false,
            enumerationFailed: true
        )
    }
}
