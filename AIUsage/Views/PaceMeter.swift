import QuotaBackend
import SwiftUI

/// 余量条：长度是剩余额度，竖线是剩余时间。条没到竖线，就是用得比时间快。
struct PaceMeter: View {
    let pace: QuotaPace
    var height: CGFloat = 5

    var body: some View {
        Capsule().fill(AppSignal.track)
            .overlay { Capsule().fill(pace.level.meterColor).mask { LeadingFraction(value: pace.remaining / 100).fill() } }
            .overlay {
                if let time = pace.timeRemaining {
                    TimeTick(value: time / 100).fill(Color.primary).padding(.vertical, -3)
                }
            }
            .frame(height: height)
            .accessibilityElement()
            .accessibilityLabel(L("Quota left", "剩余额度"))
            .accessibilityValue(accessibilityText)
    }

    private var accessibilityText: String {
        let quota = "\(Int(pace.remaining.rounded()))%"
        guard let time = pace.timeRemaining else { return quota }
        return quota + L(", time left \(Int(time.rounded()))%", "，剩余时间 \(Int(time.rounded()))%")
    }
}

/// 用形状而不是 GeometryReader：列表里有几十条，不必为每条多算一轮布局。
private struct LeadingFraction: Shape {
    var value: Double
    var animatableData: Double { get { value } set { value = newValue } }

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width * min(1, max(0, value)), height: rect.height))
    }
}

private struct TimeTick: Shape {
    var value: Double
    var animatableData: Double { get { value } set { value = newValue } }

    func path(in rect: CGRect) -> Path {
        let x = rect.minX + rect.width * min(1, max(0, value))
        let left = min(rect.maxX - 2, max(rect.minX, x - 1))
        return Path(roundedRect: CGRect(x: left, y: rect.minY, width: 2, height: rect.height), cornerRadius: 1)
    }
}

extension QuotaPace.Level {
    var meterColor: Color {
        switch self {
        case .enough: AppSignal.meter
        case .fast: AppSignal.fast
        case .short: AppSignal.short
        }
    }

    /// 文字颜色：够用时跟正文一致。
    var textColor: Color {
        switch self {
        case .enough: .primary
        case .fast: AppSignal.fast
        case .short: AppSignal.short
        }
    }
}

enum PaceText {
    static func percent(_ pace: QuotaPace) -> String { "\(Int(pace.remaining.rounded()))%" }

    /// 「2 小时 40 分」。超过一天只到小时。
    static func span(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        let (days, hours, rest) = (minutes / 1_440, minutes % 1_440 / 60, minutes % 60)
        if days > 0 { return hours == 0 ? L("\(days)d", "\(days) 天") : L("\(days)d \(hours)h", "\(days) 天 \(hours) 小时") }
        if hours > 0 { return rest == 0 ? L("\(hours)h", "\(hours) 小时") : L("\(hours)h \(rest)m", "\(hours) 小时 \(rest) 分") }
        return L("\(rest)m", "\(rest) 分钟")
    }

    static func untilReset(_ pace: QuotaPace, now: Date = Date()) -> String? {
        pace.resetAt.map { span($0.timeIntervalSince(now)) }
    }

    static func clock(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits).locale(locale))
    }

    /// 「14:05 恢复」「12 月 31 日恢复」。
    static func resetClock(_ pace: QuotaPace, now: Date = Date()) -> String? {
        guard let date = pace.resetAt else { return nil }
        if Calendar.current.isDate(date, inSameDayAs: now) {
            let time = clock(date)
            return L("Resets \(time)", "\(time) 恢复")
        }
        let day = date.formatted(.dateTime.month().day().hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits).locale(locale))
        return L("Resets \(day)", "\(day) 恢复")
    }

    /// 一句话说明够不够用；够用且没什么可说时返回 nil。
    static func verdict(_ pace: QuotaPace, now: Date = Date()) -> String? {
        if pace.remaining < 0.5 {
            return untilReset(pace, now: now).map { L("Used up, back in \($0)", "已用完，\($0)后恢复") } ?? L("Used up", "已用完")
        }
        guard let end = pace.runsOutAt, pace.level != .enough else { return nil }
        let left = end.timeIntervalSince(now)
        return left < 60 ? L("About to run out", "马上用完") : L("Runs out in about \(span(left))", "约 \(span(left))后用完")
    }

    /// 额度和时间进度对照，放在详情里解释颜色从哪来。
    static func comparison(_ pace: QuotaPace) -> String? {
        guard let time = pace.timeRemaining else { return nil }
        let used = Int((100 - pace.remaining).rounded()), passed = Int((100 - time).rounded())
        return L("\(used)% used, \(passed)% of the window gone", "额度用了 \(used)%，时间过了 \(passed)%")
    }

    private static var locale: Locale { Locale(identifier: AppSettings.shared.language == "zh" ? "zh_CN" : "en_US") }
}
