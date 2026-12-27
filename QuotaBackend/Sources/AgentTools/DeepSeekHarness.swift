import Foundation
import QuotaBackend
import Yams

/// 每个节点在一个配置档中注册一条 llm-pi-ai 路由，凭据使用独立的全局引用。
public struct HarnessNode: Identifiable, Equatable, Sendable {
    public enum API: String, CaseIterable, Sendable {
        case chat = "openai-completions"
        case responses = "openai-responses"
        case messages = "anthropic-messages"
        case gemini = "google-generative-ai"
    }
    public let id: String
    public var name: String
    public var api: API
    public var baseURL: String
    public var models: [String]
    public var keyRef: String { id.uppercased().replacingOccurrences(of: "-", with: "_") + "_KEY" }

    /// API 提供商分发出的节点直接沿用提供商的 UUID，链接关系不必另存一份映射。
    public static func linkedID(for providerID: String) -> String? {
        UUID(uuidString: providerID).map { "aiusage-" + $0.uuidString.lowercased() }
    }

    /// Harness 把地址原样交给 Anthropic SDK，SDK 会再拼 `/v1/messages`，所以这里只能留到根路径。
    public var endpoint: String {
        var value = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard api == .messages else { return value }
        while value.hasSuffix("/") { value.removeLast() }
        guard value.lowercased().hasSuffix("/v1") else { return value }
        value.removeLast(3)
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    public init(id: String? = nil, name: String = "", api: API = .chat, baseURL: String = "", models: [String] = []) {
        self.id = id ?? "aiusage-" + UUID().uuidString.lowercased()
        self.name = name
        self.api = api
        self.baseURL = baseURL
        self.models = models
    }

    fileprivate init?(id: String, value: Node) {
        guard id.hasPrefix("aiusage-"), UUID(uuidString: String(id.dropFirst(8))) != nil,
              let api = API(rawValue: value["api"]?.string ?? ""),
              let address = value["baseURL"]?.string,
              let models = value["models"]?.sequence else { return nil }
        self.id = id
        self.name = value["displayName"]?.string ?? id
        self.api = api
        self.baseURL = address
        self.models = models.compactMap { $0["id"]?.string }
        guard value["apiKeyEnv"]?.string == keyRef, self.models.count == models.count else { return nil }
    }

    fileprivate func config(preserving old: Node?) throws -> Node {
        guard !name.isEmpty, !models.isEmpty, Set(models).count == models.count,
              models.allSatisfy({ !$0.isEmpty && !$0.contains("\n") }),
              let url = URL(string: baseURL), ["http", "https"].contains(url.scheme?.lowercased()),
              url.host != nil, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
        else { throw HarnessProfile.Problem.invalid }
        var config = old ?? [:]
        config["displayName"] = Node(name, .implicit, .doubleQuoted)
        config["api"] = Node(api.rawValue)
        config["baseURL"] = Node(baseURL, .implicit, .doubleQuoted)
        config["apiKeyEnv"] = Node(keyRef)
        let existing = config["models"]?.array() ?? []
        config["models"] = Node(models.map { model in
            existing.first { $0["id"]?.string == model } ?? ["id": Node(model, .implicit, .doubleQuoted)]
        })
        return config
    }
}

/// Harness 自带的 DeepSeek 账号登录。登录、保存、续期和退出都由 Harness 完成，令牌也只供它自己使用；
/// 这里只看有没有登录记录，并能把账号设为新会话的默认来源。
public enum HarnessAccount {
    public static let provider = "deepseek-account"
    /// Harness 内置的账号模型。账号实际可用的完整列表由 Harness 登录后在线获取。
    public static let models = ["deepseek-flash", "deepseek-v4-pro"]
    fileprivate static let record = "deepseek-account-platform/default"
}

public struct HarnessProfile: Sendable {
    public enum Problem: Error { case invalid, conflict, credentials, unsafePath, storage }
    public let home: URL
    public let name: String
    public var patch: URL { home.appendingPathComponent("profiles/\(name)/cordis.patch.yml") }
    private var vault: URL { home.appendingPathComponent(".credentials.yaml") }
    public private(set) var nodes: [HarnessNode] = []
    public private(set) var defaultProvider: String?
    public private(set) var defaultModel: String?
    private var original: Data?

    public static var defaultHome: URL {
        if let value = ProcessInfo.processInfo.environment["DSH_HOME"], value.hasPrefix("/") {
            return URL(fileURLWithPath: value, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".dsh")
    }

    public init(home: URL = Self.defaultHome, name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
            throw Problem.unsafePath
        }
        self.home = home
        self.name = name
        original = try read(patch)
        let rows = try entries()
        let providers = rows.first { $0["id"]?.string == "llm-pi-ai" }?["config"]?["providers"]
        if let providers, providers.mapping == nil { throw Problem.invalid }
        nodes = providers?.mapping?.compactMap { HarnessNode(id: $0.key.string ?? "", value: $0.value) } ?? []
        let selection = rows.first { $0["id"]?.string == "agent-default-model" }?["config"]
        defaultProvider = selection?["provider"]?.string
        defaultModel = selection?["model"]?.string
    }

