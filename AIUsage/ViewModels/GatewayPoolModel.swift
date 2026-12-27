import Combine
import Foundation
import QuotaBackend

// MARK: - CPA 账号池
// 页头、概览和账号页共用同一份账号列表，数字才对得上。
// 一次登录和它名下的项目算一个账号；额度取自「订阅账号」里的同一个账号。

nonisolated struct GatewayAccountItem: Identifiable, Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case ready
        case checking
        /// 额度用完或被限流，到时间会自动恢复。
        case limited(until: Date?)
        /// 需要用户处理，附原因。
        case problem(String)
        case paused
    }

    let id: String
    let providerID: String
    let title: String
    let name: String
    /// 用备注当名字时，这里补上邮箱。
    let detail: String?
    let plan: String?
    let source: String
    let status: Status
    let files: [CLIProxyAuthFile]
    let windows: [AccountSnapshot.Window]
    let succeeded: Int
    let failed: Int
    let modelCount: Int?
    /// 上次检测通过的时间。
    let checkedAt: Date?
    /// 能用订阅账号里的登录信息更新。
    let candidate: CLIProxyAccountSyncCandidate?
    let canAddToSubscriptions: Bool

    /// 登录记录；只有项目时取第一个项目。
    var primary: CLIProxyAuthFile { files.first { !$0.runtimeOnly } ?? files[0] }
    var projects: [CLIProxyAuthFile] { files.count > 1 ? files.filter(\.runtimeOnly) : [] }
    var isEnabled: Bool { files.contains { !$0.disabled } }
    var needsAction: Bool { if case .problem = status { true } else { false } }
    var isLimited: Bool { if case .limited = status { true } else { false } }
    /// 现在能接请求。
    var isUsable: Bool { status == .ready || status == .checking }
}

nonisolated enum GatewayAccountScope: String, CaseIterable, Sendable {
    case all, usable, limited, action, paused

    func includes(_ item: GatewayAccountItem) -> Bool {
        switch self {
        case .all: true
        case .usable: item.isUsable
        case .limited: item.isLimited
        case .action: item.needsAction
        case .paused: item.status == .paused
        }
    }
}

nonisolated struct GatewayAccountGroup: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let items: [GatewayAccountItem]
    var usable: Int { items.count(where: \.isUsable) }
}

@MainActor
final class GatewayPoolModel: ObservableObject {
    static let shared = GatewayPoolModel()

    @Published private(set) var groups: [GatewayAccountGroup] = []
    var items: [GatewayAccountItem] { groups.flatMap(\.items) }

    private var observers = 0
    private var upstream: AnyCancellable?
    private var manager: CLIProxyGatewayManager { .shared }

    /// 有界面显示时才计算。
    func beginObserving() {
        observers += 1
        guard observers == 1 else { return }
        AccountsModel.shared.beginObserving()
        rebuild()
        upstream = manager.objectWillChange.map { _ in () }
            .merge(with: AccountsModel.shared.$groups.map { _ in () })
            .debounce(for: .milliseconds(40), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.rebuild() }
    }

    func endObserving() {
        observers = max(0, observers - 1)
        guard observers == 0 else { return }
        upstream = nil
        AccountsModel.shared.endObserving()
    }

