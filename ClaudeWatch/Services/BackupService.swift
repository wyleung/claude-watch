import Foundation
import SwiftData
import AppKit
import UniformTypeIdentifiers

/// Exporting usage history to a restorable file, and loading one back.
///
/// Restoring is the only operation in the app that can *reduce* stored history, so it is deliberately
/// two-stage: read and analyse the file, show what overlaps what, then apply a strategy the user
/// picked with that in front of them. Nothing is written before a strategy is chosen.
@MainActor
enum BackupService {

    // MARK: - Encoding

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    static func makeDocument(from days: [DailyUsage], now: Date) -> BackupDocument {
        BackupDocument(
            days: days.sorted { $0.date < $1.date }.map(BackupDay.init(from:)),
            exportedAt: now,
            appBuild: AppBuildInfo.label
        )
    }

    static func encode(_ document: BackupDocument) throws -> Data {
        try encoder().encode(document)
    }

    /// Reads either a full export document or a bare JSONL day-per-line file.
    ///
    /// Accepting both means the rotating snapshots written beside the store are restorable with the
    /// same code path, which matters because for most of this app's life those were the only backups
    /// that existed.
    static func decodeDays(from data: Data) throws -> [BackupDay] {
        let decoder = decoder()

        if let document = try? decoder.decode(BackupDocument.self, from: data) {
            guard document.formatVersion <= BackupFormat.currentVersion else {
                throw BackupError.newerFormat(document.formatVersion)
            }
            return document.days
        }

        // Fall back to JSONL: one day object per line.
        var days: [BackupDay] = []
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let day = try? decoder.decode(BackupDay.self, from: Data(line)) else { continue }
            days.append(day)
        }
        guard !days.isEmpty else { throw BackupError.unrecognisedFile }
        return days
    }

    // MARK: - Writing

    /// Writes a backup into `folder`, returning the file written.
    @discardableResult
    static func writeBackup(days: [DailyUsage], to folder: URL, now: Date) throws -> URL {
        guard !days.isEmpty else { throw BackupError.nothingToExport }

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try encode(makeDocument(from: days, now: now))

        let stamp = Formatters.dateString(from: now)
        let url = folder.appending(path: "claude-watch-backup-\(stamp).json")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Writes a backup to a location the user picks. Returns the file written, or nil if cancelled.
    static func saveBackupViaPanel(days: [DailyUsage], now: Date) async throws -> URL? {
        guard !days.isEmpty else { throw BackupError.nothingToExport }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "claude-watch-backup-\(Formatters.dateString(from: now)).json"
        panel.title = "Export Usage Backup"
        panel.message = "Saves every stored day, including model, hourly and session breakdowns."

        guard await present(panel) == .OK, let url = panel.url else { return nil }
        try encode(makeDocument(from: days, now: now)).write(to: url, options: .atomic)
        return url
    }

    /// Lets the user pick a folder for backups. Returns nil if cancelled.
    static func chooseBackupFolder() async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = "Choose Backup Folder"
        panel.message = "Automatic backups and one-click exports are written here."
        panel.directoryURL = BackupLocation.folder

        guard await present(panel) == .OK, let url = panel.urls.first else { return nil }
        return url
    }

    // MARK: - Reading

    /// Opens a backup file and decodes it, without touching the store.
    static func loadViaPanel() async throws -> (url: URL, days: [BackupDay])? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = "Choose Backup to Restore"
        panel.message = "A backup export, or one of the automatic snapshot files."
        panel.directoryURL = BackupLocation.folder
        // Snapshots use a .jsonl extension that macOS does not map to a known type, so the panel is
        // left unrestricted and the file is validated by decoding it instead.
        panel.treatsFilePackagesAsDirectories = true

        guard await present(panel) == .OK, let url = panel.urls.first else { return nil }
        let data = try Data(contentsOf: url)
        return (url, try decodeDays(from: data))
    }

    // MARK: - Analysis

    /// What a file contains, and how it lines up with what is already stored.
    struct Analysis {
        var incomingDays: [BackupDay]

        var fileDayCount: Int
        var fileFirstDay: String?
        var fileLastDay: String?
        var fileTotalCost: Double

        var storeDayCount: Int
        var storeFirstDay: String?
        var storeLastDay: String?
        var storeTotalCost: Double

        /// Days present in both, and the days unique to each side.
        var overlappingDays: [String]
        var daysOnlyInFile: [String]
        var daysOnlyInStore: [String]

        /// Among overlapping days, how the file's totals compare to what is stored.
        var overlapFileHigher: Int
        var overlapFileLower: Int
        var overlapEqual: Int

        var costOnlyInFile: Double
        /// Total the store would give up if overlapping days were overwritten with lower values.
        var costLostByOverwriting: Double

        var hasOverlap: Bool { !overlappingDays.isEmpty }
        /// True when importing as-is would actually reduce something.
        var overwritingWouldLoseData: Bool { overlapFileLower > 0 || costLostByOverwriting > 0 }
    }

    static func analyse(incoming: [BackupDay], existing: [DailyUsage]) -> Analysis {
        let incomingByDate = Dictionary(incoming.map { ($0.date, $0) }, uniquingKeysWith: { _, latest in latest })
        let existingByDate = Dictionary(existing.map { ($0.date, $0) }, uniquingKeysWith: { _, latest in latest })

        let incomingDates = Set(incomingByDate.keys)
        let existingDates = Set(existingByDate.keys)

        let overlapping = incomingDates.intersection(existingDates).sorted()
        var higher = 0, lower = 0, equal = 0, costLost = 0.0
        for date in overlapping {
            guard let file = incomingByDate[date], let stored = existingByDate[date] else { continue }
            if file.totalTokens > stored.totalTokens {
                higher += 1
            } else if file.totalTokens < stored.totalTokens {
                lower += 1
                costLost += max(0, stored.totalCost - file.totalCost)
            } else {
                equal += 1
            }
        }

        let onlyInFile = incomingDates.subtracting(existingDates).sorted()

        return Analysis(
            incomingDays: incoming,
            fileDayCount: incomingByDate.count,
            fileFirstDay: incomingDates.min(),
            fileLastDay: incomingDates.max(),
            fileTotalCost: incomingByDate.values.reduce(0) { $0 + $1.totalCost },
            storeDayCount: existingByDate.count,
            storeFirstDay: existingDates.min(),
            storeLastDay: existingDates.max(),
            storeTotalCost: existingByDate.values.reduce(0) { $0 + $1.totalCost },
            overlappingDays: overlapping,
            daysOnlyInFile: onlyInFile,
            daysOnlyInStore: existingDates.subtracting(incomingDates).sorted(),
            overlapFileHigher: higher,
            overlapFileLower: lower,
            overlapEqual: equal,
            costOnlyInFile: onlyInFile.compactMap { incomingByDate[$0]?.totalCost }.reduce(0, +),
            costLostByOverwriting: costLost
        )
    }

    // MARK: - Applying

    enum Strategy {
        /// Write every day in the file, overwriting any day that already exists.
        case asIs
        /// Insert only the days the store does not have. Existing days are never touched.
        case differenceOnly
        /// Delete all stored history and ingest state, then load the file.
        case replaceAll
    }

    struct Outcome {
        var inserted = 0
        var overwritten = 0
        var skipped = 0
        var deleted = 0
        var clearedIngestState = false
    }

    @discardableResult
    static func apply(
        _ days: [BackupDay],
        strategy: Strategy,
        context: ModelContext
    ) throws -> Outcome {
        var outcome = Outcome()

        if strategy == .replaceAll {
            let existing = try context.fetch(FetchDescriptor<DailyUsage>())
            outcome.deleted = existing.count
            for day in existing { context.delete(day) }
            // Ingest state describes a store that no longer exists. Clearing it lets the next poll
            // re-derive whatever the logs still cover on top of the restored history, rather than
            // leaving cursors parked past entries the restored rows never accounted for.
            try context.delete(model: ParsedFileCursor.self)
            try context.delete(model: SeenMessageKey.self)
            outcome.clearedIngestState = true
            try context.save()
        }

        for day in days.sorted(by: { $0.date < $1.date }) {
            let date = day.date
            let existing = try context.fetch(
                FetchDescriptor<DailyUsage>(predicate: #Predicate { $0.date == date })
            ).first

            guard let stored = existing else {
                insert(day, into: context)
                outcome.inserted += 1
                continue
            }
            // The whole point of this strategy: a day already on record is never rewritten.
            if strategy == .differenceOnly {
                outcome.skipped += 1
                continue
            }
            overwrite(stored, with: day, in: context)
            outcome.overwritten += 1
        }

        try context.save()
        return outcome
    }

    private static func insert(_ day: BackupDay, into context: ModelContext) {
        let usage = DailyUsage(
            date: day.date,
            inputTokens: day.inputTokens,
            outputTokens: day.outputTokens,
            cacheCreationTokens: day.cacheCreationTokens,
            cacheReadTokens: day.cacheReadTokens,
            totalTokens: day.totalTokens,
            totalCost: day.totalCost
        )
        context.insert(usage)
        populate(usage, from: day)
    }

    private static func overwrite(_ usage: DailyUsage, with day: BackupDay, in context: ModelContext) {
        for model in usage.modelBreakdowns { context.delete(model) }
        for hour in usage.hourlyBreakdowns { context.delete(hour) }
        for session in usage.sessions { context.delete(session) }
        usage.modelBreakdowns = []
        usage.hourlyBreakdowns = []
        usage.sessions = []

        usage.inputTokens = day.inputTokens
        usage.outputTokens = day.outputTokens
        usage.cacheCreationTokens = day.cacheCreationTokens
        usage.cacheReadTokens = day.cacheReadTokens
        usage.totalTokens = day.totalTokens
        usage.totalCost = day.totalCost
        populate(usage, from: day)
    }

    private static func populate(_ usage: DailyUsage, from day: BackupDay) {
        usage.lastUpdated = day.lastUpdated ?? Date()

        for model in day.models {
            usage.modelBreakdowns.append(ModelUsage(
                modelName: model.modelName,
                inputTokens: model.inputTokens,
                outputTokens: model.outputTokens,
                cacheCreationTokens: model.cacheCreationTokens,
                cacheReadTokens: model.cacheReadTokens,
                cost: model.cost,
                cacheCreation1hTokens: model.cacheCreation1hTokens
            ))
            usage.modelBreakdowns.last?.turns = model.turns ?? 0
            usage.modelBreakdowns.last?.asIfCosts = model.asIfCosts ?? [:]
        }
        for hour in day.hourly {
            usage.hourlyBreakdowns.append(HourlyUsage(
                hour: hour.hour,
                inputTokens: hour.inputTokens,
                outputTokens: hour.outputTokens,
                cacheCreationTokens: hour.cacheCreationTokens,
                cacheReadTokens: hour.cacheReadTokens
            ))
        }
        for session in day.sessions {
            usage.sessions.append(SessionUsage(
                sessionId: session.sessionId,
                inputTokens: session.inputTokens,
                outputTokens: session.outputTokens,
                cacheCreationTokens: session.cacheCreationTokens,
                cacheReadTokens: session.cacheReadTokens,
                totalTokens: session.totalTokens,
                totalCost: session.totalCost,
                lastActivity: session.lastActivity,
                modelsUsed: session.modelsUsed,
                projectPath: session.projectPath
            ))
            if let row = usage.sessions.last {
                row.projectFolder = session.projectFolder
                row.title = session.title
                row.turns = session.turns ?? 0
                row.localTurns = session.localTurns ?? 0
                row.localInputTokens = session.localInputTokens ?? 0
                row.localOutputTokens = session.localOutputTokens ?? 0
                row.localCacheCreationTokens = session.localCacheCreationTokens ?? 0
                row.localCacheReadTokens = session.localCacheReadTokens ?? 0
                row.asIfCosts = session.asIfCosts ?? [:]
            }
        }
    }

    // MARK: - Panels

    /// Presents a panel as a sheet on the active window, falling back to a modal panel when no
    /// window exists (this is a menu-bar agent, so a key/main window is not guaranteed).
    ///
    /// Takes `NSSavePanel` rather than being overloaded, since `NSOpenPanel` is a subclass.
    private static func present(_ panel: NSSavePanel) async -> NSApplication.ModalResponse {
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            return await panel.beginSheetModal(for: window)
        }
        return panel.runModal()
    }
}

enum BackupError: LocalizedError {
    case nothingToExport
    case unrecognisedFile
    case newerFormat(Int)

    var errorDescription: String? {
        switch self {
        case .nothingToExport:
            return "There is no usage history to export yet."
        case .unrecognisedFile:
            return "That file is not a Claude Watch backup — no usage days could be read from it."
        case .newerFormat(let version):
            return "That backup uses format version \(version), which this build does not understand. Update Claude Watch and try again."
        }
    }
}
