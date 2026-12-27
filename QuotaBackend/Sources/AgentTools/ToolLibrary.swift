import Foundation
import QuotaBackend

struct ToolReceipt: Codable {
    let marker: UUID, name: String, path: String, source: String, digest: String, blockHash: String?
    var adopted: Bool? // 旧版本的收据没有此字段。
}

public enum ToolAction: Sendable { case install, adopt, remove, restore }

public struct ToolChange: Identifiable, Sendable {
    public let id: UUID
    public let agent: ToolAgent, kind: ToolKind, name: String, source: String, path: String, action: ToolAction
    public internal(set) var details: [String] = []
    public internal(set) var instructions: String?
    /// 会受这次变更影响的全部 CLI，当前客户端排在最前。
    public internal(set) var affectedAgents: [ToolAgent] = []
    public internal(set) var linkedSkill = false
    /// 将写入的条目原文（安装 MCP 时）。
    public internal(set) var snippet: String?
    /// 卸载时留存副本的位置。
    public internal(set) var archivePath: String?

    // 提交所需的内部状态。
    var before: Data?, after: Data?, receipt: Data?, oldReceipt: Data?, bundle: SkillBundle?
    /// 预览时目标条目的指纹；安装时为 nil（条目尚不存在）。提交时只核对它，不要求整份文件不变。
    var entryDigest: String?
    var payload: ToolPayload?, marker = UUID(), blockHash: String?, adoptedEntry = false, archive: Data?
    /// 卸载记录（写入 Removed/<操作 ID>/removal.json）；恢复时为被恢复的那一条。界面据此提供「撤销」。
    public internal(set) var removal: ToolRemoval?
    /// 恢复 MCP 时写回的原定义：JSON 条目与 Codex 的 TOML 原文。
    var restoreEntry: Data?, restoreTOML: String?

    init(agent: ToolAgent, kind: ToolKind, name: String, source: String, path: String, action: ToolAction) {
        id = UUID()
        self.agent = agent; self.kind = kind; self.name = name; self.source = source; self.path = path; self.action = action
    }
}

/// 每个 CLI 的落盘约定集中在这里：MCP 全局配置、新 Skill 的默认目录、会扫描的全部 Skill 目录、
/// 改变配置位置的环境变量，以及判断"本机有这个客户端"的依据。新增客户端时只需补一项布局和配置格式。
struct ClientLayout {
    let scopeKey: String
    let config: URL
    let format: MCPFormat
    let skillHome: URL
    let skillRoots: [URL]
    let markers: [URL]
}

