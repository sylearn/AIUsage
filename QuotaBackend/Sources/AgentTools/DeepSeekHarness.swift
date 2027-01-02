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
    /// 各模型的上下文、输出上限和能不能看图。只补 Harness 里没写的，不参与比较。
    public var details: [String: AgentNode.Model] = [:]
    /// 用户在 Harness 里加的提供商沿用自己的凭据名。
    fileprivate var ownKeyRef: String?
    public var keyRef: String { ownKeyRef ?? id.uppercased().replacingOccurrences(of: "-", with: "_") + "_KEY" }

    /// 全局代理的固定入口，不当成节点列出来。
    public static let globalID = AgentGlobalRoute.harnessProvider

    public static func == (a: Self, b: Self) -> Bool {
        (a.id, a.name, a.api, a.baseURL) == (b.id, b.name, b.api, b.baseURL) && a.models == b.models
    }

    /// 由 AIUsage 写入，可以在这里编辑和移除。
    public var isManaged: Bool { Self.isManaged(id) }
    static func isManaged(_ id: String) -> Bool { id.hasPrefix("aiusage-") && UUID(uuidString: String(id.dropFirst(8))) != nil }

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

    /// 用户自己加的提供商也读出来，可以选用，不在这里改。只覆盖内置提供商某几项设置的条目没有地址或模型，不算。
    fileprivate init?(id: String, value: Node) {
        guard let api = API(rawValue: value["api"]?.string ?? ""),
              let address = value["baseURL"]?.string,
              let models = value["models"]?.sequence else { return nil }
        self.id = id
        self.name = value["displayName"]?.string ?? id
        self.api = api
        self.baseURL = address
        self.models = models.compactMap { $0["id"]?.string }
        details = models.reduce(into: [:]) { details, model in
            guard let id = model["id"]?.string else { return }
            details[id] = .init(id: id, contextWindow: model["contextWindow"]?.int ?? 0, maxTokens: model["maxTokens"]?.int ?? 0,
                                images: model["input"]?.sequence.map { $0.contains { $0.string == "image" } })
        }
        if !isManaged { ownKeyRef = value["apiKeyEnv"]?.string ?? "" }
        guard !isManaged || value["apiKeyEnv"]?.string == keyRef, !self.models.isEmpty, self.models.count == models.count else { return nil }
    }

    /// 我们知道、而 Harness 里还没写的模型上限。没写时 Harness 按一百万上下文处理，长会话会超出实际上限。
    public func lacksDetails(of draft: HarnessNode) -> Bool {
        draft.details.contains { id, known in
            guard models.contains(id) else { return false }
            let own = details[id]
            return known.contextWindow > 0 && (own?.contextWindow ?? 0) == 0 || known.maxTokens > 0 && (own?.maxTokens ?? 0) == 0 || known.images != nil && own?.images == nil
        }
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
            var entry: Node = existing.first { $0["id"]?.string == model } ?? ["id": Node(model, .implicit, .doubleQuoted)]
            guard let known = details[model] else { return entry }
            if entry["contextWindow"] == nil, known.contextWindow > 0 { entry["contextWindow"] = Node(String(known.contextWindow)) }
            if entry["maxTokens"] == nil, known.maxTokens > 0 { entry["maxTokens"] = Node(String(known.maxTokens)) }
            if entry["input"] == nil, let images = known.images { entry["input"] = Node((images ? ["text", "image"] : ["text"]).map { Node($0) }) }
            return entry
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
    /// 能选用的节点，不含全局代理的固定入口。
    public var nodes: [HarnessNode] { registered.filter { $0.id != HarnessNode.globalID } }
    private var registered: [HarnessNode] = []
    /// 用户在 Harness 里启用、由 Harness 自带目录提供模型的提供商。
    public private(set) var builtInProviders: [String] = []
    public private(set) var defaultProvider: String?
    public private(set) var defaultModel: String?
    private var defaultEffort: String?
    private var original: Data?
    private let memory: AgentMemory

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
        // 另指定了目录时（测试），记录放在它旁边，不动用户自己的。
        memory = AgentMemory(homeDirectory: home == Self.defaultHome ? FileManager.default.homeDirectoryForCurrentUser.path : home.deletingLastPathComponent().path)
        original = try read(patch)
        let rows = try entries()
        let providers = rows.first { $0["id"]?.string == "llm-pi-ai" }?["config"]?["providers"]
        if let providers, providers.mapping == nil { throw Problem.invalid }
        let entries = providers?.mapping?.map { (id: $0.key.string ?? "", value: $0.value) } ?? []
        registered = entries.compactMap { HarnessNode(id: $0.id, value: $0.value) }
        builtInProviders = entries.filter { entry in entry.value["baseURL"] == nil && !HarnessNode.isManaged(entry.id) && !entry.id.isEmpty }.map(\.id)
        let selection = rows.first { $0["id"]?.string == "agent-default-model" }?["config"]
        defaultProvider = selection?["provider"]?.string
        defaultModel = selection?["model"]?.string
        defaultEffort = selection?["reasoningEffort"]?.string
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

    /// 用户在 Harness 里启用的自带提供商，它的密钥。
    public func key(forBuiltIn provider: String) -> String? {
        guard let reference = (try? entries())?.first(where: { $0["id"]?.string == "llm-pi-ai" })?["config"]?["providers"]?[provider]?["apiKeyEnv"]?.string,
              let data = try? read(vault), let root = try? Yams.compose(yaml: String(decoding: data, as: UTF8.self)) else { return nil }
        return root["refs"]?[reference]?.string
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
            return profile.registered.contains { $0.id == id }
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
        let old = registered.first { $0.id == node.id }
        guard node.isManaged, node.id != HarnessNode.globalID else { throw Problem.invalid }
        if let model, !node.models.contains(model) { throw Problem.invalid }
        if key == nil && old?.endpoint != node.endpoint { throw Problem.credentials }
        if let key, key.isEmpty || key.contains("\n") || key.contains("\r") { throw Problem.credentials }
        if defaultProvider == node.id, model == nil, !node.models.contains(defaultModel ?? "") { throw Problem.invalid }
        try update(node, key: key, selection: model, remove: false)
    }

    /// 往一条线路里补一个模型，其余内容不动。用户自己在 Harness 里加的也可以补。
    public func add(_ model: AgentNode.Model, to node: HarnessNode) throws {
        guard node.id != HarnessNode.globalID, !model.id.isEmpty, !model.id.contains(where: \.isWhitespace) else { throw Problem.invalid }
        guard registered.contains(where: { $0.id == node.id }) else { throw Problem.conflict }
        guard !node.models.contains(model.id) else { return }
        var rows = try entries()
        guard let index = rows.firstIndex(where: { $0["id"]?.string == "llm-pi-ai" }), var config = rows[index]["config"],
              var providers = config["providers"]?.mapping, var entry = providers[node.id], let list = entry["models"]?.sequence else { throw Problem.conflict }
        var item: Node = ["id": Node(model.id, .implicit, .doubleQuoted)]
        if model.contextWindow > 0 { item["contextWindow"] = Node(String(model.contextWindow)) }
        if model.maxTokens > 0 { item["maxTokens"] = Node(String(model.maxTokens)) }
        if let images = model.images { item["input"] = Node((images ? ["text", "image"] : ["text"]).map { Node($0) }) }
        entry["models"] = Node(Array(list) + [item])
        providers[node.id] = entry
        config["providers"] = .mapping(providers)
        rows[index]["config"] = config
        try rewrite(rows)
    }

    /// 新会话用这个节点的这个模型。用户自己在 Harness 里加的也可以选，不改它的内容。
    public func select(_ node: HarnessNode, model: String) throws {
        guard registered.contains(node), node.models.contains(model) else { throw Problem.invalid }
        try select(provider: node.id, model: model)
    }

    /// 新会话用 Harness 自带目录里的提供商。
    public func select(provider: String, model: String) throws {
        guard !provider.isEmpty, !model.isEmpty, !(provider + model).contains(where: \.isNewline) else { throw Problem.invalid }
        var rows = try entries()
        select(provider: provider, model: model, in: &rows)
        try rewrite(rows)
    }

    // MARK: 全局代理

    public var usesGlobal: Bool { defaultProvider == HarnessNode.globalID }

    /// 让新会话都走本机的固定入口。之后换节点、换模型都在代理里完成，已经打开的会话也跟着换。
    public func activateGlobal(name: String, api: HarnessNode.API, baseURL: String, key: String, model: AgentNode.Model) throws {
        var node = HarnessNode(id: HarnessNode.globalID, name: name, api: api, baseURL: baseURL, models: [model.id])
        node.baseURL = node.endpoint
        node.details = [model.id: model]
        if !usesGlobal {
            let before = defaultProvider.flatMap { provider in
                defaultModel.map { ["provider": provider, "model": $0, "effort": defaultEffort].compactMapValues { $0 } }
            }
            do { try memory.set(before, patch.path + "#global") } catch { throw Problem.storage }
        }
        let current = registered.first { $0.id == node.id }
        guard !usesGlobal || defaultModel != model.id || current != node || self.key(for: node) != key || current?.lacksDetails(of: node) == true else { return }
        try update(node, key: key, selection: model.id, remove: false)
    }

    /// 撤掉固定入口，恢复成启用之前的选择。期间用户在 Harness 里自己换过模型的，保留用户换的。
    public func deactivateGlobal() throws {
        guard let node = registered.first(where: { $0.id == HarnessNode.globalID }) else { return }
        // 下面分两次写，合起来算一次改动。
        ClientConfigHistory.shared.begin(.harness)
        defer { ClientConfigHistory.shared.end(.harness) }
        try update(node, key: nil, selection: nil, remove: true)
        guard usesGlobal, let before = memory.value(patch.path + "#global") as? [String: String],
              let provider = before["provider"], let model = before["model"],
              !HarnessNode.isManaged(provider) || nodes.contains(where: { $0.id == provider }) else { return }
        // 重新读一遍：上面刚写过。
        let fresh = try HarnessProfile(home: home, name: name)
        var rows = try fresh.entries()
        fresh.select(provider: provider, model: model, effort: before["effort"], in: &rows)
        try fresh.rewrite(rows)
    }

    public func remove(_ node: HarnessNode) throws {
        guard node.isManaged, registered.contains(node) else { throw Problem.conflict }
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
        ClientConfigHistory.shared.begin(.harness)
        defer { ClientConfigHistory.shared.end(.harness) }
        let data = try encode(Node(rows))
        guard try read(patch) == original else { throw Problem.conflict }
        try keepOriginal()
        try write(data, to: patch)
    }

    private func select(provider: String, model: String, effort: String? = nil, in rows: inout [Node]) {
        let position = rows.firstIndex { $0["id"]?.string == "agent-default-model" } ?? rows.count
        if position == rows.count { rows.append(["id": "agent-default-model"]) }
        var values = rows[position]["config"]?.mapping ?? [:]
        // 思考强度跟着模型走，换了模型就交还给 Harness 决定。
        if defaultProvider != provider || defaultModel != model { values["reasoningEffort"] = nil }
        values["provider"] = Node(provider)
        values["model"] = Node(model, .implicit, .doubleQuoted)
        if let effort { values["reasoningEffort"] = Node(effort) }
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
        ClientConfigHistory.shared.begin(.harness)
        defer { ClientConfigHistory.shared.end(.harness) }
        var rows = try entries()
        let index = rows.firstIndex { $0["id"]?.string == "llm-pi-ai" } ?? rows.count
        if index == rows.count { rows.append(["id": "llm-pi-ai"]) }
        var config = rows[index]["config"] ?? [:]
        var providers = config["providers"]?.mapping ?? [:]
        let previous = providers[node.id]
        if previous != nil && !registered.contains(where: { $0.id == node.id }) { throw Problem.conflict }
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
