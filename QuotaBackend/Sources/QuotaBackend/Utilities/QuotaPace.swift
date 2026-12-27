import Foundation

/// 额度够不够用到恢复：把剩余额度和剩余时间放在一起看。
/// 只剩 46% 不一定要紧，窗口也只剩 37% 时间的话是够用的；反过来剩 60% 也可能提前用完。
public struct QuotaPace: Equatable, Sendable {
    public enum Level: Int, Comparable, Sendable {
        case enough, fast, short
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    /// 剩余额度，0–100。
    public let remaining: Double
    /// 窗口还剩多少时间，0–100；不知道窗口时长或恢复时间时为 nil。
    public let timeRemaining: Double?
    public let level: Level
    public let resetAt: Date?
    /// 按本窗口的平均速度，会在恢复之前用完的时间；够用、或刚开始还看不出速度时为 nil。
    public let runsOutAt: Date?

    /// 窗口过了这么多才按平均速度预测；更早时一两次请求就能让结果大变。
    static let settledFraction = 0.05

    public init(remaining raw: Double, resetAt: Date?, duration: TimeInterval?, observedAt: Date? = nil, now: Date = Date()) {
        let remaining = min(100, max(0, raw.isFinite ? raw : 0))
        self.remaining = remaining
        // 恢复时间已过说明窗口换新了，旧的比例不能再拿来推算。
        self.resetAt = resetAt.flatMap { $0 > now ? $0 : nil }
        guard let reset = self.resetAt, let duration, duration > 0 else {
            timeRemaining = nil; runsOutAt = nil; level = Self.level(remaining: remaining); return
        }
        timeRemaining = min(100, reset.timeIntervalSince(now) / duration * 100)

        let observed = min(observedAt ?? now, now)
        let elapsed = duration - reset.timeIntervalSince(observed)
        guard remaining > 0 else { runsOutAt = nil; level = .short; return }
        guard elapsed >= duration * Self.settledFraction, remaining < 100 else {
            // 还不能预测用完的时间，但刚开始就用掉一大截也要提醒。
            let isAhead = remaining < reset.timeIntervalSince(observed) / duration * 100 - 20
            runsOutAt = nil; level = max(Self.level(remaining: remaining), isAhead ? .fast : .enough); return
        }
        let runsOut = observed.addingTimeInterval(remaining / ((100 - remaining) / elapsed))
        guard runsOut < reset else { runsOutAt = nil; level = .enough; return }
        runsOutAt = max(runsOut, now)
        let share = remaining / max(1, reset.timeIntervalSince(observed) / duration * 100)
        level = share >= 0.92 ? .enough : share >= 0.5 ? .fast : .short
    }

    /// 界面用的颜色：除了会提前用完，剩得不多时也变色，即使马上就恢复。
    /// 提醒、排序和文字说明仍然只看 `level`。
    public var tone: Level { max(level, Self.level(remaining: remaining)) }

    /// 没有时间信息时沿用原来的阈值，与后端 resolveStatus 一致。
    public static func level(remaining: Double) -> Level { remaining <= 12 ? .short : remaining <= 30 ? .fast : .enough }

    /// 从后端的窗口名取时长。名称是英文原文，必须在本地化之前调用；旧版主机共享来的数据也适用。
    public static func duration(windowLabel label: String) -> TimeInterval? {
        // "GPT-5.3-Codex-Spark · 5h" 这类单独限额，时长在最后一段。
        let tail = label.components(separatedBy: " · ").last ?? label
        let name = tail.lowercased().replacingOccurrences(of: " window", with: "").trimmingCharacters(in: .whitespaces)
        switch name {
        case "weekly": return 7 * 86_400
        case "daily": return 86_400
        case "monthly": return 30 * 86_400
        default: break
        }
        guard let unit = name.last, let value = Double(name.dropLast()), value > 0 else { return nil }
        switch unit {
        case "m": return value * 60
        case "h": return value * 3_600
        case "d": return value * 86_400
        default: return nil
        }
    }
}
