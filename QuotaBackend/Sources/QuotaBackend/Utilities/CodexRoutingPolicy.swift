import Foundation

/// CPA 仍按请求模型过滤账号、处理冷却与回退。这里只给有新鲜额度的账号排序。
public struct CodexRoutingCandidate: Equatable, Sendable {
    public let id: String
    public let remaining: Double
    public let deadline: Date
    public let creditFirst: Bool

    public init?(id: String, remaining: Double?, windows: [(remaining: Double?, reset: Date?)],
                 nextReset: Date?, creditExpiry: Date?, now: Date) {
        guard let remaining, remaining > 0, remaining <= 100,
              !windows.contains(where: { ($0.remaining ?? 100) <= 0 }) else { return nil }
        // 窗口已经跨过重置点时，旧快照不能证明当前剩余额度。
        let resets = windows.compactMap(\.reset)
        guard resets.allSatisfy({ $0 > now }) else { return nil }
        let reset = resets.min() ?? nextReset
        if let reset, reset <= now { return nil }
        let expiry = creditExpiry.flatMap { $0 > now ? $0 : nil }
        guard let deadline = [reset, expiry].compactMap({ $0 }).min() else { return nil }
        self.id = id
        self.remaining = min(remaining, windows.compactMap(\.remaining).min() ?? remaining)
        self.deadline = deadline
        self.creditFirst = expiry == deadline
    }

    public static func preferred(_ a: Self, _ b: Self) -> Bool {
        if a.deadline != b.deadline { return a.deadline < b.deadline }
        if a.remaining != b.remaining { return a.remaining > b.remaining }
        return a.id < b.id
    }

    /// 未托管的非零优先级，以及用户在托管后自行调整的值，都不写入。
    public static func canManage(priority: Int, applied: Int?) -> Bool {
        if let applied { return applied == priority }
        return priority == 0
    }
}
