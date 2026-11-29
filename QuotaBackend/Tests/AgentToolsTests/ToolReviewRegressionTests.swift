import XCTest
@testable import AgentTools

/// 对应 docs/AGENT_TOOL_LIBRARY_REVIEW.md 的问题编号；每项先复现原问题，再核对验收条件。
final class ToolReviewRegressionTests: XCTestCase {
    private var home: URL!
    private let fm = FileManager.default
    override func setUpWithError() throws {
        home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try fm.removeItem(at: home) }

    private func library(_ env: [String: String] = [:]) -> ToolLibrary { ToolLibrary(home: home, variables: env) }
    private func path(_ relative: String) -> String { home.appendingPathComponent(relative).path }
    private func write(_ relative: String, _ text: String) throws {
        let url = home.appendingPathComponent(relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    private func skill(_ relative: String, name: String) throws {
        try write(relative + "/SKILL.md", "---\nname: \(name)\ndescription: >\n  Fixture skill\n  for \(name).\n---\nBody")
    }
    private func bundle(_ name: String) throws -> (LibraryTool, SkillBundle) {
        try skill("source/\(name)", name: name)
        let dir = home.appendingPathComponent("source/\(name)")
        return (LibraryTool(name, title: name, summary: "", source: dir.path, kind: .skill, payload: .folder(dir)), try SkillBundle.read(folder: dir))
    }
    private func failure(_ action: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async -> LibraryIssue? {
        do { try await action(); XCTFail("Expected refusal", file: file, line: line); return nil }
        catch { return error as? LibraryIssue }
    }

    // MARK: 1. 卸载 MCP 留存原定义

    func testRemovingMCPArchivesOriginalDefinitionPrivately() async throws {
        let lib = library()
        try write(".claude.json", #"{"mcpServers":{"github":{"type":"http","url":"https://api.example.com/mcp","headers":{"Authorization":"Bearer fixture"}}},"keep":1}"#)
        try write(".codex/config.toml", "model = \"x\"\n[mcp_servers.docs]\ncommand = \"docs\"\nargs = [\"--port\", \"1\"]\n[mcp_servers.docs.env]\nTOKEN = \"t\"\n")
        let inventory = await lib.inventory()
        for (name, agent) in [("github", ToolAgent.claude), ("docs", .codex)] {
            let item = try XCTUnwrap(inventory.entries.first { $0.name == name && $0.agent == agent })
            try await lib.apply(lib.previewAdoption(item))
            let refreshed = await lib.inventory()
            let managed = try XCTUnwrap(refreshed.entries.first { $0.name == name && $0.agent == agent })
            let removal = try await lib.previewRemoval(managed)
            let archive = try XCTUnwrap(removal.archivePath)
            XCTAssertFalse(fm.fileExists(atPath: archive), "预览不应有副作用")
            try await lib.apply(removal)
            XCTAssertEqual(try fm.attributesOfItem(atPath: archive)[.posixPermissions] as? Int, 0o600)
            XCTAssertEqual(try fm.attributesOfItem(atPath: (archive as NSString).deletingLastPathComponent)[.posixPermissions] as? Int, 0o700)
            let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: archive))) as? [String: Any])
            XCTAssertEqual(record["name"] as? String, name)
            if agent == .claude {
                let entry = try XCTUnwrap(record["entry"] as? [String: Any])
                XCTAssertEqual((entry["headers"] as? [String: String])?["Authorization"], "Bearer fixture")
            } else {
                XCTAssertEqual(record["toml"] as? String, "[mcp_servers.docs]\ncommand = \"docs\"\nargs = [\"--port\", \"1\"]\n[mcp_servers.docs.env]\nTOKEN = \"t\"\n")
            }
        }
        XCTAssertEqual(try String(contentsOfFile: path(".codex/config.toml"), encoding: .utf8), "model = \"x\"\n")
        XCTAssertTrue(try String(contentsOfFile: path(".claude.json"), encoding: .utf8).contains("\"keep\":1"))
    }

    // MARK: 2. 共享目录与软链接按目录实体判断

    func testSkillInstallRefusesNameAlreadyLoadedByAnotherReader() async throws {
        let lib = library()
        try skill(".config/opencode/skills/shared", name: "shared")
        let (tool, package) = try bundle("shared")
        for agent in [ToolAgent.codex, .claude] {
            let issue = await failure { _ = try await lib.preview(tool, agent: agent, bundle: package) }
            XCTAssertEqual(issue?.en, "OpenCode already loads a skill named shared from ~/.config/opencode/skills/shared.")
        }
        let targets = await lib.targets(for: tool, in: lib.inventory())
        XCTAssertEqual(targets.first { $0.agent == .openCode }?.action, .adopt)
        guard case .unavailable? = targets.first(where: { $0.agent == .codex })?.action else { return XCTFail("Codex 应不可安装") }
        XCTAssertFalse(fm.fileExists(atPath: path(".agents/skills/shared")))

        let (fresh, freshPackage) = try bundle("fresh")
        let plan = try await lib.preview(fresh, agent: .codex, bundle: freshPackage)
        XCTAssertEqual(plan.affectedAgents, [.codex, .openCode], "确认页需说明 OpenCode 也会加载")
    }

