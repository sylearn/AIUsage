import Combine
import Foundation
import QuotaBackend

/// 把刷新、登记、切换状态和设置合成账号快照。
/// 视图只观察这里：一次额度刷新会连着发好几个通知，合并后只重算一次，内容没变就不触发重绘。
@MainActor
final class AccountsModel: ObservableObject {
    static let shared = AccountsModel()

    @Published private(set) var groups: [AccountGroupSnapshot] = []
    /// 已隐藏的账号，只用于「恢复」菜单。
    @Published private(set) var hidden: [HiddenAccount] = []
    /// 其他页面点了某个账号，订阅账号页打开后选中它。
    @Published var revealID: String?
    private(set) var entries: [String: ProviderAccountEntry] = [:]
    var totals: AccountTotals { AccountTotals(groups) }

    private var observers = 0
    private var upstream: AnyCancellable?
    private var clock: AnyCancellable?

    private var coordinator: ProviderRefreshCoordinator { .shared }
    private var activation: ProviderActivationManager { .shared }
    private var settings: AppSettings { .shared }

    struct HiddenAccount: Identifiable, Equatable {
        let id: String
        let title: String
    }

    // MARK: Lifecycle

    /// 有界面显示时才计算；都关掉就停。
    func beginObserving() {
        observers += 1
        guard observers == 1 else { return }
        rebuild()
        upstream = coordinator.objectWillChange.map { _ in () }
            .merge(with: AccountStore.shared.objectWillChange.map { _ in () },
                   activation.objectWillChange.map { _ in () },
                   AppState.shared.$selectedProviderIds.map { _ in () },
                   GlobalProxyManager.codex.objectWillChange.map { _ in () },
                   CodexSubscriptionOrderStore.shared.objectWillChange.map { _ in () },
                   ProxyViewModel.shared.$activatedCodexConfigId.map { _ in () },
                   settings.objectWillChange.map { _ in () })
            .debounce(for: .milliseconds(40), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.rebuild() }
        // 剩余时间按分钟走。
        clock = Timer.publish(every: 60, tolerance: 5, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.rebuild() }
    }

    func endObserving() {
        observers = max(0, observers - 1)
        guard observers == 0 else { return }
        upstream = nil
        clock = nil
    }

