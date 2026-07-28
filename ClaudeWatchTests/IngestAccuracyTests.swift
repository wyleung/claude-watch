import XCTest
import SwiftData
// The app's PRODUCT_NAME is "Claude Watch", so its Swift module is Claude_Watch. Importing that
// name directly rather than renaming the module, since the module name is not worth changing on a
// shipping app that owns an irreplaceable store.
@testable import Claude_Watch

/// Tests for the arithmetic behind the numbers on screen: incremental reads, deduplication, and
/// the hourly and session aggregates now built during ingest.
@MainActor
final class IngestAccuracyTests: XCTestCase {

    func testIncrementalPassCountsOnlyNewlyAppendedBytes() async throws {
        let harness = try IngestTestHarness()
        let day = IngestTestHarness.recentDay()

        try harness.writeLog("s.jsonl", lines: [
            IngestTestHarness.entry(day: day, input: 1000, output: 100)
        ])
        await harness.polling.pollNow()
        XCTAssertEqual(try harness.day(day)?.totalTokens, 1100)

        try harness.writeLog("s.jsonl", lines: [
            IngestTestHarness.entry(day: day, input: 500, output: 50)
        ], append: true)
        await harness.polling.pollNow()

        XCTAssertEqual(
            try harness.day(day)?.totalTokens, 1650,
            "appended entries should add to the day, not replace or double it"
        )
    }

    func testPartialTrailingLineIsDeferredUntilComplete() async throws {
        let harness = try IngestTestHarness()
        let day = IngestTestHarness.recentDay()
        let complete = IngestTestHarness.entry(day: day, input: 1000)
        let partial = IngestTestHarness.entry(day: day, input: 7777)

        // Caught mid-append: the second line has no terminating newline yet.
        let half = String(partial.prefix(partial.count / 2))
        try harness.writeRaw("s.jsonl", contents: complete + "\n" + half)
        await harness.polling.pollNow()
        XCTAssertEqual(
            try harness.day(day)?.totalTokens, 1000,
            "a half-written line must not be counted"
        )

        // The writer finishes the line.
        try harness.writeRaw("s.jsonl", contents: complete + "\n" + partial + "\n")
        await harness.polling.pollNow()
        XCTAssertEqual(
            try harness.day(day)?.totalTokens, 8777,
            "the completed line should be picked up on the next pass, exactly once"
        )
    }

    func testSameMessageInTwoFilesIsCountedOnce() async throws {
        let harness = try IngestTestHarness()
        let day = IngestTestHarness.recentDay()
        let messageId = "msg-shared"
        let requestId = "req-shared"

        // Resuming or forking a session copies earlier entries verbatim into the new file.
        let line = IngestTestHarness.entry(
            day: day, messageId: messageId, requestId: requestId, input: 2000
        )
        try harness.writeLog("original.jsonl", lines: [line])
        try harness.writeLog("resumed.jsonl", lines: [line])
        await harness.polling.pollNow()

        XCTAssertEqual(
            try harness.day(day)?.totalTokens, 2000,
            "an entry present in two files was counted twice"
        )
        XCTAssertEqual(try harness.seenKeys().count, 1)
    }

    func testSyntheticModelEntriesAreIgnored() async throws {
        let harness = try IngestTestHarness()
        let day = IngestTestHarness.recentDay()

        try harness.writeLog("s.jsonl", lines: [
            IngestTestHarness.entry(day: day, input: 1000),
            IngestTestHarness.entry(day: day, model: "<synthetic>", input: 999_999),
        ])
        await harness.polling.pollNow()

        XCTAssertEqual(
            try harness.day(day)?.totalTokens, 1000,
            "<synthetic> entries are internal bookkeeping, not billable usage"
        )
    }

    func testCostIsPricedPerModelRatherThanAtOneRate() async throws {
        let harness = try IngestTestHarness()
        let day = IngestTestHarness.recentDay()

        // 1000 input at $0.001 + 100 output at $0.01 = $1.00 + $1.00
        try harness.writeLog("s.jsonl", lines: [
            IngestTestHarness.entry(day: day, input: 1000, output: 100)
        ])
        await harness.polling.pollNow()

        let cost = try XCTUnwrap(harness.day(day)?.totalCost)
        XCTAssertEqual(cost, 2.0, accuracy: 0.0001)
    }

