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

    init(_ data: Data?, agent: ToolAgent, modern: Bool) throws {
        guard let text = data.map({ String(data: $0, encoding: .utf8) }) ?? (agent == .codex ? "" : "{}") else { throw LibraryIssue.invalid }
        self.text = text; self.agent = agent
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
    }

    func digest(_ name: String) -> String? {
        guard let value = entries[name], JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return ToolRules.digest(data)
    }

    /// 在纳管预览中区分同名服务；不展示 URL 路径、查询参数、凭据或命令参数。
    func endpointLabel(_ name: String) -> String? {
        guard let server = entries[name] as? Object else { return nil }
        if let url = server["url"] as? String, let host = URLComponents(string: url)?.host { return host }
        let executable = (server["command"] as? String) ?? (server["command"] as? [String])?.first
        guard let executable, !executable.isEmpty, !executable.contains(where: { $0.isWhitespace }) else { return nil }
        return (executable as NSString).lastPathComponent
    }

    func edited(name: String, payload: ToolPayload?, marker: UUID, blockHash: String?, adopted: Bool = false) throws -> (Data, String?) {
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
        let result: String, hash: String?
        if agent == .codex {
            let start = "\n# AIUsage MCP \(marker) begin\n", end = "\n# AIUsage MCP \(marker) end\n"
            if value != nil {
                let block = start + "[mcp_servers.\(name)]\n" + toml + end
                result = text + block
                hash = ToolRules.digest(Data(block.utf8))
            } else if adopted {
                return (try ExistingCodexServer.removing(name, from: text), nil)
            } else {
                guard let a = text.range(of: start), let b = text.range(of: end, range: a.upperBound..<text.endIndex),
                      ToolRules.digest(Data(text[a.lowerBound..<b.upperBound].utf8)) == blockHash else { throw LibraryIssue.external }
                result = text.replacingCharacters(in: a.lowerBound..<b.upperBound, with: "")
                hash = nil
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
        }
        let data = Data(result.utf8), checked = try MCPDocument(data, agent: agent, modern: modern)
        guard (checked.entries[name] != nil) == (value != nil) else { throw LibraryIssue.invalid }
        return (data, hash)
    }
}

