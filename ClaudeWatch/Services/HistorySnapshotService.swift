import Foundation
import OSLog

private let snapshotLogger = Logger(subsystem: "com.claudewatch.app", category: "snapshot")

/// Writes a plain-text mirror of the stored daily history next to the SwiftData store.
///
/// The store is a single SQLite file with no automatic backup anywhere — and it is the only record
/// of usage older than Claude Code's log-retention window. A JSONL sidecar costs almost nothing
/// (a few hundred bytes per day), survives every failure mode that makes SwiftData itself refuse
/// to open (schema mismatch, torn WAL, corrupt page), and can be read by anything. Snapshots are
/// dated and rotated, so a bad write can never be the last surviving copy.
enum HistorySnapshotService {
    /// How many dated snapshots to keep. They are tiny; the depth is for recovering from a bad
    /// day rather than for saving space.
    static let keepCount = 30

    struct ModelSnapshot: Codable {
        let modelName: String
        let inputTokens: Int
        let outputTokens: Int
        let cacheCreationTokens: Int
        let cacheCreation1hTokens: Int
        let cacheReadTokens: Int
        let cost: Double
    }

    struct DaySnapshot: Codable {
        let date: String
        let inputTokens: Int
        let outputTokens: Int
        let cacheCreationTokens: Int
        let cacheReadTokens: Int
        let totalTokens: Int
        let totalCost: Double
        let models: [ModelSnapshot]
    }

    /// Mirrors `days` into `<storeDirectory>/snapshots/history-<today>.jsonl`.
    ///
    /// Refuses to write an empty snapshot: "zero days" is far more likely to mean something went
    /// wrong upstream than that the user genuinely has no history, and overwriting a good snapshot
    /// with an empty one would destroy the very thing this exists to protect.
    static func write(days: [DaySnapshot], storeDirectory: URL, today: String) {
        guard !days.isEmpty else {
            snapshotLogger.warning("Refusing to write an empty history snapshot.")
            return
        }

        let directory = storeDirectory.appending(path: "snapshots")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var body = Data()
            for day in days.sorted(by: { $0.date < $1.date }) {
                body.append(try encoder.encode(day))
                body.append(0x0A)
            }

            // Write to a temp file and replace, so an interrupted write cannot truncate the
            // previous snapshot into uselessness.
            let destination = directory.appending(path: "history-\(today).jsonl")
            let temporary = directory.appending(path: "history-\(today).jsonl.partial")
            try body.write(to: temporary, options: .atomic)
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)

            rotate(in: directory)
        } catch {
            // A failed snapshot must never fail the poll — the store is still the primary record.
            snapshotLogger.error("History snapshot failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func rotate(in directory: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return }

        let snapshots = files
            .filter { $0.lastPathComponent.hasPrefix("history-") && $0.pathExtension == "jsonl" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }

        for stale in snapshots.dropFirst(keepCount) {
            try? FileManager.default.removeItem(at: stale)
        }
    }
}
