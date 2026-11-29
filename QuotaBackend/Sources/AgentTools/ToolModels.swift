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
    /// 在线目录给出的安装量（skills.sh）；其他来源为 nil。
    public let installs: Int?
    public var id: String { "\(kind.rawValue)/\(source)/\(name)" }
    public init(_ name: String, title: String, summary: String, summaryZh: String? = nil, source: String, kind: ToolKind,
                payload: ToolPayload, installs: Int? = nil) {
        self.name = name; self.title = title; self.summary = summary; self.source = source
        self.kind = kind; self.payload = payload; self.summaryZh = summaryZh; self.installs = installs
    }
}

public struct LibraryIssue: LocalizedError, Sendable, Equatable {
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
    static let modified = Self("Changed outside AIUsage after it was registered, so it will not be removed using the old record.",
                               "登记后已在 AIUsage 之外修改，不会按旧记录卸载。")
    static let manualSetup = Self("This registry entry needs a package, arguments or credentials. Use Add MCP server to configure it.",
                                  "此目录项需要软件包、参数或凭据，请用「添加 MCP 服务」手动配置。")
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

/// 不含任何值的配置摘要：只说明连接方式、主机或可执行文件名，以及各类设置的个数。
public struct ToolSummary: Hashable, Sendable {
    public enum Transport: String, Sendable { case http = "HTTP", stdio = "stdio" }
    public var transport: Transport?
    public var endpoint: String?
    public var arguments = 0, environment = 0, headers = 0
    /// Skill 的 SKILL.md 描述。
    public var description: String?
    public init() {}
}

public enum InstallationState: String, Sendable { case managed, external, modified }

/// 下一步可做的事，由 AgentTools 依据收据、作用域和文件类型判断；界面只负责呈现。
public enum ToolNextAction: Sendable, Equatable { case remove, adopt, unavailable(LibraryIssue) }

public struct ToolInstall: Identifiable, Sendable {
    public let name: String, kind: ToolKind, agent: ToolAgent, path: String, state: InstallationState
    public let source: String?
    public internal(set) var adopted = false
    /// 会加载这个位置的全部 CLI。Skill 按目录实体判断（含软链接共享），MCP 只有所在客户端。
    public internal(set) var readers: [ToolAgent]
    /// 收据归属：同一物理位置只登记在一个客户端名下，任一使用方都能操作它。
    public internal(set) var owner: ToolAgent
    /// 项目级条目所在的项目；用户级为 nil。
    public internal(set) var scope: String?
    public internal(set) var summary: ToolSummary
    /// 不能纳管或卸载的原因：附加配置层、项目级、软链接、无法读取的收据等。
    public internal(set) var blocker: LibraryIssue?

    init(name: String, kind: ToolKind, agent: ToolAgent, path: String, state: InstallationState, source: String?,
         adopted: Bool = false, readers: [ToolAgent]? = nil, owner: ToolAgent? = nil, scope: String? = nil,
         summary: ToolSummary = .init(), blocker: LibraryIssue? = nil) {
        self.name = name; self.kind = kind; self.agent = agent; self.path = path; self.state = state; self.source = source
        self.adopted = adopted; self.readers = readers ?? [agent]; self.owner = owner ?? agent; self.scope = scope
        self.summary = summary; self.blocker = blocker
    }

    public var id: String { "\(agent.rawValue)/\(location)" }
    /// 物理位置标识：多个 CLI 读取同一目录时取值相同。
    public var location: String { "\(kind.rawValue)/\(path)/\(scope ?? "")/\(name)" }
    public var nextAction: ToolNextAction {
        if let blocker { return .unavailable(blocker) }
        switch state {
        case .managed: return .remove
        case .external: return .adopt
        case .modified: return .unavailable(.modified)
        }
    }
}

public struct InventoryNotice: Sendable {
    public let agent: ToolAgent, kind: ToolKind, issue: LibraryIssue
}

public struct ToolInventory: Sendable {
    public var entries: [ToolInstall] = []
    public var notices: [InventoryNotice] = []
    /// 本机检测到配置目录的客户端。未检测到不代表没装，只是没有可读的配置。
    public var detected: Set<ToolAgent> = []
    /// 最近卸载、尚可恢复的项，新的在前。
    public var removals: [ToolRemoval] = []
    public init() {}

