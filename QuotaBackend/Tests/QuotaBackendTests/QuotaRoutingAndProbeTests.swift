import XCTest
@testable import QuotaBackend

final class QuotaRoutingAndProbeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func row(_ id: String, _ value: Double?, _ reset: Double?, _ card: Double? = nil,
                     _ second: Double? = nil) -> CodexRoutingCandidate? {
        CodexRoutingCandidate(id: id, remaining: value, windows: [(value, reset.map(now.addingTimeInterval)),
            (second, second.map { _ in now.addingTimeInterval(120) })], nextReset: nil,
            creditExpiry: card.map(now.addingTimeInterval), now: now)
    }

    func testNearestUsableDeadlineAndTieBreak() {
        let pool = [row("later", 96, 900), row("card", 40, 700, 60),
                    row("reset", 20, 90), row("week", 99, 800, nil, 84),
                    row("tie", 90, 90), row("expiredCard", 24, 500, -1)].compactMap { $0 }
        let ranked = pool.sorted(by: CodexRoutingCandidate.preferred)
        XCTAssertEqual(ranked.map(\.id), ["card", "tie", "reset", "week", "expiredCard", "later"])
        XCTAssertEqual(ranked.filter(\.creditFirst).map(\.id), ["card"])
    }

    func testExhaustedMissingAndStaleWindowsNotPromoted() {
        XCTAssertNil(row("spent", 0, 60, 5))
        XCTAssertNil(row("week-spent", 80, 120, 5, 0))
        XCTAssertNil(row("unknown", nil, 5))
        XCTAssertNil(row("no-deadline", 65, nil))
        XCTAssertNil(row("expired", 80, -10, 30))
        XCTAssertNil(row("nan", .nan, 10))
    }

    func testManualPrioritiesAreNeverTakenOver() {
        XCTAssertTrue(CodexRoutingCandidate.canManage(priority: 0, applied: nil))
        XCTAssertTrue(CodexRoutingCandidate.canManage(priority: 3, applied: 3))
        XCTAssertFalse(CodexRoutingCandidate.canManage(priority: 3, applied: nil))
        XCTAssertFalse(CodexRoutingCandidate.canManage(priority: -2, applied: nil))
        XCTAssertFalse(CodexRoutingCandidate.canManage(priority: 10, applied: 3))
    }

    func testProbeMustContainVisibleProtocolSpecificOutput() {
        func check(_ text: String, _ format: InferenceProbe.Format) -> InferenceProbe.Failure? {
            InferenceProbe.failure(Data(text.utf8), format: format)
        }
        XCTAssertNil(check(#"{"content":[{"type":"text","text":"pong"}]}"#, .messages))
        XCTAssertNil(check(#"{"choices":[{"message":{"content":"pong"}}]}"#, .chat))
        XCTAssertNil(check(#"{"output":[{"type":"message","content":[{"type":"output_text","text":"pong"}]}]}"#, .responses))
        XCTAssertEqual(check(#"{"choices":[{"message":{"content":" \n"}}]}"#, .chat), .empty)
        XCTAssertEqual(check(#"{"content":[{"type":"thinking","thinking":"x"}]}"#, .messages), .empty)
        XCTAssertEqual(check(#"{"error":{"message":"upstream failed"}}"#, .responses), .upstream)
        XCTAssertEqual(check(#"{"output":[],"incomplete_details":{"reason":"max_output_tokens"}}"#, .responses), .truncated)
        XCTAssertEqual(check(#"{"content":[],"stop_reason":"max_tokens"}"#, .messages), .truncated)
        XCTAssertEqual(check(#"{"choices":[{"finish_reason":"length"}]}"#, .chat), .truncated)
        XCTAssertEqual(check("<html>OK</html>", .chat), .invalid)
        XCTAssertEqual(check(#"{"output_text":"pong"}"#, .messages), .invalid)
    }
}
