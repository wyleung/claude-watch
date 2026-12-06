import Foundation
import SwiftData
import Observation

@Observable
@MainActor
final class PollingService {
    var isPolling = false
    var lastPollTime: Date?
    var lastError: String?
    var pollingIntervalMinutes: Int = AppConstants.defaultPollingIntervalMinutes

    private var timer: Timer?
    private var hasStarted = false
    private let ccUsageService: CCUsageService
    private let modelContainer: ModelContainer
    private let snapshotsEnabled: Bool

    /// - Parameter snapshotsEnabled: whether to mirror history to the backup folder after a poll.
    ///   Tests turn this off; they use an in-memory store and must not write real backup files.
    init(
        ccUsageService: CCUsageService,
        modelContainer: ModelContainer,
        snapshotsEnabled: Bool = true
    ) {
        self.ccUsageService = ccUsageService
        self.modelContainer = modelContainer
        self.snapshotsEnabled = snapshotsEnabled
        // SettingsView persists the interval through @AppStorage, but nothing read it back, so
        // every launch silently reverted to the 5-minute default.
        let stored = UserDefaults.standard.integer(forKey: "pollingInterval")
        if stored > 0 {
            self.pollingIntervalMinutes = stored
        }
    }

    func startPolling() {
        guard !hasStarted else { return }
        hasStarted = true
        Task { await pollNow() }
        scheduleTimer()
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    func updateInterval(_ minutes: Int) {
        pollingIntervalMinutes = minutes
        stopPolling()
        scheduleTimer()
    }

    func pollNow() async {
        guard !isPolling else { return }
        isPolling = true
        lastError = nil

        do {
            try await ingest()
            lastPollTime = Date()
        } catch {
            lastError = error.localizedDescription
            // Discard any pending changes so the next poll starts from a clean snapshot.
            modelContainer.mainContext.rollback()
        }

        isPolling = false
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let interval = TimeInterval(pollingIntervalMinutes * 60)
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                await self.pollNow()
            }
        }
    }

    // MARK: - Incremental Ingestion

    /// Snapshots the current store, ingests only newly-appended log bytes, and applies the
    /// resulting per-day deltas. A detected file truncation triggers a one-time full rebuild.
    private func ingest() async throws {
        let context = modelContainer.mainContext
        let calendar = Calendar.current
        let now = Date()

        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "yyyy-MM-dd"

        func dayString(daysAgo days: Int) -> String {
            let date = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -(days - 1), to: now) ?? now)
            return dayFormatter.string(from: date)
        }

        // Lower bound for ingestion. Empty string keeps everything (no day sorts before "").
        let sinceDay = AppConstants.rollingFetchDays.map { dayString(daysAgo: $0) } ?? ""

        // Optional retention bound for daily history (nil = keep forever). Never prune inside the
        // fetch window, since a file's cursor has advanced past those bytes and couldn't rebuild.
        let historyPruneDay: String? = AppConstants.maxHistoryDays.map {
            dayString(daysAgo: max($0, AppConstants.rollingFetchDays ?? $0))
        }

        // Dedup keys are always bounded (source logs don't outlive this), independent of history.
        let seenKeyPruneDay = dayString(daysAgo: AppConstants.seenKeyRetentionDays)

        // Snapshot current DB state to feed the parser.
        let cursorRows = try context.fetch(FetchDescriptor<ParsedFileCursor>())
        var cursorMap: [String: FileCursor] = [:]
        for c in cursorRows {
            cursorMap[c.path] = FileCursor(byteOffset: c.byteOffset, lastSize: c.lastSize, lastModified: c.lastModified)
        }

        let dayRows = try context.fetch(FetchDescriptor<DailyUsage>())
        var dayTotals: [String: [String: ModelTokenTotals]] = [:]
        var dayHours: [String: [Int: HourTokenTotals]] = [:]
        for d in dayRows {
            var models: [String: ModelTokenTotals] = [:]
            for mb in d.modelBreakdowns {
                models[mb.modelName] = ModelTokenTotals(
                    inputTokens: mb.inputTokens,
                    outputTokens: mb.outputTokens,
                    cacheCreationTokens: mb.cacheCreationTokens,
                    cacheCreation1hTokens: mb.cacheCreation1hTokens,
                    cacheReadTokens: mb.cacheReadTokens,
                    turns: mb.turns,
                    asIf: mb.asIfCosts
                )
            }
            dayTotals[d.date] = models

            var hours: [Int: HourTokenTotals] = [:]
            for hb in d.hourlyBreakdowns {
                hours[hb.hour] = HourTokenTotals(
                    inputTokens: hb.inputTokens,
                    outputTokens: hb.outputTokens,
                    cacheCreationTokens: hb.cacheCreationTokens,
                    cacheReadTokens: hb.cacheReadTokens
                )
            }
            dayHours[d.date] = hours
        }

        let seenRows = try context.fetch(FetchDescriptor<SeenMessageKey>())
        var seenSet = Set<String>(minimumCapacity: seenRows.count)
        for s in seenRows { seenSet.insert(s.key) }

        // With no cursors there is no incremental basis: every file is read from offset 0, so day
        // totals must be rebuilt from scratch. Passing empty existing state (rather than the day
        // rows) is what prevents double-counting — including when upgrading a store written by the
        // earlier, pre-cursor layout, whose day rows would otherwise be added to a full re-parse.
        //
        // Cursors from older counting rules are no basis either: the bytes behind them were counted
        // differently, so they are re-read once from offset 0 under the current rules.
        let fullParse = cursorRows.isEmpty
            || cursorRows.contains { $0.ingestVersion < ParsedFileCursor.currentIngestVersion }

        // An incremental pass must not re-read days whose dedup keys have already been pruned.
        // Resuming or forking a session copies old entries — original timestamps and ids — into a
        // new file; with no surviving key to match, they would be added a second time on top of a
        // day total that is already complete. Days below the key horizon are sealed. A full parse
        // is exempt: it recomputes from empty, so there is nothing to double-count against.
        let firstPassSince = fullParse ? sinceDay : max(sinceDay, seenKeyPruneDay)

        var result = await ccUsageService.ingestIncremental(
            // A full parse reads every file from byte 0: older cursors would have it read only the
            // bytes past them, against empty totals, and the rebuild would then keep cursors for
            // just the files that changed, so the next pass re-read the rest on top of the store.
            state: IngestState(
                cursors: fullParse ? [:] : cursorMap,
                dayModels: fullParse ? [:] : dayTotals,
                dayHours: fullParse ? [:] : dayHours,
                seenKeys: fullParse ? [] : seenSet
            ),
            sinceDay: firstPassSince
        )

        // Abort before touching a single row if the logs could not be read. Pruning or rebuilding
        // on the strength of a failed read is precisely how two polls can erase months of history.
        if result.enumerationFailed { throw CCUsageError.logDirectoryUnreadable }
        guard !result.presentPaths.isEmpty else { throw CCUsageError.noLogFilesFound }

        if result.needsFullRebuild || fullParse {
            // Rebuild path. Only the derived *ingest state* is cleared — cursors and dedup keys,
            // both cheaply reconstructed from the logs — in their own transaction so re-inserting
            // the same #Unique keys can't collide with the rows being deleted.
            //
            // Day rows are deliberately left in place. A rebuild can only see the logs still on
            // disk, and Claude Code deletes those after `cleanupPeriodDays`, so days below the
            // recoverable floor exist nowhere else in the world. apply() upserts every day the
            // logs can account for, which means the days absent from the result are exactly the
            // days that must survive untouched.
            for c in cursorRows { context.delete(c) }
            for s in seenRows { context.delete(s) }
            try context.save()

            if result.needsFullRebuild {
                // A tracked file shrank: the first pass ran against now-stale state, so recompute
                // cleanly from empty. (A fullParse result is already computed from empty above.)
                result = await ccUsageService.ingestIncremental(
                    state: IngestState(),
                    sinceDay: sinceDay
                )
                if result.enumerationFailed { throw CCUsageError.logDirectoryUnreadable }
            }
            try apply(result, context: context, isRebuild: true)
        } else {
            try apply(result, context: context)

            // Prune daily history only when a retention bound is set (nil = keep forever). Skip
            // days we just re-priced — guard explicitly so a window change can never delete a day
            // apply() just wrote.
            if let historyPruneDay {
                let changedDays = Set(result.changedDayAggregates.keys)
                for d in dayRows where d.date < historyPruneDay && !changedDays.contains(d.date) {
                    context.delete(d)
                }
            }
            // Dedup keys are always bounded, independent of history retention.
            for s in seenRows where s.day < seenKeyPruneDay {
                context.delete(s)
            }
            // Garbage-collect cursors for log files that have since been deleted/cleaned up.
            // Confirm absence on disk too: presentPaths reflects a single enumeration, and a
            // cursor is the only thing stopping a surviving file from being re-read from byte 0.
            let fileManager = FileManager.default
            for c in cursorRows
            where !result.presentPaths.contains(c.path) && !fileManager.fileExists(atPath: c.path) {
                context.delete(c)
            }
        }

        try context.save()

        // Mirror the committed history to a plain-text sidecar. Cheap insurance: that file stays
        // readable even in the cases where SwiftData refuses to open the store at all.
        writeSnapshot(context: context, today: dayFormatter.string(from: now))
    }

    /// Copies every stored day into a dated JSONL snapshot in the backup folder.
    ///
    /// The folder is resolved per write rather than captured at init, so changing it in Settings
    /// takes effect on the next poll without restarting the app.
    private func writeSnapshot(context: ModelContext, today: String) {
        guard snapshotsEnabled,
              let rows = try? context.fetch(FetchDescriptor<DailyUsage>()) else { return }

        HistorySnapshotService.write(
            days: rows.map(BackupDay.init(from:)),
            to: BackupLocation.folder,
            today: today
        )
    }

    /// Applies one ingest result: upserts changed days, advances cursors, persists new dedup keys.
    ///
    /// On a rebuild, a stored day is only overwritten when the recomputed totals are at least as
    /// large as what is already there. A rebuild sees only the logs still on disk, so a day whose
    /// transcripts have been partly cleaned up recomputes *smaller* than the truth — and for those
    /// days the stored row is the only surviving record. Never trade it down.
    private func apply(_ result: IngestResult, context: ModelContext, isRebuild: Bool = false) throws {
        for (date, models) in result.changedDayAggregates {
            // Totals are summed before any mutation so the preservation check below can compare
            // against the stored row while it is still intact.
            var input = 0, output = 0, cacheCreate = 0, cacheRead = 0, cost = 0.0
            for m in models {
                input += m.inputTokens
                output += m.outputTokens
                cacheCreate += m.cacheCreationTokens
                cacheRead += m.cacheReadTokens
                cost += m.cost
            }
            let total = input + output + cacheCreate + cacheRead

            let targetDate = date
            let descriptor = FetchDescriptor<DailyUsage>(
                predicate: #Predicate { $0.date == targetDate }
            )
            let existing = try context.fetch(descriptor).first

            if isRebuild, let existing, total < existing.totalTokens {
                let claude = models.filter { !HostedPrices.isLocal($0.modelName) }.reduce(0) { $0 + $1.totalTokens }
                if !existing.mayBeLowered(byRecountWithClaudeTokens: claude) { continue }
            }

            let usage: DailyUsage
            if let existing {
                usage = existing
                for mb in usage.modelBreakdowns { context.delete(mb) }
                usage.modelBreakdowns = []
            } else {
                usage = DailyUsage(
                    date: date, inputTokens: 0, outputTokens: 0,
                    cacheCreationTokens: 0, cacheReadTokens: 0, totalTokens: 0, totalCost: 0
                )
                context.insert(usage)
            }

            for m in models {
                usage.modelBreakdowns.append(ModelUsage(
                    modelName: m.modelName,
                    inputTokens: m.inputTokens,
                    outputTokens: m.outputTokens,
                    cacheCreationTokens: m.cacheCreationTokens,
                    cacheReadTokens: m.cacheReadTokens,
                    cost: m.cost,
                    cacheCreation1hTokens: m.cacheCreation1hTokens
                ))
                usage.modelBreakdowns.last?.turns = m.turns
                usage.modelBreakdowns.last?.asIfCosts = m.asIfCosts
            }
            usage.inputTokens = input
            usage.outputTokens = output
            usage.cacheCreationTokens = cacheCreate
            usage.cacheReadTokens = cacheRead
            usage.totalTokens = total
            usage.totalCost = cost
            usage.lastUpdated = Date()

            // Hourly totals arrive cumulative (the pass folds new bytes into the stored values),
            // so they replace outright.
            if let hours = result.changedDayHours[date] {
                for hb in usage.hourlyBreakdowns { context.delete(hb) }
                usage.hourlyBreakdowns = []
                for h in hours {
                    usage.hourlyBreakdowns.append(HourlyUsage(
                        hour: h.hour,
                        inputTokens: h.inputTokens,
                        outputTokens: h.outputTokens,
                        cacheCreationTokens: h.cacheCreationTokens,
                        cacheReadTokens: h.cacheReadTokens
                    ))
                }
            }

            // Sessions arrive as this pass's contribution only, so they add to what is stored. A
            // rebuild is the exception: it re-read everything, so its numbers are the whole truth
            // and the stale rows must go first.
            if let sessions = result.changedDaySessions[date] {
                if isRebuild {
                    for s in usage.sessions { context.delete(s) }
                    usage.sessions = []
                }
                for delta in sessions {
                    if let existing = usage.sessions.first(where: { $0.sessionId == delta.sessionId }) {
                        existing.inputTokens += delta.inputTokens
                        existing.outputTokens += delta.outputTokens
                        existing.cacheCreationTokens += delta.cacheCreationTokens
                        existing.cacheReadTokens += delta.cacheReadTokens
                        existing.totalTokens += delta.totalTokens
                        existing.totalCost += delta.cost
                        existing.modelsUsed = Array(Set(existing.modelsUsed).union(delta.modelsUsed)).sorted()
                        if delta.lastActivity > existing.lastActivity {
                            existing.lastActivity = delta.lastActivity
                        }
                        if let path = delta.projectPath { existing.projectPath = path }
                        existing.addSplit(delta)
                    } else {
                        usage.sessions.append(SessionUsage(
                            sessionId: delta.sessionId,
                            inputTokens: delta.inputTokens,
                            outputTokens: delta.outputTokens,
                            cacheCreationTokens: delta.cacheCreationTokens,
                            cacheReadTokens: delta.cacheReadTokens,
                            totalTokens: delta.totalTokens,
                            totalCost: delta.cost,
                            lastActivity: delta.lastActivity,
                            modelsUsed: delta.modelsUsed,
                            projectPath: delta.projectPath
                        ))
                        usage.sessions.last?.addSplit(delta)
                    }
                }
            }
        }

        let touched = Set(result.changedDaySessions.values.flatMap { $0.map(\.sessionId) })
        try applyTitles(result.sessionTitles, touched: touched, context: context)

        for (path, cursor) in result.updatedCursors {
            let targetPath = path
            let descriptor = FetchDescriptor<ParsedFileCursor>(
                predicate: #Predicate { $0.path == targetPath }
            )
            if let existing = try context.fetch(descriptor).first {
                existing.byteOffset = cursor.byteOffset
                existing.lastSize = cursor.lastSize
                existing.lastModified = cursor.lastModified
                existing.ingestVersion = ParsedFileCursor.currentIngestVersion
            } else {
                let row = ParsedFileCursor(
                    path: path,
                    byteOffset: cursor.byteOffset,
                    lastSize: cursor.lastSize,
                    lastModified: cursor.lastModified
                )
                row.ingestVersion = ParsedFileCursor.currentIngestVersion
                context.insert(row)
            }
        }

        for record in result.newSeenKeys {
            context.insert(SeenMessageKey(key: record.key, day: record.day))
        }
    }

    /// Names every stored row of a session: a name is per session, not per day, and its
    /// `custom-title` line may sit in bytes an earlier pass read. A session row that has none
    /// takes the name its other days already have.
    private func applyTitles(_ titles: [String: String], touched: Set<String>, context: ModelContext) throws {
        let ids = Array(touched.union(titles.keys))
        guard !ids.isEmpty else { return }
        let rows = try context.fetch(FetchDescriptor<SessionUsage>(predicate: #Predicate { ids.contains($0.sessionId) }))
        var known: [String: String] = [:]
        for row in rows { if let title = row.title { known[row.sessionId] = title } }
        known.merge(titles) { _, new in new }
        for row in rows {
            if let title = known[row.sessionId], row.title != title { row.title = title }
        }
    }
}
