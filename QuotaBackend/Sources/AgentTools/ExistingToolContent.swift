import Foundation
import CryptoKit
import TOMLDecoder

/// 为现有目录生成指纹；不要求第三方 Skill 符合 AIUsage 自己的导入规范。
/// 遇到软链接只记录链接文本。顶层是链接时，将来移走的也只是该链接。
struct ExistingSkillContent {
    let digest: String
    let isLink: Bool

    init(_ folder: URL) throws {
        let fm = FileManager.default
        var hash = SHA256(), count = 0, bytes = 0
        func field(_ text: String) {
            hash.update(data: Data(text.utf8)); hash.update(data: Data([0]))
        }
        func visit(_ url: URL, _ relative: String, depth: Int) throws {
            count += 1
            guard count <= 2048, depth <= 32 else { throw LibraryIssue.limit }
            let info = try fm.attributesOfItem(atPath: url.path)
            field(relative)
            switch info[.type] as? FileAttributeType {
            case .typeSymbolicLink:
                field("link"); field(try fm.destinationOfSymbolicLink(atPath: url.path))
            case .typeDirectory:
                field("folder")
                for name in try fm.contentsOfDirectory(atPath: url.path).sorted() where name != ".DS_Store" {
                    try visit(url.appendingPathComponent(name), relative + "/" + name, depth: depth + 1)
                }
            case .typeRegular:
                let size = (info[.size] as? NSNumber)?.intValue ?? .max
                guard size <= SkillBundle.maxBytes, bytes <= 64 * 1024 * 1024 - size else { throw LibraryIssue.limit }
                bytes += size; field("file"); field(String((info[.posixPermissions] as? NSNumber)?.intValue ?? 0))
                field(ToolRules.digest(try Data(contentsOf: url)))
            default: throw LibraryIssue.unsafe
            }
        }
        guard fm.fileExists(atPath: folder.appendingPathComponent("SKILL.md").path) else { throw LibraryIssue.changed }
        try visit(folder, "", depth: 0)
        digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        isLink = (try fm.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType) == .typeSymbolicLink
    }
}

/// 借现有 TOML 解析器识别独立语句，保留不属于目标的所有原文；最终比较整棵解析树。
/// 不能单独移除的混合内联表在纳管预览时就拒绝，不写配置。
enum ExistingCodexServer {
    /// 返回移除后的全文，以及被移除的原文（供卸载前归档）。
    static func removing(_ name: String, from text: String) throws -> (data: Data, removed: String) {
        let unsupported = LibraryIssue("This TOML entry cannot be removed independently. Put it in a separate mcp_servers table first.",
                                       "此 TOML 条目无法单独移除，请先将它放入独立的 mcp_servers 表。")
        typealias Object = [String: Any]
        enum Scope { case root, servers, target, other }
        guard text.utf8.count <= 2 * 1024 * 1024 else { throw LibraryIssue.limit }
        var expected = try Object(TOMLTable(source: text))
        guard var servers = expected["mcp_servers"] as? Object, servers.removeValue(forKey: name) != nil else { throw LibraryIssue.changed }
        expected["mcp_servers"] = servers.isEmpty ? nil : servers

        var scope = Scope.root, cursor = text.startIndex, result = "", removed = "", parseBudget = 16 * 1024 * 1024
        func nextLine() -> Substring {
            let range = text.lineRange(for: cursor..<cursor)
            cursor = range.upperBound
            return text[range]
        }
        while cursor < text.endIndex {
            var statement = String(nextLine())
            let stripped = statement.trimmingCharacters(in: .whitespacesAndNewlines)
            if stripped.isEmpty || stripped.hasPrefix("#") { result += statement; continue }
            // 引号内的伪表头、跨行数组等由解析器作为同一条语句处理。
            var parsed: Object
            while true {
                parseBudget -= statement.utf8.count
                guard parseBudget >= 0 else { throw LibraryIssue.limit }
                if let obj = try? Object(TOMLTable(source: statement)) { parsed = obj; break }
                guard cursor < text.endIndex else { throw unsupported }
                statement += nextLine()
            }
            let subtree = parsed["mcp_servers"] as? Object
            if stripped.hasPrefix("[") {
                if let subtree { scope = subtree[name] != nil ? .target : (subtree.isEmpty ? .servers : .other) }
                else { scope = .other }
            }
            let remove: Bool
            switch scope {
            case .root: remove = subtree?.count == 1 && subtree?[name] != nil
            case .servers: remove = parsed.count == 1 && parsed[name] != nil
            case .target: remove = true
            case .other: remove = false
            }
            if remove { removed += statement } else { result += statement }
        }
        var checked = try Object(TOMLTable(source: result))
        if (checked["mcp_servers"] as? Object)?.isEmpty == true { checked["mcp_servers"] = nil }
        guard NSDictionary(dictionary: expected).isEqual(to: checked) else { throw unsupported }
        return (Data(result.utf8), removed)
    }
}

