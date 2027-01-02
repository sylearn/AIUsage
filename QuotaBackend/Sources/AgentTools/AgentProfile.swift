import Foundation
import QuotaBackend
import Yams

// MARK: - Pi / OpenClaw / Hermes 的模型配置
// 三家的写法不同，意思一样：一张提供商表，加一个新会话默认用的「提供商 + 模型」。
//   • Pi：~/.pi/agent/models.json 的 providers，默认模型在 settings.json
//   • OpenClaw：~/.openclaw/openclaw.json（JSON5）的 models.providers 与 agents.defaults.model
//   • Hermes：~/.hermes/config.yaml 的 providers 与 model
// 只改动到的键，注释和其他设置原样保留。AIUsage 写入的提供商 id 都以 `aiusage-` 开头，不会盖住三家内置的同名提供商。

public enum AgentClient: String, CaseIterable, Identifiable, Sendable, Codable {
    case pi, openClaw = "openclaw", hermes

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .pi: "Pi"
        case .openClaw: "OpenClaw"
        case .hermes: "Hermes"
        }
    }

    public var command: String { rawValue }

    /// 数据目录。规则与会话读取共用一份。
    public func home(_ environment: SessionEnvironment = SessionEnvironment()) -> URL {
        URL(fileURLWithPath: environment.root(of: sessionTool), isDirectory: true)
    }

    var sessionTool: SessionTool {
        switch self {
        case .pi: .pi
        case .openClaw: .openclaw
        case .hermes: .hermes
        }
    }

    /// 用过才算安装：别的工具可能只在它的目录里放了一个扩展。
    public func isInstalled(_ environment: SessionEnvironment = SessionEnvironment()) -> Bool {
        let home = home(environment)
        let traces = switch self {
        case .pi: ["settings.json", "auth.json", "models.json", "sessions"]
        case .openClaw: ["openclaw.json", "agents"]
        case .hermes: ["config.yaml", "state.db"]
        }
        return traces.contains { FileManager.default.fileExists(atPath: home.appendingPathComponent($0).path) }
    }
}

public struct AgentNode: Identifiable, Equatable, Sendable {
    public typealias API = HarnessNode.API

    public struct Model: Equatable, Sendable {
        public struct Price: Equatable, Sendable {
            public var input: Double, output: Double, cacheRead: Double, cacheWrite: Double
            public init(input: Double, output: Double, cacheRead: Double, cacheWrite: Double) {
                self.input = input; self.output = output; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite
            }
        }
        public var id: String
        /// 0 表示没填，由客户端自己决定。
        public var contextWindow: Int, maxTokens: Int
        /// 美元 / 百万 token。Pi 与 OpenClaw 会按它把费用记进会话。
        public var price: Price?
        /// 能不能看图、能不能调思考程度。nil 表示不清楚，配置里不写。Pi 与 OpenClaw 没写时按「不能」处理。
        public var images: Bool?, thinking: Bool?
        public init(id: String, contextWindow: Int = 0, maxTokens: Int = 0, price: Price? = nil, images: Bool? = nil, thinking: Bool? = nil) {
            self.id = id; self.contextWindow = contextWindow; self.maxTokens = maxTokens; self.price = price
            self.images = images; self.thinking = thinking
        }
    }

    public static let prefix = "aiusage-"
    /// 全局代理在客户端里的提供商。没有连字符，不会和普通节点撞名，也不当成节点列出来。
    public static let globalID = AgentGlobalRoute.provider
    /// Hermes 可以把地址和密钥直接写在 model 一节里，不经过提供商表。
    public static let inlineID = "custom"
    static func isOurs(_ provider: String?) -> Bool { provider.map { $0 == globalID || $0.hasPrefix(prefix) } ?? false }

    public let id: String
    public var name: String
    /// nil：客户端支持、但这里没有对应写法的协议；只展示，不编辑。
    public var api: API?
    public var baseURL: String
    public var models: [Model]
    /// 由 AIUsage 写入，可以在这里编辑和移除。
    public var isManaged: Bool { id.hasPrefix(Self.prefix) }

    public init(id: String = "", name: String = "", api: API? = .chat, baseURL: String = "", models: [Model] = []) {
        self.id = id; self.name = name; self.api = api; self.baseURL = baseURL; self.models = models
    }

    /// 三家都把地址交给 Anthropic SDK，SDK 会再拼 `/v1/messages`，所以只能留到根路径。
    public var endpoint: String {
        var node = HarnessNode(api: api ?? .chat, baseURL: baseURL)
        node.baseURL = node.endpoint
        return node.baseURL
    }

    /// 会出现在客户端的模型列表里（`aiusage-deepseek/deepseek-v4-pro`），所以取自名称，不用一串 UUID。
    public static func makeID(name: String, baseURL: String, taken: Set<String>) -> String {
        func slug(_ text: String) -> String {
            let latin = text.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? text
            return latin.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.joined(separator: "-").prefix(32)
                .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        }
        let base = prefix + ([slug(name), slug(URL(string: baseURL)?.host ?? "")].first { !$0.isEmpty } ?? "node")
        guard taken.contains(base) else { return base }
        return (2...).lazy.map { "\(base)-\($0)" }.first { !taken.contains($0) }!
    }
}

