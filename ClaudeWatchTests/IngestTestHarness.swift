import Foundation
import SwiftData
// The app's PRODUCT_NAME is "Claude Watch", so its Swift module is Claude_Watch. Importing that
// name directly rather than renaming the module, since the module name is not worth changing on a
// shipping app that owns an irreplaceable store.
@testable import Claude_Watch

/// Drives the real ingest pipeline against a throwaway log directory and an in-memory store.
///
/// Everything the tests exercise goes through the production path — `PollingService.pollNow()`,
/// `CCUsageService`, `ConversationService.parseTail` — because the bugs worth protecting against
/// live in how those pieces interact (a rebuild deciding what to delete, a cursor deciding what to
/// re-read), not in any one function in isolation.
@MainActor
final class IngestTestHarness {
    let claudeRoot: URL
    let projectsDir: URL
    let container: ModelContainer
    let polling: PollingService

    /// Round numbers so an expected cost can be written by hand: $1 per 1000 input tokens,
    /// $10 per 1000 output, $2 per 1000 cache-creation, $0.10 per 1000 cache-read.
    static let testModel = "claude-sonnet-4-20250514"
    static let testPricing: [String: ModelPricing] = [
        testModel: ModelPricing(
            inputCostPerToken: 0.001,
            outputCostPerToken: 0.01,
            cacheCreationCostPerToken: 0.002,
            cacheCreationCostPerToken1h: 0.004,
            cacheReadCostPerToken: 0.0001,
            inputCostAbove200k: nil,
            outputCostAbove200k: nil
        )
    ]

    /// As-if prices per million tokens, round enough to work out by hand. "big" has a long-prompt
    /// tier, as Haiku 5.5 does; "plain" has no cache-write price, as Qwen3 Coder Next, and a
    /// second row from 2026-06-01, as a re-read price would add.
    static let testHostedPrices = try! HostedPrices(json: Data("""
    {"rows": [
      {"model": "big", "name": "Big", "provider": "Test", "validFrom": "2026-01-01", "readOn": "2026-01-01",
       "source": "test", "input": 1.0, "cacheWrite5m": 2.0, "cacheRead": 0.5, "output": 10.0,
       "above": {"promptTokens": 100000, "input": 3.0, "cacheWrite5m": 6.0, "cacheRead": 1.5, "output": 30.0}},
      {"model": "plain", "name": "Plain", "provider": "Test", "validFrom": "2026-01-01", "readOn": "2026-01-01",
       "source": "test", "input": 1.0, "cacheRead": 0.25, "output": 4.0},
      {"model": "plain", "name": "Plain", "provider": "Test", "validFrom": "2026-06-01", "readOn": "2026-06-01",
       "source": "test", "input": 2.0, "cacheRead": 0.5, "output": 8.0}
    ]}
    """.utf8))

    init() throws {
        claudeRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "claude-watch-tests-\(UUID().uuidString)")
        projectsDir = claudeRoot.appending(path: "projects")
        try FileManager.default.createDirectory(at: projectsDir, withIntermediateDirectories: true)

        let schema = Schema([
            DailyUsage.self, ModelUsage.self, SessionUsage.self, HourlyUsage.self,
            ParsedFileCursor.self, SeenMessageKey.self,
        ])
        container = try ModelContainer(
            for: schema,
            configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        )
        polling = PollingService(
            ccUsageService: CCUsageService(
                claudeDirectory: claudeRoot,
                pricingService: PricingService(fixedPricing: Self.testPricing),
                hostedPrices: Self.testHostedPrices
            ),
            modelContainer: container,
            snapshotsEnabled: false
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: claudeRoot)
    }

    var context: ModelContext { container.mainContext }

    // MARK: - Fixtures

    /// Builds one assistant log line. Ids default to fresh UUIDs so entries are distinct unless a
    /// test deliberately reuses them to exercise deduplication.
    static func entry(
        day: String,
        time: String = "12:00:00.000",
        model: String? = nil,
        sessionId: String = "session-1",
        cwd: String = "/tmp/project-alpha",
        messageId: String = UUID().uuidString,
        requestId: String? = UUID().uuidString,
        input: Int = 0,
        output: Int = 0,
        cacheCreation: Int = 0,
        cacheRead: Int = 0
    ) -> String {
        let usage = """
        {"input_tokens":\(input),"output_tokens":\(output),\
        "cache_creation_input_tokens":\(cacheCreation),"cache_read_input_tokens":\(cacheRead)}
        """
        let message = """
        {"id":"\(messageId)","model":"\(model ?? testModel)","usage":\(usage)}
        """
        // Local models served through Splash leave requestId out, so a nil drops the key entirely.
        let request = requestId.map { #","requestId":"\#($0)""# } ?? ""
        return """
        {"timestamp":"\(day)T\(time)Z","sessionId":"\(sessionId)","cwd":"\(cwd)"\
        \(request),"message":\(message)}
        """
    }

    /// Writes lines to a log file, replacing it or appending as Claude Code would.
    func writeLog(_ name: String, lines: [String], append: Bool = false) throws {
        let url = projectsDir.appending(path: name)
        // A name may hold a project folder and a subagents folder, as Claude Code lays them out.
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let body = lines.joined(separator: "\n") + "\n"
        if append, let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(body.utf8))
        } else {
            try Data(body.utf8).write(to: url)
        }
        // Cursors skip a file whose size and mtime both match the last pass. Real appends always
        // move mtime forward; writes inside one test can land in the same filesystem timestamp,
        // so nudge it to keep the skip check from hiding an intended change.
        try? FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(1)], ofItemAtPath: url.path
        )
    }

    /// Writes raw bytes, for exercising a partially-flushed trailing line.
    func writeRaw(_ name: String, contents: String) throws {
        let url = projectsDir.appending(path: name)
        try Data(contents.utf8).write(to: url)
        try? FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(1)], ofItemAtPath: url.path
        )
    }

    func deleteLog(_ name: String) throws {
        try FileManager.default.removeItem(at: projectsDir.appending(path: name))
    }

    // MARK: - Store helpers

    /// Inserts a day row directly, standing in for history whose source logs are long gone.
    @discardableResult
    func seedStoredDay(
        _ date: String,
        totalTokens: Int,
        cost: Double = 999,
        model: String? = nil
    ) throws -> DailyUsage {
        let day = DailyUsage(
            date: date, inputTokens: totalTokens, outputTokens: 0,
            cacheCreationTokens: 0, cacheReadTokens: 0,
            totalTokens: totalTokens, totalCost: cost
        )
        context.insert(day)
        day.modelBreakdowns.append(ModelUsage(
            modelName: model ?? Self.testModel,
            inputTokens: totalTokens, outputTokens: 0,
            cacheCreationTokens: 0, cacheReadTokens: 0, cost: cost
        ))
        try context.save()
        return day
    }

    func day(_ date: String) throws -> DailyUsage? {
        try context.fetch(FetchDescriptor<DailyUsage>(predicate: #Predicate { $0.date == date })).first
    }

    func allDays() throws -> [DailyUsage] {
        try context.fetch(FetchDescriptor<DailyUsage>())
    }

    func cursors() throws -> [ParsedFileCursor] {
        try context.fetch(FetchDescriptor<ParsedFileCursor>())
    }

    func seenKeys() throws -> [SeenMessageKey] {
        try context.fetch(FetchDescriptor<SeenMessageKey>())
    }

    /// A day string within the ingest window, offset from today.
    static func recentDay(daysAgo: Int = 1) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        let date = Calendar(identifier: .gregorian)
            .date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
        return formatter.string(from: date)
    }
}
