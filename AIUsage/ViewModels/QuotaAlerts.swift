import AppKit
import Combine
import Foundation
import QuotaBackend
import UserNotifications

// MARK: - 提醒
// 额度不足和当天费用超出时发系统通知。每次刷新后检查一次；同一个额度周期、同一天各只提醒一次。

@MainActor
final class QuotaAlerts: ObservableObject {
    static let shared = QuotaAlerts()

    /// 用户在系统设置里关掉了通知。
    @Published private(set) var isBlocked = false
    /// 测试时替换，不真的发通知。
    var deliver: (_ id: String, _ title: String, _ body: String) -> Void = QuotaAlerts.send

    private let defaults: UserDefaults
    private var changes: AnyCancellable?
    private static let sentKey = "quotaAlerts.sent"
    static let defaultThreshold = 20.0

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// 额度或费用更新后检查。一次刷新会连着更新好几次，等它停下来再看。
    func start() {
        changes = ProviderRefreshCoordinator.shared.$providers.dropFirst()
            .debounce(for: .seconds(3), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.check() }
        if watchesQuota || AppSettings.shared.claudeDailyThreshold > 0 { requestPermission() }
    }

    private var watchesQuota: Bool { defaults.bool(forKey: DefaultsKey.showNotifications) }
    private var threshold: Double {
        let value = defaults.double(forKey: DefaultsKey.lowQuotaThreshold)
        return value > 0 ? value : Self.defaultThreshold
    }

    func check(now: Date = Date()) {
        if watchesQuota {
            AccountsModel.shared.rebuild(now: now)
            checkQuota(AccountsModel.shared.groups, now: now)
        }
        checkSpending(ProviderRefreshCoordinator.shared.providers, limit: AppSettings.shared.claudeDailyThreshold, now: now)
    }

    /// 只看正在用的和固定在菜单栏的账号，其他的用完了也不打扰。
    func checkQuota(_ groups: [AccountGroupSnapshot], now: Date) {
        // 过期的记录说明额度已经恢复，删掉后下个周期可以再提醒。
        var sent = (defaults.dictionary(forKey: Self.sentKey) as? [String: Double] ?? [:]).filter { $0.value > now.timeIntervalSince1970 }
        for group in groups {
            for account in group.accounts where account.isActive || account.isPinned {
                for window in account.windows {
                    guard let pace = window.pace else { continue }
                    let key = "\(account.id)|\(window.label)"
                    guard pace.remaining < threshold else {
                        if pace.resetAt == nil { sent[key] = nil }
                        continue
                    }
                    guard sent[key] == nil else { continue }
                    // 不知道什么时候恢复的，一天后再提醒。
                    sent[key] = (pace.resetAt ?? now.addingTimeInterval(86_400)).timeIntervalSince1970
                    let title = L("\(group.title) · \(account.name): \(PaceText.percent(pace)) left", "\(group.title) · \(account.name) 还剩 \(PaceText.percent(pace))")
                    let lines = [window.label + L(" quota", " 额度"), PaceText.verdict(pace, now: now), PaceText.resetClock(pace, now: now), suggestion(group, for: account)]
                    deliver("quota-" + key, title, lines.compactMap { $0 }.joined(separator: L(". ", "，")))
                }
            }
        }
        defaults.set(sent, forKey: Self.sentKey)
    }

    private func suggestion(_ group: AccountGroupSnapshot, for account: AccountSnapshot) -> String? {
        guard account.isActive, let next = group.suggestion, let pace = next.tightest?.pace else { return nil }
        return L("\(next.name) has \(PaceText.percent(pace))", "\(next.name) 还有 \(PaceText.percent(pace))")
    }

    /// 四个客户端当天的费用合计。
    func checkSpending(_ providers: [ProviderData], limit: Double, now: Date) {
        guard limit > 0 else { return }
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: now)
        let day = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        guard defaults.string(forKey: DefaultsKey.claudeCodeLastNotifiedDate) != day else { return }
        let spent = providers.filter { AgentVisibility.isLocalCostCatalogId($0.baseProviderId) }.compactMap { $0.costSummary?.today?.usd }.reduce(0, +)
        guard spent >= limit else { return }
        defaults.set(day, forKey: DefaultsKey.claudeCodeLastNotifiedDate)
        deliver("spending-" + day, L("\(formatCurrency(spent)) spent today", "今天已经用了 \(formatCurrency(spent))"),
                L("That's over your \(formatCurrency(limit)) limit.", "超过了你设置的 \(formatCurrency(limit))。"))
    }

    // MARK: System

    /// 打开某个提醒时才请求权限，用户知道是为了什么。
    func requestPermission() {
        Task {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            await refreshPermission()
        }
    }

    func refreshPermission() async {
        let blocked = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
        if blocked != isBlocked { isBlocked = blocked }
    }

    func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    private static func send(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}
