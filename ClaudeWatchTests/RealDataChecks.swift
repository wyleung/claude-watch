import XCTest
import SwiftData
import SwiftUI
import AppKit
@testable import Claude_Watch

/// CW-1's checks against this Mac's own data, run by hand and skipped otherwise. They only read
/// the logs; every store they write is in memory or a copy given to them.
///
///     TEST_RUNNER_TZ=UTC TEST_RUNNER_CW1_CLAUDE_DIR=~/.claude TEST_RUNNER_CW1_SPLIT_OUT=<file> \
///       TEST_RUNNER_CW1_PROJECT=<part of a project folder's name> \
///       xcodebuild test … -only-testing:ClaudeWatchTests/RealDataChecks/testWriteTheRealLogsSplit
///     TEST_RUNNER_CW1_CLAUDE_DIR=~/.claude TEST_RUNNER_CW1_STORE_COPY=<copy of the store> \
///       xcodebuild test … -only-testing:ClaudeWatchTests/RealDataChecks/testAStoreCopyOpensAndIsRecountedOnce
@MainActor
final class RealDataChecks: XCTestCase {
    private let env = ProcessInfo.processInfo.environment

    private static let schema = Schema([
        DailyUsage.self, ModelUsage.self, SessionUsage.self, HourlyUsage.self,
        ParsedFileCursor.self, SeenMessageKey.self,
    ])

    /// Never the real pricing service: that one fetches and writes the app's own pricing cache.
    private func polling(_ container: ModelContainer, claudeDir: String) -> PollingService {
        PollingService(
            ccUsageService: CCUsageService(
                claudeDirectory: URL(fileURLWithPath: claudeDir),
                pricingService: PricingService(fixedPricing: [:])
            ),
            modelContainer: container,
            snapshotsEnabled: false
        )
    }