    /// 磁盘上已有、且支持模型设置的配置档。headless 禁用本地凭据插件，精简 SDK 与 CUA 不提供这组设置。
    public static func installedNames(home: URL = Self.defaultHome) -> [String] {
        let root = home.appendingPathComponent("profiles")
        let items = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
        return items.filter(\.hasDirectoryPath).map(\.lastPathComponent)
            .filter { !["headless", "sdk-minimal", "cua-mcp"].contains($0) }.sorted()
    }

    /// 节点当前的密钥，仅供连通性测试和余额查询使用。
    public func key(for node: HarnessNode) -> String? {
        guard let data = try? read(vault),
              let root = try? Yams.compose(yaml: String(decoding: data, as: UTF8.self)) else { return nil }
        return root["refs"]?[node.keyRef]?.string
    }

    /// Harness 里有没有已登录的 DeepSeek 账号。令牌被服务器拒绝时 Harness 会自己删掉这条记录。
    public func isSignedIn() -> Bool { grant()?["token"]?.string?.isEmpty == false }

    /// 查询账号余额用的目标，令牌不会经过界面。没登录，或授权不是官方平台签发的，返回 nil。
    public func accountBalance() -> APIKeyBalanceTarget? {
        guard let grant = grant(), let token = grant["token"]?.string, let issuer = grant["issuer"]?.string else { return nil }
        return APIKeyBalanceTarget(deepSeekAccountToken: token, issuer: issuer)
    }

    private func grant() -> Node? {
        guard let data = try? read(vault),
              let root = try? Yams.compose(yaml: String(decoding: data, as: UTF8.self)),
              let record = root["records"]?[HarnessAccount.record], record["kind"]?.string == "grant" else { return nil }
        return record["payload"]
    }

    public var usesAccount: Bool { defaultProvider == HarnessAccount.provider }

    /// 新会话默认使用 DeepSeek 账号。
    public func selectAccount(model: String) throws {
        guard !model.isEmpty, !model.contains(where: \.isNewline) else { throw Problem.invalid }
        var rows = try entries()
        select(provider: HarnessAccount.provider, model: model, in: &rows)
        try rewrite(rows)
    }

    /// 凭据是全局的，同一节点可能同时注册在 Web 与 Desktop。读不出的配置档按仍在使用处理。
    private func isShared(_ id: String) -> Bool {
        Self.installedNames(home: home).contains { other in
            guard other != name else { return false }
            guard let profile = try? HarnessProfile(home: home, name: other) else { return true }
            return profile.nodes.contains { $0.id == id }
        }
    }

    private func entries() throws -> [Node] {
        guard let original, !original.isEmpty else { return [] }
        guard let root = try? Yams.compose(yaml: String(decoding: original, as: UTF8.self)),
              let rows = root.sequence else { throw Problem.invalid }
        for id in ["llm-pi-ai", "agent-default-model"] {
            let matches = rows.filter { $0["id"]?.string == id }
            guard matches.count <= 1, matches.allSatisfy({ $0["config"] == nil || $0["config"]?.mapping != nil })
            else { throw Problem.conflict }
        }
        return Array(rows)
    }

    public func save(_ draft: HarnessNode, key: String?, select model: String?) throws {
        var node = draft
        node.baseURL = draft.endpoint
        let old = nodes.first { $0.id == node.id }
        if let model, !node.models.contains(model) { throw Problem.invalid }
        if key == nil && old?.endpoint != node.endpoint { throw Problem.credentials }
        if let key, key.isEmpty || key.contains("\n") || key.contains("\r") { throw Problem.credentials }
        if defaultProvider == node.id, model == nil, !node.models.contains(defaultModel ?? "") { throw Problem.invalid }
        try update(node, key: key, selection: model, remove: false)
    }

    public func remove(_ node: HarnessNode) throws {
        guard nodes.contains(node) else { throw Problem.conflict }
        try update(node, key: nil, selection: nil, remove: true)
    }

    /// 取消默认模型，新会话恢复配置档预设。
    public func clearSelection() throws {
        var rows = try entries()
        guard let active = rows.firstIndex(where: { $0["id"]?.string == "agent-default-model" }) else { return }
        rows.remove(at: active)
        try rewrite(rows)
    }

    /// 只改配置档、不动凭据时的写入：期间被别处改过就报冲突。
    private func rewrite(_ rows: [Node]) throws {
        let data = try encode(Node(rows))
        guard try read(patch) == original else { throw Problem.conflict }
        try keepOriginal()
        try write(data, to: patch)
    }

