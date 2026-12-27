import Foundation
import AppKit
import Combine
import os.log
import QuotaBackend

internal let providerRefreshLog = Logger(subsystem: "com.aiusage.desktop", category: "ProviderRefresh")

// MARK: - ProviderRefreshCoordinator
// Owns provider snapshot refresh, dashboard fetch, localization of fetched data, and account-registry reconciliation.

final class ProviderRefreshCoordinator: ObservableObject {
    static let shared = ProviderRefreshCoordinator()

    @Published var providers: [ProviderData] = []
    @Published var overview: DashboardOverview?
    @Published var isLoading = true
    /// 是否完成过首次全量刷新。用于区分「首次加载中（还没拿到任何网络数据）」与
    /// 「确实没有数据」——前者不应展示「凭证过期/没有账号」这类吓人的空态。
    @Published private(set) var hasCompletedInitialLoad = false
    @Published var errorMessage: String?
    @Published var lastRefreshTime: Date?
    @Published var isRefreshingAllProviders = false
    @Published private(set) var refreshingProviderIDs: Set<String> = []
    @Published private(set) var refreshingAccountIDs: Set<String> = []
    @Published var providerRefreshTimes: [String: Date] = [:]
    @Published var accountRefreshTimes: [String: Date] = [:]

    let codexQuotaDidRefresh = PassthroughSubject<Void, Never>()

    /// 只缓存展示用的上次成功值，不把失败结果改成健康，也不把旧额度用于选号。
    private struct QuotaSnapshot: Equatable {
        let identity: String?
        let percent: Double?
        let timestamp: Date?
        var failed: Bool
    }
    @Published private var quotaSnapshots: [String: QuotaSnapshot] = [:]

    private func quotaKey(_ provider: ProviderData) -> String {
        let scope = settings.backendMode == "local" ? "local" : settings.remoteBaseURL
        // 查询失败可能仅返回凭据 ID。保留其旧值，但凭据更换工作区时不得串号。
        let identity = extractCredentialId(from: provider.id) == nil ? codexResetIdentity(provider) : nil
        return scope + ":" + provider.id + ":" + (identity ?? "")
    }

    private func quotaSnapshot(for provider: ProviderData) -> QuotaSnapshot? {
        guard let cached = quotaSnapshots[quotaKey(provider)] else { return nil }
        if let current = codexResetIdentity(provider), let previous = cached.identity, current != previous { return nil }
        return cached
    }

    private func recordQuotaRefresh(_ result: ProviderRefreshResult, providerID: String? = nil, credential: String? = nil) {
        if let providerID, !providers.contains(where: { $0.baseProviderId == providerID && $0.category != ProviderCategory.localCost }) { return }
        var next = quotaSnapshots
        let successes = Set(result.refreshedProviders.map(quotaKey))
        if providerID == nil {
            let visible = Set(providers.map(quotaKey))
            next = next.filter { visible.contains($0.key) }
        }
        for row in providers where row.category != ProviderCategory.localCost {
            if let providerID, row.baseProviderId != providerID { continue }
            if let credential, credentialID(for: row) != credential { continue }
            let id = quotaKey(row)
            if successes.contains(id), row.status != .error {
                next[id] = QuotaSnapshot(identity: codexResetIdentity(row), percent: row.remainingPercent,
                    timestamp: row.fetchedAt.flatMap(SharedFormatters.parseISO8601) ?? result.refreshedAt, failed: false)
            } else if let previous = quotaSnapshot(for: row), let started = result.refreshedAt,
                      let date = previous.timestamp, date > started, row.status != .error {
                continue // 期间有更新的单账号刷新
            } else {
                var previous = quotaSnapshot(for: row) ?? QuotaSnapshot(identity: codexResetIdentity(row), percent: nil, timestamp: nil, failed: true)
                previous.failed = true
                next[id] = previous
            }
        }
        if next != quotaSnapshots { quotaSnapshots = next }
        if providerID == nil || providerID == "codex" { codexQuotaDidRefresh.send() }
    }

