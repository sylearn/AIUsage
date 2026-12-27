import Foundation
import TOMLDecoder
import Yams
import QuotaBackend

/// 一种 MCP 配置格式。客户端只需在 ClientLayout 里选用格式；Gemini CLI、Cursor 等
/// 使用 `mcpServers` JSON 的客户端可以直接复用 `.claudeJSON`。
struct MCPFormat: Sendable {
    /// yaml 是 Harness 的补丁写法；yamlMap 是普通的「名称 → 定义」表。
    enum Syntax: Sendable { case toml, json, jsonc, json5, yaml, yamlMap }
    enum Stdio: Sendable {
        /// `{"type": "stdio", "command": "x", "args": [...]}`
        case split(type: String?)
        /// `{"type": "local", "command": ["x", ...]}`
        case commandArray(type: String)
    }
    let syntax: Syntax
    /// 服务表所在的键：`mcp_servers`、`mcpServers` 或 `mcp`。
    let section: String
    let remoteType: String
    /// 写明连接方式的键；nil 表示客户端按有没有 url 自己判断。
    var typeKey: String? = "type"
    let stdio: Stdio
    /// OpenCode v2 把服务嵌在 `mcp.servers` 下。
    let nestedServers: Bool
    let reservedNames: Set<String>
    /// Claude Code 的 `projects[路径].mcpServers`。
    let projectScopes: Bool
    /// 服务只可能在 `servers` 下，同级的其他键是别的设置。
    var alwaysNested = false

    static let codexTOML = Self(syntax: .toml, section: "mcp_servers", remoteType: "http", stdio: .split(type: "stdio"),
                                nestedServers: false, reservedNames: [], projectScopes: false)
    static let claudeJSON = Self(syntax: .json, section: "mcpServers", remoteType: "http", stdio: .split(type: "stdio"),
                                 nestedServers: false, reservedNames: [], projectScopes: true)
    static let openCodeJSONC = Self(syntax: .jsonc, section: "mcp", remoteType: "remote", stdio: .commandArray(type: "local"),
                                    nestedServers: true, reservedNames: ["servers", "timeout"], projectScopes: false)
    static let harnessYAML = Self(syntax: .yaml, section: "transport", remoteType: "streamable-http", stdio: .split(type: "stdio"),
                                  nestedServers: false, reservedNames: [], projectScopes: false)
    static let piJSON = Self(syntax: .jsonc, section: "mcpServers", remoteType: "http", typeKey: nil, stdio: .split(type: nil),
                             nestedServers: false, reservedNames: [], projectScopes: false)
    static let openClawJSON5 = Self(syntax: .json5, section: "mcp", remoteType: "streamable-http", typeKey: "transport", stdio: .split(type: nil),
                                    nestedServers: true, reservedNames: [], projectScopes: false, alwaysNested: true)
    static let hermesYAML = Self(syntax: .yamlMap, section: "mcp_servers", remoteType: "http", typeKey: nil, stdio: .split(type: nil),
                                 nestedServers: false, reservedNames: [], projectScopes: false)
}

/// 新装的 TOML 服务用标记块管理；纳管的原有条目按其原始声明移除。
struct MCPDocument {
    typealias Object = [String: Any]
    let text: String, format: MCPFormat
    let modern: Bool
    let root: Object
    let entries: Object
    /// Claude Code 的项目级（local scope）服务，按项目路径分组；只读展示。
    let projectEntries: [String: Object]

    /// 一次编辑的结果：写入的数据、Codex 标记块指纹、给预览看的条目原文、被移除的原文。
    struct Edit {
        let data: Data, blockHash: String?, snippet: String?, removed: String?
    }

