import Combine
import SwiftUI
import QuotaBackend

/// 不改变全局轮询策略，不修改本地 CLI 登录，也不消费重置卡。
@MainActor
final class CodexQuotaRouter: ObservableObject {
    static let shared = CodexQuotaRouter()
    private static let enabledKey = "cpaCodexSmartPriority"
    private static let ownedKey = "cpaCodexPriorityOwnership.v1"

    private struct Ownership: Codable {
        let identity: String
        let value: Int
    }

    @Published var enabled = UserDefaults.standard.bool(forKey: enabledKey) {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            schedule()
        }
    }
    @Published private(set) var summary = ""
    @Published private(set) var busy = false
    private var owned: [String: Ownership] = {
        guard let data = UserDefaults.standard.data(forKey: ownedKey) else { return [:] }
        return (try? JSONDecoder().decode([String: Ownership].self, from: data)) ?? [:]
    }() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(owned), forKey: Self.ownedKey) }
    }
    private var running = false
    private var identityCache: [String: (CLIProxyAuthFile, CLIProxyAccountIdentity)] = [:]
    private var changes: AnyCancellable?
    private var attempted: [String: Date] = [:]
    private var needsRecheck = false

    /// 只在同步状态比较时还原托管值。CPA 把默认优先级写成 0，旧副本也可能没有此字段。
    /// 只有还原后能精确匹配原基线才接受；备注等其他修改仍会报告，去重指纹不变。
    func matchesPriorityBaseline(_ data: Data, name: String, baseline: String) -> Bool {
        guard var fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let priority = fields["priority"] as? Int else { return false }
        if priority != 0 {
            guard let owner = owned[name], owner.value == priority,
                  let identity = try? CLIProxyAccountIdentity.parse(data: data, providerHint: "codex"),
                  identity.key == owner.identity else { return false }
        }
        for value in [nil, 0] as [Int?] {
            if value == priority { continue }
            if let value { fields["priority"] = value } else { fields.removeValue(forKey: "priority") }
            if let normalized = try? JSONSerialization.data(withJSONObject: fields),
               (try? CLIProxyManagedAuthSafety.syncStabilityFingerprint(for: normalized)) == baseline { return true }
        }
        return false
    }

    func runtimeChanged(running: Bool) {
        if !running { identityCache.removeAll() }
        self.running = running
        schedule()
    }

    private func schedule() {
        changes = nil
        guard running, enabled || !owned.isEmpty else {
            summary = !owned.isEmpty ? L("Restore pending CPA startup", "CPA 启动后恢复优先级") :
                (enabled ? L("Waiting for CPA", "等待 CPA 启动") : "")
            return
        }
        // 额度刷新后立即重排。没有数据变化时，每分钟只检查期限与 CPA 本地冷却状态。
        let refresh = ProviderRefreshCoordinator.shared
        changes = refresh.codexQuotaDidRefresh
            .merge(with: AppSettings.shared.$backendMode.dropFirst().map { _ in () },
                   Timer.publish(every: 60, tolerance: 5, on: .main, in: .common).autoconnect().map { _ in () })
            .debounce(for: .milliseconds(600), scheduler: RunLoop.main)
            .sink { [weak self] in self?.recheck() }
        recheck()
    }

    func recheck() {
        guard running else { return }
        guard !busy else { needsRecheck = true; return }
        busy = true
        Task {
            defer {
                busy = false
                if needsRecheck {
                    needsRecheck = false
                    recheck()
                } else if !enabled && owned.isEmpty {
                    changes = nil
                    summary = ""
                }
            }
            do { try await reconcile() }
            catch {
                summary = L("Could not verify priorities. Will retry.", "未能核验优先级，将自动重试。")
            }
        }
    }

    // 只缓存解析后的身份，不保存令牌；没有可靠文件时间时每次重新核验。
    private func identity(for file: CLIProxyAuthFile, client: CLIProxyManagementClient) async -> CLIProxyAccountIdentity? {
        if file.modTime != nil, let (previous, identity) = identityCache[file.name],
           previous.sameQuotaSource(as: file) { return identity }
        guard let data = try? await client.downloadAuthFile(name: file.name),
              let identity = try? CLIProxyAccountIdentity.parse(data: data, providerHint: "codex"),
              identity.canAutomaticallyMerge else { return nil }
        identityCache[file.name] = (file, identity)
        return identity
    }

    private func creditDeadline(_ provider: ProviderData, now: Date) async -> Date? {
        let credits = CodexResetCreditsCoordinator.shared
        let target = CodexResetCreditsCoordinator.Target(
            identity: .init(accountId: provider.accountId, userId: provider.workspaceUserId),
            credentialID: ProviderRefreshCoordinator.shared.credentialID(for: provider),
            label: "", isLocal: true
        )
        guard credits.canOperate(target),
              (credits.availableCount(for: target, summaryCount: provider.codexResetCreditsAvailableCount,
                                      summaryFetchedAt: provider.fetchedAt) ?? 0) > 0 else { return nil }
        let cached = credits.state(for: target)
        guard !cached.isConsuming, !cached.isRefreshing, !cached.isLoading else { return nil }
        if now.timeIntervalSince(cached.listFetchedAt ?? .distantPast) > 900,
           now.timeIntervalSince(attempted[target.key] ?? .distantPast) > 300 {
            attempted[target.key] = now
            await credits.load(target)
        }
        let current = credits.state(for: target)
        guard !current.listFailed, !current.refreshFailed, current.countInvalidatedAt == nil, !current.isConsuming,
              now.timeIntervalSince(current.listFetchedAt ?? .distantPast) <= 900,
              !current.isRefreshing, current.errorCode != "reset_ambiguous" else { return nil }
        return current.list?.sortedCredits.first(where: { credits.canConsume($0, for: target) })?.expirationDate
    }

    private func reconcile() async throws {
        let manager = CLIProxyGatewayManager.shared
        guard !manager.isManagingAccounts, let client = manager.managementClient() else {
            summary = L("Waiting for CPA account refresh", "等待 CPA 账号刷新")
            return
        }
        let local = enabled && AppSettings.shared.backendMode == "local"
        let refresh = ProviderRefreshCoordinator.shared
        let files = try await client.listAuthFiles().filter { !$0.runtimeOnly && $0.gatewayProviderID == "codex" }
        let now = Date()
        let rows = Dictionary(grouping: refresh.providers.filter { $0.baseProviderId == "codex" }) {
            refresh.codexResetIdentity($0) ?? ""
        }
        var candidates: [CodexRoutingCandidate] = []
        var identities: [String: String] = [:]
        var priorities: [String: Int] = [:]
        var labels: [String: String] = [:]
        var unreadable = 0
        for file in files {
            let name = file.name
            let previous = owned[name]
            guard local || previous != nil else { continue }
            guard CodexRoutingCandidate.canManage(priority: file.priority ?? 0, applied: previous?.value) else {
                if previous != nil { owned[name] = nil }
                continue
            }
            if previous == nil && (file.disabled || file.unavailable) { continue }
            // 只关联工作区 ID + 用户 ID 同时匹配的 Codex 身份。
            guard let identity = await identity(for: file, client: client),
                  let key = CodexAccountIdentity(accountId: identity.accountID, userId: identity.userID).nativeKey
            else { unreadable += 1; continue }
            if let previous, previous.identity != identity.key {
                owned[name] = nil
                continue
            }
            identities[name] = identity.key
            priorities[name] = file.priority ?? 0
            guard local, !file.disabled, !file.unavailable, (file.nextRetryAfter ?? .distantPast) <= now,
                  !["error", "disabled", "unavailable"].contains(file.status?.lowercased() ?? ""),
                  let matches = rows[key], matches.count == 1, let provider = matches.first,
                  refresh.hasFreshLocalQuota(provider, now: now), (provider.remainingPercent ?? 0) > 0
            else { continue }
            let expiry = await creditDeadline(provider, now: now)
            let windows = provider.windows.map { ($0.remainingPercent, $0.resetAt.flatMap(SharedFormatters.parseISO8601)) }
            if let candidate = CodexRoutingCandidate(
                id: name, remaining: provider.remainingPercent, windows: windows,
                nextReset: provider.nextResetAt.flatMap(SharedFormatters.parseISO8601), creditExpiry: expiry, now: now
            ) {
                candidates.append(candidate)
                labels[name] = file.gatewayAccountDisplayLabel
            }
        }
        guard running, !manager.isManagingAccounts, local == (enabled && AppSettings.shared.backendMode == "local"),
              !needsRecheck else { return }
        // 目录读取失败不能当作账号不存在。已删除的文件只释放本地记录。
        let names = Set(files.map(\.name))
        identityCache = identityCache.filter { names.contains($0.key) }
        if !owned.keys.allSatisfy(names.contains) { owned = owned.filter { names.contains($0.key) } }
        let ranked = candidates.sorted(by: CodexRoutingCandidate.preferred)
        let desired = Dictionary(uniqueKeysWithValues: ranked.enumerated().map { ($0.element.id, ranked.count - $0.offset) })
        var updates: [String: Int] = [:]
        for (name, value) in priorities where (desired[name] ?? 0) != value {
            updates[name] = desired[name] ?? 0
        }
        try await manager.applyQuotaPriorities(updates, expected: files, client: client) { [self] name, value in
            if value == 0 { owned[name] = nil }
            else if let key = identities[name] { owned[name] = Ownership(identity: key, value: value) }
        }
        if let first = ranked.first {
            let reason = first.creditFirst ? L("card expires", "重置卡到期") : L("quota resets", "额度重置")
            let date = first.deadline.formatted(date: .abbreviated, time: .shortened)
            summary = L("Preferred: ", "优先：") + (labels[first.id] ?? "Codex") + " · \(reason) \(date) · \(ranked.count) " + L("eligible", "个可选")
        } else if !local {
            summary = L("Waiting for local quota data", "等待本地额度数据")
        } else {
            summary = L("No eligible account with fresh quota", "暂无额度有效且身份匹配的可选账号")
        }
        if unreadable > 0 { summary += L(" · \(unreadable) unverified", " · \(unreadable) 个未核验") }
    }
}

