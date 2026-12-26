import Foundation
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

    public init(name: String = "", api: API = .chat, baseURL: String = "", models: [String] = []) {
        self.id = "aiusage-" + UUID().uuidString.lowercased()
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

    public func save(_ node: HarnessNode, key: String?, select model: String?) throws {
        let old = nodes.first { $0.id == node.id }
        if let model, !node.models.contains(model) { throw Problem.invalid }
        if key == nil && old?.baseURL != node.baseURL { throw Problem.credentials }
        if let key, key.isEmpty || key.contains("\n") || key.contains("\r") { throw Problem.credentials }
        if defaultProvider == node.id, model == nil, !node.models.contains(defaultModel ?? "") { throw Problem.invalid }
        try update(node, key: key, selection: model, remove: false)
    }

    public func remove(_ node: HarnessNode) throws {
        guard nodes.contains(node) else { throw Problem.conflict }
        try update(node, key: nil, selection: nil, remove: true)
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

        let active = rows.firstIndex { $0["id"]?.string == "agent-default-model" }
        if let selection {
            let position = active ?? rows.count
            if active == nil { rows.append(["id": "agent-default-model"]) }
            var values = rows[position]["config"]?.mapping ?? [:]
            if defaultProvider != node.id || defaultModel != selection { values["reasoningEffort"] = nil }
            values["provider"] = Node(node.id)
            values["model"] = Node(selection, .implicit, .doubleQuoted)
            rows[position]["config"] = .mapping(values)
        } else if remove, defaultProvider == node.id, let active {
            rows.remove(at: active)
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
        if previous == nil && refs[node.keyRef] != nil { throw Problem.conflict }
        if remove { refs[node.keyRef] = nil }
        if let key { refs[node.keyRef] = Node(key, .implicit, .doubleQuoted) }
        credentials["refs"] = .mapping(refs)
        let vaultData = try encode(credentials)
        guard try read(patch) == original, try read(vault) == oldVault else { throw Problem.conflict }
        let changeKey = key != nil || (remove && oldVault != nil)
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