    init(_ data: Data?, format: MCPFormat, modern: Bool) throws {
        guard let text = data.map({ String(data: $0, encoding: .utf8) }) ?? ([.toml, .yaml, .yamlMap].contains(format.syntax) ? "" : "{}") else { throw LibraryIssue.invalid }
        self.text = text; self.format = format
        var projects: [String: Object] = [:]
        if format.syntax == .toml {
            do {
                let table = try TOMLTable(source: text)
                root = [:]
                entries = table.contains(key: format.section) ? try Object(table.table(forKey: format.section)) : [:]
            } catch { throw LibraryIssue.invalid }
            self.modern = false
        } else if format.syntax == .yaml {
            root = [:]
            entries = try HarnessServers(text).entries
            self.modern = false
        } else if format.syntax == .yamlMap {
            guard let value = try YAMLPatch.compose(text).any as? Object else { throw LibraryIssue.invalid }
            root = value
            guard value[format.section] == nil || value[format.section] is NSNull || value[format.section] is Object else { throw LibraryIssue.invalid }
            entries = value[format.section] as? Object ?? [:]
            self.modern = false
        } else {
            if format.syntax == .json {
                guard let value = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object else { throw LibraryIssue.invalid }
                root = value
            } else {
                guard let value = JSONCEditor.parseObject(text, json5: format.syntax == .json5) else { throw LibraryIssue.invalid }
                root = value
            }
            if format.projectScopes {
                for (project, settings) in root["projects"] as? Object ?? [:] {
                    if let servers = (settings as? Object)?[format.section] as? Object, !servers.isEmpty { projects[project] = servers }
                }
            }
            let key = format.section
            guard root[key] == nil || root[key] is Object else { throw LibraryIssue.invalid }
            let section = root[key] as? Object ?? [:]
            self.modern = format.nestedServers && (format.alwaysNested || modern || (section["servers"] as? Object)?["type"] == nil && section["servers"] is Object)
            if self.modern {
                guard section["servers"] == nil || section["servers"] is Object else { throw LibraryIssue.invalid }
                var all = format.alwaysNested ? [:] : section.filter { !["servers", "timeout"].contains($0.key) }
                if let servers = section["servers"] as? Object { all.merge(servers) { _, upper in upper } }
                entries = all
            } else { entries = section }
        }
        projectEntries = projects
    }

    func digest(_ name: String) -> String? {
        guard let value = entries[name], JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return ToolRules.digest(data)
    }

    /// 在纳管预览中区分同名服务；不展示 URL 路径、查询参数、凭据或命令参数。
    func endpointLabel(_ name: String) -> String? { Self.summarize(entries[name]).endpoint }

    func summary(_ name: String) -> ToolSummary { Self.summarize(entries[name]) }

    /// 三种格式的字段名不同：Claude/Codex 用 args、env，OpenCode 把参数放进 command 数组、用 environment；
    /// Codex 的远程服务用 http_headers / env_http_headers。只计数，不取值。
    static func summarize(_ value: Any?) -> ToolSummary {
        var summary = ToolSummary()
        guard let server = value as? Object else { return summary }
        if let url = server["url"] as? String {
            summary.transport = .http
            summary.endpoint = URLComponents(string: url)?.host
        } else if server["command"] != nil {
            summary.transport = .stdio
            let command = server["command"] as? [Any]
            let executable = (server["command"] as? String) ?? (command?.first as? String)
            if let executable, !executable.isEmpty, !executable.contains(where: \.isWhitespace) {
                summary.endpoint = (executable as NSString).lastPathComponent
            }
            summary.arguments = (server["args"] as? [Any])?.count ?? max(0, (command?.count ?? 1) - 1)
        }
        summary.environment = ((server["env"] ?? server["environment"]) as? Object)?.count ?? 0
        summary.headers = ((server["headers"] as? Object)?.count ?? 0) + ((server["http_headers"] as? Object)?.count ?? 0)
            + ((server["env_http_headers"] as? Object)?.count ?? 0)
        return summary
    }

    /// 从已有条目还原连接方式，供装到别的客户端。认不出的写法返回 nil。
    static func payload(of server: Object) -> ToolPayload? {
        if let url = server["url"] as? String { return ToolRules.https(url) ? .http(url) : nil }
        if let command = server["command"] as? [Any] {
            let parts = command.compactMap { $0 as? String }
            guard parts.count == command.count, let first = parts.first else { return nil }
            return .stdio(first, Array(parts.dropFirst()))
        }
        guard let command = server["command"] as? String else { return nil }
        let arguments = server["args"] as? [Any] ?? [], parts = arguments.compactMap { $0 as? String }
        return parts.count == arguments.count ? .stdio(command, parts) : nil
    }