struct CodexQuotaRoutingControl: View {
    @ObservedObject private var router = CodexQuotaRouter.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(L("Codex · earliest deadline first", "Codex 智能选号 · 先到期先用"), isOn: $router.enabled)
                .disabled(router.busy)
            Text(L("Applies immediately to matching local OAuth accounts at default priority. The nearest quota reset or card expiry wins. No automatic redemption. Disabling restores managed priorities.",
                   "立即生效。仅管理与本地订阅匹配、优先级为默认值的 OAuth 账号。额度重置和重置卡到期取较早者，不自动用卡。关闭后恢复托管优先级。"))
                .font(.caption).foregroundStyle(.secondary)
            if router.enabled || !router.summary.isEmpty {
                HStack {
                    Text(router.busy ? L("Checking…", "核对中…") : router.summary).font(.caption)
                    Spacer()
                    Button(L("Recheck", "重新核对")) { router.recheck() }.disabled(router.busy)
                }
            }
        }
    }
}

extension CLIProxyAuthFile {
    func sameQuotaSource(as other: CLIProxyAuthFile) -> Bool {
        name == other.name && id == other.id && authIndex == other.authIndex &&
            // CPA 后台重载会单独推进 updatedAt；有文件时间时，以实际文件版本为准。
            modTime == other.modTime && (modTime != nil || updatedAt == other.updatedAt) && size == other.size &&
            gatewayProviderID == other.gatewayProviderID && runtimeOnly == other.runtimeOnly
    }
}
