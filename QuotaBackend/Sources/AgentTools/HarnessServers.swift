import Foundation
import Yams

/// DeepSeek Harness 配置档补丁（cordis.patch.yml）里的 MCP 服务。补丁是一串条目，服务有两种写法：
/// 管理器条目的 `config.servers`（Harness 设置页写的就是它），或每个服务单独一条。
/// 前者会整份替换上层的服务表，所以新增一律用后者，不影响别的服务。
struct HarnessServers {
    private static let serverRow = "@deepseek-ai/dsh-mcp-manager/server"
    private static let managerIDs: Set<String> = ["mcp", "mcp-manager"]
    static let maxNameLength = 32

    private(set) var rows: [Node]

    init(_ text: String) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { rows = []; return }
        guard let root = try? Yams.compose(yaml: text) else {
            // 只有注释的文件解析为空。
            guard (try? Yams.load(yaml: text)) == nil, text.split(separator: "\n").allSatisfy({
                let line = $0.trimmingCharacters(in: .whitespaces)
                return line.isEmpty || line.hasPrefix("#")
            }) else { throw LibraryIssue.invalid }
            rows = []
            return
        }
        guard let sequence = root.sequence else { throw LibraryIssue.invalid }
        rows = Array(sequence)
    }

    /// 服务名 → 定义。单独成条的定义里带 `serverName`，与管理器表里的写法统一去掉。
    var entries: MCPDocument.Object {
        var result: MCPDocument.Object = [:]
        for row in rows {
            for (name, value) in Self.managed(row) { result[name] = value.any }
            for item in [row] + (row["insert"]?.array() ?? []) {
                guard let name = Self.serverName(item), var value = item["config"]?.any as? MCPDocument.Object else { continue }
                value["serverName"] = nil
                if item["disabled"]?.bool == true { value["enabled"] = false }
                result[name] = value
            }
        }
        return result
    }

    private static func managed(_ row: Node) -> [(String, Node)] {
        guard managerIDs.contains(row["id"]?.string ?? ""), let servers = row["config"]?["servers"]?.mapping else { return [] }
        return servers.compactMap { key, value in key.string.map { ($0, value) } }
    }

    private static func serverName(_ row: Node) -> String? {
        guard row["config"]?["transport"] != nil else { return nil }
        return row["config"]?["serverName"]?.string
    }

    mutating func remove(_ name: String) {
        rows = rows.compactMap { row in
            if Self.serverName(row) == name { return nil }
            var row = row
            if var config = row["config"]?.mapping, var servers = config["servers"]?.mapping,
               Self.managerIDs.contains(row["id"]?.string ?? ""), servers[Node(name)] != nil {
                servers[Node(name)] = nil
                config["servers"] = .mapping(servers)
                row["config"] = .mapping(config)
            }
            if let inserted = row["insert"]?.array(), inserted.contains(where: { Self.serverName($0) == name }) {
                let rest = inserted.filter { Self.serverName($0) != name }
                if rest.isEmpty { return nil }
                row["insert"] = Node(rest)
            }
            return row
        }
    }

    /// 一个服务的条目，写成可以直接接在文件末尾的文本。
    static func block(name: String, value: MCPDocument.Object) throws -> String {
        var config = value
        let disabled = config.removeValue(forKey: "enabled") as? Bool == false
        config["serverName"] = name
        var row: MCPDocument.Object = ["id": "mcp-server-\(name)", "name": serverRow, "config": config]
        if disabled { row["disabled"] = true }
        guard let text = try? Yams.dump(object: [["insert": [row]]], allowUnicode: true, sortKeys: true) else { throw LibraryIssue.invalid }
        return text
    }

    /// 接在原文后面，注释与格式都不动。原文不是逐行写的列表时（如 `[]`）改为整份重写。
    func appending(_ block: String, to text: String) throws -> String {
        let candidate = text + (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + block
        let expected = rows + (try HarnessServers(block).rows)
        if let parsed = try? HarnessServers(candidate).rows, parsed == expected { return candidate }
        return try Self.encode(expected)
    }

    /// 我们写入的原样还在，就只删那一段；否则重新生成整份文件。
    func removing(_ name: String, value: MCPDocument.Object, from text: String) throws -> String {
        var rest = self
        rest.remove(name)
        if let range = text.range(of: try Self.block(name: name, value: value), options: .backwards) {
            let candidate = text.replacingCharacters(in: range, with: "")
            if let parsed = try? HarnessServers(candidate).rows, parsed == rest.rows { return candidate }
        }
        return try Self.encode(rest.rows)
    }

    private static func encode(_ rows: [Node]) throws -> String {
        guard let text = try? Yams.serialize(node: Node(rows)), (try? Yams.compose(yaml: text)) == Node(rows) else { throw LibraryIssue.invalid }
        return text
    }
}