public struct AgentProfile: Sendable {
    public enum Problem: Error, Equatable {
        /// 文件格式看不懂，或字段不是预期的类型。
        case unreadable
        /// 打开之后文件被别处改过。
        case conflict
        /// 名称、地址、模型或密钥不合要求。
        case invalid
        case storage
    }

    public let client: AgentClient
    /// 提供商表所在的文件。
    public let config: URL
    /// Pi 的默认模型单独放在 settings.json，另外两家与提供商表在同一个文件。
    public let settings: URL
    public private(set) var nodes: [AgentNode] = []
    public private(set) var defaultProvider: String?
    public private(set) var defaultModel: String?
    private let memory: AgentMemory
    private let credentials: AgentCredentials
    private var configText: String?, settingsText: String?

    public init(_ client: AgentClient, environment: SessionEnvironment = SessionEnvironment()) throws {
        let home = client.home(environment)
        self.client = client
        switch client {
        case .pi:
            config = home.appendingPathComponent("models.json")
            settings = home.appendingPathComponent("settings.json")
        case .openClaw:
            let override = environment.variables["OPENCLAW_CONFIG_PATH"].flatMap { $0.hasPrefix("/") ? $0 : nil }
            config = override.map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent("openclaw.json")
            settings = config
        case .hermes:
            config = home.appendingPathComponent("config.yaml")
            settings = config
        }
        memory = AgentMemory(homeDirectory: environment.homeDirectory)
        credentials = AgentCredentials(client: client, home: home)
        configText = try Self.read(config)
        settingsText = settings == config ? configText : try Self.read(settings)
        try load()
    }

    /// 节点当前的密钥，供全局代理、连通性测试和余额查询使用。写成环境变量引用或命令的取不到。
    public func key(for node: AgentNode) -> String? {
        // Pi 先用凭据文件里存的，没有存才用配置里写的。
        if client == .pi, let stored = credentials.piEntry(node.id) {
            guard stored["type"] as? String == "api_key", let value = stored["key"] as? String, !value.isEmpty else { return nil }
            return Self.unescape(value, for: client)
        }
        let entry = node.id == AgentNode.inlineID && client == .hermes ? inlineEntry() : (try? providers())?[node.id] as? Object
        if let value = entry?[client == .hermes ? "api_key" : "apiKey"] as? String, !value.isEmpty { return Self.unescape(value, for: client) }
        guard client == .hermes else { return nil }
        if let name = (entry?["key_env"] ?? entry?["api_key_env"]) as? String, !name.isEmpty { return credentials.hermesVariable(name) }
        return credentials.hermesKey(node.id)
    }

