import CryptoKit
import Foundation

// MARK: - 谁还在用旧配置
// 客户端大多只在启动时读一次配置。AIUsage 改完文件，开着的那些照旧走老路，用户却以为已经换好了。
// 这里记下每次改动前后的样子，再对照进程的启动时间，就知道谁还在用旧的；改回原样的不算。
//
// 各家的行为是拿真程序试出来的（2027-01-02）：
//   • Codex 0.166 / 0.180：开着的会话一直用旧的。同一个程序里新开的会话会读新地址，却还带着旧登录，所以要整个重启。
//   • OpenCode 1.19.6：新开的会话也用旧的，重启才行。2.7.0 自己会重新读：新会话用新的，开着的会话仍用原来的模型。
//   • Claude Code 2.1.358：env 里新增和改掉的马上生效；去掉的、ANTHROPIC_MODEL、默认模型和思考强度要重启。
//   • Pi 1.12：开着的会话用旧的，输入 /new 就换成新的。
//   • Hermes 0.15.2：终端里的一直用旧节点，/new 也不换；网关每轮都重新读。
//   • Harness 0.4.0-rc.2：自己会重新读。新对话用新的，开始过的对话记着自己的节点和模型，重启也不换；密钥和地址改了马上生效。
//   • OpenClaw 2026.12.27：网关自己会重新读，开着的对话也跟着换。

/// 会被 AIUsage 改配置的客户端。
public enum RestartClient: String, CaseIterable, Codable, Sendable, Identifiable {
    case codex, claude, opencode, pi, hermes, gemini, harness, openclaw
    public var id: String { rawValue }
}

/// 一个开着的客户端，离用上新配置还差哪一步。
public enum ConfigStanding: Int, Comparable, Sendable {
    /// 已经在用新的。
    case current
    /// 新开一个对话就能用上，开着的对话不变。
    case newSession
    /// 要重启。
    case restart
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// 一份配置里和重启有关的部分。值都是摘要，不留密钥原文。
typealias ClientConfigValues = [String: String]

extension RestartClient {
    /// 这几项 Claude Code 只在启动时读，其余 env 会热更新。
    private static let startOnlyVariables: Set = ["env.NODE_EXTRA_CA_CERTS", "env.ANTHROPIC_MODEL"]

    private func isLive(_ name: String) -> Bool { self == .claude && name.hasPrefix("env.") && !Self.startOnlyVariables.contains(name) }

    /// 启动时读到 start、之后文件依次变成 later 的进程，现在差哪一步。reloads 是 OpenCode 2：它自己会重新读。
    func standing(from start: ClientConfigValues, through later: [ClientConfigValues], reloads: Bool = false) -> ConfigStanding {
        guard let now = later.last else { return .current }
        var used = start
        // 热更新只会新增和覆盖，去掉的那几项还留在进程里。
        for step in later { for (name, value) in step where isLive(name) { used[name] = value } }
        let changed = Set(used.keys).union(now.keys).filter { used[$0] != now[$0] }
        guard !changed.isEmpty else { return .current }
        switch self {
        case .openclaw: return .current
        case .pi: return .newSession
        case .harness: return changed.contains("selection") ? .newSession : .current
        case .opencode where reloads: return changed.contains { !$0.hasPrefix("login.") } ? .newSession : .current
        default: return .restart
        }
    }

