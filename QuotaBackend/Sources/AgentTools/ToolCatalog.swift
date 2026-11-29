import Foundation
import CryptoKit

public enum ToolCatalog {
    public static let featured: [LibraryTool] = [
        .init("context7", title: "Context7", summary: "Look up version-specific documentation and code examples for the libraries in your project.", summaryZh: "让 CLI 按库和版本查阅文档，获取适合当前项目的代码示例。", source: "github.com/upstash/context7", kind: .mcp, payload: .http("https://mcp.context7.com/mcp")),
        .init("deepwiki", title: "DeepWiki", summary: "Ask questions about a public GitHub repository and explore its documentation.", summaryZh: "查询公开 GitHub 仓库的结构、实现和项目文档。", source: "deepwiki.com", kind: .mcp, payload: .http("https://mcp.deepwiki.com/mcp")),
        .init("openai-docs", title: "OpenAI Docs", summary: "Search OpenAI’s developer documentation from your coding session.", summaryZh: "在编程会话中搜索 OpenAI 官方开发文档。", source: "developers.openai.com", kind: .mcp, payload: .http("https://developers.openai.com/mcp")),
        .init("doc-coauthoring", title: "Doc Coauthoring", summary: "Draft proposals and technical documents with a structured editing and reader-review process.", summaryZh: "与 CLI 一起起草提案和技术文档，逐节修改并从读者视角审阅。", source: "anthropics/skills", kind: .skill, payload: .github(repo: "anthropics/skills", skill: "doc-coauthoring")),
        .init("frontend-design", title: "Frontend Design", summary: "Guide the design and implementation of web interfaces.", summaryZh: "为网页和组件选择视觉方向，并将设计落实到前端代码。", source: "anthropics/skills", kind: .skill, payload: .github(repo: "anthropics/skills", skill: "frontend-design")),
        .init("mcp-builder", title: "MCP Builder", summary: "Build and evaluate MCP servers for external services.", summaryZh: "编写连接外部服务的 MCP Server，并为其设计评估用例。", source: "anthropics/skills", kind: .skill, payload: .github(repo: "anthropics/skills", skill: "mcp-builder"))
    ]