    private func select(provider: String, model: String, in rows: inout [Node]) {
        let position = rows.firstIndex { $0["id"]?.string == "agent-default-model" } ?? rows.count
        if position == rows.count { rows.append(["id": "agent-default-model"]) }
        var values = rows[position]["config"]?.mapping ?? [:]
        // 思考强度跟着模型走，换了模型就交还给 Harness 决定。
        if defaultProvider != provider || defaultModel != model { values["reasoningEffort"] = nil }
        values["provider"] = Node(provider)
        values["model"] = Node(model, .implicit, .doubleQuoted)
        rows[position]["config"] = .mapping(values)
    }

    /// YAML 重新序列化会丢掉注释，首次改写带注释的文件前留一份原文。
    private func keepOriginal() throws {
        let copy = Self.originalCopy(of: patch)
        guard let original, original.contains(UInt8(ascii: "#")),
              !FileManager.default.fileExists(atPath: copy.path) else { return }
        try write(original, to: copy)
    }

    private static func originalCopy(of patch: URL) -> URL { patch.appendingPathExtension("aiusage-original") }

    /// 工具库改写同一份补丁时用。只在末尾增删一段时注释都还在，不必留底。
    static func keepOriginal(_ original: Data, beside patch: URL, ifReplacedBy after: Data) throws {
        let copy = originalCopy(of: patch)
        guard original.contains(UInt8(ascii: "#")), !after.starts(with: original), !original.starts(with: after),
              !FileManager.default.fileExists(atPath: copy.path) else { return }
        guard FileManager.default.createFile(atPath: copy.path, contents: original, attributes: [.posixPermissions: 0o600]) else { throw Problem.storage }
    }

    private func update(_ node: HarnessNode, key: String?, selection: String?, remove: Bool) throws {
        var rows = try entries()
        let index = rows.firstIndex { $0["id"]?.string == "llm-pi-ai" } ?? rows.count
        if index == rows.count { rows.append(["id": "llm-pi-ai"]) }
        var config = rows[index]["config"] ?? [:]
        var providers = config["providers"]?.mapping ?? [:]
        let previous = providers[node.id]
        if previous != nil && !nodes.contains(where: { $0.id == node.id }) { throw Problem.conflict }
        providers[node.id] = remove ? nil : try node.config(preserving: previous)
        config["providers"] = .mapping(providers)
        rows[index]["config"] = config

        if let selection {
            select(provider: node.id, model: selection, in: &rows)
        } else if remove, defaultProvider == node.id {
            rows.removeAll { $0["id"]?.string == "agent-default-model" }
        }
        let patchData = try encode(Node(rows))
        let oldVault = try read(vault)
        var credentials: Node = ["version": 1]
        if let oldVault, !oldVault.isEmpty {
            guard let root = try? Yams.compose(yaml: String(decoding: oldVault, as: UTF8.self)),
                  root["version"]?.int == 1, root["refs"] == nil || root["refs"]?.mapping != nil
            else { throw Problem.credentials }
            credentials = root
        }
        var refs = credentials["refs"]?.mapping ?? [:]
        let shared = isShared(node.id)
        if previous == nil && refs[node.keyRef] != nil && !shared { throw Problem.conflict }
        if remove && !shared { refs[node.keyRef] = nil }
        if let key { refs[node.keyRef] = Node(key, .implicit, .doubleQuoted) }
        credentials["refs"] = .mapping(refs)
        let vaultData = try encode(credentials)
        guard try read(patch) == original, try read(vault) == oldVault else { throw Problem.conflict }
        try keepOriginal()
        let changeKey = key != nil || (remove && !shared && oldVault != nil)
        if changeKey { try write(vaultData, to: vault) }
        do {
            try write(patchData, to: patch)
        } catch {
            if changeKey, try read(vault) == vaultData {
                if let oldVault { try write(oldVault, to: vault) }
                else { try FileManager.default.removeItem(at: vault) }
            }
            throw error
        }
    }

    private func encode(_ root: Node) throws -> Data {
        guard let text = try? Yams.serialize(node: root), let decoded = try? Yams.compose(yaml: text),
              decoded == root else { throw Problem.invalid }
        return Data(text.utf8)
    }

    private func read(_ url: URL) throws -> Data? {
        let fm = FileManager.default
        var cursor = url
        while cursor.path != home.path {
            guard cursor.path.hasPrefix(home.path + "/"),
                  (try? fm.destinationOfSymbolicLink(atPath: cursor.path)) == nil else { throw Problem.unsafePath }
            cursor.deleteLastPathComponent()
        }
        guard fm.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url), String(data: data, encoding: .utf8) != nil else {
            throw Problem.storage
        }
        return data
    }

    private func write(_ data: Data, to file: URL) throws {
        let fm = FileManager.default
        let parent = file.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temp = parent.appendingPathComponent(".aiusage-\(UUID().uuidString)")
        guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw Problem.storage
        }
        defer { try? fm.removeItem(at: temp) }
        guard rename(temp.path, file.path) == 0 else { throw Problem.storage }
    }
}
