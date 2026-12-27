import Foundation
import os.log
import QuotaBackend

private let loginFilesLog = Logger(subsystem: "com.aiusage.desktop", category: "ProviderActivation")

// MARK: - 登录文件
// 切换账号就是把它的登录写进 CLI 的文件。登录不一定在托管副本里：用户自己 `codex login` 的账号
// 可能还没来得及保存，代理接管时又会被挪走。所以按「文件属于谁」去找，不按「应该放在哪」去找。
// 写之前还要留好即将被盖掉的登录，否则切走就切不回来。

extension ProviderActivationManager {
    static var geminiLoginPath: String { NSHomeDirectory() + "/.gemini/oauth_creds.json" }

    // MARK: 找到账号的登录

    /// 刷新失败的卡片可能缺工作区或用户，用登记信息和凭据补全。
    private func codexIdentity(of entry: ProviderAccountEntry, credentials: [AccountCredential]) -> CodexAccountIdentity {
        let known = [entry.liveProvider.map { AccountIdentityPolicy.codexIdentity(for: $0) },
                     entry.storedAccount.map { AccountIdentityPolicy.codexIdentity(for: $0) }].compactMap { $0 }
            + credentials.map(CodexAccountIdentity.init(credential:))
        return known.first { $0.nativeKey != nil } ?? known.first { $0.key != nil }
            ?? known.first ?? CodexAccountIdentity(accountId: nil, userId: nil)
    }

    /// 同一个账号可能有好几份，取最新的：Codex CLI 会自己轮换令牌，旧的那份已经作废。
    func codexLogin(for entry: ProviderAccountEntry) -> CodexLoginFile? {
        let credentials = accountStore.matchingCredentials(for: entry).filter { $0.authMethod == .authFile }
        let identity = codexIdentity(of: entry, credentials: credentials)
        let own = Set(credentials.map { AccountCredentialStore.normalizedAuthFilePath($0.credential) })
        let paths: [String?] = credentials.flatMap { [$0.credential, $0.metadata["sourcePath"]] }
            + [entry.liveProvider?.sourceFilePath, entry.storedAccount?.sourceFilePath,
               CodexLoginFiles.livePath(), CodexLoginFiles.stashPath(), CodexLoginFiles.backupPath()]
        // 早期版本保存的账号没有记工作区，认不出身份；它自己的托管副本仍然可信。
        return CodexLoginFiles.newest(for: identity, in: paths.compactMap { $0?.nilIfBlank }) { file in
            identity.key == nil && !identity.conflicts(with: file.identity)
                && own.contains(AccountCredentialStore.normalizedAuthFilePath(file.path))
        } ?? CodexLoginFiles.newest(for: identity, in: importedFiles(for: "codex"))
    }

    /// Google 的登录令牌不轮换，几份都能用；共用路径会随切换换人，必须核对邮箱。
    func geminiLogin(for entry: ProviderAccountEntry) -> Data? {
        let credentials = accountStore.matchingCredentials(for: entry).filter { $0.authMethod == .authFile }
        let email = geminiEmail(of: entry)
        for path in credentials.map(\.credential) {
            guard let data = contents(of: path) else { continue }
            let actual = GeminiLoginFile.email(in: data)
            if actual == nil || email == nil || actual == email { return data }
        }
        guard let email else { return nil }
        let shared: [String?] = credentials.map { $0.metadata["sourcePath"] }
            + [entry.liveProvider?.sourceFilePath, entry.storedAccount?.sourceFilePath,
               Self.geminiLoginPath, Self.geminiLoginPath + ".bak"]
        return (shared.compactMap { $0?.nilIfBlank } + importedFiles(for: "gemini")).lazy
            .compactMap(contents(of:)).first { GeminiLoginFile.email(in: $0) == email }
    }

    private func geminiEmail(of entry: ProviderAccountEntry) -> String? {
        [entry.accountEmail, entry.storedAccount?.email].lazy
            .compactMap { AccountIdentityPolicy.normalizedLookupValue($0) }.first { $0.contains("@") }
    }

    private func contents(of path: String) -> Data? {
        FileManager.default.contents(atPath: NSString(string: path).expandingTildeInPath)
    }

    /// 托管目录里的全部登录：凭据记录和文件对不上时的最后一处。
    private func importedFiles(for providerId: String) -> [String] {
        ProviderManagedImportStore.readableImportRoots().flatMap { root in
            let directory = root.appendingPathComponent(providerId, isDirectory: true)
            return ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
                .filter { $0.lowercased().hasSuffix(".json") }.sorted().map { directory.appendingPathComponent($0).path }
        }
    }

