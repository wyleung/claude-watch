import Foundation

/// Aggregates Claude Code usage by incrementally parsing the JSONL transcripts under
/// `~/.claude/projects`.
actor ConversationService {
    private let projectsDir: URL
    /// `projectsDir`'s path components with symlinks resolved, to find a file's project folder.
    private let projectsDepth: Int
    private let pricingService: PricingService
    private let hostedPrices: HostedPrices

    /// - Parameter claudeDirectory: root to read logs from. Overridable so tests can point the
    ///   whole pipeline at a fixture directory instead of the real `~/.claude`.
    init(
        claudeDirectory: URL? = nil,
        pricingService: PricingService = PricingService(),
        hostedPrices: HostedPrices = .bundled
    ) {
        let claude = claudeDirectory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude")
        self.projectsDir = claude.appendingPathComponent("projects")
        self.projectsDepth = projectsDir.resolvingSymlinksInPath().pathComponents.count
        self.pricingService = pricingService
        self.hostedPrices = hostedPrices
    }

    // MARK: - Incremental Ingestion

    /// Incrementally ingests new log entries since the last pass.
    ///
    /// For each `.jsonl` under `~/.claude/projects`, this reads only the bytes past the file's
    /// cursor, deduplicates against `seenKeys`, and folds new tokens into `existingDayTotals`.
    /// It returns fully re-priced aggregates for every day that changed, the advanced cursors,
    /// and the newly-seen dedup keys. A first run (empty cursors) reads every file from offset 0.
    ///
    /// - Parameters:
    ///   - state: the store's cumulative state to fold newly-read bytes into.
    ///   - sinceDay: `yyyy-MM-dd` lower bound; entries older than this are ignored.
    func ingest(state initialState: IngestState, sinceDay: String) async -> IngestResult {
        guard let logFiles = findProjectJSONLFiles() else {
            // Enumeration failed — the directory is missing, unreadable, or on a volume that is
            // not mounted yet. That is emphatically not "no usage happened": reporting an empty
            // but successful result would let the caller garbage-collect every cursor, and the
            // poll after that would see no cursors and rebuild history from nothing.
            return .failedEnumeration()
        }

        var state = initialState
        var newKeys: [SeenKeyRecord] = []
        var updatedCursors: [String: FileCursor] = [:]
        var presentPaths: Set<String> = []
        var changedDays: Set<String> = []
        var titles: [String: String] = [:]
        var needsFullRebuild = false

        for fileURL in logFiles {
            let path = fileURL.path
            presentPaths.insert(path)

            // The enumerator prefetched these keys, so this reads cached values, not a new syscall.
            // A *failed* stat must never be treated as a zero-byte file: `0 < cursor.byteOffset`
            // would read as truncation and force a full rebuild of every day. Skip the file
            // instead, leaving its cursor untouched for the next pass.
            guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = values.fileSize,
                  let mtime = values.contentModificationDate else {
                continue
            }

            let cursor = state.cursors[path]

            // Unchanged since last pass — skip without opening the file.
            if let cursor, size == cursor.lastSize, mtime == cursor.lastModified {
                continue
            }

            var startOffset = 0
            if let cursor {
                if size < cursor.byteOffset {
                    // File shrank: a counted contribution is gone. Only a full rebuild is correct.
                    needsFullRebuild = true
                    continue
                }
                startOffset = cursor.byteOffset
            }

            let newOffset = parseTail(
                fileURL,
                from: startOffset,
                sinceDay: sinceDay,
                state: &state,
                newKeys: &newKeys,
                changedDays: &changedDays,
                titles: &titles
            )
            updatedCursors[path] = FileCursor(byteOffset: newOffset, lastSize: size, lastModified: mtime)
        }

        var aggregates: [String: [ModelAggregate]] = [:]
        var hourAggregates: [String: [HourAggregate]] = [:]
        var sessionAggregates: [String: [SessionAggregate]] = [:]

        for day in changedDays {
            // Re-price the day from its full cumulative per-model totals.
            if let models = state.dayModels[day] {
                var list: [ModelAggregate] = []
                for (modelName, totals) in models {
                    let cost = HostedPrices.isLocal(modelName) ? 0 : await pricingService.calculateCost(
                        model: modelName,
                        usage: TokenUsage(
                            inputTokens: totals.inputTokens,
                            outputTokens: totals.outputTokens,
                            cacheCreationTokens: totals.cacheCreationTokens,
                            cacheReadTokens: totals.cacheReadTokens,
                            cacheCreation1hTokens: totals.cacheCreation1hTokens
                        )
                    )
                    list.append(ModelAggregate(
                        modelName: modelName,
                        inputTokens: totals.inputTokens,
                        outputTokens: totals.outputTokens,
                        cacheCreationTokens: totals.cacheCreationTokens,
                        cacheCreation1hTokens: totals.cacheCreation1hTokens,
                        cacheReadTokens: totals.cacheReadTokens,
                        cost: cost,
                        turns: totals.turns,
                        asIfCosts: totals.asIf
                    ))
                }
                aggregates[day] = list
            }

            if let hours = state.dayHours[day] {
                hourAggregates[day] = hours
                    .map { hour, totals in
                        HourAggregate(
                            hour: hour,
                            inputTokens: totals.inputTokens,
                            outputTokens: totals.outputTokens,
                            cacheCreationTokens: totals.cacheCreationTokens,
                            cacheReadTokens: totals.cacheReadTokens
                        )
                    }
                    .sorted { $0.hour < $1.hour }
            }

            if let sessions = state.daySessions[day] {
                var list: [SessionAggregate] = []
                for (sessionId, session) in sessions {
                    var input = 0, output = 0, cacheCreate = 0, cacheRead = 0, cost = 0.0, turns = 0
                    var local = LocalPart()
                    var asIf: [String: Double] = [:]
                    for (modelName, totals) in session.perModel {
                        input += totals.inputTokens
                        output += totals.outputTokens
                        cacheCreate += totals.cacheCreationTokens
                        cacheRead += totals.cacheReadTokens
                        turns += totals.turns
                        if HostedPrices.isLocal(modelName) {
                            local.turns += totals.turns
                            local.inputTokens += totals.inputTokens
                            local.outputTokens += totals.outputTokens
                            local.cacheCreationTokens += totals.cacheCreationTokens
                            local.cacheReadTokens += totals.cacheReadTokens
                            asIf.merge(totals.asIf, uniquingKeysWith: +)
                            continue
                        }
                        cost += await pricingService.calculateCost(
                            model: modelName,
                            usage: TokenUsage(
                                inputTokens: totals.inputTokens,
                                outputTokens: totals.outputTokens,
                                cacheCreationTokens: totals.cacheCreationTokens,
                                cacheReadTokens: totals.cacheReadTokens,
                                cacheCreation1hTokens: totals.cacheCreation1hTokens
                            )
                        )
                    }
                    list.append(SessionAggregate(
                        sessionId: sessionId,
                        projectPath: session.projectPath,
                        projectFolder: session.projectFolder,
                        lastActivity: session.lastActivity,
                        inputTokens: input,
                        outputTokens: output,
                        cacheCreationTokens: cacheCreate,
                        cacheReadTokens: cacheRead,
                        cost: cost,
                        modelsUsed: session.perModel.keys.sorted(),
                        turns: turns,
                        local: local,
                        asIfCosts: asIf
                    ))
                }
                sessionAggregates[day] = list
            }
        }

        return IngestResult(
            changedDayAggregates: aggregates,
            changedDayHours: hourAggregates,
            changedDaySessions: sessionAggregates,
            updatedCursors: updatedCursors,
            presentPaths: presentPaths,
            newSeenKeys: newKeys,
            sessionTitles: titles,
            needsFullRebuild: needsFullRebuild,
            enumerationFailed: false
        )
    }


    /// Reads complete lines appended past `offset`, folding new usage into `dayTotals`.
    ///
    /// Only bytes up to the last newline are consumed; a partial trailing line (the file was
    /// caught mid-append) is left for the next pass. Returns the new, line-aligned byte offset.
    private func parseTail(
        _ fileURL: URL,
        from offset: Int,
        sinceDay: String,
        state: inout IngestState,
        newKeys: inout [SeenKeyRecord],
        changedDays: inout Set<String>,
        titles: inout [String: String]
    ) -> Int {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return offset }
        defer { try? handle.close() }

        if offset > 0 {
            do { try handle.seek(toOffset: UInt64(offset)) } catch { return offset }
        }
        guard let data = try? handle.readToEnd(), !data.isEmpty else { return offset }

        // Consume only through the last complete line; re-read any partial trailing line next time.
        guard let lastNewline = data.lastIndex(of: 0x0A) else { return offset }
        let consumed = data.distance(from: data.startIndex, to: lastNewline) + 1
        let block = data.prefix(consumed)

        let decoder = JSONDecoder()
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        // Pinned to match the day keys PollingService generates. Left unpinned, a non-Gregorian
        // system calendar would format the same instant into a different day string, and the day
        // key is what every stored row is identified by.
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.calendar = Calendar(identifier: .gregorian)
        dateFormatter.dateFormat = "yyyy-MM-dd"
        // Same calendar the day string is derived from, so an entry's hour always belongs to the
        // day it was bucketed into.
        let calendar = Calendar(identifier: .gregorian)

        // projects/<folder>/<session>.jsonl, or projects/<folder>/<session>/subagents/agent-….jsonl.
        let components = fileURL.resolvingSymlinksInPath().pathComponents
        let projectFolder = components.count > projectsDepth + 1 ? components[projectsDepth] : nil
        let isSubagent = components.contains("subagents")

        for lineSlice in block.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let entry = try? decoder.decode(ParsedEntry.self, from: Data(lineSlice)) else { continue }

            // The session's name. A subagent's log carries its parent's sessionId but its own name.
            if entry.type == "custom-title", !isSubagent,
               let sessionId = entry.sessionId, let title = entry.customTitle, !title.isEmpty {
                titles[sessionId] = title
                continue
            }

            guard let usage = entry.message?.usage,
                  let timestamp = entry.timestamp,
                  let date = isoFormatter.date(from: timestamp) else {
                continue
            }

            let model = entry.message?.model ?? "unknown"
            // Skip synthetic model (internal Claude Code operations, not real API calls).
            if model == "<synthetic>" { continue }

            let day = dateFormatter.string(from: date)
            // Ignore entries older than the rolling window (relevant only on a first/full pass).
            if day < sinceDay { continue }

            // Each message once. Its usage repeats on every line of it.
            if let key = entry.dedupeKey {
                if state.seenKeys.contains(key) { continue }
                state.seenKeys.insert(key)
                newKeys.append(SeenKeyRecord(key: key, day: day))
            }

            let input = usage.inputTokens ?? 0
            let output = usage.outputTokens ?? 0
            let cacheCreate = usage.cacheCreationInputTokens ?? 0
            let cacheCreate1h = usage.cacheCreation1hTokens
            let cacheRead = usage.cacheReadInputTokens ?? 0
            let asIf = HostedPrices.isLocal(model)
                ? hostedPrices.asIfCosts(day: day, input: input, cacheCreation: cacheCreate,
                                         cacheRead: cacheRead, output: output)
                : [:]

            var models = state.dayModels[day] ?? [:]
            var totals = models[model] ?? ModelTokenTotals()
            totals.inputTokens += input
            totals.outputTokens += output
            totals.cacheCreationTokens += cacheCreate
            totals.cacheCreation1hTokens += cacheCreate1h
            totals.cacheReadTokens += cacheRead
            totals.turns += 1
            totals.asIf.merge(asIf, uniquingKeysWith: +)
            models[model] = totals
            state.dayModels[day] = models

            let hour = calendar.component(.hour, from: date)
            var hours = state.dayHours[day] ?? [:]
            var hourTotals = hours[hour] ?? HourTokenTotals()
            hourTotals.inputTokens += input
            hourTotals.outputTokens += output
            hourTotals.cacheCreationTokens += cacheCreate
            hourTotals.cacheReadTokens += cacheRead
            hours[hour] = hourTotals
            state.dayHours[day] = hours

            let sessionId = entry.sessionId ?? "unknown"
            var sessions = state.daySessions[day] ?? [:]
            var session = sessions[sessionId] ?? SessionTokenTotals()
            if let cwd = entry.cwd, !cwd.isEmpty { session.projectPath = cwd }
            if let projectFolder { session.projectFolder = projectFolder }
            if timestamp > session.lastActivity { session.lastActivity = timestamp }
            var sessionModel = session.perModel[model] ?? ModelTokenTotals()
            sessionModel.inputTokens += input
            sessionModel.outputTokens += output
            sessionModel.cacheCreationTokens += cacheCreate
            sessionModel.cacheCreation1hTokens += cacheCreate1h
            sessionModel.cacheReadTokens += cacheRead
            sessionModel.turns += 1
            sessionModel.asIf.merge(asIf, uniquingKeysWith: +)
            session.perModel[model] = sessionModel
            sessions[sessionId] = session
            state.daySessions[day] = sessions

            changedDays.insert(day)
        }

        return offset + consumed
    }

    /// Enumerates `.jsonl` files under `~/.claude/projects` only — the conversation logs that
    /// carry usage data, rather than all of `~/.claude`.
    ///
    /// Returns `nil` when the directory itself could not be enumerated, which callers must treat
    /// as an error rather than as an empty result — the two are indistinguishable otherwise, and
    /// mistaking one for the other is what makes history-destroying rebuilds possible.
    private func findProjectJSONLFiles() -> [URL]? {
        let fm = FileManager.default
        var files: [URL] = []

        guard let enumerator = fm.enumerator(
            at: projectsDir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        for case let fileURL as URL in enumerator {
            if fileURL.pathExtension == "jsonl" {
                files.append(fileURL)
            }
        }

        return files
    }

}

