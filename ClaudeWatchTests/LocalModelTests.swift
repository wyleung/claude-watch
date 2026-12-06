import XCTest
import SwiftData
// The app's PRODUCT_NAME is "Claude Watch", so its Swift module is Claude_Watch.
@testable import Claude_Watch

/// CW-1: sessions on a local model (Splash) are counted once per message, never priced as real
/// spend, and priced "as if" on the hosted models in tokenbank's prices/hosted.json.
@MainActor
final class LocalModelTests: XCTestCase {

    /// Splash's coder model, named as Claude Code records it.
    static let localModel = "ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-Coder-GGUF:IQ1_M"

    func testLocalLinesOfOneMessageCountOnce() async throws {
        let harness = try IngestTestHarness()
        let day = IngestTestHarness.recentDay()
        // Claude Code writes one line per content block and repeats the message's usage on each.
        // Splash sends no request id, so message.id is all there is to tell them apart.
        let line = IngestTestHarness.entry(
            day: day, model: Self.localModel, messageId: "msg_local_1", requestId: nil,
            input: 100, output: 10, cacheRead: 1000
        )
        try harness.writeLog("s.jsonl", lines: [line, line, line])
        await harness.polling.pollNow()

        XCTAssertEqual(try harness.day(day)?.totalTokens, 1110, "one message, counted once")
    }

    func testLocalModelIsNeverPricedAsSpend() async throws {
        let harness = try IngestTestHarness()
        let day = IngestTestHarness.recentDay()
        try harness.writeLog("s.jsonl", lines: [
            IngestTestHarness.entry(day: day, model: Self.localModel, requestId: nil, input: 1000, output: 100),
            IngestTestHarness.entry(day: day, input: 1000),
        ])
        await harness.polling.pollNow()

        let stored = try XCTUnwrap(harness.day(day))
        let local = try XCTUnwrap(stored.modelBreakdowns.first { $0.modelName == Self.localModel })
        XCTAssertEqual(local.cost, 0, "local work costs nothing real; it was never billed")
        XCTAssertEqual(stored.totalCost, 1.0, accuracy: 1e-9, "the day's spend is Claude's alone ($1 per 1000 input)")
    }

    /// The key is message.id alone: a message whose lines carry two request ids is one message.
    func testOneMessageWithTwoRequestIdsCountsOnce() async throws {
        let harness = try IngestTestHarness()
        let day = IngestTestHarness.recentDay()
        try harness.writeLog("s.jsonl", lines: [
            IngestTestHarness.entry(day: day, messageId: "msg_1", requestId: "req_a", input: 1000),
            IngestTestHarness.entry(day: day, messageId: "msg_1", requestId: "req_b", input: 1000),
        ])
        await harness.polling.pollNow()

        let stored = try XCTUnwrap(harness.day(day))
        XCTAssertEqual(stored.totalTokens, 1000)
        XCTAssertEqual(stored.modelBreakdowns.first?.turns, 1)
    }

