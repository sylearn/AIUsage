import Foundation
import CryptoKit

public enum ToolAgent: String, CaseIterable, Identifiable, Sendable, Codable {
    case codex = "Codex", claude = "Claude Code", openCode = "OpenCode"
    public var id: Self { self }
}

public enum ToolKind: String, CaseIterable, Sendable, Codable { case mcp = "MCP", skill = "Skill" }

public enum ToolPayload: Hashable, Sendable {
    case http(String), stdio(String, [String]), github(repo: String, skill: String), folder(URL), unavailable(String)
}

public struct LibraryTool: Hashable, Identifiable, Sendable {
    public let name: String, title: String, summary: String, source: String
    public let summaryZh: String?
    public let kind: ToolKind
    public let payload: ToolPayload
    public var id: String { "\(kind.rawValue)/\(source)/\(name)" }
    public init(_ name: String, title: String, summary: String, summaryZh: String? = nil, source: String, kind: ToolKind, payload: ToolPayload) {
        self.name = name; self.title = title; self.summary = summary; self.source = source
        self.kind = kind; self.payload = payload; self.summaryZh = summaryZh
    }
}

public struct LibraryIssue: LocalizedError, Sendable {
    public let en: String, zh: String
    init(_ en: String, _ zh: String) { self.en = en; self.zh = zh }
    public var errorDescription: String? { en }
    static let changed = Self("The target changed. Refresh and preview again.", "目标已变化，请刷新后重新预览。")
    static let occupied = Self("An entry already uses this name.", "此名称已被占用。")
    static let invalid = Self("Cannot safely parse or edit this configuration.", "无法安全解析或编辑此配置。")
    static let external = Self("This entry is external or has been edited. It was left untouched.", "此项由外部管理或已被修改，未改动。")
    static let unsafe = Self("Invalid name, path, or unsupported file type.", "名称、路径无效，或文件类型不受支持。")
    static let limit = Self("This package exceeds the file or download limit.", "此包超出文件数量或下载大小限制。")
    static let takeover = Self("Release the proxy configuration in AIUsage before changing its MCP servers.", "请先在 AIUsage 解除该代理的配置接管，再更改 MCP。")
}

enum ToolRules {
    static func name(_ s: String) -> Bool {
        s.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,95}\z"#, options: .regularExpression) != nil
    }
    static func path(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count < 1024 && s.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && !$0.hasPrefix(".") && !$0.contains("\\") &&
            !$0.contains(":") && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        }
    }
    static func https(_ s: String) -> Bool {
        guard let u = URLComponents(string: s), u.scheme == "https", u.host?.isEmpty == false,
              u.user == nil, u.password == nil, u.fragment == nil else { return false }
        return !s.contains("{") && !s.contains("}") && !s.contains(where: \.isWhitespace)
    }
    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

public enum InstallationState: String, Sendable { case managed, external, modified }
public struct ToolInstall: Identifiable, Sendable {
    public let name: String, kind: ToolKind, agent: ToolAgent, path: String, state: InstallationState
    public let source: String?
    public internal(set) var adopted = false
    public var id: String { "\(agent.rawValue)/\(kind.rawValue)/\(path)/\(name)" }
}
public struct InventoryNotice: Sendable {
    public let agent: ToolAgent, kind: ToolKind, issue: LibraryIssue
}
public struct ToolInventory: Sendable {
    public var entries: [ToolInstall] = []
    public var notices: [InventoryNotice] = []
    public init() {}
}

public struct SkillBundle: Sendable {
    public struct File: Sendable {
        public let path: String, data: Data, executable: Bool
    }
    public let files: [File], revision: String, name: String
    public var instructions: String { files.first(where: { $0.path == "SKILL.md" }).flatMap { String(data: $0.data, encoding: .utf8) } ?? "" }
    static let maxFiles = 256, maxFile = 4 * 1024 * 1024, maxBytes = 24 * 1024 * 1024
    init(files: [File], revision: String) throws {
        let names = Set(files.map { $0.path.precomposedStringWithCanonicalMapping.lowercased() })
        guard files.count <= Self.maxFiles, files.reduce(0, { $0 + $1.data.count }) <= Self.maxBytes else { throw LibraryIssue.limit }
        guard names.count == files.count, files.allSatisfy({ ToolRules.path($0.path) && $0.data.count <= Self.maxFile }),
              files.contains(where: { $0.path == "SKILL.md" }) else { throw LibraryIssue.unsafe }
        guard let marker = files.first(where: { $0.path == "SKILL.md" }),
              let text = String(data: marker.data, encoding: .utf8) else { throw LibraryIssue.invalid }
        let lines = text.components(separatedBy: .newlines)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else {
            throw LibraryIssue("SKILL.md needs YAML front matter.", "SKILL.md 缺少 YAML 文件头。")
        }
        let header = lines[1..<end]
        func field(_ key: String) -> String? {
            let matches = header.filter { $0.hasPrefix(key + ":") }.map {
                String($0.dropFirst(key.count + 1)).trimmingCharacters(in: .whitespaces)
            }
            guard matches.count == 1, var value = matches.first, !value.isEmpty else { return nil }
            if value.count >= 2, (value.first == "\"" || value.first == "'"), value.first == value.last {
                value = String(value.dropFirst().dropLast())
            }
            return value
        }
        guard let name = field("name"), ToolRules.name(name), field("description") != nil else {
            throw LibraryIssue("SKILL.md requires a valid name and description.", "SKILL.md 需要有效的 name 和 description。")
        }
        self.name = name
        self.files = files.sorted { $0.path < $1.path }; self.revision = revision
    }

    public static func read(folder: URL) throws -> Self {
        let fm = FileManager.default
        let root = try folder.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard root.isDirectory == true, root.isSymbolicLink != true else { throw LibraryIssue.unsafe }
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey, .isExecutableKey]
        var files: [File] = [], bytes = 0, count = 0
        func walk(_ dir: URL, _ prefix: String) throws {
            for entry in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys)) {
                let name = entry.lastPathComponent
                if name == ".DS_Store" || (name == ".git" && prefix.isEmpty) { continue }
                let path = prefix + name
                count += 1
                guard count <= Self.maxFiles * 2, path.split(separator: "/").count <= 24 else { throw LibraryIssue.limit }
                let v = try entry.resourceValues(forKeys: keys)
                guard ToolRules.path(path), v.isSymbolicLink != true else { throw LibraryIssue.unsafe }
                if v.isDirectory == true { try walk(entry, path + "/"); continue }
                guard v.isRegularFile == true, let size = v.fileSize else { throw LibraryIssue.unsafe }
                bytes += size
                guard files.count < Self.maxFiles, size <= Self.maxFile, bytes <= Self.maxBytes else { throw LibraryIssue.limit }
                files.append(.init(path: path, data: try Data(contentsOf: entry), executable: v.isExecutable == true))
            }
        }
        try walk(folder, "")
        return try Self(files: files, revision: folder.path)
    }
}