    func rebuild(now: Date = Date()) {
        let quotas = QuotaIndex(), candidates = Self.candidates(manager)
        let built = Dictionary(grouping: manager.authFiles, by: \.gatewayProviderID).map { providerID, files in
            let title = gatewayProviderDisplayName(providerID)
            return GatewayAccountGroup(id: providerID, title: title, items: Self.families(files).map {
                item($0, providerID: providerID, title: title, quotas: quotas, candidates: candidates, now: now)
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        }.sorted { (Self.rank($0.id), $0.title) < (Self.rank($1.id), $1.title) }
        if built != groups { groups = built }
    }

    /// 和全应用的客户端顺序一致，API 接口放最后。
    nonisolated private static func rank(_ id: String) -> Int {
        let order = ["codex", "claude", "antigravity", "gemini", "gemini-cli", "kimi", "xai"]
        return order.firstIndex(of: id) ?? (CLIProxyUpstreamKind(runtimeProviderID: id) == nil ? 50 : 90)
    }

    // MARK: Building

    /// Gemini CLI 这类插件会给一次登录列出好几个项目，按登录邮箱合成一个账号。
    nonisolated static func families(_ files: [CLIProxyAuthFile]) -> [[CLIProxyAuthFile]] {
        guard files.contains(where: { $0.runtimeOnly && $0.gatewayProjectDisplayLabel != nil }) else { return files.map { [$0] } }
        return Dictionary(grouping: files) { $0.gatewayAccountDisplayLabel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .values.map { family in
                family.sorted {
                    if $0.runtimeOnly != $1.runtimeOnly { return !$0.runtimeOnly }
                    return ($0.gatewayProjectDisplayLabel ?? $0.displayLabel).localizedStandardCompare($1.gatewayProjectDisplayLabel ?? $1.displayLabel) == .orderedAscending
                }
            }
    }

    private func item(_ files: [CLIProxyAuthFile], providerID: String, title: String, quotas: QuotaIndex,
                      candidates: [String: CLIProxyAccountSyncCandidate], now: Date) -> GatewayAccountItem {
        let primary = files.first { !$0.runtimeOnly } ?? files[0]
        let identity = manager.accountIdentity(for: primary)
        let candidate = candidates[primary.name.lowercased()]
        let connectivity = files.compactMap { manager.connectivityState(for: $0) }
        let email = files.count > 1 ? primary.gatewayAccountDisplayLabel : primary.displayLabel
        let note = primary.gatewayVisibleNote
        let checkedAt = connectivity.compactMap { if case .connected(let date) = $0 { date } else { nil } }.max()
        return GatewayAccountItem(
            id: files.count > 1 ? "\(providerID):\(email.lowercased())" : "\(providerID):\(primary.id)",
            providerID: providerID, title: title,
            name: note ?? email, detail: note == nil ? nil : email,
            plan: Self.planText(primary, identity: identity), source: primary.gatewaySourceShortTitle,
            status: Self.status(files, connectivity: connectivity, now: now), files: files,
            windows: primary.isAPIConfigRuntime ? [] : quotas.windows(for: primary, identity: identity, candidate: candidate, manager: manager, now: now),
            succeeded: files.reduce(0) { $0 + Int($1.success) }, failed: files.reduce(0) { $0 + Int($1.failed) },
            modelCount: Self.modelCount(files, manager: manager), checkedAt: checkedAt, candidate: candidate,
            canAddToSubscriptions: !primary.runtimeOnly && ["codex", "antigravity", "gemini", "gemini-cli"].contains(providerID)
        )
    }

    private static func modelCount(_ files: [CLIProxyAuthFile], manager: CLIProxyGatewayManager) -> Int? {
        let known = files.compactMap { manager.cachedModelCount(for: $0) }
        return known.isEmpty ? nil : known.max()
    }

    nonisolated static func status(_ files: [CLIProxyAuthFile], connectivity: [CLIProxyAccountConnectivityState], now: Date) -> GatewayAccountItem.Status {
        let live = files.filter { !$0.disabled }
        guard !live.isEmpty else { return .paused }
        if connectivity.contains(.checking) { return .checking }
        let isCooling = { (file: CLIProxyAuthFile) in file.unavailable || (file.nextRetryAfter.map { $0 > now } ?? false) }
        if live.allSatisfy(isCooling) {
            return .limited(until: live.compactMap(\.nextRetryAfter).filter { $0 > now }.min())
        }
        // 受限的项目会自动恢复，不算异常；其余的看 CPA 报告和手动检测的结果。
        if let failed = connectivity.compactMap({ if case .failed(_, let message, _) = $0 { message } else { nil } }).first { return .problem(failed) }
        if let broken = live.first(where: { !isCooling($0) && $0.gatewayNeedsAttention }) { return .problem(reason(broken)) }
        if live.contains(where: { $0.gatewayProviderID == "unknown" }) { return .problem(L("CPA doesn't recognise this account", "CPA 无法识别这个账号")) }
        return .ready
    }

    nonisolated private static func reason(_ file: CLIProxyAuthFile) -> String {
        let raw = file.statusMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let text = raw.lowercased()
        if ["token", "expired", "unauthorized", "401", "invalid_grant"].contains(where: text.contains) { return L("Sign-in expired", "登录已失效") }
        // 上游有时直接塞一段 JSON，读不懂就给通用说法。
        return raw.isEmpty || raw.hasPrefix("{") ? L("CPA can't use this account", "CPA 用不了这个账号") : String(raw.prefix(120))
    }

    /// 套餐，或 API 上游的接口类型。
    nonisolated private static func planText(_ file: CLIProxyAuthFile, identity: CLIProxyAccountIdentity?) -> String? {
        let technical = ["oauth", "runtime", "plugin", "credential", "auth", "unknown"]
        if let plan = identity?.resolvedPlanDisplayName?.nilIfBlank { return technical.contains(plan.lowercased()) ? nil : plan }
        guard let type = file.accountType?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank, !technical.contains(type.lowercased()) else { return nil }
        if ["openai-compatible", "openai_compatible", "openai-compatibility"].contains(type.lowercased()) { return "OpenAI" }
        switch CLIProxyUpstreamKind(runtimeProviderID: type) {
        case .codex: return "Responses"
        case .claude: return "Anthropic"
        case .openAICompatibility: return "OpenAI"
        case nil: return type.capitalized
        }
    }

    /// CPA 里的文件名 → 对应的订阅账号。
    private static func candidates(_ manager: CLIProxyGatewayManager) -> [String: CLIProxyAccountSyncCandidate] {
        let known = Dictionary(manager.syncCandidates.map { ("\($0.providerId.lowercased()):\($0.credentialId.lowercased())", $0) }, uniquingKeysWith: { first, _ in first })
        var result: [String: CLIProxyAccountSyncCandidate] = [:]
        for record in manager.syncRecords {
            result[record.authFileName.lowercased()] = known["\(record.providerId.lowercased()):\(record.credentialId.lowercased())"]
        }
        for candidate in manager.syncCandidates {
            let name = manager.authFileName(for: candidate).lowercased()
            if result[name] == nil { result[name] = candidate }
        }
        return result
    }

    /// 订阅账号里还没加入 CPA 的。
    var joinable: [CLIProxyAccountSyncCandidate] {
        manager.syncCandidates.filter { $0.compatibility == .compatible && !manager.isSynced($0) }
    }
}

/// 从「订阅账号」里找同一个账号的额度。同一个邮箱可能有多个工作区，所以按凭据或原生身份认，不按邮箱。
@MainActor
private struct QuotaIndex {
    private var byCredential: [String: AccountSnapshot] = [:]
    private var byCodexIdentity: [String: AccountSnapshot] = [:]

    init() {
        let coordinator = ProviderRefreshCoordinator.shared, model = AccountsModel.shared
        guard AppSettings.shared.backendMode == "local" else { return }
        for account in model.groups.flatMap(\.accounts) {
            guard let entry = model.entries[account.id] else { continue }
            if let credential = entry.storedAccount?.credentialId ?? entry.liveProvider.flatMap(coordinator.credentialID(for:)) {
                byCredential[account.providerId + ":" + credential] = account
            }
            if let identity = entry.liveProvider.flatMap(coordinator.codexResetIdentity) { byCodexIdentity[identity] = account }
        }
    }

    func windows(for file: CLIProxyAuthFile, identity: CLIProxyAccountIdentity?, candidate: CLIProxyAccountSyncCandidate?,
                 manager: CLIProxyGatewayManager, now: Date) -> [AccountSnapshot.Window] {
        let account = match(file, identity: identity, candidate: candidate)
        if let index = file.authIndex, let checked = manager.checkedQuotas[index], checked.identity == identity?.key, !checked.windows.isEmpty,
           checked.date > (account?.updatedAt ?? .distantPast) {
            return checked.windows.compactMap { raw in
                raw.remainingPercent.map { left in
                    let label = raw.label ?? ""
                    let duration: TimeInterval? = label.contains("5") ? 5 * 3_600 : label.hasPrefix("Week") ? 7 * 86_400 : nil
                    return .init(label: AccountsModel.shortLabel(label),
                                 pace: QuotaPace(remaining: left, resetAt: raw.resetAt.flatMap(SharedFormatters.parseISO8601), duration: duration,
                                                 observedAt: checked.date, now: now), value: "", note: "")
                }
            }
        }
        return account?.windows.filter { $0.pace != nil } ?? []
    }

    private func match(_ file: CLIProxyAuthFile, identity: CLIProxyAccountIdentity?, candidate: CLIProxyAccountSyncCandidate?) -> AccountSnapshot? {
        let provider = ["gemini-cli": "gemini", "claude": "claude-subscription"][file.gatewayProviderID] ?? file.gatewayProviderID
        if provider == "codex", let account = identity?.accountID, let user = identity?.userID,
           let key = CodexAccountIdentity(accountId: account, userId: user).nativeKey { return byCodexIdentity[key] }
        guard let credential = identity?.sourceCredentialID ?? candidate?.credentialId else { return nil }
        return byCredential[provider + ":" + credential]
    }
}
