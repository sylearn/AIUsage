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
        public init(id: String, contextWindow: Int = 0, maxTokens: Int = 0, price: Price? = nil) {
            self.id = id; self.contextWindow = contextWindow; self.maxTokens = maxTokens; self.price = price
        }
    }

    public static let prefix = "aiusage-"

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
    /// 切换前的默认模型存放处，关闭时据此恢复。
    private let memory: URL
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
        memory = URL(fileURLWithPath: environment.homeDirectory).appendingPathComponent(".config/aiusage/agent-defaults.json")
        configText = try Self.read(config)
        settingsText = settings == config ? configText : try Self.read(settings)
        try load()
    }

    /// 节点当前的密钥，仅供连通性测试和余额查询使用。写成环境变量引用或命令的取不到。
    public func key(for node: AgentNode) -> String? {
        guard let entry = try? providers()[node.id] as? Object,
              let value = (client == .hermes ? entry["api_key"] : entry["apiKey"]) as? String, !value.isEmpty else { return nil }
        return Self.unescape(value, for: client)
    }

    public func usesDefault(_ node: AgentNode) -> Bool { defaultProvider == node.id }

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

    /// 新会话用这个节点的这个模型。用户自己在客户端里加的提供商也可以选。
    public func select(_ node: AgentNode, model: String) throws {
        guard nodes.contains(where: { $0.id == node.id }), node.models.contains(where: { $0.id == model }) else { throw Problem.invalid }
        var files = Files(config: configText, settings: settingsText)
        try setDefault(provider: node.id, model: model, in: &files)
        try commit(files)
    }

    /// 恢复切换之前的默认模型；没有记录时去掉这项设置，由客户端自己决定。
    public func clearSelection() throws {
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

    private func providers() throws -> Object {
        var value: Any? = try root(configText)
        for key in providerPath { value = (value as? Object)?[key] }
        if value == nil || value is NSNull { return [:] }
        guard let table = value as? Object else { throw Problem.unreadable }
        return table
    }

    private mutating func load() throws {
        do {
            nodes = try providers().compactMap { id, value in (value as? Object).flatMap { node(id: id, $0) } }
                .sorted { ($0.isManaged ? 1 : 0, $0.name.lowercased(), $0.id) < ($1.isManaged ? 1 : 0, $1.name.lowercased(), $1.id) }
            let selection = try selection(in: root(settingsText))
            defaultProvider = selection.provider
            defaultModel = selection.model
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
                         api: api.map { name in AgentNode.API.allCases.first { client.apiName($0) == name } } ?? .chat,
                         baseURL: address, models: models)
    }

    private func model(id: String, _ value: Object) -> AgentNode.Model {
        func number(_ key: String) -> Int { (value[key] as? NSNumber)?.intValue ?? 0 }
        let cost = value["cost"] as? Object
        func rate(_ key: String) -> Double { (cost?[key] as? NSNumber)?.doubleValue ?? 0 }
        let price = cost == nil ? nil : AgentNode.Model.Price(input: rate("input"), output: rate("output"),
                                                              cacheRead: rate("cacheRead"), cacheWrite: rate("cacheWrite"))
        return .init(id: id, contextWindow: client == .hermes ? number("context_length") : number("contextWindow"),
                     maxTokens: number("maxTokens"), price: price)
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
            value["models"] = node.models.map { model -> Object in
                var item = existing.first { $0["id"] as? String == model.id } ?? ["id": model.id, "name": model.id]
                if model.contextWindow > 0 { item["contextWindow"] = model.contextWindow }
                if model.maxTokens > 0 { item["maxTokens"] = model.maxTokens }
                if let price = model.price {
                    var cost = item["cost"] as? Object ?? [:]
                    cost["input"] = price.input; cost["output"] = price.output
                    cost["cacheRead"] = price.cacheRead; cost["cacheWrite"] = price.cacheWrite
                    item["cost"] = cost
                }
                return item
            }
        }
        return value
    }

    private func setDefault(provider: String, model: String, in files: inout Files) throws {
        // 从用户自己的设置切过来时记下原样，之后能恢复。
        if defaultProvider?.hasPrefix(AgentNode.prefix) != true { try remember(selectionValue(in: root(files.settings))) }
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

    private func restoreDefault(in files: inout Files) throws {
        let saved = remembered()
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

    private func remembered() -> Any? {
        let all = (try? Data(contentsOf: memory)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? Object }
        return all?[config.path]
    }

    private func remember(_ value: Any?) throws {
        var all = (try? Data(contentsOf: memory)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? Object } ?? [:]
        all[config.path] = value
        guard JSONSerialization.isValidJSONObject(all),
              let data = try? JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys]) else { throw Problem.storage }
        // Hermes 的 model 一节可能带着密钥。
        try Self.write(String(decoding: data, as: UTF8.self), to: memory)
    }

    // MARK: 文件

    private static func read(_ url: URL) throws -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else { throw Problem.storage }
        return text
    }

    /// 原子替换。配置是符号链接（dotfiles 仓库）时写到它指向的文件，权限沿用原文件；新文件只有自己可读。
    private static func write(_ text: String, to url: URL) throws {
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
