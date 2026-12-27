import XCTest
@testable import QuotaBackend

final class QuotaPaceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let hour = 3_600.0

    private func pace(_ remaining: Double, left: Double?, of duration: Double?, observedAgo: Double = 0) -> QuotaPace {
        QuotaPace(remaining: remaining, resetAt: left.map(now.addingTimeInterval), duration: duration,
                  observedAt: now.addingTimeInterval(-observedAgo), now: now)
    }

    func testLowQuotaIsFineWhenTheWindowIsAlmostOver() {
        let result = pace(28, left: 1.2 * hour, of: 5 * hour)
        XCTAssertEqual(result.level, .enough)
        XCTAssertNil(result.runsOutAt)
        XCTAssertEqual(try XCTUnwrap(result.timeRemaining), 24, accuracy: 0.01)
    }

    func testPredictsRunningOutBeforeTheReset() throws {
        // 2 小时 20 分用掉 81%，剩下的 19% 约够 33 分钟。
        let result = pace(19, left: 2 * hour + 2_400, of: 5 * hour)
        XCTAssertEqual(result.level, .short)
        XCTAssertEqual(try XCTUnwrap(result.runsOutAt).timeIntervalSince(now) / 60, 32.8, accuracy: 0.1)
        XCTAssertEqual(pace(42, left: 102 * hour, of: 168 * hour).level, .fast)
    }

    func testTooEarlyToTell() {
        let fresh = pace(97, left: 4.92 * hour, of: 5 * hour)
        XCTAssertEqual(fresh.level, .enough)
        XCTAssertNil(fresh.runsOutAt)
        XCTAssertEqual(pace(100, left: 3 * hour, of: 5 * hour).level, .enough)
        // 一周才过 4 小时就用掉 46%：不预测时间，但要提醒。
        let burst = pace(54, left: 164 * hour, of: 168 * hour)
        XCTAssertEqual(burst.level, .fast)
        XCTAssertNil(burst.runsOutAt)
    }

    func testEmptyIsAlwaysShort() {
        XCTAssertEqual(pace(0, left: 60, of: 5 * hour).level, .short)
        XCTAssertNil(pace(0, left: 60, of: 5 * hour).runsOutAt)
    }

    func testFallsBackToThresholdsWithoutTime() {
        for (remaining, level) in [(44.0, QuotaPace.Level.enough), (30, .fast), (12, .short)] {
            XCTAssertEqual(pace(remaining, left: nil, of: nil).level, level)
            XCTAssertEqual(pace(remaining, left: hour, of: nil).level, level)
            XCTAssertNil(pace(remaining, left: hour, of: nil).timeRemaining)
        }
    }

    func testOldReadingIsProjectedFromWhenItWasTaken() throws {
        // 一小时前剩 40%，当时已过 2 小时：每小时用 30%，约 80 分钟用完，也就是现在起 20 分钟。
        let result = pace(40, left: 2 * hour, of: 5 * hour, observedAgo: hour)
        XCTAssertEqual(try XCTUnwrap(result.runsOutAt).timeIntervalSince(now) / 60, 20, accuracy: 0.01)
        // 推算的时间已经过去时按现在算，不显示过去的时间。
        XCTAssertEqual(try XCTUnwrap(pace(5, left: 2 * hour, of: 5 * hour, observedAgo: hour).runsOutAt), now)
    }

    func testPassedResetDropsTimeInformation() {
        let result = pace(50, left: -60, of: 5 * hour)
        XCTAssertNil(result.resetAt)
        XCTAssertNil(result.timeRemaining)
    }

    /// 颜色在剩得不多时也要变，哪怕马上就恢复；提醒和排序不受影响。
    func testToneAlsoWarnsWhenLittleIsLeft() {
        let now = Date(timeIntervalSince1970: 0)
        func pace(_ remaining: Double) -> QuotaPace {
            QuotaPace(remaining: remaining, resetAt: now.addingTimeInterval(300), duration: 5 * 3_600, now: now)
        }
        for (remaining, tone) in [(31.0, QuotaPace.Level.enough), (30, .fast), (13, .fast), (12, .short)] {
            XCTAssertEqual(pace(remaining).level, .enough, "\(remaining)")
            XCTAssertEqual(pace(remaining).tone, tone, "\(remaining)")
        }
    }

    func testBadInputStaysInRange() {
        XCTAssertEqual(pace(.nan, left: hour, of: 5 * hour).remaining, 0)
        XCTAssertEqual(pace(140, left: hour, of: 5 * hour).remaining, 100)
        XCTAssertEqual(pace(80, left: 6 * hour, of: 5 * hour).timeRemaining, 100)
    }

    func testDurationFromWindowLabels() {
        let known: [String: Double] = ["5h Window": 5, "Weekly Window": 168, "Weekly": 168, "Monthly Window": 720, "1d Window": 24,
                                       "30m Window": 0.5, "GPT-5.3-Codex-Spark · 5h": 5, "GPT · Weekly": 168]
        for (label, hours) in known { XCTAssertEqual(QuotaPace.duration(windowLabel: label), hours * hour, label) }
        for label in ["Quota Window", "Pro", "Main Plan", "Chat", "Premium", "Monthly Credit Limit", "", "m", "5 小时"] {
            XCTAssertNil(QuotaPace.duration(windowLabel: label), label)
        }
    }
}