    func rebuild(now: Date = Date()) {
        // 时间取整到分钟，一分钟内重算的结果相同，不会白白重绘。
        let now = Date(timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
        var entries: [String: ProviderAccountEntry] = [:]
        let sources = AppState.shared.providerAccountGroups.filter {
            AppState.shared.providerCatalogItem(for: $0.providerId)?.kind == .official
        }
        let built = Self.ordered(sources, by: settings.accountGroupOrder, id: \.providerId).map { group in
            AccountGroupSnapshot(
                providerId: group.providerId,
                title: group.title,
                isScanning: group.isScanningEnabled,
                restriction: AppState.shared.providerCatalogItem(for: group.providerId)?.restriction(for: settings.language),
                accounts: Self.ordered(group.accounts, by: order(for: group.providerId), id: \.id).map { entry in
                    entries[entry.id] = entry
                    return snapshot(entry, now: now)
                }
            )
        }
        self.entries = entries
        if built != groups { groups = built }
        let hidden = AppState.shared.hiddenAccounts.map { account in
            let app = AppState.shared.providerCatalogItem(for: account.providerId)?.title(for: settings.language) ?? account.providerId
            return HiddenAccount(id: account.id, title: "\(app) · \(account.preferredLabel)")
        }
        if hidden != self.hidden { self.hidden = hidden }
    }

    /// 排过的在前，没排过的保持传入的顺序接在后面。
    nonisolated static func ordered<Item>(_ items: [Item], by order: [String], id: (Item) -> String) -> [Item] {
        guard !order.isEmpty else { return items }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return items.enumerated().sorted {
            let a = rank[id($0.element)] ?? Int.max, b = rank[id($1.element)] ?? Int.max
            return a == b ? $0.offset < $1.offset : a < b
        }.map(\.element)
    }

    // MARK: Snapshot

    private func snapshot(_ entry: ProviderAccountEntry, now: Date) -> AccountSnapshot {
        let live = entry.liveProvider
        let failed = live.map(coordinator.quotaRefreshFailed) ?? false
        let observedAt = live.flatMap { coordinator.accountRefreshDate(for: $0) }
        let windows = failed ? [] : (live?.windows ?? []).map { window in
            AccountSnapshot.Window(
                label: Self.shortLabel(window.label),
                pace: window.remainingPercent.map {
                    QuotaPace(remaining: $0, resetAt: window.resetAt.flatMap(SharedFormatters.parseISO8601),
                              duration: Self.duration(of: window, providerId: entry.providerId), observedAt: observedAt, now: now)
                },
                value: window.value, note: window.note
            )
        }
        let health = health(entry, failed: failed, windows: windows)
        let name = entry.accountNote ?? entry.accountPrimaryLabel
        let email = entry.accountEmail?.nilIfBlank
        return AccountSnapshot(
            id: entry.id,
            providerId: entry.providerId,
            providerTitle: entry.providerTitle,
            name: name,
            detail: email == name ? nil : email,
            plan: live?.membershipLabel?.nilIfBlank,
            windows: windows,
            value: failed || live?.remainingPercent != nil || windows.contains { $0.pace != nil } ? nil : live?.headline.primary.nilIfBlank,
            health: health,
            problem: problem(entry, health: health),
            lastKnownPercent: failed ? live.flatMap { coordinator.displayedQuota(for: $0) }.map { Int($0.rounded()) } : nil,
            updatedAt: observedAt ?? entry.storedAccount?.lastSeenAt.flatMap(SharedFormatters.parseISO8601),
            isActive: isActive(entry),
            canSwitch: canSwitch(entry),
            isViewOnly: activation.isRemoteViewOnly(entry),
            isPinned: settings.menuBarPinnedQuotaAccountIds.contains(entry.id),
            isRefreshing: isRefreshing(entry)
        )
    }

    /// 英文名里的 Window 是多余的：「5h Window」→「5h」。
    nonisolated static func shortLabel(_ label: String) -> String {
        label.hasSuffix(" Window") ? String(label.dropLast(7)) : label
    }

    /// 窗口名里没有时长的服务商单独补：Copilot 的额度按自然月恢复。
    nonisolated static func duration(of window: QuotaWindow, providerId: String) -> TimeInterval? {
        if let duration = window.duration { return duration }
        guard providerId == "copilot", let end = window.resetAt.flatMap(SharedFormatters.parseISO8601) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar.date(byAdding: .month, value: -1, to: end).map { end.timeIntervalSince($0) }
    }

    private func health(_ entry: ProviderAccountEntry, failed: Bool, windows: [AccountSnapshot.Window]) -> AccountSnapshot.Health {
        guard let live = entry.liveProvider else {
            let waiting = !coordinator.hasCompletedInitialLoad || coordinator.isProviderRefreshInFlight(entry.providerId)
            return waiting ? .loading : .failed
        }
        if live.needsCredentialConnection || live.errorCode == "invalid_credentials" { return .signIn }
        if failed { return .failed }
        let level = windows.filter { $0.pace != nil }.map(\.level).max()
            ?? live.remainingPercent.map { QuotaPace(remaining: $0, resetAt: nil, duration: nil).level }
        switch level {
        case .short: return .short
        case .fast: return .fast
        case .enough, nil: return .ok
        }
    }

    /// 菜单栏图标只需要一个等级，不必生成整份快照。
    static func level(of provider: ProviderData, observedAt: Date?, now: Date = Date()) -> QuotaPace.Level {
        let levels = provider.windows.compactMap { window in
            window.remainingPercent.map {
                QuotaPace(remaining: $0, resetAt: window.resetAt.flatMap(SharedFormatters.parseISO8601),
                          duration: duration(of: window, providerId: provider.baseProviderId), observedAt: observedAt, now: now).level
            }
        }
        return levels.max() ?? provider.remainingPercent.map { QuotaPace(remaining: $0, resetAt: nil, duration: nil).level } ?? .enough
    }

    private func problem(_ entry: ProviderAccountEntry, health: AccountSnapshot.Health) -> String? {
        switch health {
        case .loading, .ok, .fast, .short:
            return nil
        case .signIn:
            if entry.liveProvider?.needsCredentialConnection == true { return L("Not signed in", "还没有登录") }
            return L("Sign-in expired", "登录已失效")
        case .failed:
            if let live = entry.liveProvider { return coordinator.quotaFailureReason(live) ?? L("Refresh failed", "刷新失败") }
            return entry.storedAccount?.credentialId == nil
                ? L("Waiting for the app to sign in", "等待应用登录后自动匹配")
                : L("No data yet; the saved sign-in may have expired", "一直没有拿到数据，保存的登录可能已失效")
        }
    }

    /// Codex 被节点或全局代理接管时，订阅账号不算在用；全局代理接管期间也不能单独切换。
    private func isActive(_ entry: ProviderAccountEntry) -> Bool {
        if entry.providerId == "codex", isCodexProxied { return false }
        return activation.canActivateProvider(entry.providerId) && activation.isActiveAccount(entry)
    }

    private func canSwitch(_ entry: ProviderAccountEntry) -> Bool {
        if entry.providerId == "codex", GlobalProxyManager.codex.isEnabled { return false }
        return entry.liveProvider != nil && activation.canSwitch(to: entry) && !isActive(entry)
    }

    private var isCodexProxied: Bool {
        GlobalProxyManager.codex.isEnabled || ProxyViewModel.shared.activatedId(isCodex: true) != nil
    }

    private func isRefreshing(_ entry: ProviderAccountEntry) -> Bool {
        if let live = entry.liveProvider { return coordinator.isRefreshInProgress(for: live) }
        return coordinator.isProviderRefreshInFlight(entry.providerId)
            || entry.storedAccount?.credentialId.map(coordinator.refreshingAccountIDs.contains) == true
    }

    // MARK: Actions

    func activate(_ id: String) -> AppFlash? {
        guard let entry = entries[id] else { return nil }
        defer { activation.activationResult = nil }
        do {
            try activation.activateAccount(entry: entry)
        } catch where activation.activationResult == nil {
            return .error(SensitiveDataRedactor.redactedMessage(for: error))
        } catch {}
        switch activation.activationResult {
        case .success(let message): return .success(message)
        case .failure(let message): return .error(message)
        case nil: return nil
        }
    }

    func refresh(_ id: String) {
        guard let entry = entries[id] else { return }
        if let live = entry.liveProvider {
            coordinator.refreshProviderCard(live)
        } else if let credential = entry.storedAccount?.credentialId {
            coordinator.refreshAccount(credentialId: credential, providerId: entry.providerId)
        } else {
            coordinator.refreshProvider(entry.providerId)
        }
    }

    func reveal(_ id: String) {
        revealID = id
        AppState.shared.selectedSection = .providerAccounts
    }

    func togglePin(_ id: String) {
        if settings.menuBarPinnedQuotaAccountIds.remove(id) == nil { settings.menuBarPinnedQuotaAccountIds.insert(id) }
    }

    func hide(_ ids: Set<String>) { AppState.shared.hideAccounts(ids.compactMap { entries[$0] }) }
    func delete(_ ids: Set<String>) { AppState.shared.deleteAccounts(ids.compactMap { entries[$0] }) }

    /// Codex 沿用代理页已有的排序，两处拖动互相同步。
    private func order(for providerId: String) -> [String] {
        providerId == "codex" ? CodexSubscriptionOrderStore.shared.order : settings.accountOrder
    }

    /// 只重排一个应用内的账号，其他账号的相对顺序不动。
    func reorderAccounts(_ ids: [String]) {
        if ids.first.flatMap({ entries[$0]?.providerId }) == "codex" {
            CodexSubscriptionOrderStore.shared.reorder(ids)
            return
        }
        let all = groups.flatMap(\.accounts).map(\.id)
        let moving = Set(ids)
        var next = ids.makeIterator()
        settings.accountOrder = all.map { moving.contains($0) ? (next.next() ?? $0) : $0 }
    }

    func reorderGroups(_ ids: [String]) { settings.accountGroupOrder = ids }
}
