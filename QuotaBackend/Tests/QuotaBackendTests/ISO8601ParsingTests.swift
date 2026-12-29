import XCTest
@testable import QuotaBackend

final class ISO8601ParsingTests: XCTestCase {
    /// 快速解析必须与系统格式化器逐位一致，否则去重和增量扫描会认为时间变了。
    func testMatchesTheSystemFormatters() throws {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<4_000 {
            // 从第二天算起：1970-01-01 凌晨在西边的时区里写成 1969 年，那种写法本来就交给系统解析。
            let seconds = Double(Int.random(in: 86_400...4_102_444_800, using: &generator))
            let offset = [0, 9 * 3_600, -8 * 3_600, 19_800, -12_600].randomElement(using: &generator)!
            let plain = ISO8601DateFormatter()
            plain.timeZone = TimeZone(secondsFromGMT: offset)
            let text = plain.string(from: Date(timeIntervalSince1970: seconds))
            XCTAssertEqual(SharedFormatters.parseCommonISO8601(text), SharedFormatters.iso8601.date(from: text), text)
            let digits = String((0..<[3, 6, 9].randomElement(using: &generator)!).map { _ in "0123456789".randomElement(using: &generator)! })
            let at = text.index(text.startIndex, offsetBy: 19)
            let fractional = text[..<at] + "." + digits + text[at...]
            let expected = try XCTUnwrap(SharedFormatters.iso8601WithFractional.date(from: String(fractional)), String(fractional))
            let actual = try XCTUnwrap(SharedFormatters.parseCommonISO8601(String(fractional)), String(fractional))
            XCTAssertEqual(actual.timeIntervalSince1970, expected.timeIntervalSince1970, accuracy: 0.000_001, String(fractional))
        }
    }

    func testUnusualTextIsLeftToTheFormatters() {
        for text in ["", "2026-12-27", "2026-12-27 11:25:00Z", "2026-13-01T00:00:00Z", "2026-02-29T00:00:00Z", "2026-12-27T24:00:00Z",
                     "2026-12-27T11:25:60Z", "2026-12-27T11:25:00", "2026-12-27T11:25:00.5Z", "2026-12-27T11:25:00ZZ",
                     "2026-12-27T11:25:00+0900", "２026-12-27T11:25:00Z", "2026-12-27T11:25:00.123"] {
            XCTAssertNil(SharedFormatters.parseCommonISO8601(text), text)
        }
        XCTAssertNotNil(SharedFormatters.parseCommonISO8601("2024-02-29T23:59:59Z"))
    }

    func testFallbackKeepsAcceptingWhatTheFormattersAccept() {
        for text in ["2026-12-27T11:25:00+0900", "2026-12-27T11:25:00.5Z", "1969-07-20T20:17:40Z", "1969-12-31T17:12:29-08:00"] {
            XCTAssertEqual(SharedFormatters.parseISO8601(text),
                           SharedFormatters.iso8601WithFractional.date(from: text) ?? SharedFormatters.iso8601.date(from: text), text)
        }
        XCTAssertEqual(SharedFormatters.parseISO8601("1969-12-31T17:12:29-08:00"), Date(timeIntervalSince1970: 4_349))
    }
}