    /// 只存了密钥、没有写成一条线路的来源：官方的 API Key，或写了地址却没写模型的接口。
    /// 这里只给出是谁、地址和协议；能用哪些模型由客户端自带的目录决定，由调用方补上。
    public func keyNodes(_ accounts: [AgentAccount]) -> [AgentNode] {
        let table = (try? providers()) ?? [:], hermes = client == .hermes
        func address(_ entry: Object?) -> String? {
            ((hermes ? entry?["base_url"] ?? entry?["url"] ?? entry?["api"] : entry?["baseUrl"]) as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        var ids = Set(accounts.filter { $0.kind == .key }.map(\.provider))
        for (id, value) in table {
            guard let entry = value as? Object, address(entry) != nil else { continue }
            if key(for: AgentNode(id: id)) != nil || extendsBuiltIn(id) && node(id: id, entry) != nil { ids.insert(id) }
        }
        // 正在用、但在哪里都找不到登录记录的（多半是环境变量里的密钥），也要让人看见现在用的是谁。
        if let current = defaultProvider, !accounts.contains(where: { $0.provider == current }) { ids.insert(current) }
        return ids.subtracting(nodes.map(\.id)).filter { !AgentNode.isOurs($0) && $0 != AgentNode.inlineID }.sorted().map { id in
            let entry = table[id] as? Object, official = OfficialAPI.endpoint(id)
            let api = (hermes ? entry?["api_mode"] ?? entry?["transport"] : entry?["api"]) as? String
            let own = address(entry) ?? (hermes ? (credentials.hermesRow(id)?["base_url"] as? String).flatMap { $0.isEmpty ? nil : $0 } : nil)
            return AgentNode(id: id, name: entry?["name"] as? String ?? "",
                             api: api.map { name in AgentNode.API.allCases.first { client.apiName($0) == name } } ?? official?.api ?? (own == nil ? nil : .chat),
                             baseURL: own ?? official?.baseURL ?? "", models: entry.flatMap { node(id: id, $0)?.models } ?? [])
        }
    }

    /// Pi 里写在自带提供商名下的内容是补充：改了地址、加了模型，原有的模型都还在，所以不能当成只有这几个模型的独立线路。
    private func extendsBuiltIn(_ id: String) -> Bool { client == .pi && OfficialAPI.endpoint(id) != nil }

    /// 配置里有这一条，可以往里补模型。
    public func canAddModels(to node: AgentNode) -> Bool { node.id != AgentNode.inlineID && (try? providers())?[node.id] is Object }

    public func usesDefault(_ node: AgentNode) -> Bool { defaultProvider == node.id }

    /// 新会话正在走全局代理。
    public var usesGlobal: Bool { defaultProvider == AgentNode.globalID }

    /// 默认模型对这些 OpenClaw 智能体不起作用：它们各自指定了模型。
    public var agentsWithOwnModel: [String] {
        guard client == .openClaw, let agents = (try? root(settingsText))?["agents"] as? Object else { return [] }
        func named(_ value: Any?) -> Bool { value is String || (value as? Object)?["primary"] is String }
        let table = (agents["entries"] as? Object ?? [:]).filter { named(($0.value as? Object)?["model"]) }.map(\.key)
        let list = (agents["list"] as? [Object] ?? []).filter { named($0["model"]) }.compactMap { $0["id"] as? String }
        return Set(table + list).sorted()
    }

    // MARK: 修改

    /// 照这份内容保存会不会改动文件；后台核对用，一致就不写。
    public func isCurrent(_ draft: AgentNode, key: String) -> Bool {
        // 没有模型或模型重名的节点写不进去，也就谈不上一致。
        let ids = draft.models.map(\.id)
        guard !ids.isEmpty, Set(ids).count == ids.count,
              let api = draft.api, let old = try? providers()[draft.id] as? Object else { return false }
        var node = draft
        node.baseURL = draft.endpoint
        return NSDictionary(dictionary: entry(node, api: api, key: key, preserving: old)).isEqual(to: old)
    }

    /// 新增或更新一个 AIUsage 节点，返回它的 id。key 为 nil 时沿用原来的密钥；select 不为 nil 时同时设为默认。
    @discardableResult
    public func save(_ draft: AgentNode, key: String?, select model: String? = nil) throws -> String {
        var node = AgentNode(id: draft.id.isEmpty ? AgentNode.makeID(name: draft.name, baseURL: draft.baseURL, taken: Set(try providers().keys)) : draft.id,
                             name: draft.name.trimmingCharacters(in: .whitespacesAndNewlines), api: draft.api, baseURL: draft.endpoint, models: draft.models)
        node.baseURL = node.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let ids = node.models.map(\.id)
        guard node.isManaged, let api = node.api, client.apiName(api) != nil,
              !node.name.isEmpty, node.name.count <= 100, !node.name.contains(where: \.isNewline),
              !ids.isEmpty, Set(ids).count == ids.count, ids.allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isWhitespace) }),
              let url = URL(string: node.baseURL), ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              model.map(ids.contains) ?? true else { throw Problem.invalid }
        let previous = try providers()[node.id] as? Object
        let oldAddress = nodes.first { $0.id == node.id }?.baseURL
        // 换了地址就要重新给密钥，不把旧密钥发给新地址。
        guard key != nil || previous != nil && oldAddress == node.baseURL else { throw Problem.invalid }
        if let key, key.isEmpty || key.contains(where: \.isNewline) { throw Problem.invalid }
        // 默认模型被删掉时必须同时选一个新的，否则新会话会报错。
        if defaultProvider == node.id, model == nil, !ids.contains(defaultModel ?? "") { throw Problem.invalid }

