import Foundation
import QuotaBackend

/// 订阅账号页、菜单栏和仪表盘共用的账号展示数据。
/// 「偏快」「要处理」只在这里判断一次，三处界面的数字才对得上。
nonisolated struct AccountSnapshot: Identifiable, Equatable, Sendable {
    struct Window: Identifiable, Equatable, Sendable {
        let label: String
        /// 不限量或没有百分比时为 nil。
        let pace: QuotaPace?
        let value: String
        let note: String
        var id: String { label }
        var level: QuotaPace.Level { pace?.level ?? .enough }
    }

    enum Health: Equatable, Sendable {
        case loading
        case ok
        /// 用得比时间快，还没到会用完的程度。
        case fast
        /// 会提前用完，或已经用完。
        case short
        /// 凭据失效或还没登录，需要用户去登录。
        case signIn
        /// 这次没刷新成功，或已保存的账号一直没拿到数据。
        case failed

        var isQuotaConcern: Bool { self == .fast || self == .short }
        var needsAction: Bool { self == .signIn || self == .failed }
        /// 数值越大越靠前，用于「按紧急程度」排序。
        var urgency: Int {
            switch self {
            case .signIn: 5
            case .short: 4
            case .failed: 3
            case .fast: 2
            case .ok: 1
            case .loading: 0
            }
        }
    }

    let id: String
    let providerId: String
    let providerTitle: String
    let name: String
    /// 用备注当名字时，这里补上邮箱。
    let detail: String?
    let plan: String?
    let windows: [Window]
    /// 没有百分比额度的账号显示这个值，例如余额。
    let value: String?
    let health: Health
    /// 出错时给用户看的原因。
    let problem: String?
    /// 出错但还留着上次的额度。
    let lastKnownPercent: Int?
    let updatedAt: Date?
    let isActive: Bool
    let canSwitch: Bool
    let isViewOnly: Bool
    let isPinned: Bool
    let isRefreshing: Bool

    /// 最先会碰到的那个窗口。
    var tightest: Window? { windows.filter { $0.pace != nil }.max(by: Self.isLooser) }

    /// 列表里放得下几条就给几条；最紧的一条总在里面，顺序保持原样。
    func visibleWindows(limit: Int) -> [Window] {
        let measured = windows.filter { $0.pace != nil }
        guard measured.count > limit, limit > 0 else { return measured }
        var shown = Array(measured.prefix(limit))
        if let tightest, !shown.contains(tightest) { shown[limit - 1] = tightest }
        return shown
    }

    /// 最早恢复的时间，用于排序和仪表盘时间轴。
    var nextReset: Date? { windows.compactMap { $0.pace?.resetAt }.min() }

    private static func isLooser(_ a: Window, _ b: Window) -> Bool {
        guard let x = a.pace, let y = b.pace else { return a.pace == nil }
        if x.level != y.level { return x.level < y.level }
        return margin(x) > margin(y)
    }

    private static func margin(_ pace: QuotaPace) -> Double { pace.remaining - (pace.timeRemaining ?? 0) }

    /// 比较可以换过去的账号：够用的里面，最紧的窗口余量越多越好。
    static func isBetterFallback(_ a: AccountSnapshot, than b: AccountSnapshot) -> Bool {
        (a.tightest?.pace?.remaining ?? 0) > (b.tightest?.pace?.remaining ?? 0)
    }
}

nonisolated struct AccountGroupSnapshot: Identifiable, Equatable, Sendable {
    let providerId: String
    let title: String
    let isScanning: Bool
    let restriction: String?
    var accounts: [AccountSnapshot]
    var id: String { providerId }

    /// 正在用的账号快用完时，建议换到哪个。
    var suggestion: AccountSnapshot? {
        guard let active = accounts.first(where: \.isActive), active.health == .short else { return nil }
        return accounts.filter { !$0.isActive && $0.canSwitch && $0.health == .ok }
            .max { AccountSnapshot.isBetterFallback($1, than: $0) }
    }
}

/// 一行结论，页头、菜单栏和侧边栏都用它。
nonisolated struct AccountTotals: Equatable, Sendable {
    var all = 0
    var concern = 0
    var action = 0

    init(_ groups: [AccountGroupSnapshot]) {
        for account in groups.flatMap(\.accounts) {
            all += 1
            if account.health.isQuotaConcern { concern += 1 }
            if account.health.needsAction { action += 1 }
        }
    }
}