    /// 每个物理位置一项，取收据归属方的那一条；操作都作用在它上面。
    public var locations: [ToolInstall] {
        var seen = Set<String>()
        let owners = entries.filter { $0.agent == $0.owner }
        return (owners + entries).filter { seen.insert($0.location).inserted }
            .sorted { ($0.name.lowercased(), $0.path, $0.scope ?? "") < ($1.name.lowercased(), $1.path, $1.scope ?? "") }
    }

    /// 某个客户端在用的工具数：自有位置与经共享目录读取的分别计数。
    public func usage(of agent: ToolAgent) -> (own: Int, shared: Int) {
        let mine = entries.filter { $0.agent == agent }
        let own = mine.filter { $0.owner == agent }.count
        return (own, mine.count - own)
    }
}

/// 目录中的一个工具对某个 CLI 而言：装到哪里、已有什么、还有谁会加载、可以做什么。
public struct ToolTarget: Identifiable, Sendable {
    public enum Action: Sendable, Equatable { case install, adopt, remove, unavailable(LibraryIssue) }
    public let agent: ToolAgent
    /// 已有安装的位置，或新安装的目标位置。
    public let path: String
    public let existing: ToolInstall?
    /// 同一位置的其他读取方：安装或卸载会一并影响它们。
    public let sharedWith: [ToolAgent]
    public let detected: Bool
    public let action: Action
    public var id: ToolAgent { agent }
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
        guard let header = SkillFrontMatter(text) else {
            throw LibraryIssue("SKILL.md needs YAML front matter.", "SKILL.md 缺少 YAML 文件头。")
        }
        guard let name = header.field("name"), ToolRules.name(name), header.field("description") != nil else {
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

/// SKILL.md 文件头的最小解析：只取单值字段，多行块（`>` / `|`）拼成一行。
struct SkillFrontMatter {
    private let lines: ArraySlice<String>
    init?(_ text: String) {
        let all = text.components(separatedBy: .newlines)
        guard all.first?.trimmingCharacters(in: .whitespaces) == "---",
              let end = all.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return nil }
        lines = all[1..<end]
    }
    func field(_ key: String) -> String? {
        let matches = lines.indices.filter { lines[$0].hasPrefix(key + ":") }
        guard matches.count == 1, let index = matches.first else { return nil }
        var value = String(lines[index].dropFirst(key.count + 1)).trimmingCharacters(in: .whitespaces)
        if [">", "|", ">-", "|-"].contains(value) {
            value = lines[(index + 1)...].prefix { $0.hasPrefix(" ") || $0.isEmpty }
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        }
        guard !value.isEmpty else { return nil }
        if value.count >= 2, (value.first == "\"" || value.first == "'"), value.first == value.last {
            value = String(value.dropFirst().dropLast())
        }
        return value
    }
}

/// 一次批量纳管：每个可纳管的物理位置一项预览；不能纳管的列出原因。纳管只写收据，不改任何配置或文件。
public struct ToolBatch: Identifiable, Sendable {
    public struct Skipped: Identifiable, Sendable {
        public let item: ToolInstall, issue: LibraryIssue
        public var id: String { item.location }
    }
    public let id = UUID()
    public let changes: [ToolChange]
    public let skipped: [Skipped]
}

public struct ToolBatchResult: Sendable {
    public struct Failure: Sendable { public let change: ToolChange, issue: LibraryIssue }
    public internal(set) var applied: [ToolChange] = []
    public internal(set) var failed: [Failure] = []
}

/// 一次卸载的记录：原位置、所属客户端与留存副本。可从「最近卸载」恢复。
public struct ToolRemoval: Identifiable, Sendable, Codable {
    public let id: UUID
    public let name: String, kind: ToolKind, agent: ToolAgent, path: String, removedAt: Date
    public let source: String?
    /// 留存副本的位置（Skill 目录或 MCP 原定义文件），列出时由 ToolLibrary 填入。
    public internal(set) var archive: String
    private enum CodingKeys: String, CodingKey { case id, name, kind, agent, path, removedAt, source }
    init(id: UUID, name: String, kind: ToolKind, agent: ToolAgent, path: String, removedAt: Date, source: String?, archive: String) {
        self.id = id; self.name = name; self.kind = kind; self.agent = agent; self.path = path
        self.removedAt = removedAt; self.source = source; self.archive = archive
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id); name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(ToolKind.self, forKey: .kind); agent = try c.decode(ToolAgent.self, forKey: .agent)
        path = try c.decode(String.self, forKey: .path); removedAt = try c.decode(Date.self, forKey: .removedAt)
        source = try c.decodeIfPresent(String.self, forKey: .source); archive = ""
    }
}