    // MARK: 留好即将被盖掉的登录

    /// 已经保存过的，把 Codex 轮换后的令牌补给它；没保存过的存一份。
    /// 返回 false 说明 AIUsage 里没有它，调用方要另外留备份。
    func keepCodexLogin(_ login: CodexLoginFile) -> Bool {
        let saved = AccountCredentialStore.shared.loadCredentials(for: "codex").filter {
            $0.authMethod == .authFile && CodexAccountIdentity(credential: $0).matches(login.identity)
        }
        for credential in saved where ProviderManagedImportStore.isWritableImportPath(credential.credential) {
            let existing = CodexLoginFiles.read(credential.credential)
            if let existing {
                guard existing.identity.matches(login.identity) else { continue }
                if existing.issuedAt >= login.issuedAt { return true }
            }
            do {
                try Self.writePrivately(login.nativeData(), to: credential.credential)
                return true
            } catch {
                loginFilesLog.error("Failed to update the saved Codex login: \(SensitiveDataRedactor.redactedMessage(for: error), privacy: .public)")
            }
        }
        guard login.identity.nativeKey != nil else { return false }
        var usage = ProviderUsage(provider: "codex", label: "Codex")
        usage.usageAccountId = login.identity.accountId
        usage.accountEmail = login.identity.email
        usage.extra["userId"] = AnyCodable(login.identity.userId ?? "")
        return save(ProviderAuthManager.makeCodexCandidate(authFileURL: URL(fileURLWithPath: login.path)), usage: usage)
    }

    func keepGeminiLogin(_ data: Data) -> Bool {
        guard let email = GeminiLoginFile.email(in: data) else { return false }
        let isSaved = AccountCredentialStore.shared.loadCredentials(for: "gemini").contains { credential in
            credential.authMethod == .authFile && ProviderManagedImportStore.isManagedImportPath(credential.credential)
                && GeminiLoginFile.email(at: credential.credential) == email
        }
        if isSaved { return true }
        var usage = ProviderUsage(provider: "gemini", label: "Gemini CLI")
        usage.accountEmail = email
        return save(ProviderAuthManager.makeGeminiCandidate(authFileURL: URL(fileURLWithPath: Self.geminiLoginPath)), usage: usage)
    }

    /// 和自动发现存的是同一种账号，只是等不到联网验证。用户隐藏或删除过的不加回来。
    private func save(_ candidate: ProviderAuthCandidate, usage: ProviderUsage) -> Bool {
        let isUnwanted = accountStore.hasHiddenRegistryMatch(
            providerId: candidate.providerId,
            normalizedEmail: AccountIdentityPolicy.normalizedLookupValue(usage.accountEmail),
            normalizedAccountId: AccountIdentityPolicy.normalizedLookupValue(usage.usageAccountId),
            workspaceUserId: usage.extra["userId"]?.value as? String
        )
        guard !isUnwanted else { return false }
        var copy: String?
        do {
            let imported = try ProviderAuthManager.importCandidate(candidate)
            copy = imported.copiedPath
            // 只登记，不插入额度数据：现有的卡片还显示着上次的额度，不能换成空的。
            try accountStore.registerAuthenticatedCredential(
                imported.credential, usage: usage, note: nil, providerDisplayTitle: usage.label,
                insertImmediateProviderData: { _, _, _, _ in }, ensureProviderSelected: { _ in }
            )
            return true
        } catch {
            if let copy { try? FileManager.default.removeItem(atPath: copy) }
            loginFilesLog.error("Failed to save the outgoing \(candidate.providerId, privacy: .public) login: \(SensitiveDataRedactor.redactedMessage(for: error), privacy: .public)")
            return false
        }
    }

    // MARK: 写入

    /// 登录文件只给自己读。
    static func writePrivately(_ data: Data, to path: String) throws {
        let path = NSString(string: path).expandingTildeInPath
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }

    /// `previousIsSaved` 为 true 时，原来的内容已经存进 AIUsage，不去动备份：备份里可能是另一份没存过的登录。
    func replaceLogin(at path: String, with data: Data, previousIsSaved: Bool) throws {
        do {
            if !previousIsSaved, let previous = contents(of: path) { try Self.writePrivately(previous, to: path + ".bak") }
            try Self.writePrivately(data, to: path)
        } catch {
            let reason = SensitiveDataRedactor.redactedMessage(for: error)
            activationResult = .failure(settings.t("Switch failed: \(reason)", "切换失败：\(reason)"))
            throw error
        }
    }
}