/// 每个窗口共享一个写入队列。预览没有副作用，只有 apply 可以改变配置。
public actor ToolLibrary {
    public static let shared = ToolLibrary(modernOpenCode: nil, loginShell: LoginShellEnvironment.userShell)
    let home: URL, state: URL
    private let baseVariables: [String: String], loginShell: URL?
    /// 进程环境叠加登录 shell 中决定配置位置的变量：从访达启动的 App 读不到 shell 里 export 的 CODEX_HOME 等，
    /// 而 CLI 是在终端里按这些变量找配置的。只在第一次使用时读取一次，且不在主线程。
    private(set) lazy var variables: [String: String] = {
        guard let loginShell else { return baseVariables }
        return baseVariables.merging(LoginShellEnvironment.read(Self.locationVariables, shell: loginShell)) { _, shell in shell }
    }()
    static let locationVariables: Set<String> = ["CODEX_HOME", "CLAUDE_CONFIG_DIR", "XDG_CONFIG_HOME", "DSH_HOME",
                                                 "OPENCODE_CONFIG", "OPENCODE_CONFIG_DIR", "OPENCODE_CONFIG_CONTENT",
                                                 "PI_CODING_AGENT_DIR", "OPENCLAW_STATE_DIR", "OPENCLAW_CONFIG_PATH", "HERMES_HOME"]
    /// 测试用：在原子交换之前执行，用来模拟第三方程序恰好在这一刻写入。
    private var beforeSwap: (@Sendable (URL) -> Void)?
    func setBeforeSwap(_ hook: (@Sendable (URL) -> Void)?) { beforeSwap = hook }
    private let schemaOverride: Bool?
    private lazy var modernOpenCode = schemaOverride ?? (resolveOpenCodeStorage().schema == .v2)
    let fm = FileManager.default

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                variables: [String: String] = ProcessInfo.processInfo.environment,
                modernOpenCode: Bool? = false, loginShell: URL? = nil) {
        self.home = home.standardizedFileURL.resolvingSymlinksInPath(); baseVariables = variables; self.loginShell = loginShell
        state = self.home.appendingPathComponent(".config/aiusage/tool-library")
        schemaOverride = modernOpenCode
    }

    private var resolver: OpenCodeConfigResolver { .init(homeDirectory: home.path, environment: variables) }
    private func override(_ key: String, _ fallback: String, relativeTo base: URL) -> URL {
        let value = variables[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.hasPrefix("/") ? URL(fileURLWithPath: value) : URL(fileURLWithPath: fallback)
    }
    private func override(_ key: String, _ fallback: String) -> URL {
        let value = variables[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if value.hasPrefix("~/") { return home.appendingPathComponent(String(value.dropFirst(2))) }
        return value.hasPrefix("/") ? URL(fileURLWithPath: value) : home.appendingPathComponent(fallback)
    }

    func layout(_ agent: ToolAgent) -> ClientLayout {
        switch agent {
        case .codex:
            let codexHome = override("CODEX_HOME", ".codex"), shared = home.appendingPathComponent(".agents/skills")
            return .init(scopeKey: "CODEX_HOME", config: codexHome.appendingPathComponent("config.toml"), format: .codexTOML, skillHome: shared,
                         skillRoots: [shared, codexHome.appendingPathComponent("skills")], markers: [codexHome])
        case .claude:
            let dir = override("CLAUDE_CONFIG_DIR", ".claude"), legacy = dir.appendingPathComponent(".claude.json")
            let explicit = variables["CLAUDE_CONFIG_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            let config = explicit || fm.fileExists(atPath: legacy.path) ? legacy : home.appendingPathComponent(".claude.json")
            let skills = dir.appendingPathComponent("skills")
            return .init(scopeKey: "CLAUDE_CONFIG_DIR", config: config, format: .claudeJSON, skillHome: skills, skillRoots: [skills], markers: [dir, config])
        case .openCode:
            let dir = URL(fileURLWithPath: resolver.configDirectory), skills = dir.appendingPathComponent("skills")
            return .init(scopeKey: "XDG_CONFIG_HOME", config: URL(fileURLWithPath: resolver.resolve().managementTarget.path), format: .openCodeJSONC, skillHome: skills,
                         skillRoots: [skills, home.appendingPathComponent(".claude/skills"), home.appendingPathComponent(".agents/skills")],
                         markers: [dir])
        case .harness:
            let dir = override("DSH_HOME", ".dsh"), skills = dir.appendingPathComponent("skills")
            return .init(scopeKey: "DSH_HOME", config: harnessPatch(harnessProfiles(in: dir).first ?? "web", in: dir), format: .harnessYAML, skillHome: skills,
                         skillRoots: [skills, home.appendingPathComponent(".agents/skills")], markers: [dir])
        case .pi:
            let dir = override("PI_CODING_AGENT_DIR", ".pi/agent"), skills = dir.appendingPathComponent("skills")
            return .init(scopeKey: "PI_CODING_AGENT_DIR", config: dir.appendingPathComponent("mcp.json"), format: .piJSON, skillHome: skills,
                         skillRoots: [skills, home.appendingPathComponent(".agents/skills")], markers: [dir])
        case .openClaw:
            let dir = override("OPENCLAW_STATE_DIR", ".openclaw"), skills = dir.appendingPathComponent("skills")
            // 换了数据目录后它不再读共享的技能目录。
            let shared = dir.path == home.appendingPathComponent(".openclaw").path ? [home.appendingPathComponent(".agents/skills")] : []
            return .init(scopeKey: "OPENCLAW_STATE_DIR", config: override("OPENCLAW_CONFIG_PATH", dir.appendingPathComponent("openclaw.json").path, relativeTo: dir),
                         format: .openClawJSON5, skillHome: skills, skillRoots: [skills] + shared, markers: [dir])
        case .hermes:
            let dir = override("HERMES_HOME", ".hermes"), skills = dir.appendingPathComponent("skills")
            return .init(scopeKey: "HERMES_HOME", config: dir.appendingPathComponent("config.yaml"), format: .hermesYAML, skillHome: skills,
                         skillRoots: [skills], markers: [dir])
        }
    }

    /// 本机能管理的客户端。
    private var agents: [ToolAgent] {
        ToolAgent.allCases.filter { agent in
            guard let client = agent.client else { return true }
            return client.isInstalled(SessionEnvironment(homeDirectory: home.path, variables: variables))
        }
    }

    /// 能管理 MCP 的 Harness 配置档，Web 优先，其次桌面版。
    private func harnessProfiles(in directory: URL) -> [String] {
        let installed = HarnessProfile.installedNames(home: directory)
        return ["web", "desktop"].filter(installed.contains) + installed.filter { !["web", "desktop"].contains($0) }
    }

    private func harnessPatch(_ profile: String, in directory: URL) -> URL {
        directory.appendingPathComponent("profiles/\(profile)/cordis.patch.yml")
    }

    // MARK: - Skill 目录实体

    struct DirectoryID: Hashable { let device: UInt64, inode: UInt64 }

    /// 跟随软链接取目录的设备号与 inode：`~/.claude/skills -> ~/.agents/skills` 这类共享按同一目录处理。
    private func directoryID(_ url: URL) -> DirectoryID? {
        var info = stat()
        guard stat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return .init(device: UInt64(UInt32(bitPattern: info.st_dev)), inode: UInt64(info.st_ino))
    }

    /// 一组指向同一目录的 Skill 发现路径。canonical 优先取不经软链接的路径，所有写入都落在它上面。
    struct RootGroup {
        var paths: [URL], readers: [ToolAgent], id: DirectoryID?
        var canonical: URL
    }

    private func rootGroups(excluding invalid: Set<ToolAgent> = []) -> [RootGroup] {
        var groups: [RootGroup] = [], index: [String: Int] = [:]
        for agent in agents where !invalid.contains(agent) {
            for root in layout(agent).skillRoots {
                let id = directoryID(root)
                let key = id.map { "id:\($0.device):\($0.inode)" } ?? "path:" + root.standardizedFileURL.path
                if let i = index[key] {
                    if !groups[i].paths.contains(where: { $0.path == root.path }) { groups[i].paths.append(root) }
                    if !groups[i].readers.contains(agent) { groups[i].readers.append(agent) }
                } else {
                    index[key] = groups.count
                    groups.append(.init(paths: [root], readers: [agent], id: id, canonical: root))
                }
            }
        }
        for i in groups.indices { groups[i].canonical = groups[i].paths.first { linkedComponent($0) == nil } ?? groups[i].paths[0] }
        return groups
    }

    private func group(containing directory: URL, in groups: [RootGroup]) -> RootGroup? {
        let path = directory.standardizedFileURL.path, id = directoryID(directory)
        return groups.first { $0.paths.contains { $0.standardizedFileURL.path == path } } ?? id.flatMap { id in groups.first { $0.id == id } }
    }

    func readers(ofSkillAt path: String, name: String) -> [ToolAgent] {
        group(containing: URL(fileURLWithPath: path).deletingLastPathComponent(), in: rootGroups())?.readers ?? []
    }

    /// 收据归属：同一目录只登记一次，优先归给把它当作默认安装目录的客户端。
    private func owner(of path: String, name: String, readers: [ToolAgent]) -> ToolAgent? {
        readers.first { layout($0).skillHome.appendingPathComponent(name).path == path } ?? readers.first
    }

    private func receiptOwner(_ agent: ToolAgent, kind: ToolKind, path: String, name: String) -> ToolAgent {
        guard kind == .skill else { return agent }
        return owner(of: path, name: name, readers: readers(ofSkillAt: path, name: name)) ?? agent
    }

    private func orderedReaders(_ agent: ToolAgent, path: String, name: String) -> [ToolAgent] {
        [agent] + readers(ofSkillAt: path, name: name).filter { $0 != agent }
    }

    // MARK: - 路径与可写性

    func display(_ path: String) -> String {
        path.hasPrefix(home.path + "/") ? "~" + path.dropFirst(home.path.count) : path
    }

    private func linkedComponent(_ url: URL) -> URL? {
        var cursor = url.standardizedFileURL
        while cursor.path != home.path && cursor.path != "/" && !cursor.path.isEmpty {
            if (try? fm.destinationOfSymbolicLink(atPath: cursor.path)) != nil { return cursor }
            cursor.deleteLastPathComponent()
        }
        return nil
    }

    /// 目录链上有软链接时不写入，并说明是哪一级。
    private func directoryBlocker(_ directory: URL) -> LibraryIssue? {
        guard let link = linkedComponent(directory) else { return nil }
        let target = (try? fm.destinationOfSymbolicLink(atPath: link.path)) ?? "?"
        return LibraryIssue("\(display(link.path)) is a symbolic link to \(target). AIUsage does not write through links.",
                            "\(display(link.path)) 是指向 \(target) 的软链接，AIUsage 不经软链接写入。")
    }

    /// 配置文件本身或其所在目录经软链接时：清单照常读取，写入一律拒绝。
    private func configBlocker(_ url: URL) -> LibraryIssue? {
        if let target = try? fm.destinationOfSymbolicLink(atPath: url.path) {
            return LibraryIssue("\(display(url.path)) is a symbolic link to \(target). AIUsage reads it but does not rewrite linked configuration; edit the original file instead.",
                                "\(display(url.path)) 是指向 \(target) 的软链接。AIUsage 只读取，不改写软链接配置，请直接编辑原文件。")
        }
        return directoryBlocker(url.deletingLastPathComponent())
    }

    private func layerIssue(_ path: String) -> LibraryIssue {
        LibraryIssue("Defined in another configuration layer (\(display(path))). Manage it in that layer.",
                     "定义在附加配置层（\(display(path))），请在该配置层管理。")
    }

    private func projectIssue(_ project: String, _ name: String) -> LibraryIssue {
        LibraryIssue("Project-scoped server for \(display(project)). This version manages user-level configuration only; run `claude mcp remove \(name) -s local` in that project to remove it.",
                     "项目级服务（\(display(project))）。本版只管理用户级配置，可在该项目中运行 claude mcp remove \(name) -s local 移除。")
    }

    private func issue(_ error: Error) -> LibraryIssue {
        (error as? LibraryIssue) ?? LibraryIssue(error.localizedDescription, error.localizedDescription)
    }

    public func destination(_ agent: ToolAgent, kind: ToolKind, name: String) -> String {
        if kind == .mcp { return layout(agent).config.path }
        // 默认放共享目录；那里若会让别的客户端看到两个同名技能，就放到只有它自己读的目录。
        let home = layout(agent), groups = rootGroups()
        let paths = ([home.skillHome] + home.skillRoots.filter { group(containing: $0, in: groups)?.readers == [agent] }).map {
            (group(containing: $0, in: groups)?.canonical ?? $0).appendingPathComponent(name).path
        }
        return paths.first { (try? checkVacantSkill(agent, name, destination: $0)) != nil } ?? paths[0]
    }

    private func validateScope(_ agent: ToolAgent) throws {
        let key = layout(agent).scopeKey
        if let v = variables[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty,
           !v.hasPrefix("/"), !v.hasPrefix("~/") {
            throw LibraryIssue("Use an absolute directory for \(key).", "请为 \(key) 指定绝对目录。")
        }
    }

    private func validateExisting(agent: ToolAgent, kind: ToolKind, name: String, path: String, scope: String?) throws {
        try validateScope(agent)
        guard !name.isEmpty, !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw LibraryIssue.unsafe }
        let url = URL(fileURLWithPath: path)
        if kind == .skill {
            guard !name.hasPrefix("."), !name.contains("/"), readers(ofSkillAt: path, name: name).contains(agent) else { throw LibraryIssue.unsafe }
            if let issue = directoryBlocker(url.deletingLastPathComponent()) { throw issue }
        } else {
            if let scope { throw projectIssue(scope, name) }
            guard path == layout(agent).config.path else { throw layerIssue(path) }
            if let issue = configBlocker(url) { throw issue }
        }
    }

    private func skillDigest(_ url: URL, receipt: ToolReceipt) throws -> String {
        receipt.adopted == true ? try ExistingSkillContent(url).digest : try SkillBundle.read(folder: url).digest
    }

    private func receiptURL(_ path: String, _ name: String, _ agent: ToolAgent) -> URL {
        state.appendingPathComponent("receipts/" + ToolRules.digest(Data("\(agent.rawValue)\0\(path)\0\(name)".utf8)) + ".json")
    }

    private func removedFolder(_ id: UUID) -> URL { state.appendingPathComponent("Removed/\(id.uuidString)") }

    func read(_ url: URL) throws -> Data? {
        do {
            let v = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
            guard v.isRegularFile == true, v.isSymbolicLink != true, (v.fileSize ?? .max) <= 32 * 1024 * 1024 else { throw LibraryIssue.unsafe }
            return try Data(contentsOf: url)
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile || e.code == .fileNoSuchFile { return nil }
    }

    /// 只用于展示清单：配置文件是软链接时读取其目标内容。
    private func readForListing(_ url: URL) throws -> Data? {
        guard (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil else { return try read(url) }
        return try read(url.resolvingSymlinksInPath())
    }

    private func guardMCP(_ agent: ToolAgent, _ name: String, _ url: URL, _ text: String) throws {
        switch agent {
        case .codex:
            if fm.fileExists(atPath: url.path + ".aiusage.bak") || text.contains("# >>> AIUSAGE-CODEX-") { throw LibraryIssue.takeover }
        case .openCode:
            let res = resolver.resolve()
            if fm.fileExists(atPath: home.appendingPathComponent(".config/aiusage/opencode-takeover.json").path) ||
                res.globalLayers.contains(where: { fm.fileExists(atPath: $0.path + ".aiusage.bak") }) { throw LibraryIssue.takeover }
            for (layer, doc) in try openCodeLayers(listing: false) where layer != url.path && doc.entries[name] != nil {
                throw LibraryIssue("Another OpenCode layer defines this server: \(layer)", "其他 OpenCode 配置层已定义此服务：\(layer)")
            }
        case .harness:
            guard fm.fileExists(atPath: url.deletingLastPathComponent().path) else {
                throw LibraryIssue("Open DeepSeek Harness once first so it creates its profile.", "请先打开一次 DeepSeek Harness，让它建好配置档。")
            }
        case .openClaw, .hermes:
            // 从零写一份配置会缺少它们首次设置时生成的内容。
            guard fm.fileExists(atPath: url.path) else {
                throw LibraryIssue("Set up \(agent.rawValue) once first so it creates its configuration.", "请先完成一次 \(agent.rawValue) 的初始设置，让它建好配置文件。")
            }
        case .claude, .pi: break
        }
    }

    /// Harness 的每个配置档各有一份服务；除了默认那份，其余只列出，不改写。
    private func otherHarnessPatches(_ agent: ToolAgent) -> [URL] {
        guard agent == .harness else { return [] }
        let directory = override("DSH_HOME", ".dsh")
        return harnessProfiles(in: directory).dropFirst().map { harnessPatch($0, in: directory) }
    }

    private func openCodeLayers(listing: Bool) throws -> [(String, MCPDocument)] {
        let res = resolver.resolve()
        var paths = res.existingGlobalLayers.map(\.path)
        if let custom = res.customConfigPath { paths.append(custom) }
        paths += res.customDirectoryLayers.filter(\.exists).map(\.path)
        var docs: [(String, MCPDocument)] = []
        for path in paths {
            let url = URL(fileURLWithPath: path)
            if let bytes = try listing ? readForListing(url) : read(url) {
                docs.append((path, try MCPDocument(bytes, format: layout(.openCode).format, modern: modernOpenCode)))
            }
        }
        if let inline = variables["OPENCODE_CONFIG_CONTENT"], !inline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            docs.append(("OPENCODE_CONFIG_CONTENT", try MCPDocument(Data(inline.utf8), format: layout(.openCode).format, modern: modernOpenCode)))
        }
        return docs
    }

    private func receipt(_ path: String, _ name: String, _ agent: ToolAgent) throws -> ToolReceipt? {
        guard let bytes = try read(receiptURL(path, name, agent)) else { return nil }
        let r = try JSONDecoder().decode(ToolReceipt.self, from: bytes)
        guard r.path == path, r.name == name else { throw LibraryIssue.invalid }
        return r
    }

    // MARK: - 清单

    public func inventory() -> ToolInventory {
        var snapshot = ToolInventory()
        var invalid = Set<ToolAgent>()
        for agent in agents {
            do { try validateScope(agent) } catch {
                invalid.insert(agent)
                for kind in ToolKind.allCases { snapshot.notices.append(.init(agent: agent, kind: kind, issue: issue(error))) }
            }
        }
        for agent in agents where !invalid.contains(agent) {
            if layout(agent).markers.contains(where: { fm.fileExists(atPath: $0.path) }) { snapshot.detected.insert(agent) }
            do { snapshot.entries += try mcpEntries(agent) }
            catch { snapshot.notices.append(.init(agent: agent, kind: .mcp, issue: issue(error))) }
        }
        for group in rootGroups(excluding: invalid) where fm.fileExists(atPath: group.canonical.path) {
            do { snapshot.entries += try skillEntries(in: group) }
            catch { for reader in group.readers { snapshot.notices.append(.init(agent: reader, kind: .skill, issue: issue(error))) } }
        }
        snapshot.entries.sort { ($0.name.lowercased(), $0.agent.rawValue, $0.path, $0.scope ?? "") < ($1.name.lowercased(), $1.agent.rawValue, $1.path, $1.scope ?? "") }
        snapshot.removals = removals()
        return snapshot
    }

    private func mcpEntries(_ agent: ToolAgent) throws -> [ToolInstall] {
        let url = layout(agent).config
        let docs = agent == .openCode ? try openCodeLayers(listing: true) : try ([url] + otherHarnessPatches(agent)).reversed()
            .map { ($0.path, try MCPDocument(readForListing($0), format: layout(agent).format, modern: false)) }
        var items: [String: ToolInstall] = [:], projects: [ToolInstall] = []
        for (path, doc) in docs {
            let layerBlocker = path == url.path ? configBlocker(url) : layerIssue(path)
            for name in doc.entries.keys {
                var state = InstallationState.external, record: ToolReceipt?, blocker = layerBlocker
                do {
                    record = try receipt(path, name, agent)
                    if let r = record { state = r.digest == doc.digest(name) ? .managed : .modified }
                } catch { blocker = blocker ?? issue(error) }
                items[name] = ToolInstall(name: name, kind: .mcp, agent: agent, path: path, state: state, source: record?.source,
                                          adopted: record?.adopted == true, summary: doc.summary(name), blocker: blocker)
            }
            for (project, servers) in doc.projectEntries {
                for (name, value) in servers {
                    projects.append(ToolInstall(name: name, kind: .mcp, agent: agent, path: path, state: .external, source: nil, scope: project,
                                                summary: MCPDocument.summarize(value), blocker: projectIssue(project, name)))
                }
            }
        }
        return Array(items.values) + projects
    }

    private func skillEntries(in group: RootGroup) throws -> [ToolInstall] {
        var result: [ToolInstall] = []
        let directory = group.canonical, blockerForGroup = directoryBlocker(directory)
        let bundled = bundledSkills(in: directory)
        for folder in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            let name = folder.lastPathComponent, marker = folder.appendingPathComponent("SKILL.md")
            guard fm.fileExists(atPath: marker.path) else {
                if group.readers == [.hermes] || group.readers == [.openClaw] {
                    result += categorySkills(in: directory.appendingPathComponent(name), agent: group.readers[0], excluding: bundled)
                }
                continue
            }
            if bundled.contains(name) { continue }
            // 枚举返回的 URL 在 macOS 上可能把 /var 改写成 /private/var；收据始终使用与安装预览一致的逻辑路径。
            let path = directory.appendingPathComponent(name).path
            let owner = owner(of: path, name: name, readers: group.readers) ?? group.readers[0]
            var state = InstallationState.external, record: ToolReceipt?, blocker = blockerForGroup
            do {
                record = try receipt(path, name, owner)
                if let r = record { state = (try? skillDigest(folder, receipt: r)) == r.digest ? .managed : .modified }
            } catch { blocker = blocker ?? issue(error) }
            var summary = ToolSummary()
            summary.description = skillDescription(marker)
            for agent in group.readers {
                result.append(ToolInstall(name: name, kind: .skill, agent: agent, path: path, state: state, source: record?.source,
                                          adopted: record?.adopted == true, readers: group.readers, owner: owner, summary: summary, blocker: blocker))
            }
        }
        return result
    }

    /// Hermes 与 OpenClaw 会把技能按分类放进子目录。这些由它们自己维护，只列出，不改动。
    private func categorySkills(in category: URL, agent: ToolAgent, excluding bundled: Set<String>) -> [ToolInstall] {
        ((try? fm.contentsOfDirectory(atPath: category.path)) ?? []).filter { !$0.hasPrefix(".") && !bundled.contains($0) }.compactMap { name in
            let path = category.appendingPathComponent(name), marker = path.appendingPathComponent("SKILL.md")
            guard fm.fileExists(atPath: marker.path) else { return nil }
            var summary = ToolSummary()
            summary.description = skillDescription(marker)
            let issue = LibraryIssue("\(agent.rawValue) keeps this skill in its own \(category.lastPathComponent) folder. Manage it in \(agent.rawValue).",
                                     "\(agent.rawValue) 把它放在自己的 \(category.lastPathComponent) 分类里，请在 \(agent.rawValue) 中管理。")
            return ToolInstall(name: name, kind: .skill, agent: agent, path: path.path, state: .external, source: nil,
                               readers: [agent], owner: agent, summary: summary, blocker: issue)
        }
    }

    /// Hermes 自带的技能登记在 .bundled_manifest（每行「名称:指纹」），由它自己更新，不算用户安装的。
    private func bundledSkills(in directory: URL) -> Set<String> {
        guard let data = fm.contents(atPath: directory.appendingPathComponent(".bundled_manifest").path) else { return [] }
        return Set(String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { $0.split(separator: ":").first.map(String.init) })
    }

    private func skillDescription(_ marker: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: marker) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 64 * 1024), let text = String(data: data, encoding: .utf8),
              let value = SkillFrontMatter(text)?.field("description") else { return nil }
        return value.count > 280 ? String(value.prefix(279)) + "…" : value
    }

    // MARK: - 目录中的工具在各 CLI 的落点

    /// 规则集中在这里，界面不再比较来源字符串或按名字猜配对：
    /// 同名已安装优先取目标位置那一项；共享目录列出其他读取方；不能安装时给出原因。
    public func targets(for tool: LibraryTool, in inventory: ToolInventory) -> [ToolTarget] {
        agents.map { agent in
            let destination = destination(agent, kind: tool.kind, name: tool.name)
            let visible = inventory.entries.filter { $0.agent == agent && $0.kind == tool.kind && $0.name == tool.name && $0.scope == nil }
            let existing = visible.first { $0.path == destination } ?? visible.first
            let shared = tool.kind == .skill
                ? (existing?.readers ?? readers(ofSkillAt: destination, name: tool.name)).filter { $0 != agent } : []
            let action: ToolTarget.Action
            if let existing {
                switch existing.nextAction {
                case .remove where existing.adopted || existing.source == tool.source: action = .remove
                case .remove:
                    let origin = existing.source.map(display) ?? "?"
                    action = .unavailable(LibraryIssue("A tool with this name was installed from \(origin). Manage it under Installed.",
                                                       "同名工具已从 \(origin) 安装，请在「已安装」中管理。"))
                case .adopt: action = .adopt
                case .unavailable(let reason): action = .unavailable(reason)
                }
            } else if let reason = installBlocker(tool, agent, destination: destination) {
                action = .unavailable(reason)
            } else { action = .install }
            return ToolTarget(agent: agent, path: existing?.path ?? destination, existing: existing, sharedWith: shared,
                              detected: inventory.detected.contains(agent), action: action)
        }
    }

    private func installBlocker(_ tool: LibraryTool, _ agent: ToolAgent, destination: String) -> LibraryIssue? {
        if case .unavailable = tool.payload { return .manualSetup }
        do {
            try validateScope(agent)
            let url = URL(fileURLWithPath: destination)
            if tool.kind == .mcp {
                if let reason = configBlocker(url) { return reason }
                let doc = try MCPDocument(read(url), format: layout(agent).format, modern: modernOpenCode)
                try guardMCP(agent, tool.name, url, doc.text)
            } else {
                if let reason = directoryBlocker(url.deletingLastPathComponent()) { return reason }
                try checkVacantSkill(agent, tool.name, destination: destination)
            }
            return nil
        } catch { return issue(error) }
    }

    /// 新 Skill 不能与任何读取方已加载的同名 Skill 并存，否则该 CLI 会看到两个同名条目。
    private func checkVacantSkill(_ agent: ToolAgent, _ name: String, destination: String) throws {
        for reader in orderedReaders(agent, path: destination, name: name) {
            for root in layout(reader).skillRoots {
                let path = root.appendingPathComponent(name).path
                guard fm.fileExists(atPath: path) || (try? fm.destinationOfSymbolicLink(atPath: path)) != nil else { continue }
                if path == destination { throw LibraryIssue.occupied }
                throw LibraryIssue("\(reader.rawValue) already loads a skill named \(name) from \(display(path)).",
                                   "\(reader.rawValue) 已从 \(display(path)) 加载同名 Skill。")
            }
        }
    }

    // MARK: - 预览

    public func preview(_ tool: LibraryTool, agent: ToolAgent, bundle: SkillBundle? = nil) throws -> ToolChange {
        try validateScope(agent)
        guard ToolRules.name(tool.name) else { throw LibraryIssue.unsafe }
        let path = destination(agent, kind: tool.kind, name: tool.name), url = URL(fileURLWithPath: path)
        var change = ToolChange(agent: agent, kind: tool.kind, name: tool.name, source: tool.source, path: path, action: .install)
        let digest: String
        if tool.kind == .mcp {
            if let reason = configBlocker(url) { throw reason }
            let before = try read(url)
            let doc = try MCPDocument(before, format: layout(agent).format, modern: modernOpenCode)
            try guardMCP(agent, tool.name, url, doc.text)
            let edit = try doc.edited(name: tool.name, payload: tool.payload, marker: change.marker, blockHash: nil)
            guard let d = try MCPDocument(edit.data, format: layout(agent).format, modern: modernOpenCode).digest(tool.name) else { throw LibraryIssue.invalid }
            digest = d
            change.before = before; change.after = edit.data; change.blockHash = edit.blockHash
            change.snippet = edit.snippet; change.payload = tool.payload; change.affectedAgents = [agent]
            switch tool.payload {
            case let .http(s): change.details = [s]
            case let .stdio(c, args): change.details = [c] + args
            default: throw LibraryIssue.invalid
            }
        } else {
            guard let bundle, bundle.name == tool.name else { throw LibraryIssue("Skill name does not match SKILL.md.", "Skill 名称与 SKILL.md 不一致。") }
            if let reason = directoryBlocker(url.deletingLastPathComponent()) { throw reason }
            try checkVacantSkill(agent, tool.name, destination: path)
            digest = bundle.digest
            change.bundle = bundle; change.instructions = bundle.instructions
            change.details = [bundle.revision] + bundle.files.map(\.path)
            change.affectedAgents = orderedReaders(agent, path: path, name: tool.name)
        }
        let owner = receiptOwner(agent, kind: tool.kind, path: path, name: tool.name)
        change.receipt = try JSONEncoder().encode(ToolReceipt(marker: change.marker, name: tool.name, path: path, source: tool.source,
                                                              digest: digest, blockHash: change.blockHash))
        change.oldReceipt = try read(receiptURL(path, tool.name, owner))
        return change
    }

    /// 纳管只登记现有内容，不安装、不改写。预演一次移除，确保承诺的管理动作确实可用。
    public func previewAdoption(_ item: ToolInstall) throws -> ToolChange { try previewAdoption(item, replacingRecord: false) }

    private func previewAdoption(_ item: ToolInstall, replacingRecord: Bool) throws -> ToolChange {
        if let blocker = item.blocker { throw blocker }
        try validateExisting(agent: item.agent, kind: item.kind, name: item.name, path: item.path, scope: item.scope)
        let owner = receiptOwner(item.agent, kind: item.kind, path: item.path, name: item.name)
        let record = try read(receiptURL(item.path, item.name, owner))
        guard replacingRecord ? record != nil : item.state == .external && record == nil else { throw LibraryIssue.changed }
        let url = URL(fileURLWithPath: item.path)
        try validateParents(url)
        var change = ToolChange(agent: item.agent, kind: item.kind, name: item.name, source: item.path, path: item.path, action: .adopt)
        let digest: String
        if item.kind == .mcp {
            guard let data = try read(url) else { throw LibraryIssue.changed }
            let doc = try MCPDocument(data, format: layout(item.agent).format, modern: modernOpenCode)
            try guardMCP(item.agent, item.name, url, doc.text)
            guard let signature = doc.digest(item.name) else { throw LibraryIssue.invalid }
            _ = try doc.edited(name: item.name, payload: nil, marker: change.marker, blockHash: nil, adopted: true)
            digest = signature
            change.before = data; change.entryDigest = signature; change.affectedAgents = [item.agent]
            if let label = doc.endpointLabel(item.name) { change.details = [label] }
        } else {
            let content = try ExistingSkillContent(url)
            digest = content.digest
            change.before = Data(content.digest.utf8); change.linkedSkill = content.isLink
            change.affectedAgents = orderedReaders(item.agent, path: item.path, name: item.name)
        }
        change.receipt = try JSONEncoder().encode(ToolReceipt(marker: change.marker, name: item.name, path: item.path, source: item.path,
                                                              digest: digest, blockHash: nil, adopted: true))
        change.oldReceipt = record
        return change
    }

    /// 不论是不是 AIUsage 装的都能卸载。没有登记过，或登记后又改过的，先按现状登记，这样卸载时才能留底、之后能恢复。
    /// 登记只写收据，不改动工具本身；用户取消卸载也没有影响。
    public func previewUninstall(_ item: ToolInstall) throws -> ToolChange {
        if item.state != .managed { try apply(previewAdoption(item, replacingRecord: item.state == .modified)) }
        return try previewRemoval(item)
    }

    /// 把已经装在某个客户端的工具变成可以装到别处的模板。MCP 带有请求头或环境变量时不照抄，那里通常是密钥。
    public func template(for item: ToolInstall) throws -> LibraryTool {
        let source = item.source ?? item.path
        guard item.kind == .mcp else {
            return LibraryTool(item.name, title: item.name, summary: item.summary.description ?? "", source: source, kind: .skill,
                               payload: .folder(URL(fileURLWithPath: item.path).resolvingSymlinksInPath()))
        }
        guard item.summary.environment == 0, item.summary.headers == 0 else {
            throw LibraryIssue("This server uses environment variables or headers, often secrets, so it isn't copied automatically. Add it with those values filled in.",
                               "这个服务带有环境变量或请求头，通常是密钥，不会自动复制。请手动添加并填写。")
        }
        let doc = try MCPDocument(readForListing(URL(fileURLWithPath: item.path)), format: layout(item.agent).format, modern: modernOpenCode)
        guard let entry = (item.scope.map { doc.projectEntries[$0] ?? [:] } ?? doc.entries)[item.name] as? MCPDocument.Object,
              let payload = MCPDocument.payload(of: entry) else { throw LibraryIssue.manualSetup }
        return LibraryTool(item.name, title: item.name, summary: "", source: source, kind: .mcp, payload: payload)
    }

    public func previewRemoval(_ item: ToolInstall) throws -> ToolChange {
        if let blocker = item.blocker { throw blocker }
        try validateExisting(agent: item.agent, kind: item.kind, name: item.name, path: item.path, scope: item.scope)
        let owner = receiptOwner(item.agent, kind: item.kind, path: item.path, name: item.name)
        guard let r = try receipt(item.path, item.name, owner) else { throw LibraryIssue.external }
        let url = URL(fileURLWithPath: item.path)
        var change = ToolChange(agent: item.agent, kind: item.kind, name: item.name, source: r.source, path: item.path, action: .remove)
        if item.kind == .mcp {
            let before = try read(url)
            let doc = try MCPDocument(before, format: layout(item.agent).format, modern: modernOpenCode)
            try guardMCP(item.agent, item.name, url, doc.text)
            guard doc.digest(item.name) == r.digest else { throw LibraryIssue.external }
            let edit = try doc.edited(name: item.name, payload: nil, marker: r.marker, blockHash: r.blockHash, adopted: r.adopted == true)
            change.before = before; change.after = edit.data; change.entryDigest = r.digest
            change.marker = r.marker; change.blockHash = r.blockHash; change.adoptedEntry = r.adopted == true
            change.archive = try archiveRecord(item, configuration: url, entry: doc.entries[item.name], removed: edit.removed)
            change.archivePath = removedFolder(change.id).appendingPathComponent("\(item.name).mcp.json").path
            change.affectedAgents = [item.agent]
        } else {
            guard try skillDigest(url, receipt: r) == r.digest else { throw LibraryIssue.external }
            change.before = Data(r.digest.utf8)
            change.archivePath = removedFolder(change.id).appendingPathComponent(item.name).path
            change.affectedAgents = orderedReaders(item.agent, path: item.path, name: item.name)
            change.linkedSkill = (try? fm.destinationOfSymbolicLink(atPath: item.path)) != nil
        }
        change.oldReceipt = try read(receiptURL(item.path, item.name, owner))
        change.removal = ToolRemoval(id: change.id, name: item.name, kind: item.kind, agent: item.agent, path: item.path,
                                     removedAt: Date(), source: r.source, archive: change.archivePath ?? "")
        return change
    }

    /// 卸载 MCP 前留存原定义：JSON 条目原样保存；Codex 另存被移除的 TOML 原文，便于逐字恢复。
    private func archiveRecord(_ item: ToolInstall, configuration: URL, entry: Any?, removed: String?) throws -> Data {
        var record: [String: Any] = ["client": item.agent.rawValue, "configuration": configuration.path, "name": item.name,
                                     "removedAt": ISO8601DateFormatter().string(from: Date())]
        if let entry, JSONSerialization.isValidJSONObject([entry]) { record["entry"] = entry }
        if layout(item.agent).format.syntax == .toml, let removed { record["toml"] = removed }
        return try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    // MARK: - 提交

    /// 提交前再次核对目标与收据；完成目标变更后更新收据，失败时回退本次写入。
    public func apply(_ plan: ToolChange) throws {
        if plan.action == .install {
            guard plan.path == destination(plan.agent, kind: plan.kind, name: plan.name) else { throw LibraryIssue.changed }
        } else if plan.action == .restore {
            try validateRestoreTarget(plan.agent, kind: plan.kind, name: plan.name, path: plan.path)
        } else {
            try validateExisting(agent: plan.agent, kind: plan.kind, name: plan.name, path: plan.path, scope: nil)
        }
        let owner = receiptOwner(plan.agent, kind: plan.kind, path: plan.path, name: plan.name)
        let url = URL(fileURLWithPath: plan.path), record = receiptURL(plan.path, plan.name, owner)
        try validateParents(url); try validateParents(record)
        guard try read(record) == plan.oldReceipt else { throw LibraryIssue.changed }
        if plan.kind == .mcp { return try applyMCP(plan, url: url, record: record) }
        if plan.action == .restore { return try restoreSkill(plan, url: url, record: record) }
        if plan.action == .adopt {
            guard Data(try ExistingSkillContent(url).digest.utf8) == plan.before else { throw LibraryIssue.changed }
            try replace(record, data: plan.receipt, expected: plan.oldReceipt)
            return
        }
        try safeParents(url); try safeParents(record)
        if plan.action == .remove {
            guard let r = try receipt(plan.path, plan.name, owner),
                  Data(try skillDigest(url, receipt: r).utf8) == plan.before else { throw LibraryIssue.changed }
            let archived = removedFolder(plan.id).appendingPathComponent(plan.name)
            try safeParents(archived)
            try writeRemovalRecord(plan)
            do { try fm.moveItem(at: url, to: archived) }
            catch { try? fm.removeItem(at: removedFolder(plan.id)); throw error }
            do { try replace(record, data: nil, expected: plan.oldReceipt) }
            catch { try fm.moveItem(at: archived, to: url); try? fm.removeItem(at: removedFolder(plan.id)); throw error }
        } else {
            try checkVacantSkill(plan.agent, plan.name, destination: plan.path)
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

    /// 只要求目标条目与预览时一致。Claude Code 等程序常在预览与确认之间改写同一文件的无关字段，
    /// 此时在最新内容上重做同一编辑并保留它们的改动；目标条目本身变了则拒绝。
    private func applyMCP(_ plan: ToolChange, url: URL, record: URL) throws {
        if let reason = configBlocker(url) { throw reason }
        let current = try read(url)
        let doc = try MCPDocument(current, format: layout(plan.agent).format, modern: modernOpenCode)
        try guardMCP(plan.agent, plan.name, url, doc.text)
        guard doc.digest(plan.name) == plan.entryDigest else { throw LibraryIssue.changed }
        if plan.action == .adopt {
            _ = try doc.edited(name: plan.name, payload: nil, marker: plan.marker, blockHash: nil, adopted: true)
            try replace(record, data: plan.receipt, expected: plan.oldReceipt)
            return
        }
        let after: Data
        if current == plan.before, let planned = plan.after { after = planned }
        else if plan.action == .restore {
            let entry = try plan.restoreEntry.map { try JSONSerialization.jsonObject(with: $0) as? MCPDocument.Object }
            after = try doc.restoring(name: plan.name, entry: entry ?? nil, toml: plan.restoreTOML).data
        } else if plan.action == .install {
            after = try doc.edited(name: plan.name, payload: plan.payload, marker: plan.marker, blockHash: nil).data
        } else {
            after = try doc.edited(name: plan.name, payload: nil, marker: plan.marker, blockHash: plan.blockHash, adopted: plan.adoptedEntry).data
        }
        try safeParents(url); try safeParents(record)
        if layout(plan.agent).format.syntax == .yaml, let current { try HarnessProfile.keepOriginal(current, beside: url, ifReplacedBy: after) }
        if plan.action == .remove, let archive = plan.archive, let path = plan.archivePath {
            try writeRemovalRecord(plan)
            try writePrivate(archive, to: URL(fileURLWithPath: path))
        }
        do {
            try replace(url, data: after, expected: current)
            guard try read(url) == after else { throw LibraryIssue.changed }
        } catch {
            // 配置没改成：不留下会出现在「最近卸载」里的记录。
            if plan.action == .remove { try? fm.removeItem(at: removedFolder(plan.id)) }
            throw error
        }
        do { try replace(record, data: plan.receipt, expected: plan.oldReceipt) }
        catch {
            try replace(url, data: current, expected: after)
            if plan.action == .remove { try? fm.removeItem(at: removedFolder(plan.id)) }
            throw error
        }
        if plan.action == .restore, let removal = plan.removal { try? fm.removeItem(at: removedFolder(removal.id)) }
    }

    // MARK: - 卸载记录与恢复

    private func writeRemovalRecord(_ plan: ToolChange) throws {
        guard let removal = plan.removal else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try writePrivate(try encoder.encode(removal), to: removedFolder(plan.id).appendingPathComponent("removal.json"))
    }

    /// 最近卸载、尚可恢复的项，新的在前。只列出带记录的操作；恢复后记录随之删除。
    public func removals() -> [ToolRemoval] {
        let root = state.appendingPathComponent("Removed")
        guard let folders = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return folders.compactMap { folder -> ToolRemoval? in
            guard let data = try? read(folder.appendingPathComponent("removal.json")),
                  var removal = try? decoder.decode(ToolRemoval.self, from: data),
                  removal.id.uuidString == folder.lastPathComponent else { return nil }
            let archive = removedFolder(removal.id).appendingPathComponent(removal.kind == .mcp ? "\(removal.name).mcp.json" : removal.name)
            guard fm.fileExists(atPath: archive.path) || (try? fm.destinationOfSymbolicLink(atPath: archive.path)) != nil else { return nil }
            removal.archive = archive.path
            return removal
        }
        .sorted { $0.removedAt > $1.removedAt }
    }

    private func validateRestoreTarget(_ agent: ToolAgent, kind: ToolKind, name: String, path: String) throws {
        try validateScope(agent)
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/") else { throw LibraryIssue.unsafe }
        let url = URL(fileURLWithPath: path)
        if kind == .mcp {
            guard path == layout(agent).config.path else { throw LibraryIssue.changed }
            if let reason = configBlocker(url) { throw reason }
        } else {
            guard url.lastPathComponent == name, readers(ofSkillAt: path, name: name).contains(agent) else { throw LibraryIssue.changed }
            if let reason = directoryBlocker(url.deletingLastPathComponent()) { throw reason }
        }
    }

    /// 恢复卸载：MCP 把留存的原定义写回原配置，Skill 把归档目录移回原位，均重新登记为托管。
    /// 同名项此后又出现时拒绝，不覆盖。
    public func previewRestore(_ removal: ToolRemoval) throws -> ToolChange {
        try validateRestoreTarget(removal.agent, kind: removal.kind, name: removal.name, path: removal.path)
        var change = ToolChange(agent: removal.agent, kind: removal.kind, name: removal.name, source: removal.source ?? removal.path,
                                path: removal.path, action: .restore)
        change.removal = removal; change.archivePath = removal.archive
        let url = URL(fileURLWithPath: removal.path), archive = URL(fileURLWithPath: removal.archive)
        let owner = receiptOwner(removal.agent, kind: removal.kind, path: removal.path, name: removal.name)
        if removal.kind == .mcp {
            guard let data = try read(archive),
                  let record = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw LibraryIssue.changed }
            let entry = record["entry"] as? MCPDocument.Object, toml = record["toml"] as? String
            let before = try read(url)
            let doc = try MCPDocument(before, format: layout(removal.agent).format, modern: modernOpenCode)
            try guardMCP(removal.agent, removal.name, url, doc.text)
            let edit = try doc.restoring(name: removal.name, entry: entry, toml: toml)
            guard let digest = try MCPDocument(edit.data, format: layout(removal.agent).format, modern: modernOpenCode).digest(removal.name)
            else { throw LibraryIssue.invalid }
            change.before = before; change.after = edit.data; change.snippet = edit.snippet
            change.restoreEntry = try entry.map { try JSONSerialization.data(withJSONObject: $0) }; change.restoreTOML = toml
            change.affectedAgents = [removal.agent]
            change.receipt = try JSONEncoder().encode(ToolReceipt(marker: change.marker, name: removal.name, path: removal.path,
                                                                  source: change.source, digest: digest, blockHash: nil, adopted: true))
        } else {
            guard fm.fileExists(atPath: archive.path) || (try? fm.destinationOfSymbolicLink(atPath: archive.path)) != nil else { throw LibraryIssue.changed }
            try checkVacantSkill(removal.agent, removal.name, destination: removal.path)
            change.linkedSkill = (try? fm.destinationOfSymbolicLink(atPath: archive.path)) != nil
            change.affectedAgents = orderedReaders(removal.agent, path: removal.path, name: removal.name)
        }
        change.oldReceipt = try read(receiptURL(removal.path, removal.name, owner))
        return change
    }

    /// Skill 移回原位后按其现状登记；登记失败则移回归档，原样保留卸载记录。
    private func restoreSkill(_ plan: ToolChange, url: URL, record: URL) throws {
        guard let removal = plan.removal else { throw LibraryIssue.invalid }
        try checkVacantSkill(plan.agent, plan.name, destination: plan.path)
        try safeParents(url); try safeParents(record)
        let archive = URL(fileURLWithPath: removal.archive)
        try fm.moveItem(at: archive, to: url)
        do {
            let receipt = ToolReceipt(marker: plan.marker, name: plan.name, path: plan.path, source: plan.source,
                                      digest: try ExistingSkillContent(url).digest, blockHash: nil, adopted: true)
            try replace(record, data: try JSONEncoder().encode(receipt), expected: plan.oldReceipt)
        } catch {
            try? fm.moveItem(at: url, to: archive)
            throw error
        }
        try? fm.removeItem(at: removedFolder(removal.id))
    }

    private func writePrivate(_ data: Data, to url: URL) throws {
        try safeParents(url)
        guard !fm.fileExists(atPath: url.path),
              fm.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteFileExists) }
    }

    private func validateParents(_ url: URL) throws {
        let parent = url.deletingLastPathComponent().standardizedFileURL
        // resolvingSymlinksInPath 对尚不存在的后缀不能保证解析每一级；
        // 新建 skills/ 或收据目录前也要检查已存在的上级。
        if let reason = directoryBlocker(parent) { throw reason }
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
        beforeSwap?(url)
        if expected == nil {
            // 目标必须仍不存在：独占改名，不会盖掉同一时刻新建的文件。
            guard renamex_np(tmp.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
                if errno == EEXIST { throw LibraryIssue.changed }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return
        }
        // 交换后核对：换下来的必须正是刚才读到的内容。若有程序恰好在这段间隙写入，把它的版本换回原位并放弃，
        // 不会丢掉对方的修改。
        guard renamex_np(tmp.path, url.path, UInt32(RENAME_SWAP)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if (try? Data(contentsOf: tmp)) != expected {
            _ = renamex_np(tmp.path, url.path, UInt32(RENAME_SWAP))
            throw LibraryIssue.changed
        }
    }
}

extension SkillBundle {
    var digest: String {
        let manifest = files.map { "\($0.path)\0\($0.executable)\0\(ToolRules.digest($0.data))" }.joined(separator: "\0")
        return ToolRules.digest(Data(manifest.utf8))
    }
}
