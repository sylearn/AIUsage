import XCTest
@testable import QuotaBackend

final class CallAnalyticsEngineTests: XCTestCase {
    func testOpenCodeScanCutoffFullImportReturnsNil() {
        let cutoff = CallAnalyticsEngine.openCodeScanCutoff(
            ledgerNeedsFullImport: true,
            lastSuccessfulScanDate: Date(timeIntervalSince1970: 1_700_000_000),
            fallbackCutoff: Date(timeIntervalSince1970: 1_700_100_000)
        )
        XCTAssertNil(cutoff)
    }

    func testOpenCodeScanCutoffUsesCursorMinusOverlap() {
        let cursor = Date(timeIntervalSince1970: 1_700_000_000)
        let fallback = Date(timeIntervalSince1970: 1_700_100_000)

        let cutoff = CallAnalyticsEngine.openCodeScanCutoff(
            ledgerNeedsFullImport: false,
            lastSuccessfulScanDate: cursor,
            fallbackCutoff: fallback
        )

        XCTAssertEqual(cutoff, cursor.addingTimeInterval(-24 * 3600))
    }

    func testOpenCodeScanCutoffFallsBackWhenNoCursor() {
        let fallback = Date(timeIntervalSince1970: 1_700_100_000)

        let cutoff = CallAnalyticsEngine.openCodeScanCutoff(
            ledgerNeedsFullImport: false,
            lastSuccessfulScanDate: nil,
            fallbackCutoff: fallback
        )

        XCTAssertEqual(cutoff, fallback)
    }

    func testLegacyOpenCodeDroppedWhenLegacyArchiveMigrated() {
        let opencodeBash = CallAnalyticsEntry(
            source: .opencode, kind: .builtin, name: "bash", server: nil,
            dayKey: "2026-01-01", count: 1
        )
        let claudeBash = CallAnalyticsEntry(
            source: .claude, kind: .builtin, name: "bash", server: nil,
            dayKey: "2026-01-01", count: 1
        )

        let deduped = CallAnalyticsEngine.deduplicateLegacyOpenCode(
            entries: [opencodeBash, claudeBash],
            legacyArchiveMigrated: true
        )

        XCTAssertEqual(deduped.count, 1)
        XCTAssertEqual(deduped.first?.source, .claude)
    }

    func testLegacyOpenCodeEntryKeptWhenArchiveNotMigrated() {
        let opencodeBash = CallAnalyticsEntry(
            source: .opencode, kind: .builtin, name: "bash", server: nil,
            dayKey: "2026-01-01", count: 1
        )

        let deduped = CallAnalyticsEngine.deduplicateLegacyOpenCode(
            entries: [opencodeBash],
            legacyArchiveMigrated: false
        )

        XCTAssertEqual(deduped.count, 1)
        XCTAssertEqual(deduped.first?.source, .opencode)
    }

    func testResidualEntriesPreservesPartialSameDayDeletion() {
        let legacyBash = CallAnalyticsEntry(
            source: .opencode, kind: .builtin, name: "bash", server: nil,
            dayKey: "2026-01-01", count: 2, outcomeKnownCount: 2, successCount: 2
        )
        let legacyRead = CallAnalyticsEntry(
            source: .opencode, kind: .builtin, name: "read", server: nil,
            dayKey: "2026-01-01", count: 1, outcomeKnownCount: 1, successCount: 1
        )
        let ledgerBash = CallAnalyticsEntry(
            source: .opencode, kind: .builtin, name: "bash", server: nil,
            dayKey: "2026-01-01", count: 1, outcomeKnownCount: 1, successCount: 1
        )

        let residual = CallAnalyticsEngine.residualEntries(
            legacy: [legacyBash, legacyRead],
            ledger: [ledgerBash]
        )

        XCTAssertEqual(residual.count, 2)
        XCTAssertEqual(residual.first(where: { $0.name == "bash" })?.count, 1)
        XCTAssertEqual(residual.first(where: { $0.name == "read" })?.count, 1)
    }

    func testResidualEntriesEmptyWhenFullyOverlapped() {
        let legacyBash = CallAnalyticsEntry(
            source: .opencode, kind: .builtin, name: "bash", server: nil,
            dayKey: "2026-01-01", count: 1, outcomeKnownCount: 1, successCount: 1
        )
        let ledgerBash = CallAnalyticsEntry(
            source: .opencode, kind: .builtin, name: "bash", server: nil,
            dayKey: "2026-01-01", count: 1, outcomeKnownCount: 1, successCount: 1
        )

        let residual = CallAnalyticsEngine.residualEntries(
            legacy: [legacyBash],
            ledger: [ledgerBash]
        )

        XCTAssertTrue(residual.isEmpty)
    }

    func testResidualEntriesKeepsFullyDeletedEntry() {
        let legacyBash = CallAnalyticsEntry(
            source: .opencode, kind: .builtin, name: "bash", server: nil,
            dayKey: "2026-01-01", count: 2, outcomeKnownCount: 2, successCount: 2
        )

        let residual = CallAnalyticsEngine.residualEntries(
            legacy: [legacyBash],
            ledger: []
        )

        XCTAssertEqual(residual.count, 1)
        XCTAssertEqual(residual.first?.count, 2)
    }

    /// App 下午关掉、第二天才打开时，昨天剩下的调用要补上；更早的日子不动，会话被删也不会变少。
    func testTheLastRecordedDayIsCompletedOnTheNextScan() async throws {
        let home = NSTemporaryDirectory() + "codex-reopen-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: home) }
        let zone = TimeZone(identifier: "UTC")!, clock = CallAnalyticsClock(timeZone: zone)
        let yesterday = clock.calendar.date(byAdding: .day, value: -1, to: clock.calendar.startOfDay(for: Date()))!
        let key = clock.dayKey(yesterday), older = clock.dayKey(yesterday.addingTimeInterval(-86_400))
        func entry(_ day: String) -> CallAnalyticsEntry { .init(source: .codex, kind: .builtin, name: "exec", server: nil, dayKey: day, count: 1) }
        let archive = CallAnalyticsArchive(version: 1, updatedAt: ISO8601DateFormatter().string(from: yesterday.addingTimeInterval(15 * 3600)),
                                           fullHistoryImportedAt: "done", days: [key: .init(entries: [entry(key)], agentInvocations: []),
                                                                                older: .init(entries: [entry(older)], agentInvocations: [])])
        let file = CallAnalyticsArchiveStore.fileURL(homeDirectory: home)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(archive).write(to: file)
        let log = URL(fileURLWithPath: home + "/.codex/sessions/a.jsonl")
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lines = [older + "T10:00:00Z", older + "T11:00:00Z", key + "T10:00:00Z", key + "T18:00:00Z", key + "T19:00:00Z"].map {
            #"{"timestamp":"\#($0)","type":"response_item","payload":{"type":"function_call","name":"exec","arguments":"{}"}}"#
        }
        try lines.joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8)
        func counts() async -> [String: Int] {
            let snapshot = await CallAnalyticsEngine(homeDirectory: home, timeZone: zone, environment: [:]).computeSnapshot(rangeKey: "all", cutoff: nil)
            return Dictionary(snapshot.entries.map { ($0.dayKey, $0.count) }, uniquingKeysWith: +)
        }
        let first = await counts()
        XCTAssertEqual(first, [older: 1, key: 3])
        try FileManager.default.removeItem(at: log)
        let afterDeletion = await counts()
        XCTAssertEqual(afterDeletion, [older: 1, key: 3])
    }
}
