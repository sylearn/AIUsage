import QuotaBackend
import SwiftUI

extension EnvironmentValues {
    /// 设置里的「显示剩余 / 已用」，在窗口和菜单栏面板的根视图注入。
    @Entry var quotaShowsUsed = false
}

/// 余量条：长度是剩余额度，竖线是剩余时间。条没到竖线，就是用得比时间快。
/// 够用是绿色；会提前用完，或剩余不到 30% 是黄色；很快用完，或不到 12% 是红色。
/// 选择显示「已用」时两者一起反过来：条超过竖线才是用得快。
struct PaceMeter: View {
    let pace: QuotaPace
    var height: CGFloat = 5
    @Environment(\.quotaShowsUsed) private var showsUsed

    var body: some View {
        Capsule().fill(AppSignal.track)
            .overlay { Capsule().fill(pace.tone.meterColor).mask { LeadingFraction(value: fraction(pace.remaining)).fill() } }
            .overlay {
                if let time = pace.timeRemaining {
                    TimeTick(value: fraction(time)).fill(Color.primary).padding(.vertical, -3)
                }
            }
            .frame(height: height)
            // 条很细，把停留范围上下各放宽一点，不影响布局。
            .padding(.vertical, 5).help(explanation).padding(.vertical, -5)
            .accessibilityElement()
            .accessibilityLabel(L("Quota left", "剩余额度"))
            .accessibilityValue(accessibilityText)
    }

    private func fraction(_ remaining: Double) -> Double { (showsUsed ? 100 - remaining : remaining) / 100 }

    /// 竖线的含义光看不出来，鼠标停上去时说清楚。
    private var explanation: String {
        guard let time = pace.timeRemaining else { return "" }
        let (quota, left) = (Int(pace.remaining.rounded()), Int(time.rounded()))
        return showsUsed
            ? L("\(100 - quota)% of the quota used, \(100 - left)% of the time gone (the line)", "额度用了 \(100 - quota)%，时间过了 \(100 - left)%（竖线）")
            : L("\(quota)% of the quota left, \(left)% of the time left (the line)", "额度剩 \(quota)%，时间剩 \(left)%（竖线）")
    }

    private var accessibilityText: String {
        let quota = "\(Int(pace.remaining.rounded()))%"
        guard let time = pace.timeRemaining else { return quota }
        return quota + L(", time left \(Int(time.rounded()))%", "，剩余时间 \(Int(time.rounded()))%")
    }
}

/// 余量条旁边的百分比，跟着「剩余 / 已用」设置走。
struct PacePercent: View {
    let pace: QuotaPace
    var font = AppFont.number()
    @Environment(\.quotaShowsUsed) private var showsUsed

    var body: some View {
        Text("\(Int((showsUsed ? 100 - pace.remaining : pace.remaining).rounded()))%")
            .font(font).foregroundStyle(pace.tone.textColor).lineLimit(1).fixedSize()
            .accessibilityLabel(showsUsed ? L("Used", "已用") : L("Left", "剩余")).accessibilityValue(PaceText.percent(pace))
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
        case .enough: AppSignal.enough
        case .fast: AppSignal.fastBar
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

@MainActor enum PaceText {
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