    func displayedQuota(for provider: ProviderData) -> Double? {
        let snapshot = quotaSnapshot(for: provider)
        if provider.status == .error || snapshot?.failed == true { return snapshot?.percent }
        return provider.remainingPercent
    }

    func quotaRefreshFailed(_ provider: ProviderData) -> Bool {
        provider.status == .error || quotaSnapshot(for: provider)?.failed == true
    }

    /// 这次为什么没刷新成功。远程模式下账号在另一台 Mac 上，要到那里处理。
    func quotaFailureReason(_ provider: ProviderData) -> String? {
        guard provider.status == .error, let reason = provider.headline.secondary.nilIfBlank else { return nil }
        guard settings.backendMode != "local",
              ["invalid_credentials", "not_logged_in", "missing_token"].contains(provider.errorCode ?? "") else { return reason }
        return reason + " " + L("Do this on the Mac that shares the quota.", "请在共享额度的那台 Mac 上操作。")
    }

    func hasFreshLocalQuota(_ provider: ProviderData, now: Date) -> Bool {
        settings.backendMode == "local" && quotaSnapshot(for: provider)?.failed == false && !isQuotaStale(provider, now: now)
    }

    func isQuotaStale(_ provider: ProviderData, now: Date = Date()) -> Bool {
        guard !quotaRefreshFailed(provider), let last = accountRefreshDate(for: provider) else { return true }
        let limit = settings.autoRefreshInterval > 0 ? max(120, settings.autoRefreshInterval * 2) : 1800
        return now.timeIntervalSince(last) > Double(limit)
    }

    var codexResetRefreshFence = CodexResetRefreshFence()

    let engine = ProviderEngine()
    private var refreshTimer: Timer?
    private var claudeCodeRefreshTimer: Timer?
    private var callAnalyticsSyncTimer: Timer?
    private var lastLocalScan = Date.distantPast
    private var lastAnalyticsScan = Date.distantPast
    private var localScanRunning = false
    private var analyticsRunning = false
    private var conservingResources: Bool { settings.reduceBackgroundWork && !NSApp.isActive }
    private var isCodexFullHistoryRefreshInProgress = false

    /// Used by toolbar / menu bar "Refresh All" buttons to decide between the
    /// spinner and the affordance. Intentionally narrow: single-provider or
    /// single-account refreshes can run for several minutes (Codex archive
    /// import has a 300s timeout), so they must NOT lock out the global
    /// "Refresh All" affordance. Callers that need a stricter "any refresh in
    /// progress" check should compose `refreshingProviderIDs` and
    /// `refreshingAccountIDs` explicitly at the call site.
    var isAnyRefreshInProgress: Bool {
        isLoading || isRefreshingAllProviders
    }

    let settings = AppSettings.shared
    let accountStore = AccountStore.shared

    var discoveryFailureBackoff: [String: Date] = [:]
    let discoveryFailureCooldown: TimeInterval = 5 * 60

    var selectedProviderIds: () -> Set<String> = { [] }
    var providerCatalogIds: () -> [String] = { [] }
    var ensureProviderSelected: (String) -> Void = { _ in }
    var providerTitleForId: (String) -> String = { $0 }

    private init() {
        // 复制给内置 CPA 的 Codex 账号与订阅监控共用一条 refresh_token 链，刷新时要一起读写。
        CodexLinkedCredentialCopies.registerDirectory(CLIProxyPaths().authDirectory)
        setupAutoRefresh()
        setupClaudeCodeAutoRefresh()
        setupCallAnalyticsAutoSync()
    }

    func configure(
        selectedProviderIds: @escaping () -> Set<String>,
        providerCatalogIds: @escaping () -> [String],
        ensureProviderSelected: @escaping (String) -> Void,
        providerTitleForId: @escaping (String) -> String
    ) {
        self.selectedProviderIds = selectedProviderIds
        self.providerCatalogIds = providerCatalogIds
        self.ensureProviderSelected = ensureProviderSelected
        self.providerTitleForId = providerTitleForId
    }

    // MARK: - Timers

