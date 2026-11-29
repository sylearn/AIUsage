import Foundation
import TOMLDecoder
import QuotaBackend

/// 新装的 TOML 服务用标记块管理；纳管的原有条目按其原始声明移除。
struct MCPDocument {
    typealias Object = [String: Any]
    let text: String, agent: ToolAgent
    let modern: Bool
    let root: Object
    let entries: Object
    /// Claude Code 的项目级（local scope）服务，按项目路径分组；只读展示。
    let projectEntries: [String: Object]

    /// 一次编辑的结果：写入的数据、Codex 标记块指纹、给预览看的条目原文、被移除的原文。
    struct Edit {
        let data: Data, blockHash: String?, snippet: String?, removed: String?
    }

    init(_ data: Data?, agent: ToolAgent, modern: Bool) throws {
        guard let text = data.map({ String(data: $0, encoding: .utf8) }) ?? (agent == .codex ? "" : "{}") else { throw LibraryIssue.invalid }
        self.text = text; self.agent = agent
        var projects: [String: Object] = [:]
        if agent == .codex {
            do {
                let table = try TOMLTable(source: text)
                root = [:]
                entries = table.contains(key: "mcp_servers") ? try Object(table.table(forKey: "mcp_servers")) : [:]
            } catch { throw LibraryIssue.invalid }
            self.modern = false
        } else {
            if agent == .claude {
                guard let value = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object else { throw LibraryIssue.invalid }
                root = value
                for (project, settings) in value["projects"] as? Object ?? [:] {
                    if let servers = (settings as? Object)?["mcpServers"] as? Object, !servers.isEmpty { projects[project] = servers }
                }
            } else {
                guard let value = JSONCEditor.parseObject(text) else { throw LibraryIssue.invalid }
                root = value
            }
            let key = agent == .claude ? "mcpServers" : "mcp"
            guard root[key] == nil || root[key] is Object else { throw LibraryIssue.invalid }
            let section = root[key] as? Object ?? [:]
            self.modern = agent == .openCode && (modern || (section["servers"] as? Object)?["type"] == nil && section["servers"] is Object)
            if self.modern {
                guard section["servers"] == nil || section["servers"] is Object else { throw LibraryIssue.invalid }
                var all = section.filter { !["servers", "timeout"].contains($0.key) }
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

    func edited(name: String, payload: ToolPayload?, marker: UUID, blockHash: String?, adopted: Bool = false) throws -> Edit {
        guard (adopted && payload == nil) || ToolRules.name(name) else { throw LibraryIssue.unsafe }
        if adopted, agent != .codex, JSONCEditor.parseObject(text, rejectingDuplicateKeys: true) == nil {
            throw LibraryIssue("This configuration contains ambiguous or unreadable keys.", "此配置有重复键或无法确认的内容，未改动。")
        }
        if payload != nil, entries[name] != nil { throw LibraryIssue.occupied }
        if agent == .openCode && ["servers", "timeout"].contains(name) { throw LibraryIssue.unsafe }
        var value: Object?, toml = ""
        if let payload {
            func quote(_ s: String) throws -> String {
                let data = try JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes])
                return String(decoding: data, as: UTF8.self)
            }
            switch payload {
            case let .http(url) where ToolRules.https(url):
                value = ["type": agent == .openCode ? "remote" : "http", "url": url]
                toml = "url = " + (try quote(url))
            case let .stdio(command, args) where !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                !([command] + args).contains(where: { $0.contains("\0") }):
                value = agent == .openCode ? ["type": "local", "command": [command] + args] : ["type": "stdio", "command": command, "args": args]
                toml = "command = " + (try quote(command)) + "\nargs = [" + (try args.map(quote)).joined(separator: ", ") + "]"
            default: throw LibraryIssue.unsafe
            }
        }
        let result: String, hash: String?, snippet: String?
        var removed: String?
        if agent == .codex {
            let start = "\n# AIUsage MCP \(marker) begin\n", end = "\n# AIUsage MCP \(marker) end\n"
            if value != nil {
                let table = "[mcp_servers.\(name)]\n" + toml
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
            let key = agent == .claude ? "mcpServers" : "mcp"
            var target = root, section = root[key] as? Object ?? [:]
            let modernServers = section["servers"] as? Object
            if modern, payload == nil, section[name] != nil && modernServers?[name] != nil { throw LibraryIssue.invalid }
            if modern && (payload != nil || modernServers?[name] != nil) {
                var servers = section["servers"] as? Object ?? [:]
                servers[name] = value; section["servers"] = servers
            } else { section[name] = value }
            target[key] = section
            guard let merged = JSONCEditor.merge(baseText: text, target: target) else { throw LibraryIssue.invalid }
            result = merged; hash = nil
            snippet = value.flatMap { Self.pretty([name: $0]) }
            if value == nil { removed = entries[name].flatMap { Self.pretty([name: $0]) } }
        }
        let data = Data(result.utf8), checked = try MCPDocument(data, agent: agent, modern: modern)
        guard (checked.entries[name] != nil) == (value != nil) else { throw LibraryIssue.invalid }
        return Edit(data: data, blockHash: hash, snippet: snippet, removed: removed)
    }

    static func pretty(_ object: Object) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