    func testHourlyBreakdownIsPersistedAndSumsToTheDay() async throws {
        let harness = try IngestTestHarness()
        let day = IngestTestHarness.recentDay()

        // Three entries, two sharing an hour, all far from midnight so no timezone shift can move
        // them onto another day.
        try harness.writeLog("s.jsonl", lines: [
            IngestTestHarness.entry(day: day, time: "10:05:00.000", input: 100),
            IngestTestHarness.entry(day: day, time: "10:45:00.000", input: 200),
            IngestTestHarness.entry(day: day, time: "14:00:00.000", input: 400),
        ])
        await harness.polling.pollNow()

        let stored = try XCTUnwrap(harness.day(day))
        XCTAssertEqual(stored.hourlyBreakdowns.count, 2, "entries should collapse into two hours")
        XCTAssertEqual(stored.hourlyBreakdowns.reduce(0) { $0 + $1.totalTokens }, 700)
        XCTAssertEqual(stored.hourlyBreakdowns.reduce(0) { $0 + $1.totalTokens }, stored.totalTokens)
    }

    func testHourlyBreakdownAccumulatesAcrossPassesWithoutDoubling() async throws {
        let harness = try IngestTestHarness()
        let day = IngestTestHarness.recentDay()

        try harness.writeLog("s.jsonl", lines: [
            IngestTestHarness.entry(day: day, time: "09:00:00.000", input: 100)
        ])
        await harness.polling.pollNow()

        try harness.writeLog("s.jsonl", lines: [
            IngestTestHarness.entry(day: day, time: "09:30:00.000", input: 300)
        ], append: true)
        await harness.polling.pollNow()

        let stored = try XCTUnwrap(harness.day(day))
        XCTAssertEqual(stored.hourlyBreakdowns.count, 1)
        XCTAssertEqual(
            stored.hourlyBreakdowns.first?.totalTokens, 400,
            "the hour's stored total should fold in the new entry, not replace or double it"
        )
    }

    func testSessionBreakdownIsPersistedPerSession() async throws {
        let harness = try IngestTestHarness()
        let day = IngestTestHarness.recentDay()

        try harness.writeLog("a.jsonl", lines: [
            IngestTestHarness.entry(day: day, sessionId: "sess-a", cwd: "/tmp/alpha", input: 1000),
            IngestTestHarness.entry(day: day, sessionId: "sess-a", cwd: "/tmp/alpha", output: 100),
        ])
        try harness.writeLog("b.jsonl", lines: [
            IngestTestHarness.entry(day: day, sessionId: "sess-b", cwd: "/tmp/beta", input: 500)
        ])
        await harness.polling.pollNow()

        let stored = try XCTUnwrap(harness.day(day))
        XCTAssertEqual(stored.sessions.count, 2)

        let a = try XCTUnwrap(stored.sessions.first { $0.sessionId == "sess-a" })
        XCTAssertEqual(a.totalTokens, 1100)
        XCTAssertEqual(a.projectPath, "/tmp/alpha")
        XCTAssertEqual(a.modelsUsed, [IngestTestHarness.testModel])

        let b = try XCTUnwrap(stored.sessions.first { $0.sessionId == "sess-b" })
        XCTAssertEqual(b.totalTokens, 500)

        XCTAssertEqual(
            stored.sessions.reduce(0) { $0 + $1.totalTokens }, stored.totalTokens,
            "session totals should account for the whole day"
        )
    }

    func testSessionTotalsAccumulateAcrossPasses() async throws {
        let harness = try IngestTestHarness()
        let day = IngestTestHarness.recentDay()

        try harness.writeLog("a.jsonl", lines: [
            IngestTestHarness.entry(day: day, sessionId: "sess-a", input: 1000)
        ])
        await harness.polling.pollNow()

        try harness.writeLog("a.jsonl", lines: [
            IngestTestHarness.entry(day: day, sessionId: "sess-a", input: 250)
        ], append: true)
        await harness.polling.pollNow()

        let stored = try XCTUnwrap(harness.day(day))
        XCTAssertEqual(stored.sessions.count, 1, "the same session must not be duplicated")
        XCTAssertEqual(stored.sessions.first?.totalTokens, 1250)
    }

    func testUnchangedFileIsNotReReadOnASecondPass() async throws {
        let harness = try IngestTestHarness()
        let day = IngestTestHarness.recentDay()

        try harness.writeLog("s.jsonl", lines: [
            IngestTestHarness.entry(day: day, input: 1000)
        ])
        await harness.polling.pollNow()
        let firstTotal = try harness.day(day)?.totalTokens

        // Nothing changed on disk, so the cursor's size/mtime check should skip the file entirely.
        await harness.polling.pollNow()

        XCTAssertEqual(try harness.day(day)?.totalTokens, firstTotal)
        XCTAssertEqual(try harness.cursors().count, 1)
    }
}