    func configValues(_ environment: SessionEnvironment) -> ClientConfigValues {
        let home = URL(fileURLWithPath: environment.homeDirectory, isDirectory: true)
        switch self {
        case .codex: return Self.codex(home.appendingPathComponent(".codex"))
        case .claude: return Self.claude(home.appendingPathComponent(".claude/settings.json"))
        case .opencode: return Self.openCode(environment)
        case .pi: return Self.pi(URL(fileURLWithPath: environment.root(of: .pi)))
        case .hermes: return Self.hermes(URL(fileURLWithPath: environment.root(of: .hermes)))
        case .gemini:
            let login = FileManager.default.contents(atPath: home.appendingPathComponent(".gemini/oauth_creds.json").path)
            return ["login": login.flatMap(GeminiLoginFile.email(in:)).map(digest) ?? (login == nil ? "none" : "unknown")]
        case .harness: return Self.harness(URL(fileURLWithPath: environment.root(of: .harness)))
        case .openclaw:
            let settings = Self.object(URL(fileURLWithPath: environment.root(of: .openclaw)).appendingPathComponent("openclaw.json")) ?? [:]
            return settings.filter { ["models", "agents", "env", "auth"].contains($0.key) }.mapValues { digest(Self.canonical($0)) }
        }
    }

    // MARK: 读取

    /// 只看连到哪里、用谁的身份。模型、MCP 这些新会话会自己读，不用重启。
    private static func codex(_ folder: URL) -> ClientConfigValues {
        let keys: Set = ["openai_base_url", "chatgpt_base_url", "model_provider", "forced_login_method", "model_catalog_json"]
        var values: ClientConfigValues = [:], table: String?, providers: [String] = []
        for line in lines(folder.appendingPathComponent("config.toml")) {
            if line.hasPrefix("[") { table = line }
            if let table {
                if table.hasPrefix("[model_providers") { providers.append(line) }
            } else if let equals = line.firstIndex(of: "=") {
                let key = line[..<equals].trimmingCharacters(in: .whitespaces)
                guard keys.contains(key) else { continue }
                let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
                values[key] = digest(value)
                // 目录文件的路径不变，内容会变。
                if key == "model_catalog_json" {
                    let path = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    values["model_catalog"] = FileManager.default.contents(atPath: path).map(digest)
                }
            }
        }
        if !providers.isEmpty { values["model_providers"] = digest(providers.joined(separator: "\n")) }
        let auth = folder.appendingPathComponent("auth.json")
        // 令牌会自己刷新，只认是哪个账号。
        if let key = object(auth)?["OPENAI_API_KEY"] as? String, !key.isEmpty { values["key"] = digest(key) }
        if let login = CodexLoginFiles.read(auth.path) { values["account"] = digest(login.identity.key ?? "unknown") }
        let variables = lines(folder.appendingPathComponent(".env"))
        if !variables.isEmpty { values["env"] = digest(variables.sorted().joined(separator: "\n")) }
        return values
    }

    private static func claude(_ file: URL) -> ClientConfigValues {
        let settings = object(file) ?? [:]
        var values: ClientConfigValues = [:]
        for (name, value) in settings["env"] as? [String: Any] ?? [:] { values["env." + name] = digest("\(value)") }
        for name in ["model", "effortLevel"] { if let value = settings[name] { values[name] = digest("\(value)") } }
        return values
    }

    private static func openCode(_ environment: SessionEnvironment) -> ClientConfigValues {
        var values: ClientConfigValues = [:]
        let layers = OpenCodeConfigResolver(homeDirectory: environment.homeDirectory, environment: environment.variables).resolve().globalLayers
        for layer in layers where layer.exists {
            for (name, value) in object(URL(fileURLWithPath: layer.path)) ?? [:] where name != "$schema" { values["\(layer.fileName).\(name)"] = digest(canonical(value)) }
        }
        let auth = URL(fileURLWithPath: environment.openCodeDataDirectory).appendingPathComponent("auth.json")
        values.merge(logins(auth)) { $1 }
        return values
    }

    private static func pi(_ folder: URL) -> ClientConfigValues {
        var values = logins(folder.appendingPathComponent("auth.json"))
        let settings = object(folder.appendingPathComponent("settings.json")) ?? [:]
        for name in ["defaultProvider", "defaultModel"] { if let value = settings[name] { values[name] = digest("\(value)") } }
        if let providers = object(folder.appendingPathComponent("models.json"))?["providers"] { values["providers"] = digest(canonical(providers)) }
        return values
    }