        var files = Files(config: configText, settings: settingsText)
        try write(entry(node, api: api, key: key, preserving: previous), at: providerPath + [node.id], to: &files.config)
        if settings == config { files.settings = files.config }
        if let model { try setDefault(provider: node.id, model: model, in: &files) }
        try commit(files)
        return node.id
    }

    public func remove(_ node: AgentNode) throws {
        guard node.isManaged, nodes.contains(where: { $0.id == node.id }) else { throw Problem.conflict }
        var files = Files(config: configText, settings: settingsText)
        try write(nil, at: providerPath + [node.id], to: &files.config)
        if settings == config { files.settings = files.config }
        if defaultProvider == node.id { try restoreDefault(in: &files) }
        try commit(files)
    }

    /// 往一条线路里补一个模型，其余内容不动。用户自己在客户端里加的也可以补。
    /// 客户端只认配置里写着的模型：选了没写的，Pi 会不声不响地换成别的提供商。
    public func add(_ model: AgentNode.Model, to node: AgentNode) throws {
        guard node.id != AgentNode.globalID, !model.id.isEmpty, !model.id.contains(where: \.isWhitespace) else { throw Problem.invalid }
        guard var entry = try providers()[node.id] as? Object else { throw Problem.conflict }
        if client == .hermes {
            if var list = entry["models"] as? [Any] {
                guard !list.contains(where: { $0 as? String == model.id || ($0 as? Object)?["id"] as? String == model.id }) else { return }
                list.append(list.first is Object ? ["id": model.id] : model.id)
                entry["models"] = list
            } else {
                var table = entry["models"] as? Object ?? [:]
                guard table[model.id] == nil else { return }
                table[model.id] = model.contextWindow > 0 ? ["context_length": model.contextWindow] : Object()
                entry["models"] = table
            }
        } else {
            var list = entry["models"] as? [Any] ?? []
            guard !list.contains(where: { ($0 as? Object)?["id"] as? String == model.id }) else { return }
            var item = modelEntry(model, api: node.api, old: nil)
            // 只改了地址的官方提供商，整条上没有写协议，新加的模型要自己带着。
            if entry["api"] == nil, let api = node.api { item["api"] = client.apiName(api) }
            list.append(item)
            entry["models"] = list
        }
        var files = Files(config: configText, settings: settingsText)
        try write(entry, at: providerPath + [node.id], to: &files.config)
        if settings == config { files.settings = files.config }
        try commit(files)
    }

    /// 新会话用这个节点的这个模型。用户自己在客户端里加的提供商也可以选。
    public func select(_ node: AgentNode, model: String) throws {
        // 直接写在 model 一节里的接口没有模型表，写什么就用什么。
        let isInline = client == .hermes && node.id == AgentNode.inlineID && !model.isEmpty && !model.contains(where: \.isNewline)
        guard nodes.contains(where: { $0.id == node.id }), isInline || node.models.contains(where: { $0.id == model }) else { throw Problem.invalid }
        var files = Files(config: configText, settings: settingsText)
        if client == .hermes, node.id == AgentNode.inlineID, var entry = inlineEntry() {
            // 地址和密钥都在这一节里，原样写回去，只换模型。
            entry["default"] = model; entry["model"] = nil
            try writeSelection(entry, in: &files)
        } else {
            try setDefault(provider: node.id, model: model, in: &files)
        }
        try commit(files)
    }

    /// 新会话用客户端自带的提供商，比如在客户端里登录好的账号。
    public func select(provider: String, model: String) throws {
        guard !provider.isEmpty, !AgentNode.isOurs(provider), !model.isEmpty, !(provider + model).contains(where: \.isWhitespace) else { throw Problem.invalid }
        var files = Files(config: configText, settings: settingsText)
        try setDefault(provider: provider, model: model, in: &files)
        try commit(files)
    }

    // MARK: 全局代理

    /// 让新会话都走本机的固定入口。之后换节点、换模型都在代理里完成，已经打开的会话也跟着换。
    /// adaptiveThinking：上游只接受自适应思考。入口的模型名是固定的，看不出背后是哪个模型，要另外说明。
    public func activateGlobal(name: String, api: AgentNode.API, baseURL: String, key: String, model: AgentNode.Model, adaptiveThinking: Bool = false) throws {
        let node = AgentNode(id: AgentNode.globalID, name: name, api: api, baseURL: baseURL, models: [model])
        guard client.apiName(api) != nil, !key.isEmpty, !model.id.isEmpty, !model.id.contains(where: \.isWhitespace) else { throw Problem.invalid }
        var files = Files(config: configText, settings: settingsText)
        // 入口整条重写：换过协议或模型名时不留旧的。
        var target = node
        target.baseURL = node.endpoint
        var value = entry(target, api: api, key: key, preserving: nil)
        if client == .pi, adaptiveThinking, model.thinking == true, var models = value["models"] as? [Object] {
            models[0]["compat"] = ["forceAdaptiveThinking": true]
            value["models"] = models
        }
        try write(value, at: providerPath + [node.id], to: &files.config)
        if settings == config { files.settings = files.config }
        if !usesGlobal { try remember(selectionValue(in: root(files.settings)), as: "#global") }
        if !usesGlobal || defaultModel != model.id { try setDefault(provider: node.id, model: model.id, in: &files) }
        try commit(files)
    }

    /// 撤掉固定入口，恢复成启用之前的选择。期间用户在客户端里自己换过模型的，保留用户换的。
    public func deactivateGlobal() throws {
        var files = Files(config: configText, settings: settingsText)
        if try providers()[AgentNode.globalID] != nil { try write(nil, at: providerPath + [AgentNode.globalID], to: &files.config) }
        if settings == config { files.settings = files.config }
        if usesGlobal {
            let before = remembered("#global"), provider = Self.provider(of: before, client: client)
            // 之前用的节点已经删掉了，就恢复成更早的、用户自己的设置。
            if AgentNode.isOurs(provider), !nodes.contains(where: { $0.id == provider }) { try restoreDefault(in: &files) } else {
                try writeSelection(before, in: &files)
                try updateScope(selecting: AgentNode.isOurs(provider) ? Self.reference(of: before, client: client) : nil, in: &files)
            }
        } else {
            // 没启用成功的回滚也走到这里：正在用的节点要留在白名单里。
            try updateScope(selecting: AgentNode.isOurs(defaultProvider) ? defaultModel.map { "\(defaultProvider!)/\($0)" } : nil, in: &files)
        }
        try commit(files)
    }

    /// 关掉现在的来源之后有没有地方可回。用户自己选的、又没有更早的记录时没有，只能换成别的。
    public var canRestore: Bool {
        guard let defaultProvider else { return false }
        if AgentNode.isOurs(defaultProvider) { return true }
        // Hermes 的 model 一节里可能写着地址和密钥，没有记录就不能删。
        guard let before = remembered() else { return client != .hermes }
        return Self.provider(of: before, client: client) != defaultProvider
    }

    /// 恢复切换之前的默认模型；没有记录时去掉这项设置，由客户端自己决定。
    public func clearSelection() throws {
        guard canRestore else { return }
        var files = Files(config: configText, settings: settingsText)
        try restoreDefault(in: &files)
        try commit(files)
    }

    // MARK: 读取

    private typealias Object = [String: Any]
    private struct Files { var config: String?, settings: String? }

    private var providerPath: [String] { client == .openClaw ? ["models", "providers"] : ["providers"] }

    private func root(_ text: String?) throws -> Object {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [:] }
        if client == .hermes {
            guard let value = try YAMLPatch.compose(text).any as? Object else { throw Problem.unreadable }
            return value
        }
        guard let value = JSONCEditor.parseObject(text, json5: client == .openClaw) else { throw Problem.unreadable }
        return value
    }

    func settingsObject() throws -> [String: Any] { try root(settingsText) }

    private func providers() throws -> Object {
        var value: Any? = try root(configText)
        for key in providerPath { value = (value as? Object)?[key] }
        if value == nil || value is NSNull { return [:] }
        guard let table = value as? Object else { throw Problem.unreadable }
        return table
    }

    private mutating func load() throws {
        do {
            nodes = try providers().compactMap { id, value in id == AgentNode.globalID || extendsBuiltIn(id) ? nil : (value as? Object).flatMap { node(id: id, $0) } }
                .sorted { ($0.isManaged ? 1 : 0, $0.name.lowercased(), $0.id) < ($1.isManaged ? 1 : 0, $1.name.lowercased(), $1.id) }
            let selection = try selection(in: root(settingsText))
            defaultProvider = selection.provider
            defaultModel = selection.model
            if client == .hermes, let entry = inlineEntry(), let address = entry["base_url"] as? String,
               let model = (entry["default"] ?? entry["model"]) as? String, !model.isEmpty {
                let api = entry["api_mode"] as? String
                nodes.insert(AgentNode(id: AgentNode.inlineID, name: URL(string: address)?.host ?? address,
                                       api: api.map { name in AgentNode.API.allCases.first { client.apiName($0) == name } } ?? .chat,
                                       baseURL: address, models: [.init(id: model)]), at: 0)
            }
        } catch is LibraryIssue { throw Problem.unreadable }
    }

    private func node(id: String, _ value: Object) -> AgentNode? {
        let hermes = client == .hermes
        // 只覆盖内置提供商某几项设置的条目没有地址或模型，不是一条独立的线路。
        let address = hermes ? (value["base_url"] ?? value["url"] ?? value["api"]) : value["baseUrl"]
        guard let address = address as? String, !address.isEmpty else { return nil }
        let api = (hermes ? value["api_mode"] ?? value["transport"] : value["api"]) as? String
        var models: [AgentNode.Model] = []
        if let list = value["models"] as? [Any] {
            models = list.compactMap { item in
                if let id = item as? String { return .init(id: id) }
                guard let item = item as? Object, let id = (item["id"] ?? item["name"]) as? String,
                      (item["type"] as? String ?? "chat") == "chat" else { return nil }
                return model(id: id, item)
            }
        } else if let table = value["models"] as? Object {
            // 表里没有先后：默认模型排最前，其余按名称。
            let first = (value["default_model"] ?? value["model"]) as? String
            models = table.sorted { ($0.key == first ? 0 : 1, $0.key) < ($1.key == first ? 0 : 1, $1.key) }.map { model(id: $0.key, $0.value as? Object ?? [:]) }
        }
        guard !models.isEmpty else { return nil }
        return AgentNode(id: id, name: (value["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id,
                         api: api.map { name in AgentNode.API.allCases.first { client.apiName($0) == name } } ?? OfficialAPI.endpoint(id)?.api ?? .chat,
                         baseURL: address, models: models)
    }

    private func model(id: String, _ value: Object) -> AgentNode.Model {
        func number(_ key: String) -> Int { (value[key] as? NSNumber)?.intValue ?? 0 }
        let cost = value["cost"] as? Object
        func rate(_ key: String) -> Double { (cost?[key] as? NSNumber)?.doubleValue ?? 0 }
        let price = cost == nil ? nil : AgentNode.Model.Price(input: rate("input"), output: rate("output"),
                                                              cacheRead: rate("cacheRead"), cacheWrite: rate("cacheWrite"))
        return .init(id: id, contextWindow: client == .hermes ? number("context_length") : number("contextWindow"),
                     maxTokens: number("maxTokens"), price: price,
                     images: (value["input"] as? [String]).map { $0.contains("image") }, thinking: value["reasoning"] as? Bool)
    }

    /// Hermes 直接写在 model 一节里的接口：现在就在用的，或者切换到别处之前记下的。
    private func inlineEntry() -> Object? {
        func inline(_ value: Any?) -> Object? {
            guard let entry = value as? Object, let address = entry["base_url"] as? String, !address.isEmpty,
                  ["", AgentNode.inlineID].contains(entry["provider"] as? String ?? "") else { return nil }
            return entry
        }
        return inline((try? root(settingsText))?["model"]) ?? inline(remembered("#inline"))
    }

    private func selection(in settings: Object) -> (provider: String?, model: String?) {
        func text(_ value: Any?) -> String? { (value as? String).flatMap { $0.isEmpty ? nil : $0 } }
        switch client {
        case .pi:
            return (text(settings["defaultProvider"]), text(settings["defaultModel"]))
        case .openClaw:
            let model = ((settings["agents"] as? Object)?["defaults"] as? Object)?["model"]
            guard let reference = text(model) ?? text((model as? Object)?["primary"]) else { return (nil, nil) }
            guard let slash = reference.firstIndex(of: "/") else { return (nil, reference) }
            return (String(reference[..<slash]), String(reference[reference.index(after: slash)...]))
        case .hermes:
            if let name = text(settings["model"]) { return (nil, name) }
            let model = settings["model"] as? Object
            let provider = text(model?["provider"]).map { $0.hasPrefix("custom:") ? String($0.dropFirst(7)) : $0 }
            return (provider, text(model?["default"]) ?? text(model?["model"]))
        }
    }

    // MARK: 写入

    private func entry(_ node: AgentNode, api: AgentNode.API, key: String?, preserving old: Object?) -> Object {
        var value = old ?? [:]
        let hermes = client == .hermes
        value["name"] = node.name
        value[hermes ? "base_url" : "baseUrl"] = node.baseURL
        value[hermes ? "api_mode" : "api"] = client.apiName(api)
        if let key { value[hermes ? "api_key" : "apiKey"] = Self.escape(key, for: client) }
        if hermes {
            let existing = value["models"] as? Object ?? [:]
            value["models"] = Dictionary(uniqueKeysWithValues: node.models.map { model -> (String, Any) in
                var item = existing[model.id] as? Object ?? [:]
                if model.contextWindow > 0 { item["context_length"] = model.contextWindow }
                return (model.id, item)
            })
            // 表里没有先后，默认用哪个要单独写。
            value["default_model"] = node.models[0].id
        } else {
            let existing = (value["models"] as? [Object] ?? [])
            value["models"] = node.models.map { model in modelEntry(model, api: api, old: existing.first { $0["id"] as? String == model.id }) }
        }
        return value
    }

    /// Pi 与 OpenClaw 的模型一项。
    private func modelEntry(_ model: AgentNode.Model, api: AgentNode.API?, old: Object?) -> Object {
        var item = old ?? ["id": model.id, "name": model.id]
        if model.contextWindow > 0 { item["contextWindow"] = model.contextWindow }
        if model.maxTokens > 0 { item["maxTokens"] = model.maxTokens }
        if let price = model.price {
            var cost = item["cost"] as? Object ?? [:]
            cost["input"] = price.input; cost["output"] = price.output
            cost["cacheRead"] = price.cacheRead; cost["cacheWrite"] = price.cacheWrite
            item["cost"] = cost
        }
        if let images = model.images { item["input"] = images ? ["text", "image"] : ["text"] }
        if let thinking = model.thinking {
            item["reasoning"] = thinking
            // 新的 Claude 只接受自适应思考，Pi 对自定义提供商要写明；旧写法会被拒绝。
            if client == .pi, api == .messages, thinking, item["compat"] == nil, Self.needsAdaptiveThinking(model.id) {
                item["compat"] = ["forceAdaptiveThinking": true]
            }
        }
        return item
    }

    private func setDefault(provider: String, model: String, in files: inout Files) throws {
        // 从用户自己的设置切过来时记下原样，之后能恢复。只换模型不算；全局代理另有一份记录。
        if !AgentNode.isOurs(defaultProvider), ![defaultProvider, AgentNode.globalID].contains(provider) { try remember(selectionValue(in: root(files.settings))) }
        if client == .hermes, defaultProvider == nil || defaultProvider == AgentNode.inlineID, provider != AgentNode.inlineID, let entry = inlineEntry() {
            try remember(entry, as: "#inline")
        }
        try updateScope(selecting: "\(provider)/\(model)", in: &files)
        switch client {
        case .pi:
            try write(provider, at: ["defaultProvider"], to: &files.settings)
            try write(model, at: ["defaultModel"], to: &files.settings)
        case .openClaw:
            // 对象写法里还有备用模型，只换主模型。
            let current = ((try root(files.settings)["agents"] as? Object)?["defaults"] as? Object)?["model"]
            let path = ["agents", "defaults", "model"] + (current is Object ? ["primary"] : [])
            try write("\(provider)/\(model)", at: path, to: &files.settings)
        case .hermes:
            // 地址、协议和密钥都在提供商里；这里残留的旧值会盖过它们。
            var value = try root(files.settings)["model"] as? Object ?? [:]
            for key in ["base_url", "api_mode", "api_key", "api", "key_env", "key_cmd", "model", "context_length"] { value[key] = nil }
            value["default"] = model
            value["provider"] = provider
            try write(value, at: ["model"], to: &files.settings)
        }
        if settings == config { files.config = files.settings }
    }

    /// Pi 的 enabledModels 和 OpenClaw 的 modelPolicy.allow 是模型白名单：默认模型不在里面时，客户端会改用名单里的别的模型，
    /// 看起来就像切换没有生效。名单不为空时把选中的补进去，换走时再拿掉我们补的，用户自己列的不动。
    private func updateScope(selecting reference: String?, in files: inout Files) throws {
        guard let path = scopePath else { return }
        var value: Any? = try root(files.settings)
        for key in path { value = (value as? Object)?[key] }
        guard let list = value as? [String], !list.isEmpty else { return try remember(nil, as: "#allowed") }
        let added = Set(remembered("#allowed") as? [String] ?? [])
        var next = list.filter { !added.contains($0) || $0 == reference }, ours = added.filter { next.contains($0) }
        if let reference, !next.contains(where: { Self.scope($0, covers: reference, client: client) }) {
            next.append(reference)
            ours.insert(reference)
        }
        try remember(ours.isEmpty ? nil : ours.sorted(), as: "#allowed")
        if next != list { try write(next, at: path, to: &files.settings) }
        if settings == config { files.config = files.settings }
    }

    private var scopePath: [String]? {
        switch client {
        case .pi: ["enabledModels"]
        case .openClaw: ["agents", "defaults", "modelPolicy", "allow"]
        case .hermes: nil
        }
    }

    static func scope(_ pattern: String, covers reference: String, client: AgentClient) -> Bool {
        let pattern = pattern.lowercased(), reference = reference.lowercased()
        if pattern == reference { return true }
        if client == .openClaw { return pattern.hasSuffix("*") && reference.hasPrefix(pattern.dropLast()) }
        // Pi 允许在后面带思考程度：provider/model:high。其他通配写法不猜，补一条确切的，Pi 会自动去重。
        guard pattern.hasPrefix(reference + ":") else { return false }
        return ["off", "minimal", "low", "medium", "high", "xhigh", "max"].contains(String(pattern.dropFirst(reference.count + 1)))
    }

    /// Opus、Sonnet 从 4.6 起，Haiku 从 5 起，以及全部 Fable。
    public static func needsAdaptiveThinking(_ model: String) -> Bool {
        let parts = (model.lowercased().split(separator: "/").last ?? "").split(whereSeparator: { "-.@".contains($0) })
        guard let family = parts.firstIndex(where: { ["opus", "sonnet", "haiku", "fable"].contains($0) }) else { return false }
        if parts[family] == "fable" { return true }
        // 日期后缀（20251101）不是小版本号。
        let numbers = parts[(family + 1)...].prefix(2).compactMap { Int($0) }.filter { $0 < 100 }
        guard let major = numbers.first else { return false }
        let version = Double(major) + Double(numbers.dropFirst().first ?? 0) / 100
        return version >= (parts[family] == "haiku" ? 5 : 4.06)
    }

    private func restoreDefault(in files: inout Files) throws {
        try writeSelection(remembered(), in: &files)
        try updateScope(selecting: nil, in: &files)
    }

    private static func provider(of selection: Any?, client: AgentClient) -> String? {
        switch client {
        case .pi: (selection as? Object)?["defaultProvider"] as? String
        case .openClaw: reference(of: selection, client: client)?.split(separator: "/", maxSplits: 1).first.map(String.init)
        case .hermes: (selection as? Object)?["provider"] as? String
        }
    }

    private static func reference(of selection: Any?, client: AgentClient) -> String? {
        if client == .openClaw { return selection as? String ?? (selection as? Object)?["primary"] as? String }
        guard let selection = selection as? Object, let provider = provider(of: selection, client: client),
              let model = selection[client == .pi ? "defaultModel" : "default"] as? String else { return nil }
        return "\(provider)/\(model)"
    }

    /// 写回一份原样记下的选择；nil 表示去掉这项设置。
    private func writeSelection(_ saved: Any?, in files: inout Files) throws {
        switch client {
        case .pi:
            for key in ["defaultProvider", "defaultModel"] { try write((saved as? Object)?[key], at: [key], to: &files.settings) }
        case .openClaw:
            try write(saved, at: ["agents", "defaults", "model"], to: &files.settings)
        case .hermes:
            try write(saved, at: ["model"], to: &files.settings)
        }
        if settings == config { files.config = files.settings }
    }

    private func selectionValue(in settings: Object) -> Any? {
        switch client {
        case .pi: settings.filter { ["defaultProvider", "defaultModel"].contains($0.key) }
        case .openClaw: ((settings["agents"] as? Object)?["defaults"] as? Object)?["model"]
        case .hermes: settings["model"]
        }
    }

    private func write(_ value: Any?, at path: [String], to text: inout String?) throws {
        do {
            if client == .hermes {
                let node = try value.map { try Yams.compose(yaml: Yams.dump(object: $0, allowUnicode: true, sortKeys: true)) ?? [:] }
                text = try YAMLPatch.setting(path, to: node, in: text ?? "")
                return
            }
            func setting(_ path: ArraySlice<String>, in object: Object) throws -> Object {
                var object = object
                guard let key = path.first else { return object }
                if path.count == 1 { object[key] = value; return object }
                guard object[key] == nil || object[key] is Object else { throw Problem.unreadable }
                if value == nil, object[key] == nil { return object }
                object[key] = try setting(path.dropFirst(), in: object[key] as? Object ?? [:])
                return object
            }
            let base = text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? "{}\n"
            guard let merged = JSONCEditor.merge(baseText: base, target: try setting(path[...], in: root(text)), json5: client == .openClaw)
            else { throw Problem.unreadable }
            text = merged
        } catch let problem as Problem { throw problem } catch { throw Problem.unreadable }
    }

    /// 两个文件都核对过没有被别处改动才写；第二个写失败时把第一个恢复原样。
    private func commit(_ files: Files) throws {
        let restarts: RestartClient? = switch client { case .pi: .pi; case .hermes: .hermes; case .openClaw: nil }
        if let restarts { ClientConfigHistory.shared.begin(restarts) }
        defer { if let restarts { ClientConfigHistory.shared.end(restarts) } }
        guard try Self.read(config) == configText, try Self.read(settings) == settingsText else { throw Problem.conflict }
        let configChanged = files.config != configText
        if configChanged, let text = files.config { try Self.write(text, to: config) }
        guard settings != config, files.settings != settingsText, let text = files.settings else { return }
        do { try Self.write(text, to: settings) } catch {
            if configChanged {
                if let configText { try Self.write(configText, to: config) } else { try? FileManager.default.removeItem(at: config) }
            }
            throw error
        }
    }

    // MARK: 切换前的默认模型

    private func remembered(_ part: String = "") -> Any? { memory.value(config.path + part) }
    private func remember(_ value: Any?, as part: String = "") throws { try memory.set(value, config.path + part) }

    // MARK: 文件

    private static func read(_ url: URL) throws -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else { throw Problem.storage }
        return text
    }

    /// 原子替换。配置是符号链接（dotfiles 仓库）时写到它指向的文件，权限沿用原文件；新文件只有自己可读。
    static func write(_ text: String, to url: URL) throws {
        let fm = FileManager.default, target = url.resolvingSymlinksInPath()
        let mode = (try? fm.attributesOfItem(atPath: target.path))?[.posixPermissions] ?? 0o600
        do {
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { throw Problem.storage }
        let temporary = target.deletingLastPathComponent().appendingPathComponent(".aiusage-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: temporary) }
        guard fm.createFile(atPath: temporary.path, contents: Data(text.utf8), attributes: [.posixPermissions: mode]),
              rename(temporary.path, target.path) == 0 else { throw Problem.storage }
    }

    /// 三家都会展开值里的环境变量，密钥里的 `$` 要按各自的规则写成字面量。
    private static func escape(_ key: String, for client: AgentClient) -> String {
        switch client {
        case .pi:
            let text = key.replacingOccurrences(of: "$", with: "$$")
            return text.hasPrefix("!") ? "$" + text : text
        case .openClaw: return key.replacingOccurrences(of: "${", with: "$${")
        case .hermes: return key
        }
    }

    private static func unescape(_ value: String, for client: AgentClient) -> String? {
        switch client {
        case .pi:
            if value.hasPrefix("!") { return nil }
            let text = value.replacingOccurrences(of: "$$", with: "\u{0}").replacingOccurrences(of: "$!", with: "!")
            return text.contains("$") ? nil : text.replacingOccurrences(of: "\u{0}", with: "$")
        case .openClaw:
            let text = value.replacingOccurrences(of: "$${", with: "\u{0}")
            return text.contains("${") ? nil : text.replacingOccurrences(of: "\u{0}", with: "${")
        case .hermes: return value.contains("${") ? nil : value
        }
    }
}

extension AgentClient {
    /// nil 表示这个客户端的自定义提供商不支持该协议。
    public func apiName(_ api: AgentNode.API) -> String? {
        guard self == .hermes else { return api.rawValue }
        switch api {
        case .chat: return "chat_completions"
        case .responses: return "codex_responses"
        case .messages: return "anthropic_messages"
        case .gemini: return nil
        }
    }
}