    typealias Fetch = @Sendable (URL, Int) async throws -> Data

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15; config.timeoutIntervalForResource = 60
        config.httpShouldSetCookies = false; config.urlCredentialStorage = nil
        return URLSession(configuration: config)
    }()

    static func fetch(_ url: URL, _ limit: Int) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("AIUsage-Tool-Library", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            bytes.task.cancel()
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw LibraryIssue("Source returned HTTP \(code). Try again later.", "来源返回 HTTP \(code)，请稍后重试。")
        }
        guard response.expectedContentLength <= limit else { bytes.task.cancel(); throw LibraryIssue.limit }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { bytes.task.cancel(); throw LibraryIssue.limit }
            data.append(byte)
        }
        return data
    }

    public static func search(_ query: String, kind: ToolKind) async throws -> [LibraryTool] {
        try await search(query, kind: kind, fetch: { try await fetch($0, $1) })
    }

    /// 同时查询多个来源：结果按传入顺序合并，单个来源失败不影响其他来源。
    public static func search(_ query: String, kinds: [ToolKind]) async -> (tools: [LibraryTool], failures: [(ToolKind, Error)]) {
        await search(query, kinds: kinds, fetch: { try await fetch($0, $1) })
    }

    static func search(_ query: String, kinds: [ToolKind], fetch: @escaping Fetch) async -> (tools: [LibraryTool], failures: [(ToolKind, Error)]) {
        await withTaskGroup(of: (Int, Result<[LibraryTool], Error>).self) { group in
            for (index, kind) in kinds.enumerated() {
                group.addTask {
                    do { return (index, .success(try await search(query, kind: kind, fetch: fetch))) }
                    catch { return (index, .failure(error)) }
                }
            }
            var results = Array<Result<[LibraryTool], Error>?>(repeating: nil, count: kinds.count)
            for await (index, result) in group { results[index] = result }
            var tools: [LibraryTool] = [], failures: [(ToolKind, Error)] = []
            for (kind, result) in zip(kinds, results) {
                switch result {
                case .success(let rows)?: tools += rows
                case .failure(let error)?: failures.append((kind, error))
                case nil: break
                }
            }
            return (tools, failures)
        }
    }

    static func search(_ query: String, kind: ToolKind, fetch: Fetch) async throws -> [LibraryTool] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        var c = URLComponents()
        c.scheme = "https"; c.host = kind == .skill ? "skills.sh" : "registry.modelcontextprotocol.io"
        c.path = kind == .skill ? "/api/search" : "/v0.1/servers"
        c.queryItems = [URLQueryItem(name: kind == .skill ? "q" : "search", value: String(term.prefix(180))), .init(name: "limit", value: "40")]
        if kind == .mcp { c.queryItems?.append(.init(name: "version", value: "latest")) }
        guard let url = c.url else { throw LibraryIssue.unsafe }
        let bytes = try await fetch(url, 2_000_000)
        if kind == .skill {
            struct Response: Decodable { struct Row: Decodable { let source: String, skillId: String; let name: String?; let installs: Int? }; let skills: [Row] }
            return try JSONDecoder().decode(Response.self, from: bytes).skills.compactMap { row in
                guard validRepo(row.source), ToolRules.name(row.skillId) else { return nil }
                return .init(row.skillId, title: row.name ?? row.skillId, summary: row.source, source: row.source,
                             kind: .skill, payload: .github(repo: row.source, skill: row.skillId), installs: row.installs)
            }
        }
        struct Response: Decodable {
            struct Entry: Decodable {
                struct Server: Decodable {
                    struct Remote: Decodable {
                        struct Header: Decodable { let isRequired: Bool?; let value: String? }
                        let type: String, url: String; let headers: [Header]?
                    }
                    struct Package: Decodable {
                        struct Transport: Decodable { let type: String }
                        let registryType: String, identifier: String, version: String?, registryBaseUrl: String?, runtimeHint: String?
                        let transport: Transport?
                        let environmentVariables: [Remote.Header]?, packageArguments: [Remote.Header]?, runtimeArguments: [Remote.Header]?
                        var payload: ToolPayload? {
                            guard registryType == "npm", transport?.type == "stdio",
                                  registryBaseUrl == nil || registryBaseUrl == "https://registry.npmjs.org",
                                  runtimeHint == nil || runtimeHint == "npx",
                                  (runtimeArguments ?? []).isEmpty, (packageArguments ?? []).isEmpty,
                                  !(environmentVariables ?? []).contains(where: { $0.isRequired == true || $0.value != nil }),
                                  let version, version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?\z"#, options: .regularExpression) != nil,
                                  identifier.range(of: #"^(?:@[a-z0-9][a-z0-9._-]*/)?[a-z0-9][a-z0-9._-]*\z"#, options: .regularExpression) != nil else { return nil }
                            return .stdio("npx", ["--yes", "--registry=https://registry.npmjs.org", identifier + "@" + version])
                        }
                    }
                    let name: String, title: String?, description: String?, remotes: [Remote]?, packages: [Package]?
                }
                let server: Server
            }
            let servers: [Entry]
        }
        return try JSONDecoder().decode(Response.self, from: bytes).servers.compactMap { entry in
            let s = entry.server
            let last = String(s.name.split(separator: "/").last ?? "")
            let slug = String(last.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") ? $0 : "-" }.prefix(96))
            guard ToolRules.name(slug) else { return nil }
            let remote = s.remotes?.first { r in
                r.type == "streamable-http" && ToolRules.https(r.url) && (r.headers ?? []).isEmpty
            }
            return .init(slug, title: s.title ?? last, summary: s.description ?? "", source: s.name, kind: .mcp,
                         payload: remote.map { .http($0.url) } ?? s.packages?.compactMap(\.payload).first ?? .unavailable("manual"))
        }
    }

    static func validRepo(_ s: String) -> Bool {
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { p in
            p.range(of: #"^[A-Za-z0-9_-][A-Za-z0-9._-]{0,99}\z"#, options: .regularExpression) != nil
        }
    }

    public static func prepare(_ tool: LibraryTool) async throws -> SkillBundle? {
        switch tool.payload {
        case let .folder(folder): return try SkillBundle.read(folder: folder)
        case let .github(repo, skill): return try await download(repo: repo, skill: skill, fetch: { try await fetch($0, $1) })
        default: return nil
        }
    }

    /// 先解析提交，再按不可变 URL 拉取选中的子目录。每个 blob 校验 Git 对象哈希。
    static func download(repo: String, skill: String, fetch: Fetch) async throws -> SkillBundle {
        guard validRepo(repo), ToolRules.name(skill) else { throw LibraryIssue.unsafe }
        let api = URL(string: "https://api.github.com/repos/")!.appendingPathComponent(repo)
        struct Commit: Decodable { let sha: String }
        let sha = try JSONDecoder().decode(Commit.self, from: await fetch(api.appendingPathComponent("commits/HEAD"), 2_000_000)).sha
        guard sha.range(of: #"^[a-f0-9]{40}\z"#, options: .regularExpression) != nil else { throw LibraryIssue.invalid }
        struct Tree: Decodable {
            struct Node: Decodable { let path: String, mode: String, type: String, sha: String; let size: Int? }
            let truncated: Bool, tree: [Node]
        }
        var c = URLComponents(url: api.appendingPathComponent("git/trees/\(sha)"), resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "recursive", value: "1")]
        let tree = try JSONDecoder().decode(Tree.self, from: await fetch(c.url!, 12_000_000))
        guard !tree.truncated else { throw LibraryIssue.limit }
        let folders = tree.tree.filter { node in
            let parts = node.path.split(separator: "/")
            return parts.last == "SKILL.md" && (parts.dropLast().last.map(String.init) ?? String(repo.split(separator: "/").last!)) == skill
        }
        guard folders.count == 1 else { throw LibraryIssue("Cannot identify a unique skill directory in this repository.", "无法在仓库中唯一定位该 Skill 目录。") }
        let prefix = String(folders[0].path.dropLast("SKILL.md".count))
        let nodes = tree.tree.filter { $0.path.hasPrefix(prefix) && $0.type != "tree" }
        guard nodes.count <= SkillBundle.maxFiles else { throw LibraryIssue.limit }
        var total = 0
        for n in nodes {
            guard ToolRules.path(String(n.path.dropFirst(prefix.count))), ["100644", "100755"].contains(n.mode),
                  n.type == "blob", let size = n.size, size >= 0, size <= SkillBundle.maxFile else { throw LibraryIssue.unsafe }
            total += size
        }
        guard total <= SkillBundle.maxBytes else { throw LibraryIssue.limit }
        var files: [SkillBundle.File] = []
        for n in nodes {
            try Task.checkCancellation()
            let url = URL(string: "https://raw.githubusercontent.com/")!.appendingPathComponent(repo + "/" + sha + "/" + n.path)
            let data = try await fetch(url, n.size!)
            var object = Data("blob \(data.count)\0".utf8); object.append(data)
            let oid = Insecure.SHA1.hash(data: object).map { String(format: "%02x", $0) }.joined()
            guard data.count == n.size, oid == n.sha else { throw LibraryIssue.changed }
            files.append(.init(path: String(n.path.dropFirst(prefix.count)), data: data, executable: n.mode == "100755"))
        }
        return try .init(files: files, revision: "\(repo)@\(sha)")
    }
}

