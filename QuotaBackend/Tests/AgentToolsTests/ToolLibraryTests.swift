import XCTest
@testable import AgentTools

final class ToolLibraryTests: XCTestCase {
    private var home: URL!
    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: home) }
    private func library(_ env: [String: String] = [:], modern: Bool = false) -> ToolLibrary { .init(home: home, variables: env, modernOpenCode: modern) }
    private let mcp = LibraryTool("sample", title: "Example", summary: "", source: "Fixture", kind: .mcp, payload: .http("https://example.org/mcp"))
    private func write(_ path: String, _ value: String) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(value.utf8).write(to: url)
    }
    private func fixtureSkill() throws -> (LibraryTool, SkillBundle) {
        let dir = home.appendingPathComponent("source")
        try write(dir.appendingPathComponent("SKILL.md").path, "---\nname: sample\ndescription: sample skill\n---\nOriginal instructions")
        try write(dir.appendingPathComponent("refs/notes.md").path, "Notes")
        return (.init("sample", title: "Sample", summary: "", source: dir.path, kind: .skill, payload: .folder(dir)), try SkillBundle.read(folder: dir))
    }
    private func rejects(_ block: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do { try await block(); XCTFail("Expected refusal", file: file, line: line) } catch {}
    }

    func testMCPRoundTripForEachAgentPreservesUnrelatedTextAndPermissions() async throws {
        let lib = library()
        for agent in ToolAgent.allCases {
            let path = await lib.destination(agent, kind: .mcp, name: "sample")
            let before: String
            switch agent {
            case .codex: before = "# comments\nmodel = \"fixture\"\n[mcp_servers.'other']\ncommand = 'another'\n"
            case .claude: before = "{\"projects\": {\"fixture\": {}}, \"mcpServers\": {\"other\": {\"command\":\"another\"}}}"
            case .openCode: before = "{ // annotations\n \"provider\": {}, \"mcp\": {\"other\": {\"type\":\"local\", \"command\":[\"another\"]},},}"
            case .harness: before = "# 我的配置\n- id: mcp-manager\n  config:\n    servers:\n      other: {transport: stdio, command: another} # 旧写法\n- id: agent-default-model\n  config: {provider: p, model: m}\n"
            case .pi:
                try write(home.appendingPathComponent(".pi/agent/settings.json").path, "{}")
                before = "{\n  // annotations\n  \"mcpServers\": { \"other\": { \"command\": \"another\" } }\n}\n"
            case .openClaw: before = "{\n  // annotations\n  gateway: { mode: 'local' },\n  mcp: { sessionIdleTtlMs: 1, servers: { other: { command: 'another' } } },\n}\n"
            case .hermes: before = "# annotations\nmcp_servers:\n  other:\n    command: another # mine\n\n# next\nskills:\n  x: 1\n"
            }
            try write(path, before)
            try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: path)
            let change = try await lib.preview(mcp, agent: agent)
            XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), before)
            try await lib.apply(change)
            let inv = await library().inventory()
            XCTAssertTrue(inv.notices.isEmpty)
            let entry = try XCTUnwrap(inv.entries.first { $0.agent == agent && $0.name == "sample" })
            XCTAssertEqual(entry.state, .managed)
            let other = try XCTUnwrap(inv.entries.first { $0.agent == agent && $0.name == "other" })
            XCTAssertEqual(other.state, .external)
            await rejects { _ = try await lib.previewRemoval(other) }
            await rejects { _ = try await lib.preview(mcp, agent: agent) }
            try await lib.apply(lib.previewRemoval(entry))
            let after = try String(contentsOfFile: path, encoding: .utf8)
            XCTAssertTrue(after.contains("another"))
            XCTAssertFalse(after.contains("example.org"))
            if agent == .codex || agent == .harness { XCTAssertEqual(after, before) }
            if agent == .openCode { XCTAssertTrue(after.contains("// annotations")) }
            if agent == .pi || agent == .openClaw || agent == .hermes { XCTAssertEqual(after, before) }
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int, 0o640)
        }
    }

    /// 预览后其他程序改写了无关字段（Claude Code 常这样做）：在最新内容上完成安装并保留它的改动；
    /// 目标条目本身在预览后出现或被改动：拒绝，文件不变。
    func testStalePreviewRebasesUnrelatedEditsButRejectsTargetChanges() async throws {
        let lib = library()
        let change = try await lib.preview(mcp, agent: .claude)
        try write(change.path, "{\"counter\": 27}")
        try await lib.apply(change)
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: change.path))) as? [String: Any]
        XCTAssertEqual(root?["counter"] as? Int, 27)
        XCTAssertEqual(((root?["mcpServers"] as? [String: Any])?["sample"] as? [String: Any])?["url"] as? String, "https://example.org/mcp")

        let other = LibraryTool("other", title: "Other", summary: "", source: "Fixture", kind: .mcp, payload: .http("https://example.net/mcp"))
        let racing = try await lib.preview(other, agent: .claude)
        let raced = #"{"counter": 28, "mcpServers": {"other": {"command": "third-party"}}}"#
        try write(change.path, raced)
        await rejects { try await lib.apply(racing) }
        XCTAssertEqual(try String(contentsOfFile: change.path, encoding: .utf8), raced)

        try write(change.path, "{}")
        try await lib.apply(lib.preview(mcp, agent: .claude))
        let text = try String(contentsOfFile: change.path, encoding: .utf8).replacingOccurrences(of: "example.org", with: "changed.org")
        try write(change.path, text)
        let inv = await lib.inventory(), item = try XCTUnwrap(inv.entries.first { $0.name == "sample" })
        XCTAssertEqual(item.state, .modified)
        XCTAssertEqual(item.nextAction, .unavailable(LibraryIssue.modified))
        await rejects { _ = try await lib.previewRemoval(item) }
        XCTAssertEqual(try String(contentsOfFile: change.path, encoding: .utf8), text)
    }

    func testCodexHandlesDottedAndInlineDefinitionsAndBrokenFiles() async throws {
        let lib = library(), path = await lib.destination(.codex, kind: .mcp, name: "sample")
        for text in ["mcp_servers.sample.url='https://occupied.org'", "mcp_servers = {sample = {command = 'old'}}", "invalid=[["] {
            try write(path, text); await rejects { _ = try await lib.preview(mcp, agent: .codex) }
            XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), text)
        }
        let notices = await lib.inventory().notices
        XCTAssertTrue(notices.contains { $0.agent == .codex })
    }

    func testOpenCodeLayersModernSchemaAndProxyTakeover() async throws {
        let xdg = home.appendingPathComponent("config").path
        let lib = library(["XDG_CONFIG_HOME": xdg], modern: true)
        let legacy = "\(xdg)/opencode/config.json"
        try write(legacy, "{\"mcp\":{\"servers\":{\"sample\":{\"disabled\":true}}}}")
        await rejects { _ = try await lib.preview(mcp, agent: .openCode) }
        try FileManager.default.removeItem(atPath: legacy)
        let command = LibraryTool("sample", title: "Example", summary: "", source: "Fixture", kind: .mcp, payload: .stdio("node", ["a b", "\"quoted\""]))
        let plan = try await lib.preview(command, agent: .openCode)
        try write(home.appendingPathComponent(".config/aiusage/opencode-takeover.json").path, "{}")
        await rejects { try await lib.apply(plan) }
        try FileManager.default.removeItem(at: home.appendingPathComponent(".config/aiusage/opencode-takeover.json"))
        try await lib.apply(plan)
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: plan.path))) as? [String: Any]
        let section = root?["mcp"] as? [String: Any], servers = section?["servers"] as? [String: Any], item = servers?["sample"] as? [String: Any]
        XCTAssertEqual(item?["command"] as? [String], ["node", "a b", "\"quoted\""])
        let inv = await lib.inventory()
        try await lib.apply(lib.previewRemoval(XCTUnwrap(inv.entries.first)))
        let empty = await lib.inventory()
        XCTAssertTrue(empty.entries.isEmpty)
    }

    func testSkillsAllTargetsPreservePackageAndExposeSharedLocations() async throws {
        for marker in [".pi/agent/settings.json", ".openclaw/openclaw.json", ".hermes/config.yaml"] { try write(home.appendingPathComponent(marker).path, "") }
        let lib = library(); let (tool, bundle) = try fixtureSkill()
        for agent in ToolAgent.allCases {
            let plan = try await lib.preview(tool, agent: agent, bundle: bundle)
            XCTAssertFalse(FileManager.default.fileExists(atPath: plan.path))
            try await lib.apply(plan)
            let inv = await library().inventory()
            let e = try XCTUnwrap(inv.entries.first { $0.agent == agent })
            XCTAssertEqual(e.path, plan.path)
            XCTAssertEqual(e.state, .managed)
            if agent == .codex || agent == .claude {
                XCTAssertTrue(inv.entries.contains { $0.agent == .openCode && $0.path == plan.path && $0.state == .managed })
            }
            XCTAssertEqual(try String(contentsOfFile: plan.path + "/refs/notes.md", encoding: .utf8), "Notes")
            let removal = try await lib.previewRemoval(e)
            try await lib.apply(removal)
            XCTAssertFalse(FileManager.default.fileExists(atPath: plan.path))
            let archived = home.appendingPathComponent(".config/aiusage/tool-library/Removed/\(removal.id)/sample/SKILL.md")
            XCTAssertTrue(FileManager.default.fileExists(atPath: archived.path))
        }
    }

    func testSkillSymlinksAndModifiedSupportingFilesCannotBeRemoved() async throws {
        let lib = library(); let (tool, bundle) = try fixtureSkill()
        let change = try await lib.preview(tool, agent: .codex, bundle: bundle)
        try await lib.apply(change)
        let inv = await lib.inventory(), entry = try XCTUnwrap(inv.entries.first { $0.agent == .codex })
        let removal = try await lib.previewRemoval(entry)
        try write(change.path + "/refs/notes.md", "External edit")
        await rejects { try await lib.apply(removal) }
        let updated = await lib.inventory()
        XCTAssertEqual(updated.entries.first { $0.agent == .codex }?.state, .modified)
        let dir = home.appendingPathComponent("source")
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("link"), withDestinationURL: home)
        XCTAssertThrowsError(try SkillBundle.read(folder: dir))
        try write(dir.appendingPathComponent("SKILL.md").path, "No metadata")
        try FileManager.default.removeItem(at: dir.appendingPathComponent("link"))
        XCTAssertThrowsError(try SkillBundle.read(folder: dir))
    }

    func testSymlinkDestinationAndEnvironmentOverrides() async throws {
        let custom = home.appendingPathComponent("profile")
        let lib = library(["CLAUDE_CONFIG_DIR": custom.path, "CODEX_HOME": custom.appendingPathComponent("codex").path])
        let path = await lib.destination(.claude, kind: .mcp, name: "sample")
        XCTAssertEqual(path, custom.appendingPathComponent(".claude.json").path)
        let codex = await lib.destination(.codex, kind: .mcp, name: "sample")
        XCTAssertEqual(codex, custom.appendingPathComponent("codex/config.toml").path)
        try FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)
        try write(home.appendingPathComponent("external").path, "{}")
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: home.appendingPathComponent("external").path)
        await rejects { _ = try await lib.preview(mcp, agent: .claude) }
    }

    func testMissingChildUnderLinkedDirectoryAndRelativeOverridesDoNotWrite() async throws {
        let destination = home.appendingPathComponent("external")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".agents"), withDestinationURL: destination)
        let (tool, bundle) = try fixtureSkill()
        let lib = library()
        // 预览阶段就说明是哪一级软链接，界面据此在点击前给出原因。
        do { _ = try await lib.preview(tool, agent: .codex, bundle: bundle); XCTFail("Expected refusal") }
        catch let issue as LibraryIssue { XCTAssertTrue(issue.en.contains("~/.agents is a symbolic link")) }
        let targets = await lib.targets(for: tool, in: lib.inventory())
        guard case .unavailable? = targets.first(where: { $0.agent == .codex })?.action else { return XCTFail("Codex target should be unavailable") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("skills").path))
        let relative = library(["CLAUDE_CONFIG_DIR": "profile"])
        await rejects { _ = try await relative.preview(mcp, agent: .claude) }
    }

    func testCatalogSearchDoesNotDiscardUnsupportedEntriesOrInjectArguments() async throws {
        let data = Data(#"{"servers":[{"server":{"name":"demo/secured","remotes":[{"url":"https://fixture.org","type":"streamable-http","headers":[{"isRequired":true}]}]}},{"server":{"name":"demo/available","remotes":[{"type":"streamable-http","url":"https://fixture.org/mcp"}]}}]}"#.utf8)
        let rows = try await ToolCatalog.search("hello & world", kind: .mcp) { url, _ in
            XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "hello & world"); return data
        }
        XCTAssertEqual(rows.map(\.payload), [.unavailable("manual"), .http("https://fixture.org/mcp")])
    }

    /// Hermes 自带的技能不算用户安装的；放在分类目录里的只列出，不能在这里删。
    func testHermesListsOwnSkillsWithoutBundledOnes() async throws {
        let root = home.appendingPathComponent(".hermes")
        try write(root.appendingPathComponent("config.yaml").path, "a: 1\n")
        try write(root.appendingPathComponent("skills/.bundled_manifest").path, "arxiv:abc\n")
        for path in ["skills/arxiv", "skills/research/arxiv", "skills/research/mine", "skills/top"] {
            try write(root.appendingPathComponent(path + "/SKILL.md").path, "---\nname: x\ndescription: d\n---\n")
        }
        let lib = library(), entries = await lib.inventory().entries.filter { $0.agent == .hermes }
        XCTAssertEqual(entries.map(\.name), ["mine", "top"])
        XCTAssertNotNil(entries[0].blocker)
        XCTAssertNil(entries[1].blocker)
    }

    func testOptionalClientsNeedToBeSetUpBeforeAddingServers() async throws {
        let lib = library()
        await rejects { _ = try await lib.preview(mcp, agent: .openClaw) }
        await rejects { _ = try await lib.preview(mcp, agent: .hermes) }
        let none = await lib.targets(for: mcp, in: lib.inventory())
        XCTAssertFalse(none.contains { [.pi, .openClaw, .hermes].contains($0.agent) })
    }
}