    /// Local is decided by the name alone: one that doesn't start with "claude" is local, so a
    /// missing name, or a provider's id for a Claude model, is never counted as spend.
    func testAModelNotNamedClaudeIsLocalWhateverItIs() async throws {
        let harness = try IngestTestHarness()
        let day = IngestTestHarness.recentDay()
        let unnamed = IngestTestHarness.entry(day: day, sessionId: "s", input: 1000)
            .replacingOccurrences(of: #""model":"\#(IngestTestHarness.testModel)","#, with: "")
        XCTAssertFalse(unnamed.contains("model"))
        try harness.writeLog("s.jsonl", lines: [
            unnamed,
            IngestTestHarness.entry(day: day, model: "us.anthropic.claude-sonnet-5-5-v1:0", sessionId: "s", input: 1000),
        ])
        await harness.polling.pollNow()

        let stored = try XCTUnwrap(harness.day(day))
        XCTAssertEqual(Set(stored.modelBreakdowns.map(\.modelName)), ["unknown", "us.anthropic.claude-sonnet-5-5-v1:0"])
        XCTAssertEqual(stored.totalCost, 0)
        let session = try XCTUnwrap(stored.sessions.first)
        XCTAssertEqual(session.localTurns, 2)
        XCTAssertEqual(session.totalCost, 0)
    }

    /// Days stored before turns were counted have tokens and no turns, and a local part priced
    /// before the table had the reference model has no estimate for it: both read as not
    /// recorded, never as 0.
    func testWhatWasNotRecordedReadsSoAndNotAsZero() throws {
        let harness = try IngestTestHarness()
        let old = try harness.seedStoredDay("2026-03-01", totalTokens: 5000)
        let counted = try harness.seedStoredDay("2026-03-02", totalTokens: 100)
        counted.modelBreakdowns.first?.turns = 1
        let local = try harness.seedStoredDay("2026-03-03", totalTokens: 200, model: Self.localModel)
        local.modelBreakdowns.first?.turns = 2
        local.modelBreakdowns.first?.asIfCosts = ["plain": 0.5]

        XCTAssertEqual(UsageSplit(days: [old], reference: "plain").claude.turnsLabel, "–")
        XCTAssertEqual(UsageSplit(days: [old, counted], reference: "plain").claude.turnsLabel, "–",
                       "a count with a day missing is unknown too")
        XCTAssertEqual(UsageSplit(days: [counted], reference: "plain").claude.turnsLabel, Formatters.formatTokenCount(1))
        XCTAssertEqual(UsageSplit(days: [old], reference: "plain").local.turnsLabel, Formatters.formatTokenCount(0),
                       "no local work at all is a real 0")
        XCTAssertEqual(UsageSplit(days: [local], reference: "plain").asIfLabel, "~" + Formatters.formatCost(0.5))
        XCTAssertEqual(UsageSplit(days: [local], reference: "big").asIfLabel, "n/a",
                       "priced before the table had the model")
        XCTAssertEqual(UsageSplit(days: [old], reference: "big").asIfLabel, "~" + Formatters.formatCost(0),
                       "no local work: nothing to estimate")

        let session = SessionUsage(sessionId: "s", inputTokens: 5000, outputTokens: 0, cacheCreationTokens: 0,
                                   cacheReadTokens: 0, totalTokens: 5000, totalCost: 1, lastActivity: "",
                                   modelsUsed: [], projectPath: nil)
        harness.context.insert(session)
        XCTAssertEqual(UsageSplit(sessions: [session], reference: "plain").claude.turnsLabel, "–")
        session.turns = 1
        session.localTurns = 1
        session.localInputTokens = 100
        XCTAssertEqual(UsageSplit(sessions: [session], reference: "plain").claude.turnsLabel, "–",
                       "its Claude part has tokens and no turns")
        XCTAssertEqual(UsageSplit(sessions: [session], reference: "plain").local.turnsLabel, Formatters.formatTokenCount(1))
        XCTAssertEqual(UsageSplit(sessions: [session], reference: "plain").asIfLabel, "n/a")
    }

    // MARK: - Turns and the split

    func testTurnsAndTheLocalPartAreCountedPerModelAndPerSession() async throws {
        let harness = try IngestTestHarness()
        let day = IngestTestHarness.recentDay()
        let local = { (id: String, input: Int, read: Int, output: Int) in
            IngestTestHarness.entry(day: day, model: Self.localModel, sessionId: "s", messageId: id,
                                    requestId: nil, input: input, output: output, cacheRead: read)
        }
        let claudeLine = IngestTestHarness.entry(day: day, sessionId: "s", messageId: "msg_c1", input: 10, output: 5)
        try harness.writeLog("-proj/s.jsonl", lines: [
            claudeLine, claudeLine,
            IngestTestHarness.entry(day: day, sessionId: "s", messageId: "msg_c2", cacheRead: 100),
            local("msg_l1", 100, 1000, 10), local("msg_l1", 100, 1000, 10),
            local("msg_l2", 200, 2000, 20),
        ])
        // A subagent's log carries its parent's sessionId, so it counts in the parent.
        try harness.writeLog("-proj/s/subagents/agent-1.jsonl", lines: [local("msg_l3", 300, 3000, 30)])
        await harness.polling.pollNow()

        let stored = try XCTUnwrap(harness.day(day))
        let byModel = Dictionary(uniqueKeysWithValues: stored.modelBreakdowns.map { ($0.modelName, $0) })
        XCTAssertEqual(byModel[IngestTestHarness.testModel]?.turns, 2)
        XCTAssertEqual(byModel[Self.localModel]?.turns, 3)

        XCTAssertEqual(stored.sessions.count, 1, "the subagent is counted under its parent")
        let session = try XCTUnwrap(stored.sessions.first)
        XCTAssertEqual(session.turns, 5)
        XCTAssertEqual(session.localTurns, 3)
        XCTAssertEqual(session.localInputTokens, 600)
        XCTAssertEqual(session.localCacheReadTokens, 6000)
        XCTAssertEqual(session.localOutputTokens, 60)
        XCTAssertEqual(session.localCacheCreationTokens, 0)

        let split = UsageSplit(sessions: [session], reference: "big")
        XCTAssertEqual(split.claude, .init(turns: 2, output: 5, withoutCacheReads: 15, cacheReads: 100))
        XCTAssertEqual(split.local, .init(turns: 3, output: 60, withoutCacheReads: 660, cacheReads: 6000))
        XCTAssertEqual(UsageSplit(days: [stored], reference: "big").local, split.local,
                       "the day's split and its sessions' agree")
        XCTAssertEqual(UsageSplit(days: [stored], reference: "big").claude, split.claude)
    }

    // MARK: - As if on a hosted model

    func testAsIfIsPricedPerRequestOnEveryModelInTheTable() async throws {
        let harness = try IngestTestHarness()
        let line = { (day: String, id: String, input: Int, read: Int, output: Int) in
            IngestTestHarness.entry(day: day, model: Self.localModel, sessionId: "s", messageId: id,
                                    requestId: nil, input: input, output: output, cacheRead: read)
        }
        try harness.writeLog("s.jsonl", lines: [
            // 51k-token prompt: big's base rates, fresh input at its 5-minute cache-write price.
            //   big   1000×2 + 50000×0.5 + 1000×10 = 37,000 → $0.037;  plain 1000×1 + 50000×0.25 + 1000×4 → $0.0175
            line("2026-03-01", "msg_1", 1000, 50_000, 1000),
            // 151k-token prompt: over big's 100k tier, so all of it at the higher rates.
            //   big   1000×6 + 150000×1.5 + 1000×30 = 261,000 → $0.261; plain 1000×1 + 150000×0.25 + 1000×4 → $0.0425
            line("2026-03-01", "msg_2", 1000, 150_000, 1000),
            // After plain's second row: plain 1000×2 + 1000×8 → $0.01; big 1000×2 + 1000×10 → $0.012
            line("2026-07-01", "msg_3", 1000, 0, 1000),
            IngestTestHarness.entry(day: "2026-03-01", sessionId: "s", input: 1000),
        ])
        await harness.polling.pollNow()

        let march = try XCTUnwrap(harness.day("2026-03-01"))
        let local = try XCTUnwrap(march.modelBreakdowns.first { $0.modelName == Self.localModel })
        XCTAssertEqual(local.asIfCosts["big"] ?? -1, 0.298, accuracy: 1e-9,
                       "the tier is per request: the day's totals priced at either rate would give 0.124 or 0.372")
        XCTAssertEqual(local.asIfCosts["plain"] ?? -1, 0.06, accuracy: 1e-9,
                       "no cache-write price: fresh input at the input price")
        XCTAssertEqual(march.totalCost, 1.0, accuracy: 1e-9, "the estimate never reaches spend")
        let claude = try XCTUnwrap(march.modelBreakdowns.first { $0.modelName == IngestTestHarness.testModel })
        XCTAssertTrue(claude.asIfCosts.isEmpty, "Claude's work has a real price, not an estimate")

        let july = try XCTUnwrap(harness.day("2026-07-01"))
        XCTAssertEqual(july.modelBreakdowns.first?.asIfCosts["plain"] ?? -1, 0.01, accuracy: 1e-9,
                       "each day priced by the row that held then")
        XCTAssertEqual(july.modelBreakdowns.first?.asIfCosts["big"] ?? -1, 0.012, accuracy: 1e-9)

        let session = try XCTUnwrap(march.sessions.first)
        XCTAssertEqual(session.asIfCosts["big"] ?? -1, 0.298, accuracy: 1e-9)
        XCTAssertEqual(session.totalCost, 1.0, accuracy: 1e-9, "the session's spend is its Claude part alone")
        XCTAssertEqual(UsageSplit(days: [march, july], reference: "plain").asIfCost, 0.07, accuracy: 1e-9)
    }

    func testAsIfCostsAccumulateAcrossPassesWithoutDoubling() async throws {
        let harness = try IngestTestHarness()
        // Recent: an incremental pass leaves days past the dedup-key horizon sealed.
        let day = IngestTestHarness.recentDay()
        let line = { (id: String) in
            IngestTestHarness.entry(day: day, model: Self.localModel, sessionId: "s", messageId: id,
                                    requestId: nil, input: 1000, output: 1000, cacheRead: 50_000)
        }
        try harness.writeLog("s.jsonl", lines: [line("msg_1")])
        await harness.polling.pollNow()
        try harness.writeLog("s.jsonl", lines: [line("msg_2")], append: true)
        await harness.polling.pollNow()

        let stored = try XCTUnwrap(harness.day(day))
        XCTAssertEqual(stored.modelBreakdowns.first?.asIfCosts["big"] ?? -1, 0.074, accuracy: 1e-9)
        XCTAssertEqual(stored.modelBreakdowns.first?.turns, 2)
        XCTAssertEqual(stored.sessions.first?.asIfCosts["big"] ?? -1, 0.074, accuracy: 1e-9)
        XCTAssertEqual(stored.sessions.first?.localTurns, 2)
    }

    func testTheBundledTableIsTokenbanksWithTheDefaultReferenceInIt() throws {
        let models = HostedPrices.bundled.models.map(\.model)
        XCTAssertEqual(models, ["claude-haiku-5-5", "claude-sonnet-5-5", "claude-opus-5-5", "qwen/qwen3-coder-next"])
        XCTAssertTrue(models.contains(AppConstants.defaultAsIfModel))
        let day = /^\d{4}-\d{2}-\d{2}$/
        for row in HostedPrices.bundled.rows {
            XCTAssertNotNil(row.validFrom.wholeMatch(of: day), "\(row.model) validFrom")
            XCTAssertNotNil(row.readOn.wholeMatch(of: day), "\(row.model) readOn")
        }
    }

    // MARK: - Projects and names

    func testSessionsAreFiledByProjectFolderAndNamedByTheirTitle() async throws {
        let harness = try IngestTestHarness()
        let first = IngestTestHarness.recentDay(daysAgo: 2), second = IngestTestHarness.recentDay(daysAgo: 1)
        let title = { (name: String) in #"{"type":"custom-title","customTitle":"\#(name)","sessionId":"s"}"# }
        try harness.writeLog("-Users-x-code-shop/s.jsonl", lines: [
            title("tb-7-login-push"),
            IngestTestHarness.entry(day: first, sessionId: "s", cwd: "/Users/x/code/shop", input: 10),
        ])
        await harness.polling.pollNow()
        // In a pass of its own, so the subagent's name is read after its parent's whatever order
        // the directory lists them in.
        try harness.writeLog("-Users-x-code-shop/s/subagents/agent-1.jsonl", lines: [
            title("a-subagent-name"),
            IngestTestHarness.entry(day: first, sessionId: "s", input: 5),
        ])
        await harness.polling.pollNow()

        let row = try XCTUnwrap(harness.day(first)?.sessions.first)
        XCTAssertEqual(row.projectFolder, "-Users-x-code-shop")
        XCTAssertEqual(row.title, "tb-7-login-push", "a subagent's own name is not its parent's")
        XCTAssertEqual(row.displayName, "tb-7-login-push")
        XCTAssertEqual(row.turns, 2)

        // A later day's bytes hold no title line: the name is the session's, not the day's.
        try harness.writeLog("-Users-x-code-shop/s.jsonl", lines: [
            IngestTestHarness.entry(day: second, sessionId: "s", input: 10),
        ], append: true)
        await harness.polling.pollNow()
        XCTAssertEqual(try harness.day(second)?.sessions.first?.title, "tb-7-login-push")

        try harness.writeLog("-Users-x-code-shop/s.jsonl", lines: [title("renamed")], append: true)
        await harness.polling.pollNow()
        XCTAssertEqual(try harness.day(first)?.sessions.first?.title, "renamed", "a rename reaches every day")
        XCTAssertEqual(try harness.day(second)?.sessions.first?.title, "renamed")
    }

    // MARK: - The upgrade

    func testDaysCountedPerLineAreRecountedOnceAndOthersKept() async throws {
        let harness = try IngestTestHarness()
        let day = IngestTestHarness.recentDay(daysAgo: 1), claudeDay = IngestTestHarness.recentDay(daysAgo: 2)
        let newLocalDay = IngestTestHarness.recentDay(daysAgo: 3)
        let partialDay = IngestTestHarness.recentDay(daysAgo: 4)
        let grownDay = IngestTestHarness.recentDay(daysAgo: 5)
        let line = IngestTestHarness.entry(
            day: day, model: Self.localModel, messageId: "msg_local_1", requestId: nil,
            input: 100, output: 10, cacheRead: 1000
        )
        try harness.writeLog("s.jsonl", lines: [
            line, line, line,
            IngestTestHarness.entry(day: claudeDay, input: 1000),
            IngestTestHarness.entry(day: newLocalDay, model: Self.localModel, requestId: nil, input: 1000),
            IngestTestHarness.entry(day: partialDay, model: Self.localModel, messageId: "msg_p", requestId: nil, input: 100),
            IngestTestHarness.entry(day: partialDay, model: Self.localModel, messageId: "msg_p", requestId: nil, input: 100),
            IngestTestHarness.entry(day: partialDay, input: 1000),
        ])
        // A second log that grew since the previous build last read it, as most logs on a live
        // machine have: it is read in the recount and so gets a fresh cursor of its own.
        try harness.writeLog("t.jsonl", lines: [IngestTestHarness.entry(day: grownDay, input: 7)])

        // The store as the previous build left it: the local message counted once per line and
        // priced as spend, a Claude day whose other logs are gone, and a cursor already at the end.
        try harness.seedStoredDay(day, totalTokens: 3330, cost: 0.01, model: Self.localModel)
        try harness.seedStoredDay(claudeDay, totalTokens: 5000, cost: 5)
        // A local day already counted per message (it has turns) whose other logs are gone.
        try harness.seedStoredDay(newLocalDay, totalTokens: 5000, cost: 0, model: Self.localModel)
            .modelBreakdowns.first?.turns = 4
        // Counted per line too, but most of its Claude logs are gone: 5000 stored, 1000 on disk.
        let partial = try harness.seedStoredDay(partialDay, totalTokens: 200, cost: 0.01, model: Self.localModel)
        partial.modelBreakdowns.append(ModelUsage(
            modelName: IngestTestHarness.testModel, inputTokens: 5000, outputTokens: 0,
            cacheCreationTokens: 0, cacheReadTokens: 0, cost: 5
        ))
        partial.totalTokens = 5200
        // The path exactly as the app's enumerator reports it (/private/var, not /var), or the
        // cursor would match nothing and the file be re-read whatever the rules say.
        let path = try XCTUnwrap(
            FileManager.default.enumerator(at: harness.projectsDir, includingPropertiesForKeys: nil)?
                .allObjects.compactMap { ($0 as? URL)?.path }.first { $0.hasSuffix("/s.jsonl") }
        )
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        let size = try XCTUnwrap(attributes[.size] as? Int)
        harness.context.insert(ParsedFileCursor(
            path: path, byteOffset: size, lastSize: size,
            lastModified: try XCTUnwrap(attributes[.modificationDate] as? Date)
        ))
        harness.context.insert(ParsedFileCursor(
            path: path.replacingOccurrences(of: "/s.jsonl", with: "/t.jsonl"),
            byteOffset: 0, lastSize: 0, lastModified: .distantPast
        ))
        try harness.context.save()

        await harness.polling.pollNow()

        let recounted = try XCTUnwrap(harness.day(day))
        XCTAssertEqual(recounted.totalTokens, 1110, "the over-counted day is recounted, though that lowers it")
        XCTAssertEqual(recounted.totalCost, 0, "and its local work is no longer spend")
        XCTAssertEqual(recounted.modelBreakdowns.first?.turns, 1)
        XCTAssertEqual(try harness.day(claudeDay)?.totalTokens, 5000, "a day the logs only partly cover is kept")
        XCTAssertEqual(try harness.day(newLocalDay)?.totalTokens, 5000, "and so is a local day counted per message")
        XCTAssertEqual(try harness.day(partialDay)?.totalTokens, 5200,
                       "a day counted per line is kept when its Claude part would come back smaller")
        XCTAssertTrue(try harness.cursors().allSatisfy { $0.ingestVersion == ParsedFileCursor.currentIngestVersion })

        // Once is enough: the next pass is incremental again and leaves both days as they are.
        try harness.writeLog("s.jsonl", lines: [
            IngestTestHarness.entry(day: day, model: Self.localModel, requestId: nil, input: 1)
        ], append: true)
        await harness.polling.pollNow()
        XCTAssertEqual(try harness.day(day)?.totalTokens, 1111, "an incremental pass adds only the new line")
        XCTAssertEqual(try harness.day(claudeDay)?.totalTokens, 5000)
        XCTAssertEqual(try harness.day(grownDay)?.totalTokens, 7)
    }

    // MARK: - Backups

    func testABackupCarriesTheSplitTheAsIfCostsAndTheNames() async throws {
        let source = try IngestTestHarness()
        let day = IngestTestHarness.recentDay()
        try source.writeLog("-proj/s.jsonl", lines: [
            #"{"type":"custom-title","customTitle":"named","sessionId":"s"}"#,
            IngestTestHarness.entry(day: day, model: Self.localModel, sessionId: "s", requestId: nil,
                                    input: 1000, output: 1000, cacheRead: 50_000),
            IngestTestHarness.entry(day: day, sessionId: "s", input: 10),
        ])
        await source.polling.pollNow()

        let target = try IngestTestHarness()
        try BackupService.apply(
            try BackupService.decodeDays(from: BackupService.encode(
                BackupService.makeDocument(from: try source.allDays(), now: Date())
            )),
            strategy: .asIs, context: target.context
        )
        let before = try XCTUnwrap(source.day(day)), after = try XCTUnwrap(target.day(day))
        XCTAssertEqual(UsageSplit(days: [after], reference: "big"), UsageSplit(days: [before], reference: "big"))
        let a = try XCTUnwrap(after.sessions.first), b = try XCTUnwrap(before.sessions.first)
        XCTAssertEqual(UsageSplit(sessions: [a], reference: "big"), UsageSplit(sessions: [b], reference: "big"))
        XCTAssertEqual(a.title, "named")
        XCTAssertEqual(a.projectFolder, "-proj")
        XCTAssertEqual(a.localCacheCreationTokens, b.localCacheCreationTokens)
        XCTAssertEqual(a.localInputTokens, 1000)
    }

    func testABackupFromBeforeTheSplitStillDecodes() throws {
        let line = #"""
        {"date":"2026-01-10","inputTokens":1,"outputTokens":0,"cacheCreationTokens":0,"cacheReadTokens":0,\#
        "totalTokens":1,"totalCost":0.5,"models":[{"modelName":"m","inputTokens":1,"outputTokens":0,\#
        "cacheCreationTokens":0,"cacheCreation1hTokens":0,"cacheReadTokens":0,"cost":0.5}],"hourly":[],\#
        "sessions":[{"sessionId":"s","lastActivity":"","inputTokens":1,"outputTokens":0,"cacheCreationTokens":0,\#
        "cacheReadTokens":0,"totalTokens":1,"totalCost":0.5,"modelsUsed":["m"]}]}
        """#
        let days = try BackupService.decodeDays(from: Data(line.utf8))
        XCTAssertEqual(days.first?.models.first?.turns, nil)
        XCTAssertEqual(days.first?.sessions.first?.localTurns, nil)
    }
}