    func setupAutoRefresh() {
        refreshTimer?.invalidate()
        let normalized = AppSettings.normalizedAutoRefreshInterval(settings.autoRefreshInterval)
        if settings.autoRefreshInterval != normalized {
            settings.autoRefreshInterval = normalized
        }

        if settings.autoRefreshInterval > 0 {
            refreshTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(settings.autoRefreshInterval), repeats: true) { [weak self] _ in
                self?.refreshAllProviders()
            }
            refreshTimer?.tolerance = min(15, Double(normalized) * 0.05)
        }
    }

    func setupClaudeCodeAutoRefresh() {
        claudeCodeRefreshTimer?.invalidate()
        let normalized = AppSettings.normalizedClaudeCodeRefreshInterval(settings.claudeCodeRefreshInterval)
        if settings.claudeCodeRefreshInterval != normalized {
            settings.claudeCodeRefreshInterval = normalized
        }

        if settings.claudeCodeRefreshInterval > 0 {
            claudeCodeRefreshTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(settings.claudeCodeRefreshInterval), repeats: true) { [weak self] _ in
                guard let self, !self.isRefreshingAllProviders,
                      !self.conservingResources || Date().timeIntervalSince(self.lastLocalScan) >= 110 else { return }
                self.refreshLocalTokenStatsOnly()
            }
            claudeCodeRefreshTimer?.tolerance = min(10, Double(normalized) * 0.1)
        }
    }

    func setupCallAnalyticsAutoSync() {
        callAnalyticsSyncTimer?.invalidate()
        let normalized = AppSettings.normalizedAutoRefreshInterval(settings.autoRefreshInterval)
        if settings.autoRefreshInterval != normalized {
            settings.autoRefreshInterval = normalized
        }

        if settings.autoRefreshInterval > 0 {
            callAnalyticsSyncTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(settings.autoRefreshInterval), repeats: true) { [weak self] _ in
                guard let self, !self.conservingResources || Date().timeIntervalSince(self.lastAnalyticsScan) >= 870 else { return }
                self.syncCallAnalytics()
            }
            callAnalyticsSyncTimer?.tolerance = min(30, Double(normalized) * 0.1)
        }
    }

    private func syncCallAnalytics() {
        guard !analyticsRunning else { return }
        analyticsRunning = true
        lastAnalyticsScan = Date()
        Task {
            defer { analyticsRunning = false }
            await CallAnalyticsEngine.shared.syncToday()
        }
    }

    // MARK: - Public refresh API

    func refreshAllProviders() {
        Task { @MainActor in
            guard !isRefreshingAllProviders else { return }
            isRefreshingAllProviders = true
            defer { isRefreshingAllProviders = false }
            _ = await fetchDashboard()
        }
    }

    func refreshLocalTokenStatsOnly() {
        Task { @MainActor in
            guard !localScanRunning else { return }
            let active = (AgentKind.allCases.map(\.costProviderId) + ["antigravity-cost"]).filter(selectedProviderIds().contains)
            guard !active.isEmpty else { return }
            localScanRunning = true
            lastLocalScan = Date()
            defer { localScanRunning = false }
            // Claude（及 Codex 代理轨）统计读取代理用量永久归档；先把待写入的脏日期
            // 入档落盘（异步等待后台写盘完成），确保引擎随后读到的归档反映最新请求。
            await ProxyViewModel.shared.flushPersistenceAsync()
            // Fan-out so a slow `codex-cost` (300s archive timeout) cannot
            // hold up Claude's refresh. Each call goes through
            // `refreshingProviderIDs` so concurrent refreshes of the same
            // provider still deduplicate inside `refreshProviderNow`.
            await withTaskGroup(of: Void.self) { group in
                for providerId in active {
                    group.addTask { @MainActor in
                        await self.refreshProviderNow(providerId)
                    }
                }
            }
            // 价格要联网查，不拖住刷新；查到新价格再把用它估价的几家重算一次。
            let estimated = [AgentKind.harness, .pi, .openclaw, .hermes].map(\.costProviderId).filter(active.contains)
            if !estimated.isEmpty {
                Task { if await HarnessPricing.update() { for id in estimated { await self.refreshProviderNow(id) } } }
            }
        }
    }

    func refreshCodexCostFullHistoryIfNeeded() {
        Task { @MainActor in
            let providerId = "codex-cost"

            // Front-load the cheap guards so we don't flip the in-progress
            // flag for refreshes that would have bailed anyway. The flag now
            // only covers the actual async work that competes with itself.
            guard settings.backendMode == "local",
                  selectedProviderIds().contains(providerId),
                  !refreshingProviderIDs.contains(providerId),
                  let provider = ProviderRegistry.provider(for: providerId) as? CodexCostProvider,
                  !isCodexFullHistoryRefreshInProgress else {
                return
            }

            isCodexFullHistoryRefreshInProgress = true
            defer { isCodexFullHistoryRefreshInProgress = false }

            guard await provider.needsFullHistoryImport() else { return }
            await provider.requestFullHistoryImport()
            await refreshProviderNow(providerId)
        }
    }

    func refreshProvider(_ providerId: String) {
        Task { @MainActor in
            await refreshProviderNow(providerId)
        }
    }

    func refreshProviderCard(_ provider: ProviderData) {
        Task {
            await refreshProviderCardNow(provider)
        }
    }

    @MainActor
    func refreshProviderCardNow(_ provider: ProviderData) async {
        if let credentialId = credentialID(for: provider) {
            await refreshAccountNow(credentialId: credentialId, providerId: provider.baseProviderId)
        } else {
            await refreshProviderNow(provider.baseProviderId)
        }
    }

    func refreshAccount(credentialId: String, providerId: String) {
        Task {
            await refreshAccountNow(credentialId: credentialId, providerId: providerId)
        }
    }

    @MainActor
    func refreshProviderNow(_ providerId: String) async {
        guard selectedProviderIds().contains(providerId),
              !refreshingProviderIDs.contains(providerId) else { return }
        refreshingProviderIDs.insert(providerId)
        defer { refreshingProviderIDs.remove(providerId) }
        errorMessage = nil
        let result = await fetchSingleProvider(providerId)
        recordQuotaRefresh(result, providerID: providerId)
        completeProviderRefresh(providerId: providerId, result: result)
        errorMessage = result.userMessage
    }

    @MainActor
    func refreshAccountNow(credentialId: String, providerId: String) async {
        guard selectedProviderIds().contains(providerId) else { return }
        let refreshKey = accountRefreshKey(providerId: providerId, credentialId: credentialId)
        guard !refreshingAccountIDs.contains(refreshKey) else { return }
        refreshingAccountIDs.insert(refreshKey)
        defer { refreshingAccountIDs.remove(refreshKey) }
        errorMessage = nil
        let result = await fetchAccountByCredential(
            credentialId: credentialId,
            providerId: providerId
        )
        recordQuotaRefresh(result, providerID: providerId, credential: credentialId)
        completeAccountRefresh(refreshKey: refreshKey, result: result)
        errorMessage = result.userMessage
    }

    /// 消费结果回读必须发起新请求；不走会跳过 in-flight 的手动刷新入口，也不回退到整个 provider。
    @MainActor
    func refreshCodexAccountAfterReset(credentialId: String, identity: CodexAccountIdentity) async -> Bool {
        guard settings.backendMode == "local", let key = identity.nativeKey,
              let credential = AccountCredentialStore.shared.loadCredential(providerId: "codex", credentialId: credentialId),
              CodexAccountIdentity(credential: credential).nativeKey == key else { return false }
        codexResetRefreshFence.invalidate(key)
        defer { codexResetRefreshFence.invalidate(key) }
        let result = await fetchAccountByCredential(credentialId: credentialId, providerId: "codex", expectedCodexIdentity: key)
        recordQuotaRefresh(result, providerID: "codex", credential: credentialId)
        completeAccountRefresh(refreshKey: accountRefreshKey(providerId: "codex", credentialId: credentialId), result: result)
        return result.shouldUpdateTimestamps
    }

    @MainActor
    func fetchSingleProvider(_ providerId: String) async -> ProviderRefreshResult {
        guard selectedProviderIds().contains(providerId) else {
            return .failure()
        }
        if settings.backendMode == "local" {
            return await fetchSingleProviderLocal(providerId)
        } else {
            return await fetchSingleProviderRemote(providerId)
        }
    }

    @MainActor
    @discardableResult
    func fetchDashboard() async -> ProviderRefreshResult {
        let isInitialLoad = providers.isEmpty && overview == nil
        if isInitialLoad { isLoading = true }
        errorMessage = nil

        guard !selectedProviderIds().isEmpty else {
            providers = []
            overview = localizeOverview(convertOverview(UsageNormalizer.createDashboardOverview(
                summaries: [],
                generatedAt: SharedFormatters.iso8601String(from: Date())
            )), language: language)
            isLoading = false
            hasCompletedInitialLoad = true
            return .emptySuccess()
        }

        let result: ProviderRefreshResult
        if settings.backendMode == "local" {
            result = await fetchDashboardLocal()
        } else {
            result = await fetchDashboardRemote(showMessageOnFailure: providers.isEmpty)
        }

        if result.refreshedProviders.contains(where: { $0.category == ProviderCategory.localCost }) { lastLocalScan = Date() }
        recordQuotaRefresh(result)
        completeGlobalRefresh(result)
        errorMessage = result.userMessage
        isLoading = false
        hasCompletedInitialLoad = true
        return result
    }

    @discardableResult
    func registerAuthenticatedCredential(
        _ credential: AccountCredential,
        usage: ProviderUsage,
        note: String?,
        providerDisplayTitle: String
    ) throws -> String {
        return try accountStore.registerAuthenticatedCredential(
            credential,
            usage: usage,
            note: note,
            providerDisplayTitle: providerDisplayTitle,
            insertImmediateProviderData: { [weak self] providerId, credentialId, accountLabel, usage in
                self?.insertImmediateProviderData(
                    providerId: providerId,
                    credentialId: credentialId,
                    accountLabel: accountLabel,
                    usage: usage
                )
            },
            ensureProviderSelected: ensureProviderSelected
        )
    }

    func insertImmediateProviderData(
        providerId: String,
        credentialId: String,
        accountLabel: String?,
        usage: ProviderUsage
    ) {
        guard let providerFetcher = ProviderRegistry.provider(for: providerId) else { return }

        var summary = UsageNormalizer.normalize(provider: providerFetcher, usage: usage)
        summary.id = "\(providerId):cred:\(credentialId)"
        summary.providerId = providerId
        summary.accountId = usage.usageAccountId
        if summary.accountLabel?.nilIfBlank == nil {
            summary.accountLabel = accountLabel
        }

        let providerData = localizeProviderData(convertSummary(summary), language: language)

        // 用户首次连接时，旧的「未连接」占位（`not_logged_in` / `missing_token`）必须随凭证写入立刻清掉。
        // 否则 fetchSingleProvider 完成前 UI 会渲染「占位 ghost + 真卡片」两张，连接成功后看到「多出一张空卡」。
        providers.removeAll { $0.baseProviderId == providerId && $0.needsCredentialConnection }

        if let index = providers.firstIndex(where: { $0.id == providerData.id }) {
            providers[index] = providerData
        } else {
            providers.append(providerData)
            providers = providers.sorted(by: providerSort)
        }
    }

    func removeProviders(matchingBaseProviderIds removed: Set<String>) {
        providers.removeAll { removed.contains($0.baseProviderId) }
    }

    func removeProviders(matchingBaseProviderId providerId: String) {
        providers.removeAll { $0.baseProviderId == providerId }
    }

    /// Drop in-memory live rows for a deleted/hidden account so the UI updates before the next refresh.
    func removeLiveProviders(matching entry: ProviderAccountEntry) {
        if let live = entry.liveProvider {
            let identity = liveProviderIdentity(live)
            providers.removeAll {
                if live.baseProviderId == "codex" {
                    return $0.baseProviderId == "codex" && AccountIdentityPolicy.codexLiveAccountsMatch($0, live)
                }
                return $0.id == live.id || liveProviderIdentity($0) == identity
            }
            return
        }

        providers.removeAll { provider in
            guard provider.baseProviderId == entry.providerId else { return false }
            if let stored = entry.storedAccount {
                return accountStore.matchesStoredWithLive(stored, provider: provider)
            }
            return false
        }
    }

    func removeLiveProviders(matching entries: [ProviderAccountEntry]) {
        for entry in entries {
            removeLiveProviders(matching: entry)
        }
    }

    func reapplyVisibleSortedProviders() {
        providers = visibleProviders(from: providers).sorted(by: providerSort)
    }

    func buildProviderEntries(
        providerId: String,
        providerTitle: String,
        providerSubtitle: String?,
        liveProviders: [ProviderData],
        storedAccounts: [StoredProviderAccount]
    ) -> [ProviderAccountEntry] {
        var remainingLive = liveProviders
        var entries: [ProviderAccountEntry] = []
        var codexOwners: [String: String] = [:]
        if providerId == "codex" {
            // 与刷新协调使用同一归属规则，旧记录不能抢走原生身份完整的另一张卡片。
            for live in liveProviders {
                if let owner = AccountIdentityPolicy.bestStoredAccountIndex(
                    in: storedAccounts, for: live, excluding: [], allowUnseenCredentialFallback: false
                ) {
                    codexOwners[live.id] = storedAccounts[owner].id
                }
            }
        }

        for stored in storedAccounts {
            let matches = remainingLive.filter { live in
                if providerId == "codex" {
                    return codexOwners[live.id] == stored.id
                }
                return accountStore.matchesStoredWithLive(stored, provider: live)
            }

            if let preferredLive = preferredLiveProvider(among: matches, storedAccount: stored) {
                let consumedIDs = Set(matches.map(\.id))
                remainingLive.removeAll { consumedIDs.contains($0.id) }
                entries.append(
                    ProviderAccountEntry(
                        id: stored.id,
                        providerId: providerId,
                        providerTitle: providerTitle,
                        providerSubtitle: providerSubtitle,
                        liveProvider: preferredLive,
                        storedAccount: stored
                    )
                )
            } else {
                entries.append(
                    ProviderAccountEntry(
                        id: stored.id,
                        providerId: providerId,
                        providerTitle: providerTitle,
                        providerSubtitle: providerSubtitle,
                        liveProvider: nil,
                        storedAccount: stored
                    )
                )
            }
        }

        let unmatchedLive = Dictionary(grouping: remainingLive, by: liveProviderIdentity(_:))
            .values
            .compactMap { preferredLiveProvider(among: Array($0), storedAccount: nil) }

        for live in unmatchedLive {
            entries.append(
                ProviderAccountEntry(
                    id: live.id,
                    providerId: providerId,
                    providerTitle: providerTitle,
                    providerSubtitle: providerSubtitle,
                    liveProvider: live,
                    storedAccount: nil
                )
            )
        }

        return entries
    }

    func providerRefreshDate(for providerId: String) -> Date? {
        if let refreshedAt = providerRefreshTimes[providerId] {
            return refreshedAt
        }

        return providers
            .filter { $0.baseProviderId == providerId }
            .compactMap { accountRefreshDate(for: $0) }
            .max()
    }

    func accountRefreshDate(for provider: ProviderData) -> Date? {
        if let snapshot = quotaSnapshot(for: provider) { return snapshot.timestamp }
        guard provider.status != .error else { return nil }
        for key in accountRefreshKeys(for: provider) {
            if let refreshedAt = accountRefreshTimes[key] {
                return refreshedAt
            }
        }

        guard let fetchedAt = provider.fetchedAt else { return nil }
        return parseISO8601(fetchedAt)
    }

    func isProviderRefreshInFlight(_ providerId: String) -> Bool {
        isRefreshingAllProviders || refreshingProviderIDs.contains(providerId)
    }

    func isRefreshInProgress(for provider: ProviderData) -> Bool {
        if isRefreshingAllProviders || refreshingProviderIDs.contains(provider.baseProviderId) {
            return true
        }

        return accountRefreshKeys(for: provider).contains { refreshingAccountIDs.contains($0) }
    }
}
