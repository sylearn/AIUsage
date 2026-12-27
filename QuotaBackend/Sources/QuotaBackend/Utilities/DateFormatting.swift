import Foundation

// MARK: - Shared ISO 8601 Formatters

public enum SharedFormatters {

    public static let iso8601: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    public static let iso8601WithFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    /// ISO 8601 with fractional seconds in UTC (legacy Kiro auth JSON token timestamps).
    public static let iso8601FractionalUTC: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(secondsFromGMT: 0)
        return f
    }()

    /// Parse an ISO 8601 string, trying fractional seconds first.
    /// The usual shape is read directly: `ISO8601DateFormatter` costs about 0.1 ms a call, which adds up in lists and logs.
    public static func parseISO8601(_ value: String) -> Date? {
        if let date = parseCommonISO8601(value) { return date }
        if let date = iso8601WithFractional.date(from: value) { return date }
        return iso8601.date(from: value)
    }

    /// `2026-12-27T11:25:00Z`, optionally with fractional seconds or a `±hh:mm` offset. Anything else returns nil
    /// and is left to the formatters.
    static func parseCommonISO8601(_ value: String) -> Date? {
        var value = value
        return value.withUTF8 { bytes -> Date? in
            guard bytes.count >= 20, bytes[4] == 0x2D, bytes[7] == 0x2D, bytes[10] == 0x54, bytes[13] == 0x3A, bytes[16] == 0x3A else { return nil }
            func number(_ start: Int, _ length: Int) -> Int? {
                var result = 0
                for index in start..<(start + length) {
                    guard index < bytes.count, case let digit = Int(bytes[index]) - 48, (0...9).contains(digit) else { return nil }
                    result = result * 10 + digit
                }
                return result
            }
            guard let year = number(0, 4), let month = number(5, 2), let day = number(8, 2),
                  let hour = number(11, 2), let minute = number(14, 2), let second = number(17, 2),
                  year >= 1970, (1...12).contains(month), day >= 1, hour < 24, minute < 60, second < 60 else { return nil }
            let isLeap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
            let lengths = [31, isLeap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
            guard day <= lengths[month - 1] else { return nil }

            var index = 19
            var fraction = 0.0
            if bytes[index] == 0x2E {
                index += 1
                let start = index
                var milliseconds = 0
                while index < bytes.count, case let digit = Int(bytes[index]) - 48, (0...9).contains(digit) {
                    if index - start < 3 { milliseconds = milliseconds * 10 + digit }
                    index += 1
                }
                guard index - start >= 3 else { return nil }
                fraction = Double(milliseconds) / 1_000
            }
            guard index < bytes.count else { return nil }
            var offset = 0
            switch bytes[index] {
            case 0x5A:
                guard index + 1 == bytes.count else { return nil }
            case 0x2B, 0x2D:
                guard index + 6 == bytes.count, bytes[index + 3] == 0x3A,
                      let hours = number(index + 1, 2), let minutes = number(index + 4, 2), hours < 24, minutes < 60 else { return nil }
                offset = (hours * 3_600 + minutes * 60) * (bytes[index] == 0x2D ? -1 : 1)
            default: return nil
            }

            // 1970-01-01 起的天数（公历）。
            let y = month > 2 ? year : year - 1
            let era = y / 400, yearOfEra = y - era * 400
            let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
            let days = era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
            return Date(timeIntervalSince1970: Double(days * 86_400 + hour * 3_600 + minute * 60 + second - offset) + fraction)
        }
    }

    /// Format a Date to ISO 8601 string (standard, no fractional).
    public static func iso8601String(from date: Date) -> String {
        iso8601.string(from: date)
    }
}

// MARK: - Date Formatting Helpers

public enum DateFormat {

    /// Thread-local `DateFormatter` cache keyed by format+timeZone.
    /// `DateFormatter` is not thread-safe, so we use a per-thread cache.
    private static let threadCache: ThreadLocal<[String: DateFormatter]> = ThreadLocal(initial: [:])

    public static func formatter(_ format: String, timeZone: TimeZone = .current, locale: Locale = Locale(identifier: "en_US_POSIX")) -> DateFormatter {
        let key = "\(format)|\(timeZone.identifier)|\(locale.identifier)"
        if let cached = threadCache.value[key] { return cached }
        let f = DateFormatter()
        f.dateFormat = format
        f.timeZone = timeZone
        f.locale = locale
        threadCache.value[key] = f
        return f
    }

    public static func string(from date: Date, format: String, timeZone: TimeZone = .current) -> String {
        formatter(format, timeZone: timeZone).string(from: date)
    }

    public static func date(from string: String, format: String, timeZone: TimeZone = .current) -> Date? {
        formatter(format, timeZone: timeZone).date(from: string)
    }
}

// MARK: - ThreadLocal Helper

/// Minimal thread-local storage wrapper.
final class ThreadLocal<T>: @unchecked Sendable {
    private let key: String
    private let initial: T

    init(initial: T) {
        self.key = "ThreadLocal.\(UUID().uuidString)"
        self.initial = initial
    }

    var value: T {
        get {
            Thread.current.threadDictionary[key] as? T ?? initial
        }
        set {
            Thread.current.threadDictionary[key] = newValue
        }
    }
}