    /// The Claude-against-local split of the real logs per UTC day, for the project folders whose
    /// name holds CW1_PROJECT, in token-split.py's field names: what compare-token-split.py reads.
    func testWriteTheRealLogsSplit() async throws {
        guard let dir = env["CW1_CLAUDE_DIR"], let out = env["CW1_SPLIT_OUT"], let project = env["CW1_PROJECT"] else {
            throw XCTSkip("set CW1_CLAUDE_DIR, CW1_SPLIT_OUT and CW1_PROJECT")
        }
        XCTAssertEqual(TimeZone.current.secondsFromGMT(), 0, "run with TZ=UTC: token-split.py's days are UTC days")

        let container = try ModelContainer(
            for: Self.schema, configurations: ModelConfiguration(schema: Self.schema, isStoredInMemoryOnly: true)
        )
        let service = polling(container, claudeDir: dir)
        await service.pollNow()
        XCTAssertNil(service.lastError)

        var rows: [String: [String: Int]] = [:]
        for day in try container.mainContext.fetch(FetchDescriptor<DailyUsage>()) {
            for s in day.sessions where (s.projectFolder ?? "").contains(project) {
                let parts: [(String, [Int])] = [
                    ("claude", [s.turns - s.localTurns, s.inputTokens - s.localInputTokens,
                                s.outputTokens - s.localOutputTokens,
                                s.cacheCreationTokens - s.localCacheCreationTokens,
                                s.cacheReadTokens - s.localCacheReadTokens]),
                    ("local", [s.localTurns, s.localInputTokens, s.localOutputTokens,
                               s.localCacheCreationTokens, s.localCacheReadTokens]),
                ]
                for (origin, values) in parts where values[0] > 0 {
                    var row = rows["\(day.date)|\(origin)", default: [:]]
                    for (key, value) in zip(["msgs", "input_tokens", "output_tokens",
                                             "cache_creation_input_tokens", "cache_read_input_tokens"], values) {
                        row[key, default: 0] += value
                    }
                    rows["\(day.date)|\(origin)"] = row
                }
            }
        }
        let data = try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys, .prettyPrinted])
        try data.write(to: URL(fileURLWithPath: out))
    }

    /// Opens a copy of a real store with this build's schema and polls the real logs into it, as
    /// the first launch after the upgrade does, then prints what changed per day.
    func testAStoreCopyOpensAndIsRecountedOnce() async throws {
        guard let dir = env["CW1_CLAUDE_DIR"], let copy = env["CW1_STORE_COPY"] else {
            throw XCTSkip("set CW1_CLAUDE_DIR and CW1_STORE_COPY")
        }
        let container = try ModelContainer(
            for: Self.schema, configurations: ModelConfiguration(schema: Self.schema, url: URL(fileURLWithPath: copy))
        )
        let context = container.mainContext
        func snapshot() throws -> [String: (tokens: Int, cost: Double, claude: Int, local: Int)] {
            Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<DailyUsage>()).map { d in
                let local = d.modelBreakdowns.filter { HostedPrices.isLocal($0.modelName) }
                    .reduce(0) { $0 + $1.inputTokens + $1.outputTokens + $1.cacheCreationTokens + $1.cacheReadTokens }
                return (d.date, (d.totalTokens, d.totalCost, d.totalTokens - local, local))
            })
        }
        let before = try snapshot()
        XCTAssertFalse(before.isEmpty, "the copy opened empty: the migration lost the days")
        XCTAssertTrue(try context.fetch(FetchDescriptor<ParsedFileCursor>()).allSatisfy { $0.ingestVersion == 0 },
                      "a store from before CW-1 reads its cursors as version 0")

        let service = polling(container, claudeDir: dir)
        await service.pollNow()
        XCTAssertNil(service.lastError)
        let after = try snapshot()

        XCTAssertGreaterThanOrEqual(after.count, before.count, "no day lost")
        for (date, was) in before.sorted(by: { $0.key < $1.key }) {
            let now = try XCTUnwrap(after[date])
            XCTAssertGreaterThanOrEqual(now.claude, was.claude, "\(date): Claude's part never goes down")
            if now.tokens != was.tokens || was.local > 0 {
                print("CW1-DAY \(date) tokens \(was.tokens) -> \(now.tokens) | claude \(was.claude) -> \(now.claude)"
                      + " | local \(was.local) -> \(now.local)")
            }
        }
        for model in try context.fetch(FetchDescriptor<ModelUsage>()) where HostedPrices.isLocal(model.modelName) {
            let date = model.dailyUsage?.date ?? "?"
            if model.turns == 0 {
                // Kept as stored: the day's Claude logs are partly gone, so it was not recounted.
                print("CW1-KEPT \(date) \(model.modelName) cost \(model.cost)")
            } else {
                XCTAssertEqual(model.cost, 0, "\(date) \(model.modelName): local work is not spend")
            }
        }
        XCTAssertTrue(try context.fetch(FetchDescriptor<ParsedFileCursor>())
            .allSatisfy { $0.ingestVersion == ParsedFileCursor.currentIngestVersion })

        // The next launch is incremental again: nothing moves.
        await service.pollNow()
        let again = try snapshot()
        for (date, was) in after where date < Formatters.todayDateString() {
            XCTAssertEqual(again[date]?.tokens, was.tokens, "\(date) moved on a second, incremental pass")
        }

        // What the person sees, drawn from the recounted copy: the app itself is never launched here.
        if let shots = env["CW1_SHOT_DIR"] {
            let today = try XCTUnwrap(context.fetch(FetchDescriptor<DailyUsage>()).max { $0.date < $1.date })
            try render(MenuBarPopoverView(pollingService: service), container: container,
                       width: 280, to: URL(fileURLWithPath: shots).appending(path: "cw1-popover.png"))
            try render(DayDetailView(usage: today), container: container,
                       width: 900, to: URL(fileURLWithPath: shots).appending(path: "cw1-day-\(today.date).png"))
            // Older days by choice (CW1_SHOT_DAYS=2026-09-15,2026-10-21): one stored before turns
            // were counted, one with worktrees to fold.
            for date in (env["CW1_SHOT_DAYS"] ?? "").split(separator: ",").map(String.init) {
                let day = try XCTUnwrap(context.fetch(FetchDescriptor<DailyUsage>(predicate: #Predicate { $0.date == date })).first)
                try render(DayDetailView(usage: day), container: container,
                           width: 900, to: URL(fileURLWithPath: shots).appending(path: "cw1-day-\(date).png"))
            }
        }
    }

    private func render<V: View>(_ view: V, container: ModelContainer, width: CGFloat, to url: URL) throws {
        // The menu-bar window draws the popover's background; off screen it needs one of its own.
        let host = NSHostingView(rootView: view.modelContainer(container).frame(width: width)
            .fixedSize(horizontal: false, vertical: true).background(Color(nsColor: .windowBackgroundColor)))
        host.frame = CGRect(x: 0, y: 0, width: width, height: 2400)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        host.frame = CGRect(x: 0, y: 0, width: width, height: min(max(size.height, 200), 2400))
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
    }
}