    func testLinkedSkillRootIsOneLocationForEveryReader() async throws {
        try skill(".agents/skills/review", name: "review")
        try fm.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: path(".claude/skills"), withDestinationPath: path(".agents/skills"))
        let lib = library(), inventory = await lib.inventory()
        let locations = inventory.locations.filter { $0.name == "review" }
        XCTAssertEqual(locations.count, 1)
        XCTAssertEqual(Set(locations[0].readers), [.codex, .claude, .openCode])
        XCTAssertEqual(locations[0].path, path(".agents/skills/review"))
        XCTAssertEqual(inventory.usage(of: .claude).shared, 1)

        let viaClaude = try XCTUnwrap(inventory.entries.first { $0.agent == .claude && $0.name == "review" })
        try await lib.apply(lib.previewAdoption(viaClaude))
        let refreshed = await lib.inventory()
        let managed = try XCTUnwrap(refreshed.entries.first { $0.agent == .claude && $0.name == "review" })
        XCTAssertEqual(managed.state, .managed)
        let removal = try await lib.previewRemoval(managed)
        XCTAssertEqual(Set(removal.affectedAgents), [.codex, .claude, .openCode], "卸载会让三个 CLI 都失去它")
        let destination = await lib.destination(.claude, kind: .skill, name: "other")
        XCTAssertEqual(destination, path(".agents/skills/other"), "经软链接的目录写入落在实体目录上")
    }

    // MARK: 3. 软链接配置只读列出

    func testLinkedConfigurationIsListedReadOnly() async throws {
        let config = "[mcp_servers.docs]\nurl = \"https://docs.example.com/mcp\"\n"
        try write("dotfiles/codex.toml", config)
        try fm.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: path(".codex/config.toml"), withDestinationPath: path("dotfiles/codex.toml"))
        let lib = library(), inventory = await lib.inventory()
        XCTAssertTrue(inventory.notices.isEmpty)
        let item = try XCTUnwrap(inventory.entries.first { $0.name == "docs" })
        XCTAssertEqual(item.summary.endpoint, "docs.example.com")
        guard case .unavailable(let reason) = item.nextAction else { return XCTFail("软链接配置应只读") }
        XCTAssertTrue(reason.zh.contains("软链接"))
        _ = await failure { _ = try await lib.previewAdoption(item) }
        let tool = LibraryTool("other", title: "Other", summary: "", source: "Fixture", kind: .mcp, payload: .http("https://example.org/mcp"))
        _ = await failure { _ = try await lib.preview(tool, agent: .codex) }
        let linkedTargets = await lib.targets(for: tool, in: inventory)
        guard case .unavailable? = linkedTargets.first(where: { $0.agent == .codex })?.action else {
            return XCTFail("目标应在点击前标为不可用")
        }
        XCTAssertEqual(try String(contentsOfFile: path("dotfiles/codex.toml"), encoding: .utf8), config)
    }

    // MARK: 4. 由第 4 项的回归见 ToolLibraryTests.testStalePreviewRebasesUnrelatedEditsButRejectsTargetChanges

    func testAdoptionAndRemovalSurviveUnrelatedRewrites() async throws {
        let lib = library()
        try write(".claude.json", #"{"numStartups":1,"mcpServers":{"docs":{"command":"docs"}}}"#)
        let first = await lib.inventory()
        let item = try XCTUnwrap(first.entries.first { $0.name == "docs" })
        let adoption = try await lib.previewAdoption(item)
        try write(".claude.json", #"{"numStartups":2,"mcpServers":{"docs":{"command":"docs"}}}"#)
        try await lib.apply(adoption)
        let second = await lib.inventory()
        let managed = try XCTUnwrap(second.entries.first { $0.name == "docs" })
        let removal = try await lib.previewRemoval(managed)
        try write(".claude.json", #"{"numStartups":3,"tipsHistory":{"a":1},"mcpServers":{"docs":{"command":"docs"}}}"#)
        try await lib.apply(removal)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path(".claude.json")))) as? [String: Any])
        XCTAssertEqual(root["numStartups"] as? Int, 3)
        XCTAssertNotNil(root["tipsHistory"])
        XCTAssertEqual((root["mcpServers"] as? [String: Any])?.isEmpty, true)
    }

    // MARK: 5、6. 状态与可执行操作由库给出；按物理位置计数

    func testTargetsCarryRulesTheViewUsedToGuess() async throws {
        let lib = library()
        try write(".claude.json", #"{"mcpServers":{"context7":{"type":"http","url":"https://mcp.context7.com/mcp"}}}"#)
        let featured = LibraryTool("context7", title: "Context7", summary: "", source: "github.com/upstash/context7", kind: .mcp,
                                   payload: .http("https://mcp.context7.com/mcp"))
        let registry = LibraryTool("context7", title: "Context7", summary: "", source: "io.github.upstash/context7", kind: .mcp,
                                   payload: .http("https://mcp.context7.com/mcp"))
        var targets = await lib.targets(for: featured, in: lib.inventory())
        XCTAssertEqual(targets.map(\.action), [.install, .adopt, .install])
        XCTAssertEqual(targets.first { $0.agent == .claude }?.detected, true)
        XCTAssertEqual(targets.first { $0.agent == .openCode }?.detected, false)

        try await lib.apply(lib.preview(featured, agent: .codex))
        targets = await lib.targets(for: featured, in: lib.inventory())
        XCTAssertEqual(targets.first { $0.agent == .codex }?.action, .remove)
        let other = await lib.targets(for: registry, in: lib.inventory())
        guard case .unavailable(let reason)? = other.first(where: { $0.agent == .codex })?.action else { return XCTFail("不同来源的同名项不应提供卸载") }
        XCTAssertTrue(reason.en.contains("github.com/upstash/context7"))
        let manual = LibraryTool("manual", title: "Manual", summary: "", source: "demo/manual", kind: .mcp, payload: .unavailable("manual"))
        let manualTargets = await lib.targets(for: manual, in: lib.inventory())
        XCTAssertEqual(manualTargets.map(\.action), Array(repeating: .unavailable(.manualSetup), count: 3))
    }

    func testInventoryCountsSharedSkillsOnce() async throws {
        try skill(".agents/skills/shared", name: "shared")
        try skill(".claude/skills/own", name: "own")
        let inventory = await library().inventory()
        XCTAssertEqual(inventory.entries.count, 4)
        XCTAssertEqual(inventory.locations.count, 2)
        XCTAssertEqual(inventory.usage(of: .openCode).own, 0)
        XCTAssertEqual(inventory.usage(of: .openCode).shared, 2)
        XCTAssertEqual(inventory.usage(of: .codex).own, 1)
        XCTAssertEqual(inventory.locations.first { $0.name == "shared" }?.summary.description, "Fixture skill for shared.")
    }

    // MARK: 7. 项目级 MCP 可见但只读；摘要不含值

    func testClaudeProjectServersAreVisibleButReadOnly() async throws {
        let lib = library()
        try write(".claude.json", #"{"mcpServers":{"user":{"type":"http","url":"https://u:p@api.example.com/mcp?token=s","headers":{"A":"secret"}}},"projects":{"/work/app":{"mcpServers":{"postgres":{"command":"/usr/local/bin/npx","args":["-y","pg","postgres://secret"],"env":{"PGPASSWORD":"secret"}}}}}}"#)
        let inventory = await lib.inventory()
        let user = try XCTUnwrap(inventory.entries.first { $0.name == "user" })
        XCTAssertEqual(user.summary, { var s = ToolSummary(); s.transport = .http; s.endpoint = "api.example.com"; s.headers = 1; return s }())
        let project = try XCTUnwrap(inventory.entries.first { $0.name == "postgres" })
        XCTAssertEqual(project.scope, "/work/app")
        XCTAssertEqual(project.summary.endpoint, "npx")
        XCTAssertEqual(project.summary.arguments, 3)
        XCTAssertEqual(project.summary.environment, 1)
        guard case .unavailable(let reason) = project.nextAction else { return XCTFail("项目级条目应只读") }
        XCTAssertTrue(reason.en.contains("claude mcp remove postgres -s local"))
        _ = await failure { _ = try await lib.previewAdoption(project) }
        XCTAssertFalse(String(describing: inventory).contains("secret"), "清单不应携带任何配置值")
    }

    // MARK: 13. 在线来源并行请求，失败互不影响

    func testParallelSearchKeepsOrderAndIsolatesFailures() async throws {
        let registry = Data(#"{"servers":[{"server":{"name":"demo/remote","remotes":[{"type":"streamable-http","url":"https://demo.example/mcp"}]}}]}"#.utf8)
        let skills = Data(#"{"skills":[{"source":"demo/skills","skillId":"writer","name":"writer","installs":1181926}]}"#.utf8)
        let both = await ToolCatalog.search("demo", kinds: [.mcp, .skill]) { url, _ in url.host == "skills.sh" ? skills : registry }
        XCTAssertEqual(both.tools.map(\.kind), [.mcp, .skill])
        XCTAssertEqual(both.tools.last?.installs, 1_181_926)
        let partial = await ToolCatalog.search("demo", kinds: [.mcp, .skill]) { url, _ in
            if url.host == "skills.sh" { throw LibraryIssue.limit }
            return registry
        }
        XCTAssertEqual(partial.tools.map(\.name), ["remote"])
        XCTAssertEqual(partial.failures.map(\.0), [.skill])
    }
}
