import XCTest
import SwiftData
// The app's PRODUCT_NAME is "Claude Watch", so its Swift module is Claude_Watch. Importing that
// name directly rather than renaming the module, since the module name is not worth changing on a
// shipping app that owns an irreplaceable store.
@testable import Claude_Watch

/// Tests for exporting history and loading it back.
///
/// Restore is the only operation in the app that can reduce stored history, so each strategy is
/// pinned to exactly what it claims to do — particularly "difference only", which is the one a user
/// picks specifically because they were told it cannot lose anything.
@MainActor
final class BackupTests: XCTestCase {

    private func seed(_ harness: IngestTestHarness) throws {
        try harness.seedStoredDay("2026-01-10", totalTokens: 1000, cost: 10)
        try harness.seedStoredDay("2026-01-11", totalTokens: 2000, cost: 20)
    }

    private func days(_ harness: IngestTestHarness) throws -> [String: DailyUsage] {
        Dictionary(try harness.allDays().map { ($0.date, $0) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: - Round trip

    func testExportedBackupDecodesBackToTheSameNumbers() async throws {
        let harness = try IngestTestHarness()
        let day = IngestTestHarness.recentDay()
        try harness.writeLog("s.jsonl", lines: [
            IngestTestHarness.entry(day: day, time: "11:00:00.000", input: 1000, output: 100),
            IngestTestHarness.entry(day: day, time: "15:00:00.000", sessionId: "sess-b", input: 500),
        ])
        await harness.polling.pollNow()

        let original = try XCTUnwrap(harness.day(day))
        let document = BackupService.makeDocument(from: [original], now: Date())
        let data = try BackupService.encode(document)
        let decoded = try BackupService.decodeDays(from: data)

        let restored = try XCTUnwrap(decoded.first)
        XCTAssertEqual(restored.date, original.date)
        XCTAssertEqual(restored.totalTokens, original.totalTokens)
        XCTAssertEqual(restored.totalCost, original.totalCost, accuracy: 0.000001)
        XCTAssertEqual(restored.models.count, original.modelBreakdowns.count)
        XCTAssertEqual(
            restored.hourly.count, original.hourlyBreakdowns.count,
            "hourly breakdowns must survive the round trip, or a restore silently drops them"
        )
        XCTAssertEqual(restored.sessions.count, original.sessions.count)
        XCTAssertEqual(restored.hourly.reduce(0) { $0 + $1.inputTokens }, 1500)
    }

    func testBareJSONLSnapshotLinesAreAcceptedAsABackup() throws {
        let harness = try IngestTestHarness()
        try seed(harness)

        // What HistorySnapshotService writes: one day object per line, no wrapper document.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var body = Data()
        for day in try harness.allDays() {
            body.append(try encoder.encode(BackupDay(from: day)))
            body.append(0x0A)
        }

        let decoded = try BackupService.decodeDays(from: body)
        XCTAssertEqual(decoded.count, 2, "the automatic snapshots must be restorable too")
    }

    func testSnapshotLinesWithoutHourlyOrSessionsStillDecode() throws {
        // A snapshot written before those aggregates existed. Decoding must not fail over fields
        // that are legitimately absent, or the user's oldest backups become unreadable.
        let line = """
        {"cacheCreationTokens":0,"cacheReadTokens":0,"date":"2026-02-02","inputTokens":10,\
        "models":[],"outputTokens":5,"totalCost":1.5,"totalTokens":15}
        """
        let decoded = try BackupService.decodeDays(from: Data(line.utf8))
        let day = try XCTUnwrap(decoded.first)
        XCTAssertEqual(day.date, "2026-02-02")
        XCTAssertEqual(day.totalTokens, 15)
        XCTAssertTrue(day.hourly.isEmpty)
        XCTAssertTrue(day.sessions.isEmpty)
    }

    func testGarbageFileIsRejectedRatherThanImportedAsNothing() throws {
        let data = Data("this is not a backup".utf8)
        XCTAssertThrowsError(try BackupService.decodeDays(from: data))
    }

    // MARK: - Analysis

    func testAnalysisReportsPeriodsAndOverlap() throws {
        let harness = try IngestTestHarness()
        try seed(harness) // stored: 01-10 (1000), 01-11 (2000)

        var incoming = [
            BackupDay(from: try XCTUnwrap(harness.day("2026-01-11"))), // overlaps, equal
            BackupDay(from: try XCTUnwrap(harness.day("2026-01-10"))),
        ]
        incoming[1].totalTokens = 500 // overlapping day where the file has LESS
        incoming[1].totalCost = 5
        var newDay = incoming[0]
        newDay.date = "2026-01-20" // only in the file
        newDay.totalTokens = 7000
        newDay.totalCost = 70
        incoming.append(newDay)

        let analysis = BackupService.analyse(incoming: incoming, existing: try harness.allDays())

        XCTAssertEqual(analysis.fileDayCount, 3)
        XCTAssertEqual(analysis.fileFirstDay, "2026-01-10")
        XCTAssertEqual(analysis.fileLastDay, "2026-01-20")
        XCTAssertEqual(analysis.storeDayCount, 2)
        XCTAssertEqual(analysis.overlappingDays, ["2026-01-10", "2026-01-11"])
        XCTAssertEqual(analysis.daysOnlyInFile, ["2026-01-20"])
        XCTAssertTrue(analysis.daysOnlyInStore.isEmpty)
        XCTAssertEqual(analysis.overlapFileLower, 1)
        XCTAssertEqual(analysis.overlapEqual, 1)
        XCTAssertEqual(analysis.overlapFileHigher, 0)
        XCTAssertEqual(analysis.costOnlyInFile, 70, accuracy: 0.0001)
        XCTAssertEqual(analysis.costLostByOverwriting, 5, accuracy: 0.0001)
        XCTAssertTrue(analysis.overwritingWouldLoseData)
    }

    func testAnalysisSeesNoRiskWhenTheFileOnlyAdds() throws {
        let harness = try IngestTestHarness()
        try seed(harness)

        var newDay = BackupDay(from: try XCTUnwrap(harness.day("2026-01-10")))
        newDay.date = "2026-03-01"

        let analysis = BackupService.analyse(incoming: [newDay], existing: try harness.allDays())
        XCTAssertFalse(analysis.hasOverlap)
        XCTAssertFalse(analysis.overwritingWouldLoseData)
        XCTAssertEqual(analysis.daysOnlyInStore.count, 2)
    }

    // MARK: - Strategies

    func testDifferenceOnlyAddsMissingDaysAndTouchesNothingElse() throws {
        let harness = try IngestTestHarness()
        try seed(harness)

        var lower = BackupDay(from: try XCTUnwrap(harness.day("2026-01-10")))
        lower.totalTokens = 1 // would be a reduction if it were applied
        lower.totalCost = 0.5
        var fresh = lower
        fresh.date = "2026-01-20"
        fresh.totalTokens = 9000
        fresh.totalCost = 90

        let outcome = try BackupService.apply(
            [lower, fresh], strategy: .differenceOnly, context: harness.context
        )

        XCTAssertEqual(outcome.inserted, 1)
        XCTAssertEqual(outcome.skipped, 1)
        XCTAssertEqual(outcome.overwritten, 0)

        let stored = try days(harness)
        XCTAssertEqual(stored.count, 3)
        XCTAssertEqual(
            stored["2026-01-10"]?.totalTokens, 1000,
            "difference-only must never rewrite a day that already exists"
        )
        XCTAssertEqual(stored["2026-01-20"]?.totalTokens, 9000)
    }

    func testImportAsIsOverwritesOverlappingDaysEvenWhenLower() throws {
        let harness = try IngestTestHarness()
        try seed(harness)

        var lower = BackupDay(from: try XCTUnwrap(harness.day("2026-01-10")))
        lower.totalTokens = 1
        lower.totalCost = 0.5

        let outcome = try BackupService.apply([lower], strategy: .asIs, context: harness.context)

        XCTAssertEqual(outcome.overwritten, 1)
        XCTAssertEqual(outcome.inserted, 0)

        let stored = try days(harness)
        XCTAssertEqual(
            stored["2026-01-10"]?.totalTokens, 1,
            "as-is is documented as overwriting; if it silently kept the higher value the warning "
                + "shown to the user would be a lie"
        )
        XCTAssertEqual(
            stored["2026-01-11"]?.totalTokens, 2000,
            "a day absent from the file must be left alone"
        )
    }

    func testReplaceAllDropsDaysTheFileDoesNotContain() async throws {
        let harness = try IngestTestHarness()
        try seed(harness)

        // Give the store some ingest state, so the reset of it can be observed.
        let day = IngestTestHarness.recentDay()
        try harness.writeLog("s.jsonl", lines: [IngestTestHarness.entry(day: day, input: 100)])
        await harness.polling.pollNow()
        XCTAssertFalse(try harness.cursors().isEmpty)

        var only = BackupDay(from: try XCTUnwrap(harness.day("2026-01-11")))
        only.date = "2026-05-05"

        let outcome = try BackupService.apply([only], strategy: .replaceAll, context: harness.context)

        XCTAssertGreaterThan(outcome.deleted, 0)
        XCTAssertEqual(outcome.inserted, 1)
        XCTAssertTrue(outcome.clearedIngestState)

        let stored = try days(harness)
        XCTAssertEqual(stored.count, 1)
        XCTAssertNotNil(stored["2026-05-05"])
        XCTAssertNil(stored["2026-01-10"])
        XCTAssertTrue(
            try harness.cursors().isEmpty,
            "replacing the database must reset ingest state, or the next poll skips logs whose "
                + "entries the restored rows never accounted for"
        )
    }

    func testRestoringIntoAnEmptyStoreReproducesTheBackupExactly() async throws {
        let source = try IngestTestHarness()
        let day = IngestTestHarness.recentDay()
        try source.writeLog("s.jsonl", lines: [
            IngestTestHarness.entry(day: day, time: "08:00:00.000", input: 800, output: 80),
            IngestTestHarness.entry(day: day, time: "09:00:00.000", sessionId: "b", input: 200),
        ])
        await source.polling.pollNow()

        let exported = try BackupService.encode(
            BackupService.makeDocument(from: try source.allDays(), now: Date())
        )

        // A different machine: empty store, no logs.
        let target = try IngestTestHarness()
        XCTAssertTrue(try target.allDays().isEmpty)
        try BackupService.apply(
            try BackupService.decodeDays(from: exported),
            strategy: .asIs,
            context: target.context
        )

        let before = try XCTUnwrap(source.day(day))
        let after = try XCTUnwrap(target.day(day))
        XCTAssertEqual(after.totalTokens, before.totalTokens)
        XCTAssertEqual(after.totalCost, before.totalCost, accuracy: 0.000001)
        XCTAssertEqual(after.modelBreakdowns.count, before.modelBreakdowns.count)
        XCTAssertEqual(after.hourlyBreakdowns.count, before.hourlyBreakdowns.count)
        XCTAssertEqual(after.sessions.count, before.sessions.count)
    }
}
