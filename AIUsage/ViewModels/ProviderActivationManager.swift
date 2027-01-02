import Foundation
import Combine
import QuotaBackend
import os.log

private let providerActivationLog = Logger(subsystem: "com.aiusage.desktop", category: "ProviderActivation")

extension Notification.Name {
    /// Codex 订阅账号即将激活（写 ~/.codex/auth.json）。Codex 代理监听此通知后自动停用，
    /// 还原 config.toml，避免 ~/.codex 下的 auth.json 与 config.toml 冲突、用量统计串台。
    static let codexSubscriptionAccountActivating = Notification.Name("com.aiusage.codexSubscriptionAccountActivating")
}

// MARK: - Provider Account Activation
// Manages CLI auth file switching for Codex and Gemini: detection from disk,
// activation from managed/proxy sources, format normalization, and UserDefaults persistence.

final class ProviderActivationManager: ObservableObject {
    static let shared = ProviderActivationManager()

    static let activatableProviders: Set<String> = ["codex", "gemini"]

    @Published var activeProviderAccountIds: [String: String] = {
        guard let data = UserDefaults.standard.data(forKey: DefaultsKey.activeProviderAccountIds) else {
            if let legacyCodex = UserDefaults.standard.string(forKey: DefaultsKey.activeCodexAccountId) {
                return ["codex": legacyCodex]
            }
            return [:]
        }

        var ids: [String: String]
        do {
            ids = try JSONDecoder().decode([String: String].self, from: data)
        } catch {
            providerActivationLog.error("Failed to decode persisted active provider ids: \(String(describing: error), privacy: .public)")
            if let legacyCodex = UserDefaults.standard.string(forKey: DefaultsKey.activeCodexAccountId) {
                return ["codex": legacyCodex]
            }
            return [:]
        }

        let staleKeys = ids.keys.filter { !activatableProviders.contains($0) }
        if !staleKeys.isEmpty {
            staleKeys.forEach { ids.removeValue(forKey: $0) }
            if let cleaned = try? JSONEncoder().encode(ids) {
                UserDefaults.standard.set(cleaned, forKey: DefaultsKey.activeProviderAccountIds)
            }
        }
        return ids
    }()

    @Published var activationResult: ActivationResult?

    /// 用户手动停用的账号。文件没换人之前，重新识别时不再把它标成在用。
    private var dismissedIds: [String: String] = [:]
    /// 「这台 Mac 上有没有它的登录」要读文件，列表每次重算都会问，几秒内复用同一个答案。
    private var localLoginCache: [String: (isPresent: Bool, until: TimeInterval)] = [:]

    let accountStore = AccountStore.shared
    let settings = AppSettings.shared

    var activeCodexAccountId: String? {
        get { activeProviderAccountIds["codex"] }
        set {
            activeProviderAccountIds["codex"] = newValue
            persistActiveIds()
        }
    }

    enum ActivationResult: Equatable {
        case success(String)
        case failure(String)
    }

    private init() {}

    private func persistActiveIds() {
        do {
            let data = try JSONEncoder().encode(activeProviderAccountIds)
            UserDefaults.standard.set(data, forKey: DefaultsKey.activeProviderAccountIds)
        } catch {
            providerActivationLog.error("Failed to persist active provider ids: \(String(describing: error), privacy: .public)")
        }
    }

    func canActivateProvider(_ providerId: String) -> Bool {
        Self.activatableProviders.contains(providerId)
    }

    static var remoteViewOnlyLabel: String { L("From remote · view only", "来自远程 · 仅查看") }