// MARK: - Decodable Types for Conversation Entries

private struct UsageInfo: Decodable {
    let inputTokens: Int?
    let outputTokens: Int?
    let cacheCreationInputTokens: Int?
    let cacheReadInputTokens: Int?
    let cacheCreation: CacheCreationBreakdown?

    /// Cache-creation tokens written with a 1-hour TTL — billed higher than 5-minute writes.
    var cacheCreation1hTokens: Int {
        cacheCreation?.ephemeral1hInputTokens ?? 0
    }

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case cacheCreationInputTokens = "cache_creation_input_tokens"
        case cacheReadInputTokens = "cache_read_input_tokens"
        case cacheCreation = "cache_creation"
    }
}

private struct CacheCreationBreakdown: Decodable {
    let ephemeral1hInputTokens: Int?

    enum CodingKeys: String, CodingKey {
        case ephemeral1hInputTokens = "ephemeral_1h_input_tokens"
    }
}

/// Extended entry type for full parsing with session and model info.
private struct ParsedEntry: Decodable {
    let type: String?
    let customTitle: String?
    let timestamp: String?
    let sessionId: String?
    let cwd: String?
    let message: ParsedMessageContent?

    /// Unique key for deduplication: the message id alone, nil without one.
    ///
    /// ccusage pairs it with requestId, but local servers send none, and then every repeated line
    /// of a message counted again. message.id is unique on its own: in a week of this Mac's logs
    /// (47,946 ids) none had two request ids, so Claude's totals are unchanged.
    var dedupeKey: String? { message?.id }

    enum CodingKeys: String, CodingKey {
        case type
        case customTitle
        case timestamp
        case sessionId
        case cwd
        case message
    }
}

private struct ParsedMessageContent: Decodable {
    let id: String?
    let model: String?
    let usage: UsageInfo?
}
