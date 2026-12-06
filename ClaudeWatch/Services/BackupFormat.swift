import Foundation

/// The on-disk shape of a usage backup.
///
/// Deliberately plain JSON rather than a copy of the SQLite store. The store is the only record of
/// usage older than Claude Code's log-retention window, and a copy of it is only readable by a
/// build whose schema still matches — exactly the situation a backup exists to survive. These types
/// are also what the automatic snapshots beside the store are written in, so those double as
/// restorable backups.
///
/// Decoding is tolerant of missing collections so that snapshots written before hourly and session
/// aggregates existed still load.
enum BackupFormat {
    /// Bumped only for a change that older readers could misinterpret. Adding a field that decodes
    /// to a sensible empty value does not need a bump.
    static let currentVersion = 1
}

struct BackupModel: Codable {
    var modelName: String
    var inputTokens: Int
    var outputTokens: Int
    var cacheCreationTokens: Int
    var cacheCreation1hTokens: Int
    var cacheReadTokens: Int
    var cost: Double
    // CW-1. Optional so backups written before them still decode.
    var turns: Int?
    var asIfCosts: [String: Double]?

    init(from model: ModelUsage) {
        self.modelName = model.modelName
        self.inputTokens = model.inputTokens
        self.outputTokens = model.outputTokens
        self.cacheCreationTokens = model.cacheCreationTokens
        self.cacheCreation1hTokens = model.cacheCreation1hTokens
        self.cacheReadTokens = model.cacheReadTokens
        self.cost = model.cost
        self.turns = model.turns
        self.asIfCosts = model.asIfCosts
    }
}

struct BackupHour: Codable {
    var hour: Int
    var inputTokens: Int
    var outputTokens: Int
    var cacheCreationTokens: Int
    var cacheReadTokens: Int

    init(from hour: HourlyUsage) {
        self.hour = hour.hour
        self.inputTokens = hour.inputTokens
        self.outputTokens = hour.outputTokens
        self.cacheCreationTokens = hour.cacheCreationTokens
        self.cacheReadTokens = hour.cacheReadTokens
    }
}

struct BackupSession: Codable {
    var sessionId: String
    var projectPath: String?
    var lastActivity: String
    var inputTokens: Int
    var outputTokens: Int
    var cacheCreationTokens: Int
    var cacheReadTokens: Int
    var totalTokens: Int
    var totalCost: Double
    var modelsUsed: [String]
    // CW-1. Optional so backups written before them still decode.
    var projectFolder: String?
    var title: String?
    var turns: Int?
    var localTurns: Int?
    var localInputTokens: Int?
    var localOutputTokens: Int?
    var localCacheCreationTokens: Int?
    var localCacheReadTokens: Int?
    var asIfCosts: [String: Double]?

    init(from session: SessionUsage) {
        self.sessionId = session.sessionId
        self.projectPath = session.projectPath
        self.lastActivity = session.lastActivity
        self.inputTokens = session.inputTokens
        self.outputTokens = session.outputTokens
        self.cacheCreationTokens = session.cacheCreationTokens
        self.cacheReadTokens = session.cacheReadTokens
        self.totalTokens = session.totalTokens
        self.totalCost = session.totalCost
        self.modelsUsed = session.modelsUsed
        self.projectFolder = session.projectFolder
        self.title = session.title
        self.turns = session.turns
        self.localTurns = session.localTurns
        self.localInputTokens = session.localInputTokens
        self.localOutputTokens = session.localOutputTokens
        self.localCacheCreationTokens = session.localCacheCreationTokens
        self.localCacheReadTokens = session.localCacheReadTokens
        self.asIfCosts = session.asIfCosts
    }
}

/// One day of usage, with everything needed to rebuild its row and all its breakdowns.
struct BackupDay: Codable {
    var date: String
    var inputTokens: Int
    var outputTokens: Int
    var cacheCreationTokens: Int
    var cacheReadTokens: Int
    var totalTokens: Int
    var totalCost: Double
    var lastUpdated: Date?
    var models: [BackupModel]
    var hourly: [BackupHour]
    var sessions: [BackupSession]

    init(from day: DailyUsage) {
        self.date = day.date
        self.inputTokens = day.inputTokens
        self.outputTokens = day.outputTokens
        self.cacheCreationTokens = day.cacheCreationTokens
        self.cacheReadTokens = day.cacheReadTokens
        self.totalTokens = day.totalTokens
        self.totalCost = day.totalCost
        self.lastUpdated = day.lastUpdated
        self.models = day.modelBreakdowns.map(BackupModel.init(from:))
        self.hourly = day.hourlyBreakdowns.sorted { $0.hour < $1.hour }.map(BackupHour.init(from:))
        self.sessions = day.sessions.map(BackupSession.init(from:))
    }

    /// Hand-written so a file that predates the hourly and session aggregates still decodes, rather
    /// than failing the whole restore over fields that are legitimately absent.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        date = try container.decode(String.self, forKey: .date)
        inputTokens = try container.decode(Int.self, forKey: .inputTokens)
        outputTokens = try container.decode(Int.self, forKey: .outputTokens)
        cacheCreationTokens = try container.decode(Int.self, forKey: .cacheCreationTokens)
        cacheReadTokens = try container.decode(Int.self, forKey: .cacheReadTokens)
        totalTokens = try container.decode(Int.self, forKey: .totalTokens)
        totalCost = try container.decode(Double.self, forKey: .totalCost)
        lastUpdated = try container.decodeIfPresent(Date.self, forKey: .lastUpdated)
        models = try container.decodeIfPresent([BackupModel].self, forKey: .models) ?? []
        hourly = try container.decodeIfPresent([BackupHour].self, forKey: .hourly) ?? []
        sessions = try container.decodeIfPresent([BackupSession].self, forKey: .sessions) ?? []
    }
}

/// A complete export: metadata plus every stored day.
struct BackupDocument: Codable {
    var formatVersion: Int
    var exportedAt: Date
    var appBuild: String?
    var days: [BackupDay]

    init(days: [BackupDay], exportedAt: Date, appBuild: String?) {
        self.formatVersion = BackupFormat.currentVersion
        self.exportedAt = exportedAt
        self.appBuild = appBuild
        self.days = days
    }
}