    func edited(name: String, payload: ToolPayload?, marker: UUID, blockHash: String?, adopted: Bool = false) throws -> Edit {
        guard (adopted && payload == nil) || ToolRules.name(name) else { throw LibraryIssue.unsafe }
        if adopted, [.json, .jsonc, .json5].contains(format.syntax),
           JSONCEditor.parseObject(text, rejectingDuplicateKeys: true, json5: format.syntax == .json5) == nil {
            throw LibraryIssue("This configuration contains ambiguous or unreadable keys.", "此配置有重复键或无法确认的内容，未改动。")
        }
        if payload != nil, entries[name] != nil { throw LibraryIssue.occupied }
        if format.reservedNames.contains(name) { throw LibraryIssue.unsafe }
        var value: Object?, toml = ""
        if let payload {
            func quote(_ s: String) throws -> String {
                let data = try JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes])
                return String(decoding: data, as: UTF8.self)
            }
            switch payload {
            case let .http(url) where ToolRules.https(url):
                value = ["url": url]
                if let key = format.typeKey { value?[key] = format.remoteType }
                toml = "url = " + (try quote(url))
            case let .stdio(command, args) where !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                !([command] + args).contains(where: { $0.contains("\0") }):
                switch format.stdio {
                case let .commandArray(type): value = ["type": type, "command": [command] + args]
                case let .split(type):
                    value = ["command": command, "args": args]
                    if let type { value?["type"] = type }
                }
                toml = "command = " + (try quote(command)) + "\nargs = [" + (try args.map(quote)).joined(separator: ", ") + "]"
            default: throw LibraryIssue.unsafe
            }
        }
        let result: String, hash: String?, snippet: String?
        var removed: String?
        if format.syntax == .yaml { return try editedHarness(name: name, value: value) }
        if format.syntax == .yamlMap { return try editedMap(name: name, value: value) }
        if format.syntax == .toml {
            let start = "\n# AIUsage MCP \(marker) begin\n", end = "\n# AIUsage MCP \(marker) end\n"
            if value != nil {
                let table = "[\(format.section).\(name)]\n" + toml
                let block = start + table + end
                result = text + block
                hash = ToolRules.digest(Data(block.utf8)); snippet = table
            } else if adopted {
                let removal = try ExistingCodexServer.removing(name, from: text)
                return Edit(data: removal.data, blockHash: nil, snippet: nil, removed: removal.removed)
            } else {
                guard let a = text.range(of: start), let b = text.range(of: end, range: a.upperBound..<text.endIndex),
                      ToolRules.digest(Data(text[a.lowerBound..<b.upperBound].utf8)) == blockHash else { throw LibraryIssue.external }
                removed = String(text[a.upperBound..<b.lowerBound])
                result = text.replacingCharacters(in: a.lowerBound..<b.upperBound, with: "")
                hash = nil; snippet = nil
            }
        } else {
            let key = format.section
            var target = root, section = root[key] as? Object ?? [:]
            let modernServers = section["servers"] as? Object
            if modern, payload == nil, section[name] != nil && modernServers?[name] != nil { throw LibraryIssue.invalid }
            if modern && (payload != nil || modernServers?[name] != nil) {
                var servers = section["servers"] as? Object ?? [:]
                servers[name] = value; section["servers"] = servers
            } else { section[name] = value }
            target[key] = section
            guard let merged = JSONCEditor.merge(baseText: text, target: target, json5: format.syntax == .json5) else { throw LibraryIssue.invalid }
            result = merged; hash = nil
            snippet = value.flatMap { Self.pretty([name: $0]) }
            if value == nil { removed = entries[name].flatMap { Self.pretty([name: $0]) } }
        }
        let data = Data(result.utf8), checked = try MCPDocument(data, format: format, modern: modern)
        guard (checked.entries[name] != nil) == (value != nil) else { throw LibraryIssue.invalid }
        return Edit(data: data, blockHash: hash, snippet: snippet, removed: removed)
    }

    /// 恢复卸载时留存的原定义：JSON 格式按原对象写回；TOML 逐字追加当时移除的原文，
    /// 并核对解析结果与留存的条目一致（若有）。
    func restoring(name: String, entry: Object?, toml: String?) throws -> Edit {
        guard entries[name] == nil else { throw LibraryIssue.occupied }
        if format.syntax == .yaml {
            guard let entry else { throw LibraryIssue.invalid }
            return try editedHarness(name: name, value: entry)
        }
        if format.syntax == .yamlMap {
            guard let entry else { throw LibraryIssue.invalid }
            return try editedMap(name: name, value: entry)
        }
        let result: String
        if format.syntax == .toml {
            guard let toml, !toml.isEmpty else { throw LibraryIssue.invalid }
            result = text + (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + toml + (toml.hasSuffix("\n") ? "" : "\n")
        } else {
            guard let entry else { throw LibraryIssue.invalid }
            var target = root, section = root[format.section] as? Object ?? [:]
            if modern {
                var servers = section["servers"] as? Object ?? [:]
                servers[name] = entry; section["servers"] = servers
            } else { section[name] = entry }
            target[format.section] = section
            guard let merged = JSONCEditor.merge(baseText: text, target: target, json5: format.syntax == .json5) else { throw LibraryIssue.invalid }
            result = merged
        }
        let data = Data(result.utf8), checked = try MCPDocument(data, format: format, modern: modern)
        guard let restored = checked.entries[name] else { throw LibraryIssue.invalid }
        if let entry, JSONSerialization.isValidJSONObject(entry), JSONSerialization.isValidJSONObject(restored),
           !NSDictionary(dictionary: entry).isEqual(to: restored as? Object ?? [:]) { throw LibraryIssue.invalid }
        return Edit(data: data, blockHash: nil, snippet: toml ?? entry.flatMap { Self.pretty([name: $0]) }, removed: nil)
    }

    /// 普通 YAML 表：只改这一个服务，其余注释与排版不动。
    private func editedMap(name: String, value: Object?) throws -> Edit {
        let old = entries[name] as? Object
        guard value != nil || old != nil else { throw LibraryIssue.external }
        let node: Node?
        do { node = try value.flatMap { try Yams.compose(yaml: Yams.dump(object: $0, allowUnicode: true, sortKeys: true)) } } catch { throw LibraryIssue.invalid }
        let data = Data(try YAMLPatch.setting([format.section, name], to: node, in: text).utf8)
        let written = try MCPDocument(data, format: format, modern: false).entries[name] as? Object
        guard value.map({ NSDictionary(dictionary: $0).isEqual(to: written ?? [:]) }) ?? (written == nil) else { throw LibraryIssue.invalid }
        return Edit(data: data, blockHash: nil, snippet: value.flatMap { try? Yams.dump(object: [name: $0], allowUnicode: true, sortKeys: true) },
                    removed: value == nil ? old.flatMap { Self.pretty([name: $0]) } : nil)
    }

    /// Harness 的条目把连接方式写在 `transport`；value 为 nil 表示移除。
    private func editedHarness(name: String, value: Object?) throws -> Edit {
        let servers = try HarnessServers(text)
        guard var value else {
            guard let entry = entries[name] as? Object else { throw LibraryIssue.external }
            let data = Data(try servers.removing(name, value: entry, from: text).utf8)
            guard try MCPDocument(data, format: format, modern: false).entries[name] == nil else { throw LibraryIssue.invalid }
            return Edit(data: data, blockHash: nil, snippet: nil, removed: Self.pretty([name: entry]))
        }
        guard name.count <= HarnessServers.maxNameLength else {
            throw LibraryIssue("DeepSeek Harness allows server names of up to \(HarnessServers.maxNameLength) characters.",
                               "DeepSeek Harness 的服务名最长 \(HarnessServers.maxNameLength) 个字符。")
        }
        if let type = value.removeValue(forKey: "type") { value["transport"] = type }
        let block = try HarnessServers.block(name: name, value: value)
        let data = Data(try servers.appending(block, to: text).utf8)
        guard let written = try MCPDocument(data, format: format, modern: false).entries[name] as? Object,
              NSDictionary(dictionary: written).isEqual(to: value) else { throw LibraryIssue.invalid }
        return Edit(data: data, blockHash: nil, snippet: block, removed: nil)
    }

    static func pretty(_ object: Object) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