    private static func hermes(_ folder: URL) -> ClientConfigValues {
        var sections: [String: [String]] = [:], current: String?
        for line in lines(folder.appendingPathComponent("config.yaml"), trimming: false) {
            if let first = line.first, first != " ", first != "-", let colon = line.firstIndex(of: ":") { current = String(line[..<colon]) }
            if let current, ["model", "providers", "custom_providers"].contains(current) { sections[current, default: []].append(line) }
        }
        var values = sections.mapValues { digest($0.joined(separator: "\n")) }
        // 同一提供商有几份登录时先用哪一份。令牌自己刷新不算。
        for (provider, rows) in object(folder.appendingPathComponent("auth.json"))?["credential_pool"] as? [String: Any] ?? [:] {
            let order = (rows as? [[String: Any]] ?? []).sorted { ($0["priority"] as? Int ?? 0) < ($1["priority"] as? Int ?? 0) }
            values["login." + provider] = digest(order.map { "\($0["id"] ?? $0["label"] ?? "")" }.joined(separator: "\n"))
        }
        return values
    }

    /// 每个配置档选中的来源和模型，单独记成 selection；节点内容和密钥改了它会自己重新读。
    private static func harness(_ folder: URL) -> ClientConfigValues {
        let root = folder.appendingPathComponent("profiles")
        var selection: [String] = [], content: [String] = []
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted() {
            let all = lines(root.appendingPathComponent(name + "/cordis.patch.yml"), trimming: false)
            guard !all.isEmpty else { continue }
            // 顶层是一串以「- 」开头的条目。
            let entries = all.reduce(into: [[String]]()) { list, line in if line.hasPrefix("-") || list.isEmpty { list.append([line]) } else { list[list.count - 1].append(line) } }
            func isSelection(_ entry: [String]) -> Bool {
                entry.contains { $0.trimmingCharacters(in: CharacterSet(charactersIn: " -")).replacingOccurrences(of: "[\"']", with: "", options: .regularExpression) == "id: agent-default-model" }
            }
            let chosen = entries.filter(isSelection).flatMap { $0 }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " -")) }
            selection.append(name + "\n" + chosen.filter { $0.hasPrefix("provider:") || $0.hasPrefix("model:") }.sorted().joined(separator: "\n"))
            content.append(name + "\n" + entries.filter { !isSelection($0) }.flatMap { $0 }.joined(separator: "\n"))
        }
        var values = ["selection": digest(selection.joined(separator: "\n")), "content": digest(content.joined(separator: "\n"))]
        values["keys"] = FileManager.default.contents(atPath: folder.appendingPathComponent(".credentials.yaml").path).map(digest)
        return values
    }

    /// 存着的登录：密钥变了算变，令牌自己刷新不算。
    private static func logins(_ file: URL) -> ClientConfigValues {
        (object(file) ?? [:]).reduce(into: [:]) { values, item in
            let entry = item.value as? [String: Any]
            values["login." + item.key] = digest(entry?["key"] as? String ?? entry?["accountId"] as? String ?? entry?["type"] as? String ?? "login")
        }
    }

    private static func lines(_ file: URL, trimming: Bool = true) -> [String] {
        guard let data = FileManager.default.contents(atPath: file.path) else { return [] }
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { line in
            let text = line.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, !text.hasPrefix("#") else { return nil }
            return trimming ? text : String(line)
        }
    }

    private static func object(_ file: URL) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: file.path) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: .json5Allowed) as? [String: Any]
    }

    private static func canonical(_ value: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])).map { String(decoding: $0, as: UTF8.self) } ?? "\(value)"
    }
}

private func digest(_ text: String) -> String { digest(Data(text.utf8)) }
private func digest(_ data: Data) -> String { SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined() }

