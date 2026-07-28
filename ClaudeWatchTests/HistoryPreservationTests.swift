import XCTest
import SwiftData
// The app's PRODUCT_NAME is "Claude Watch", so its Swift module is Claude_Watch. Importing that
// name directly rather than renaming the module, since the module name is not worth changing on a
// shipping app that owns an irreplaceable store.
@testable import Claude_Watch

/// Regression tests for the guarantee the app exists to provide: once a day is recorded, nothing
/// short of the user explicitly deleting it may remove or reduce it.
///
/// This matters because Claude Code deletes its own transcripts after `cleanupPeriodDays`. Any
/// path that rebuilds "from the logs" can therefore only ever see a recent slice, and every one of
/// these tests represents a way that history was previously destroyed or silently shrunk.
@MainActor
final class HistoryPreservationTests: XCTestCase {

    func testRebuildKeepsDaysTheLogsCanNoLongerProduce() async throws {
        let harness = try IngestTestHarness()

        // An archived day: recorded months ago, its transcripts long since cleaned up.
        try harness.seedStoredDay("2026-01-15", totalTokens: 500_000, cost: 42)

        // Only a recent day still has a log file, so a rebuild can only ever produce that one.
        let recent = IngestTestHarness.recentDay()
        try harness.writeLog("recent.jsonl", lines: [
            IngestTestHarness.entry(day: recent, input: 1000, output: 100)
        ])

        // No cursors yet, which is exactly what sends the poll down the full-rebuild path.
        XCTAssertTrue(try harness.cursors().isEmpty)
        await harness.polling.pollNow()
        XCTAssertNil(harness.polling.lastError)

        let archived = try harness.day("2026-01-15")
        XCTAssertNotNil(archived, "a rebuild deleted a day that no surviving log could rebuild")
        XCTAssertEqual(archived?.totalTokens, 500_000)
        XCTAssertEqual(archived?.totalCost, 42)

        XCTAssertNotNil(try harness.day(recent), "the day covered by logs should have been ingested")
    }

    func testRebuildNeverLowersAStoredDay() async throws {
        let harness = try IngestTestHarness()

        // The stored figure came from a time when every transcript for that day still existed.
        let day = IngestTestHarness.recentDay()
        try harness.seedStoredDay(day, totalTokens: 900_000, cost: 500)

        // Today only a fragment of that day's logs survives.
        try harness.writeLog("fragment.jsonl", lines: [
            IngestTestHarness.entry(day: day, input: 10, output: 1)
        ])

        await harness.polling.pollNow()

        let stored = try harness.day(day)
        XCTAssertEqual(
            stored?.totalTokens, 900_000,
            "a rebuild overwrote a complete day with a partial re-read"
        )
        XCTAssertEqual(stored?.totalCost, 500)
    }

    func testUnreadableLogDirectoryAbortsWithoutTouchingStoredData() async throws {
        let harness = try IngestTestHarness()
        try harness.seedStoredDay("2026-02-01", totalTokens: 1234, cost: 9)

        // Establish a cursor first, so this exercises the dangerous case: state exists to lose.
        let day = IngestTestHarness.recentDay()
        try harness.writeLog("a.jsonl", lines: [IngestTestHarness.entry(day: day, input: 100)])
        await harness.polling.pollNow()
        XCTAssertFalse(try harness.cursors().isEmpty)
        let cursorCount = try harness.cursors().count

        // The log directory disappears — a moved ~/.claude, an unmounted home, a permissions change.
        try FileManager.default.removeItem(at: harness.projectsDir)
        await harness.polling.pollNow()

        XCTAssertNotNil(harness.polling.lastError, "an unreadable log directory must be reported")
        XCTAssertEqual(
            try harness.cursors().count, cursorCount,
            "cursors were garbage-collected on a failed read; the next poll would then rebuild from nothing"
        )
        XCTAssertNotNil(try harness.day("2026-02-01"))
        XCTAssertNotNil(try harness.day(day))
    }

    func testTruncatedFileRebuildsWithoutDiscardingArchivedDays() async throws {
        let harness = try IngestTestHarness()
        try harness.seedStoredDay("2026-03-03", totalTokens: 777_777, cost: 77)

        let day = IngestTestHarness.recentDay()
        try harness.writeLog("session.jsonl", lines: [
            IngestTestHarness.entry(day: day, input: 500),
            IngestTestHarness.entry(day: day, input: 500),
        ])
        await harness.polling.pollNow()

        // The file shrinks — a rewrite or compaction. Its counted contribution can't be subtracted,
        // so the pipeline recomputes; that recompute must not reach the archived day.
        try harness.writeLog("session.jsonl", lines: [
            IngestTestHarness.entry(day: day, input: 1)
        ])
        await harness.polling.pollNow()

        XCTAssertNotNil(
            try harness.day("2026-03-03"),
            "a truncated log file wiped a day that had nothing to do with it"
        )
        XCTAssertEqual(try harness.day("2026-03-03")?.totalTokens, 777_777)
    }

    func testDeletedLogFileReleasesItsCursorButKeepsTheDay() async throws {
        let harness = try IngestTestHarness()
        let day = IngestTestHarness.recentDay()
        try harness.writeLog("gone.jsonl", lines: [
            IngestTestHarness.entry(day: day, input: 4321)
        ])
        await harness.polling.pollNow()
        XCTAssertEqual(try harness.cursors().count, 1)
        let recorded = try harness.day(day)?.totalTokens

        // Claude Code cleans the transcript up. The day it produced must outlive it.
        try harness.deleteLog("gone.jsonl")
        try harness.writeLog("other.jsonl", lines: [
            IngestTestHarness.entry(day: day, input: 1)
        ])
        await harness.polling.pollNow()

        XCTAssertFalse(
            try harness.cursors().contains { $0.path.hasSuffix("gone.jsonl") },
            "a cursor for a deleted file should be collected"
        )
        XCTAssertNotNil(try harness.day(day))
        XCTAssertGreaterThanOrEqual(try harness.day(day)?.totalTokens ?? 0, recorded ?? 0)
    }
}
