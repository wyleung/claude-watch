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
}
