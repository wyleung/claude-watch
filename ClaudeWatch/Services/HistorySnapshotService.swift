import Foundation
import OSLog

private let snapshotLogger = Logger(subsystem: "com.claudewatch.app", category: "snapshot")

/// Writes a plain-text mirror of the stored daily history to the backup folder.
///
/// The store is a single SQLite file, and it is the only record of usage older than Claude Code's
/// log-retention window. A JSONL sidecar costs almost nothing (a few hundred bytes per day), survives
/// every failure mode that makes SwiftData refuse to open the store at all (schema mismatch, torn
/// WAL, corrupt page), and can be read by anything. Snapshots are dated and rotated, so a bad write
/// can never be the last surviving copy.
///
/// Lines are `BackupDay` objects, the same type an explicit export uses, which means any snapshot can
/// be restored through the normal restore flow.
enum HistorySnapshotService {
    /// How many dated snapshots to keep. They are small; the depth is for recovering from a bad day
    /// rather than for saving space.
    static let keepCount = 30

    /// Mirrors `days` into `<folder>/history-<today>.jsonl`.
    ///
    /// Refuses to write an empty snapshot: "zero days" is far more likely to mean something went
    /// wrong upstream than that the user genuinely has no history, and overwriting a good snapshot
    /// with an empty one would destroy the very thing this exists to protect.
    static func write(days: [BackupDay], to folder: URL, today: String) {
        guard !days.isEmpty else {
            snapshotLogger.warning("Refusing to write an empty history snapshot.")
            return
        }

        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            var body = Data()
            for day in days.sorted(by: { $0.date < $1.date }) {
                body.append(try encoder.encode(day))
                body.append(0x0A)
            }

            // Write to a temp file and replace, so an interrupted write cannot truncate the
            // previous snapshot into uselessness.
            let destination = folder.appending(path: "history-\(today).jsonl")
            let temporary = folder.appending(path: "history-\(today).jsonl.partial")
            try body.write(to: temporary, options: .atomic)
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)

            rotate(in: folder)
        } catch {
            // A failed snapshot must never fail the poll — the store is still the primary record.
            snapshotLogger.error("History snapshot failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func rotate(in folder: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil
        ) else { return }

        let snapshots = files
            .filter { $0.lastPathComponent.hasPrefix("history-") && $0.pathExtension == "jsonl" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }

        for stale in snapshots.dropFirst(keepCount) {
            try? FileManager.default.removeItem(at: stale)
        }
    }
}
