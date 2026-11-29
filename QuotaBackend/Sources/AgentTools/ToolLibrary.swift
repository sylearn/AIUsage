import Foundation
import QuotaBackend

struct ToolReceipt: Codable {
    let marker: UUID, name: String, path: String, source: String, digest: String, blockHash: String?
    var adopted: Bool? // 旧版本的收据没有此字段。
}

public enum ToolAction: Sendable { case install, adopt, remove }
public struct ToolChange: Identifiable, Sendable {
    public let id = UUID()
    public let agent: ToolAgent, kind: ToolKind, name: String, source: String, path: String, action: ToolAction
    public let details: [String], instructions: String?
    public internal(set) var affectedAgents: [ToolAgent] = []
    public internal(set) var linkedSkill = false
    fileprivate let before: Data?, after: Data?, receipt: Data?, oldReceipt: Data?, bundle: SkillBundle?
}

/// 每个窗口共享一个写入队列。预览没有副作用，只有 apply 可以改变配置。
public actor ToolLibrary {
    public static let shared = ToolLibrary(modernOpenCode: nil)
    let home: URL, variables: [String: String], state: URL
    private let schemaOverride: Bool?
    private lazy var modernOpenCode = schemaOverride ?? (resolveOpenCodeStorage().schema == .v2)
    let fm = FileManager.default

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                variables: [String: String] = ProcessInfo.processInfo.environment,
                modernOpenCode: Bool? = false) {
        self.home = home.standardizedFileURL.resolvingSymlinksInPath(); self.variables = variables
        state = self.home.appendingPathComponent(".config/aiusage/tool-library")
        schemaOverride = modernOpenCode
    }

    private var resolver: OpenCodeConfigResolver { .init(homeDirectory: home.path, environment: variables) }
    private func override(_ key: String, _ fallback: String) -> URL {
        let value = variables[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if value.hasPrefix("~/") { return home.appendingPathComponent(String(value.dropFirst(2))) }
        return value.hasPrefix("/") ? URL(fileURLWithPath: value) : home.appendingPathComponent(fallback)
    }

    func skillRoot(_ agent: ToolAgent) -> URL {
        switch agent {
        case .codex: return home.appendingPathComponent(".agents/skills")
        case .claude: return override("CLAUDE_CONFIG_DIR", ".claude").appendingPathComponent("skills")
        case .openCode: return URL(fileURLWithPath: resolver.configDirectory).appendingPathComponent("skills")
        }
    }

    private func skillRoots(_ agent: ToolAgent) -> [URL] {
        var roots = [skillRoot(agent)]
        if agent == .codex { roots.append(override("CODEX_HOME", ".codex").appendingPathComponent("skills")) }
        if agent == .openCode { roots += [home.appendingPathComponent(".claude/skills"), skillRoot(.codex)] }
        var seen = Set<String>()
        return roots.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    private func readers(ofSkillAt path: String, name: String) -> [ToolAgent] {
        ToolAgent.allCases.filter { agent in skillRoots(agent).contains { $0.appendingPathComponent(name).path == path } }
    }

    /// 同一目录可能被多个 CLI 发现。收据按存放位置归属，避免重复登记同一个目录。
    private func receiptOwner(_ agent: ToolAgent, kind: ToolKind, path: String, name: String) -> ToolAgent {
        guard kind == .skill else { return agent }
        let readers = readers(ofSkillAt: path, name: name)
        return readers.first { skillRoot($0).appendingPathComponent(name).path == path } ?? readers.first ?? agent
    }

    private func validateExisting(agent: ToolAgent, kind: ToolKind, name: String, path: String) throws {
        try validateScope(agent)
        guard !name.isEmpty, !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw LibraryIssue.unsafe }
        if kind == .skill {
            guard !name.hasPrefix("."), !name.contains("/"), readers(ofSkillAt: path, name: name).contains(agent) else { throw LibraryIssue.unsafe }
        } else if path != configURL(agent).path {
            throw LibraryIssue("This entry comes from a separate configuration layer. Manage it in that layer.", "此项来自附加配置层，请在该配置层管理。")
        }
    }

    private func skillDigest(_ url: URL, receipt: ToolReceipt) throws -> String {
        receipt.adopted == true ? try ExistingSkillContent(url).digest : try SkillBundle.read(folder: url).digest
    }

    private func configURL(_ agent: ToolAgent) -> URL {
        switch agent {
        case .codex: return override("CODEX_HOME", ".codex").appendingPathComponent("config.toml")
        case .claude:
            let dir = override("CLAUDE_CONFIG_DIR", ".claude")
            if variables["CLAUDE_CONFIG_DIR"]?.isEmpty == false { return dir.appendingPathComponent(".claude.json") }
            let legacy = dir.appendingPathComponent(".claude.json")
            return fm.fileExists(atPath: legacy.path) ? legacy : home.appendingPathComponent(".claude.json")
        case .openCode: return URL(fileURLWithPath: resolver.resolve().managementTarget.path)
        }
    }

    public func destination(_ agent: ToolAgent, kind: ToolKind, name: String) -> String {
        kind == .mcp ? configURL(agent).path : skillRoot(agent).appendingPathComponent(name).path
    }

    private func validateScope(_ agent: ToolAgent) throws {
        let key: String
        switch agent {
        case .claude: key = "CLAUDE_CONFIG_DIR"
        case .codex: key = "CODEX_HOME"
        case .openCode: key = "XDG_CONFIG_HOME"
        }
        if let v = variables[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty,
           !v.hasPrefix("/"), !v.hasPrefix("~/") {
            throw LibraryIssue("Use an absolute directory for \(key).", "请为 \(key) 指定绝对目录。")
        }
    }

    private func receiptURL(_ path: String, _ name: String, _ agent: ToolAgent) -> URL {
        state.appendingPathComponent("receipts/" + ToolRules.digest(Data("\(agent.rawValue)\0\(path)\0\(name)".utf8)) + ".json")
    }

    func read(_ url: URL) throws -> Data? {
        do {
            let v = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
            guard v.isRegularFile == true, v.isSymbolicLink != true, (v.fileSize ?? .max) <= 32 * 1024 * 1024 else { throw LibraryIssue.unsafe }
            return try Data(contentsOf: url)
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile || e.code == .fileNoSuchFile { return nil }
    }

    private func guardMCP(_ agent: ToolAgent, _ name: String, _ url: URL, _ text: String) throws {
        switch agent {
        case .codex:
            if fm.fileExists(atPath: url.path + ".aiusage.bak") || text.contains("# >>> AIUSAGE-CODEX-") { throw LibraryIssue.takeover }
        case .openCode:
            let res = resolver.resolve()
            if fm.fileExists(atPath: home.appendingPathComponent(".config/aiusage/opencode-takeover.json").path) ||
                res.globalLayers.contains(where: { fm.fileExists(atPath: $0.path + ".aiusage.bak") }) { throw LibraryIssue.takeover }
            for (layer, doc) in try openCodeLayers() where layer != url.path && doc.entries[name] != nil {
                throw LibraryIssue("Another OpenCode layer defines this server: \(layer)", "其他 OpenCode 配置层已定义此服务：\(layer)")
            }
        case .claude: break
        }
    }

    private func openCodeLayers() throws -> [(String, MCPDocument)] {
        let res = resolver.resolve()
        var paths = res.existingGlobalLayers.map(\.path)
        if let custom = res.customConfigPath { paths.append(custom) }
        paths += res.customDirectoryLayers.filter(\.exists).map(\.path)
        var docs: [(String, MCPDocument)] = []
        for path in paths {
            if let bytes = try read(URL(fileURLWithPath: path)) {
                docs.append((path, try MCPDocument(bytes, agent: .openCode, modern: modernOpenCode)))
            }
        }
        if let inline = variables["OPENCODE_CONFIG_CONTENT"], !inline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            docs.append(("OPENCODE_CONFIG_CONTENT", try MCPDocument(Data(inline.utf8), agent: .openCode, modern: modernOpenCode)))
        }
        return docs
    }

    private func receipt(_ path: String, _ name: String, _ agent: ToolAgent) throws -> ToolReceipt? {
        guard let bytes = try read(receiptURL(path, name, agent)) else { return nil }
        let r = try JSONDecoder().decode(ToolReceipt.self, from: bytes)
        guard r.path == path, r.name == name else { throw LibraryIssue.invalid }
        return r
    }

    public func inventory() -> ToolInventory {
        var snapshot = ToolInventory()
        for agent in ToolAgent.allCases {
            for kind in ToolKind.allCases {
                do {
                    try validateScope(agent)
                    if kind == .mcp {
                        let url = configURL(agent)
                        let docs = agent == .openCode ? try openCodeLayers() : [(url.path, try MCPDocument(read(url), agent: agent, modern: false))]
                        var items: [String: ToolInstall] = [:]
                        for (path, doc) in docs {
                            for name in doc.entries.keys {
                                let r = try receipt(path, name, agent)
                                let state: InstallationState = r == nil ? .external : (r?.digest == doc.digest(name) ? .managed : .modified)
                                items[name] = .init(name: name, kind: kind, agent: agent, path: path, state: state, source: r?.source, adopted: r?.adopted == true)
                            }
                        }
                        snapshot.entries += items.values
                    } else {
                        for root in skillRoots(agent) where fm.fileExists(atPath: root.path) {
                            for folder in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                                guard fm.fileExists(atPath: folder.appendingPathComponent("SKILL.md").path) else { continue }
                                // 枚举返回的 URL 在 macOS 上可能把 /var 改写成 /private/var；
                                // 收据始终使用与安装预览一致的逻辑路径。
                                let path = root.appendingPathComponent(folder.lastPathComponent).path
                                let owner = receiptOwner(agent, kind: kind, path: path, name: folder.lastPathComponent)
                                let r = try receipt(path, folder.lastPathComponent, owner)
                                let state: InstallationState = r.map { (try? skillDigest(folder, receipt: $0)) == $0.digest ? .managed : .modified } ?? .external
                                snapshot.entries.append(.init(name: folder.lastPathComponent, kind: kind, agent: agent, path: path, state: state, source: r?.source, adopted: r?.adopted == true))
                            }
                        }
                    }
                } catch {
                    snapshot.notices.append(.init(agent: agent, kind: kind, issue: (error as? LibraryIssue) ?? .invalid))
                }
            }
        }
        snapshot.entries.sort { ($0.name.lowercased(), $0.agent.rawValue, $0.path) < ($1.name.lowercased(), $1.agent.rawValue, $1.path) }
        return snapshot
    }

    public func preview(_ tool: LibraryTool, agent: ToolAgent, bundle: SkillBundle? = nil) throws -> ToolChange {
        try validateScope(agent)
        guard ToolRules.name(tool.name) else { throw LibraryIssue.unsafe }
        let path = destination(agent, kind: tool.kind, name: tool.name)
        let url = URL(fileURLWithPath: path), marker = UUID()
        let before: Data?, after: Data?, digest: String, blockHash: String?, details: [String]
        if tool.kind == .mcp {
            before = try read(url)
            let doc = try MCPDocument(before, agent: agent, modern: modernOpenCode)
            try guardMCP(agent, tool.name, url, doc.text)
            let (data, hash) = try doc.edited(name: tool.name, payload: tool.payload, marker: marker, blockHash: nil)
            let installed = try MCPDocument(data, agent: agent, modern: modernOpenCode)
            guard let d = installed.digest(tool.name) else { throw LibraryIssue.invalid }
            digest = d; after = data; blockHash = hash
            switch tool.payload {
            case let .http(s): details = [s]
            case let .stdio(c, args): details = [c] + args
            default: throw LibraryIssue.invalid
            }
        } else {
            guard let bundle, bundle.name == tool.name else { throw LibraryIssue("Skill name does not match SKILL.md.", "Skill 名称与 SKILL.md 不一致。") }
            try checkVacantSkill(agent, tool.name)
            before = nil; after = nil; digest = bundle.digest; blockHash = nil
            details = [bundle.revision] + bundle.files.map(\.path)
        }
        let owner = receiptOwner(agent, kind: tool.kind, path: path, name: tool.name)
        let r = ToolReceipt(marker: marker, name: tool.name, path: path, source: tool.source, digest: digest, blockHash: blockHash)
        return .init(agent: agent, kind: tool.kind, name: tool.name, source: tool.source, path: path, action: .install,
                     details: details, instructions: bundle?.instructions, before: before, after: after, receipt: try JSONEncoder().encode(r),
                     oldReceipt: try read(receiptURL(path, tool.name, owner)), bundle: bundle)
    }

    private func checkVacantSkill(_ agent: ToolAgent, _ name: String) throws {
        for root in skillRoots(agent) {
            let path = root.appendingPathComponent(name).path
            if fm.fileExists(atPath: path) || (try? fm.destinationOfSymbolicLink(atPath: path)) != nil { throw LibraryIssue.occupied }
        }
    }

    /// 纳管只登记现有内容，不安装、不改写。预演一次移除，确保承诺的管理动作确实可用。
    public func previewAdoption(_ item: ToolInstall) throws -> ToolChange {
        try validateExisting(agent: item.agent, kind: item.kind, name: item.name, path: item.path)
        let owner = receiptOwner(item.agent, kind: item.kind, path: item.path, name: item.name)
        let record = receiptURL(item.path, item.name, owner)
        guard item.state == .external, try read(record) == nil else { throw LibraryIssue.changed }
        let url = URL(fileURLWithPath: item.path), marker = UUID()
        try validateParents(url)
        let before: Data, digest: String
        var linked = false, details: [String] = []
        if item.kind == .mcp {
            guard let data = try read(url) else { throw LibraryIssue.changed }
            let doc = try MCPDocument(data, agent: item.agent, modern: modernOpenCode)
            try guardMCP(item.agent, item.name, url, doc.text)
            guard let signature = doc.digest(item.name) else { throw LibraryIssue.invalid }
            _ = try doc.edited(name: item.name, payload: nil, marker: marker, blockHash: nil, adopted: true)
            before = data; digest = signature
            if let label = doc.endpointLabel(item.name) { details = [label] }
        } else {
            let content = try ExistingSkillContent(url)
            before = Data(content.digest.utf8); digest = content.digest; linked = content.isLink
        }
        let r = ToolReceipt(marker: marker, name: item.name, path: item.path, source: item.path, digest: digest, blockHash: nil, adopted: true)
        return .init(agent: item.agent, kind: item.kind, name: item.name, source: item.path, path: item.path,
                     action: .adopt, details: details, instructions: nil,
                     affectedAgents: item.kind == .skill ? readers(ofSkillAt: item.path, name: item.name) : [item.agent], linkedSkill: linked,
                     before: before, after: nil, receipt: try JSONEncoder().encode(r), oldReceipt: nil, bundle: nil)
    }

    public func previewRemoval(_ item: ToolInstall) throws -> ToolChange {
        try validateExisting(agent: item.agent, kind: item.kind, name: item.name, path: item.path)
        let owner = receiptOwner(item.agent, kind: item.kind, path: item.path, name: item.name)
        guard let r = try receipt(item.path, item.name, owner) else { throw LibraryIssue.external }
        let url = URL(fileURLWithPath: item.path)
        let before: Data?, after: Data?
        if item.kind == .mcp {
            before = try read(url)
            let doc = try MCPDocument(before, agent: item.agent, modern: modernOpenCode)
            try guardMCP(item.agent, item.name, url, doc.text)
            guard doc.digest(item.name) == r.digest else { throw LibraryIssue.external }
            after = try doc.edited(name: item.name, payload: nil, marker: r.marker, blockHash: r.blockHash, adopted: r.adopted == true).0
        } else {
            guard try skillDigest(url, receipt: r) == r.digest else { throw LibraryIssue.external }
            before = Data(r.digest.utf8); after = nil
        }
        return .init(agent: item.agent, kind: item.kind, name: item.name, source: r.source, path: item.path, action: .remove,
                     details: [], instructions: nil,
                     affectedAgents: item.kind == .skill ? readers(ofSkillAt: item.path, name: item.name) : [item.agent],
                     linkedSkill: item.kind == .skill && (try? fm.destinationOfSymbolicLink(atPath: item.path)) != nil,
                     before: before, after: after, receipt: nil, oldReceipt: try read(receiptURL(item.path, item.name, owner)), bundle: nil)
    }

    /// 提交前再次核对目标与收据；完成目标变更后更新收据，失败时回退本次写入。
    public func apply(_ plan: ToolChange) throws {
        if plan.action == .install {
            guard plan.path == destination(plan.agent, kind: plan.kind, name: plan.name) else { throw LibraryIssue.changed }
        } else {
            try validateExisting(agent: plan.agent, kind: plan.kind, name: plan.name, path: plan.path)
        }
        let owner = receiptOwner(plan.agent, kind: plan.kind, path: plan.path, name: plan.name)
        let url = URL(fileURLWithPath: plan.path), record = receiptURL(plan.path, plan.name, owner)
        try validateParents(url); try validateParents(record)
        guard try read(record) == plan.oldReceipt else { throw LibraryIssue.changed }
        if plan.action == .adopt {
            if plan.kind == .mcp {
                guard try read(url) == plan.before else { throw LibraryIssue.changed }
                try guardMCP(plan.agent, plan.name, url, String(decoding: plan.before ?? Data(), as: UTF8.self))
            } else {
                guard Data(try ExistingSkillContent(url).digest.utf8) == plan.before else { throw LibraryIssue.changed }
            }
            try replace(record, data: plan.receipt, expected: nil)
            return
        }
        try safeParents(url); try safeParents(record)
        if plan.kind == .mcp {
            try guardMCP(plan.agent, plan.name, url, String(decoding: plan.before ?? Data(), as: UTF8.self))
            guard try read(url) == plan.before, let after = plan.after else { throw LibraryIssue.changed }
            try replace(url, data: after, expected: plan.before)
            guard try read(url) == after else { throw LibraryIssue.changed }
            do { try replace(record, data: plan.receipt, expected: plan.oldReceipt) }
            catch {
                try replace(url, data: plan.before, expected: after)
                throw error
            }
        } else if plan.action == .remove {
            guard let r = try receipt(plan.path, plan.name, owner),
                  Data(try skillDigest(url, receipt: r).utf8) == plan.before else { throw LibraryIssue.changed }
            let archived = state.appendingPathComponent("Removed/\(plan.id)/\(plan.name)")
            try safeParents(archived)
            try fm.moveItem(at: url, to: archived)
            do { try replace(record, data: nil, expected: plan.oldReceipt) }
            catch { try fm.moveItem(at: archived, to: url); throw error }
        } else {
            try checkVacantSkill(plan.agent, plan.name)
            guard let bundle = plan.bundle else { throw LibraryIssue.invalid }
            let stage = url.deletingLastPathComponent().appendingPathComponent(".aiusage-\(UUID())")
            try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: stage) }
            for file in bundle.files {
                let child = stage.appendingPathComponent(file.path)
                try safeParents(child)
                try file.data.write(to: child, options: .withoutOverwriting)
                try fm.setAttributes([.posixPermissions: file.executable ? 0o700 : 0o600], ofItemAtPath: child.path)
            }
            guard try SkillBundle.read(folder: stage).digest == bundle.digest else { throw LibraryIssue.changed }
            try fm.moveItem(at: stage, to: url)
            do { try replace(record, data: plan.receipt, expected: plan.oldReceipt) }
            catch {
                if (try? SkillBundle.read(folder: url).digest) == bundle.digest { try fm.moveItem(at: url, to: stage) }
                throw error
            }
        }
    }

    private func validateParents(_ url: URL) throws {
        let parent = url.deletingLastPathComponent().standardizedFileURL
        // resolvingSymlinksInPath 对尚不存在的后缀不能保证解析每一级；
        // 新建 skills/ 或收据目录前也要检查已存在的上级。
        var cursor = parent
        while cursor.path != home.path && cursor.path != "/" {
            if (try? fm.destinationOfSymbolicLink(atPath: cursor.path)) != nil { throw LibraryIssue.unsafe }
            cursor.deleteLastPathComponent()
        }
        guard parent.resolvingSymlinksInPath().path == parent.path else { throw LibraryIssue.unsafe }
    }

    private func safeParents(_ url: URL) throws {
        try validateParents(url)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private func replace(_ url: URL, data: Data?, expected: Data?) throws {
        try safeParents(url)
        guard try read(url) == expected else { throw LibraryIssue.changed }
        guard let data else {
            if expected != nil { try fm.removeItem(at: url) }
            return
        }
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".aiusage-\(UUID())")
        defer { try? fm.removeItem(at: tmp) }
        let mode = (try? fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0o600
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: mode]) else { throw CocoaError(.fileWriteUnknown) }
        guard try read(url) == expected else { throw LibraryIssue.changed }
        if expected == nil { try fm.moveItem(at: tmp, to: url) }
        else if rename(tmp.path, url.path) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}

extension SkillBundle {
    var digest: String {
        let manifest = files.map { "\($0.path)\0\($0.executable)\0\(ToolRules.digest($0.data))" }.joined(separator: "\0")
        return ToolRules.digest(Data(manifest.utf8))
    }
}

