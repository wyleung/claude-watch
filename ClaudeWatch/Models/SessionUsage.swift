import Foundation
import SwiftData

@Model
final class SessionUsage {
    var sessionId: String
    var inputTokens: Int
    var outputTokens: Int
    var cacheCreationTokens: Int
    var cacheReadTokens: Int
    var totalTokens: Int
    var totalCost: Double
    var lastActivity: String
    var modelsUsed: [String]
    var projectPath: String?

    // CW-1. Defaulted so stores written before them migrate in place.
    /// The folder under ~/.claude/projects its logs are in: what the day's sessions group by.
    var projectFolder: String?
    /// The session's name, where Claude Code records one (`/rename`).
    var title: String?
    /// Messages, each message.id once, the session's subagents' included.
    var turns: Int = 0
    /// The part of this session's turns and tokens that ran on local models.
    var localTurns: Int = 0
    var localInputTokens: Int = 0
    var localOutputTokens: Int = 0
    var localCacheCreationTokens: Int = 0
    var localCacheReadTokens: Int = 0
    /// What the local part would have cost on each model in hosted.json, by id.
    var asIfCosts: [String: Double] = [:]

    var dailyUsage: DailyUsage?

    init(sessionId: String, inputTokens: Int, outputTokens: Int,
         cacheCreationTokens: Int, cacheReadTokens: Int,
         totalTokens: Int, totalCost: Double, lastActivity: String,
         modelsUsed: [String], projectPath: String?) {
        self.sessionId = sessionId
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheCreationTokens = cacheCreationTokens
        self.cacheReadTokens = cacheReadTokens
        self.totalTokens = totalTokens
        self.totalCost = totalCost
        self.lastActivity = lastActivity
        self.modelsUsed = modelsUsed
        self.projectPath = projectPath
    }

    /// Adds one ingest pass's contribution of the CW-1 fields (the token fields are the caller's).
    func addSplit(_ delta: SessionAggregate) {
        turns += delta.turns
        localTurns += delta.local.turns
        localInputTokens += delta.local.inputTokens
        localOutputTokens += delta.local.outputTokens
        localCacheCreationTokens += delta.local.cacheCreationTokens
        localCacheReadTokens += delta.local.cacheReadTokens
        asIfCosts.merge(delta.asIfCosts, uniquingKeysWith: +)
        if let folder = delta.projectFolder { projectFolder = folder }
    }

    var displayName: String {
        if let title, !title.isEmpty { return title }
        if let path = projectPath, path != "Unknown Project" {
            return path
        }
        let components = sessionId.split(separator: "-")
        if components.count >= 2 {
            return String(components.suffix(2).joined(separator: "/"))
        }
        return sessionId
    }
}