    /// 本机是否有该账号的登录——切换就是把它写进 ~/.codex 或 ~/.gemini。
    func hasLocalAuthSource(for entry: ProviderAccountEntry) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = localLoginCache[entry.id], cached.until > now { return cached.isPresent }
        let isPresent = entry.providerId == "codex" ? codexLogin(for: entry) != nil : geminiLogin(for: entry) != nil
        localLoginCache[entry.id] = (isPresent, now + 10)
        return isPresent
    }

    /// 远程后端模式下本机没有凭据的账号：只有远程共享的额度快照，界面标注「来自远程 · 仅查看」、不提供切换。
    /// 本地模式缺登录时仍可点切换，会提示重新连接。
    func isRemoteViewOnly(_ entry: ProviderAccountEntry) -> Bool {
        settings.backendMode == "remote"
            && canActivateProvider(entry.providerId)
            && !hasLocalAuthSource(for: entry)
    }

    /// 各处「切换 / 激活」入口的统一判定。
    func canSwitch(to entry: ProviderAccountEntry) -> Bool {
        canActivateProvider(entry.providerId) && !isRemoteViewOnly(entry)
    }

    /// 互斥：Codex 代理接管 ~/.codex/config.toml 时调用，把当前 Codex 订阅账号标记为未激活，
    /// 保证账号轨道与代理轨道在 UI 与用量统计上互斥（不改动 auth.json 内容）。
    func markCodexSubscriptionInactiveForProxy() {
        guard activeProviderAccountIds["codex"] != nil else { return }
        activeProviderAccountIds["codex"] = nil
        persistActiveIds()
        providerActivationLog.info("Codex subscription account marked inactive due to proxy activation")
    }

    func activateAccount(entry: ProviderAccountEntry) throws {
        localLoginCache = [:]
        if isRemoteViewOnly(entry) {
            let msg = settings.t(
                "This account comes from the remote device and is view-only here.",
                "该账号来自远程，只能查看额度，不能在本机切换。"
            )
            activationResult = .failure(msg)
            throw ProviderError("remote_view_only", msg)
        }
        switch entry.providerId {
        case "codex":
            try activateCodexAccount(entry: entry)
        case "gemini":
            try activateGeminiAccount(entry: entry)
        default:
            break
        }
        dismissedIds[entry.providerId] = nil
        localLoginCache = [:]
    }

    /// 给人看的失败原因，不带内部代号。
    static func reason(for error: Error) -> String {
        (error as? ProviderError)?.message ?? SensitiveDataRedactor.redactedMessage(for: error)
    }

    private func missingLogin(_ label: String) -> ProviderError {
        let message = settings.t(
            "This Mac has no sign-in for \(label). Reconnect the account, then switch.",
            "这台 Mac 上没有 \(label) 的登录信息，重新连接这个账号后就能切换。"
        )
        activationResult = .failure(message)
        return ProviderError("source_not_found", message)
    }

    /// 用户主动停用某账号（清除该 provider 的「当前激活」标记，不改动 auth.json 内容）。
    /// 与节点开关「关」对齐：关掉后该 provider 无激活账号（账号轨道与代理轨道仍互斥）。
    func deactivateAccount(entry: ProviderAccountEntry) {
        guard isActiveAccount(entry) else { return }
        dismissedIds[entry.providerId] = activeProviderAccountIds[entry.providerId]
        activeProviderAccountIds[entry.providerId] = nil
        persistActiveIds()
        providerActivationLog.info("Deactivated \(entry.providerId, privacy: .public) account by user toggle")
    }

    func isActiveAccount(_ entry: ProviderAccountEntry) -> Bool {
        guard let activeId = activeProviderAccountIds[entry.providerId]?.lowercased() else { return false }

        if entry.providerId == "codex" {
            let identity = entry.liveProvider.map { AccountIdentityPolicy.codexIdentity(for: $0) }
                ?? entry.storedAccount.map { AccountIdentityPolicy.codexIdentity(for: $0) }
            return identity?.key != nil && identity?.key == activeId
        }

        if AccountIdentityPolicy.isMultiWorkspace(entry.providerId) {
            let entryPath = entry.storedAccount?.sourceFilePath ?? entry.liveProvider?.sourceFilePath
            guard let entryPath else { return false }
            return AccountCredentialStore.normalizedAuthFilePath(entryPath) == activeId
        }

        let entryAccountId = (entry.storedAccount?.accountId ?? entry.liveProvider?.accountId)?.lowercased().nilIfBlank
        if let entryAccountId, entryAccountId == activeId {
            return true
        }

        let email = entry.accountEmail?.lowercased().nilIfBlank
        return email != nil && email == activeId
    }

    func isActiveCodexAccount(_ entry: ProviderAccountEntry) -> Bool {
        isActiveAccount(entry)
    }

    // MARK: Codex activation

    func activateCodexAccount(entry: ProviderAccountEntry) throws {
        ClientConfigHistory.shared.begin(.codex)
        defer { ClientConfigHistory.shared.end(.codex) }
        let label = entry.accountPrimaryLabel
        guard let login = codexLogin(for: entry) else { throw missingLogin(label) }

        // 找到目标账号的登录后再解除代理接管，避免当前可用的路由先被停掉。
        // 停进程走通知（异步），但文件必须在写账号之前同步归位，否则异步 restore 会覆盖新账号。
        NotificationCenter.default.post(name: .codexSubscriptionAccountActivating, object: nil)
        try CodexConfigManager.shared.restore()

        let path = CodexLoginFiles.livePath()
        let current = CodexLoginFiles.read(path)
        let isSameAccount = current?.identity.matches(login.identity) == true
        // 代理停用后搬回来的可能正是这个账号，而且更新：它已经在位，不能用旧的盖掉。
        if let current, isSameAccount, current.issuedAt >= login.issuedAt {
            providerActivationLog.info("Codex already holds the newest login of this account")
        } else {
            try replaceLogin(at: path, with: login.nativeData(), previousIsSaved: isSameAccount || current.map(keepCodexLogin) == true)
        }

        activeProviderAccountIds["codex"] = login.identity.key
        persistActiveIds()
        activationResult = .success(settings.t("Switched to \(label)", "已切换到 \(label)"))
    }

    // MARK: Gemini activation

    func activateGeminiAccount(entry: ProviderAccountEntry) throws {
        ClientConfigHistory.shared.begin(.gemini)
        defer { ClientConfigHistory.shared.end(.gemini) }
        let label = entry.accountPrimaryLabel
        let email = entry.accountEmail
            ?? entry.storedAccount?.email
            ?? entry.liveProvider?.accountLabel
        guard let login = geminiLogin(for: entry) else { throw missingLogin(label) }

        let path = Self.geminiLoginPath
        let current = FileManager.default.contents(atPath: path)
        let isSameAccount = current.flatMap(GeminiLoginFile.email(in:)).map { $0 == GeminiLoginFile.email(in: login) } ?? false
        try replaceLogin(at: path, with: convertToGeminiNativeFormat(login), previousIsSaved: isSameAccount || current.map(keepGeminiLogin) == true)

        if let email {
            let accounts = (path as NSString).deletingLastPathComponent + "/google_accounts.json"
            try updateGeminiActiveAccount(googleAccountsPath: accounts, email: email, fm: .default)
        }

        activeProviderAccountIds["gemini"] = email
        persistActiveIds()
        activationResult = .success(settings.t("Switched to \(label)", "已切换到 \(label)"))
    }

    private func convertToGeminiNativeFormat(_ data: Data) throws -> Data {
        try CLIProxyGeminiCredentialBridge.makeNativePayload(from: data)
    }

    private func updateGeminiActiveAccount(googleAccountsPath: String, email: String, fm: FileManager) throws {
        var accounts: [String: Any]
        if let data = fm.contents(atPath: googleAccountsPath),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            accounts = json
        } else {
            accounts = [:]
        }

        let previousActive = accounts["active"] as? String
        var oldList = (accounts["old"] as? [String]) ?? []

        if let previousActive, previousActive != email, !oldList.contains(previousActive) {
            oldList.append(previousActive)
        }
        oldList.removeAll { $0 == email }

        accounts["active"] = email
        accounts["old"] = oldList

        let data = try JSONSerialization.data(withJSONObject: accounts, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: googleAccountsPath), options: .atomic)
    }

    // MARK: Detection

    private func applyDetectedActiveId(_ detectedId: String?, for providerId: String, reason: String) {
        let normalizedDetectedId = detectedId?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
        let previousDetectedId = activeProviderAccountIds[providerId]
        if let normalizedDetectedId, dismissedIds[providerId] == normalizedDetectedId { return }
        dismissedIds[providerId] = nil

        if let normalizedDetectedId {
            guard normalizedDetectedId != previousDetectedId else { return }
            activeProviderAccountIds[providerId] = normalizedDetectedId
            persistActiveIds()
            return
        }

        guard previousDetectedId != nil else { return }
        activeProviderAccountIds.removeValue(forKey: providerId)
        persistActiveIds()
        providerActivationLog.info("Cleared active \(providerId, privacy: .public) account detection: \(reason, privacy: .public)")
    }

    /// 额度刷新、代理停用之后重新看一眼：用户可能在终端里换了登录，「在用」要跟着变。
    func detectActiveAccounts(for providerIds: Set<String> = activatableProviders) {
        localLoginCache = [:]
        if providerIds.contains("codex") { detectActiveCodexAccount() }
        if providerIds.contains("gemini") { detectActiveGeminiAccount() }
    }

    func detectActiveCodexAccount() {
        guard let identity = CodexLoginFiles.read(CodexLoginFiles.livePath())?.identity else {
            applyDetectedActiveId(nil, for: "codex", reason: "no ChatGPT login on disk")
            return
        }
        // 以磁盘中当前的完整身份检测，既能识别外部登录切换，也不会被同邮箱或同路径误导。
        let matches = accountStore.accountRegistry.filter {
            $0.providerId == "codex" && !$0.isHidden
                && AccountIdentityPolicy.codexIdentity(for: $0).matches(identity)
        }
        applyDetectedActiveId(
            matches.isEmpty ? nil : identity.key,
            for: "codex",
            reason: "matched workspace and user"
        )
    }

    func detectActiveGeminiAccount() {
        let googleAccountsPath = NSString(string: "~/.gemini/google_accounts.json").expandingTildeInPath
        guard let data = FileManager.default.contents(atPath: googleAccountsPath) else {
            applyDetectedActiveId(nil, for: "gemini", reason: "google_accounts.json missing")
            return
        }

        let json: [String: Any]
        do {
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                applyDetectedActiveId(nil, for: "gemini", reason: "google_accounts.json root object is not a dictionary")
                return
            }
            json = object
        } catch {
            providerActivationLog.error("Failed to decode Gemini google_accounts.json: \(String(describing: error), privacy: .public)")
            applyDetectedActiveId(nil, for: "gemini", reason: "google_accounts.json contains invalid JSON")
            return
        }

        let active = (json["active"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
        applyDetectedActiveId(active, for: "gemini", reason: "google_accounts.json has no active account")
    }

}