/// 每个客户端的配置改动记录。改文件的地方在前后各叫一次 begin / end；没有 start 过（命令行工具、测试）时什么都不做。
public final class ClientConfigHistory: @unchecked Sendable {
    public static let shared = ClientConfigHistory()
    /// 有客户端的配置真的变了。可能在任意线程发出。
    public static let didChange = Notification.Name("ClientConfigHistory.didChange")

    private struct Entry: Codable { var date: Date; var values: ClientConfigValues }
    private static let key = "clientConfigHistory"

    private let lock = NSLock()
    private var defaults: UserDefaults?
    private var environment = SessionEnvironment()
    private var entries: [String: [Entry]] = [:]
    private var depth: [RestartClient: Int] = [:]

    public init() {}

    public func start(defaults: UserDefaults = .standard, environment: SessionEnvironment = SessionEnvironment()) {
        lock.withLock {
            self.defaults = defaults
            self.environment = environment
            entries = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: [Entry]].self, from: $0) } ?? [:]
        }
    }

    /// 准备改这个客户端的配置。可以嵌套，只有最外面一层算数。
    public func begin(_ client: RestartClient) {
        lock.withLock {
            guard defaults != nil else { return }
            depth[client, default: 0] += 1
            guard depth[client] == 1 else { return }
            let values = client.configValues(environment)
            guard let last = entries[client.rawValue]?.indices.last else {
                entries[client.rawValue] = [Entry(date: .distantPast, values: values)]
                return
            }
            // 上次之后被用户或客户端自己改过：那是他们知道的改动，不算在我们头上。
            entries[client.rawValue]?[last].values = values
        }
    }

    public func end(_ client: RestartClient) {
        let changed = lock.withLock { () -> Bool in
            guard let defaults, let level = depth[client], level > 0 else { return false }
            depth[client] = level - 1
            guard level == 1 else { return false }
            let values = client.configValues(environment)
            guard var list = entries[client.rawValue], list.last?.values != values else { return false }
            list.append(Entry(date: Date(), values: values))
            entries[client.rawValue] = list.suffix(40)
            defaults.set(try? JSONEncoder().encode(entries), forKey: Self.key)
            return true
        }
        if changed { NotificationCenter.default.post(name: Self.didChange, object: nil, userInfo: ["client": client.rawValue]) }
    }

    /// 改的内容不影响开着的会话时用：照常写，但不算一次改动。
    /// 全局代理运行中换节点就是这样：入口没变，只是顺带更新窗口大小，开着的会话已经走新节点了。
    public func quietly<T>(_ client: RestartClient, _ write: () throws -> T) rethrows -> T {
        begin(client)
        defer {
            lock.withLock {
                if defaults != nil, let level = depth[client], level > 0 {
                    depth[client] = level - 1
                    if level == 1, let last = entries[client.rawValue]?.indices.last {
                        entries[client.rawValue]?[last].values = client.configValues(environment)
                        defaults?.set(try? JSONEncoder().encode(entries), forKey: Self.key)
                    }
                }
            }
        }
        return try write()
    }

    /// AIUsage 最近一次改动它的时间；没改过是 nil。
    public func lastChange(_ client: RestartClient) -> Date? {
        lock.withLock { entries[client.rawValue].flatMap { $0.count > 1 ? $0.last?.date : nil } }
    }

    /// 在这个时间启动的进程，离用上新配置差哪一步。
    public func standing(_ client: RestartClient, startedAt start: Date, reloads: Bool = false) -> ConfigStanding {
        lock.withLock {
            guard let list = entries[client.rawValue], !list.isEmpty else { return .current }
            let index = list.lastIndex { $0.date <= start } ?? 0
            return client.standing(from: list[index].values, through: list[(index + 1)...].map(\.values), reloads: reloads)
        }
    }

    public func standing(_ process: ClientProcess) -> ConfigStanding { standing(process.client, startedAt: process.started, reloads: process.reloads) }
}
