import XCTest
@testable import AgentTools

/// 审查遗留项：并发写入、登录 shell 环境、卸载后恢复。
final class ToolRecoveryTests: XCTestCase {
    private var home: URL!
    private let fm = FileManager.default
    override func setUpWithError() throws {
        home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try fm.removeItem(at: home) }
    private func path(_ relative: String) -> String { home.appendingPathComponent(relative).path }
    private func write(_ relative: String, _ text: String) throws {
        let url = home.appendingPathComponent(relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    private func text(_ relative: String) throws -> String { try String(contentsOfFile: path(relative), encoding: .utf8) }
    private func entry(_ lib: ToolLibrary, _ name: String, _ agent: ToolAgent) async throws -> ToolInstall {
        let inventory = await lib.inventory()
        return try XCTUnwrap(inventory.entries.first { $0.name == name && $0.agent == agent })
    }
    private func rejects(_ action: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do { try await action(); XCTFail("Expected refusal", file: file, line: line) } catch {}
    }

    // MARK: 并发写入

    func testWriteDuringTheSwapWindowKeepsTheOtherProgramsVersion() async throws {
        let lib = ToolLibrary(home: home, variables: [:])
        try write(".claude.json", #"{"numStartups":1}"#)
        let tool = LibraryTool("docs", title: "Docs", summary: "", source: "Fixture", kind: .mcp, payload: .http("https://docs.example.com/mcp"))
        let plan = try await lib.preview(tool, agent: .claude)
        let config = path(".claude.json")
        // 模拟 Claude Code 恰好在最后一次核对之后、替换之前改写文件。
        await lib.setBeforeSwap { url in
            guard url.path == config else { return }
            try? Data(#"{"numStartups":2}"#.utf8).write(to: url, options: .atomic)
        }
        await rejects { try await lib.apply(plan) }
        XCTAssertEqual(try text(".claude.json"), #"{"numStartups":2}"#, "对方的写入必须保留")
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: home.path).filter { $0.hasPrefix(".aiusage-") }.isEmpty, "不留临时文件")
        await lib.setBeforeSwap(nil)
        try await lib.apply(lib.preview(tool, agent: .claude))
        XCTAssertTrue(try text(".claude.json").contains("docs.example.com"))
    }

    func testFailedRemovalLeavesNoRemovalRecord() async throws {
        let lib = ToolLibrary(home: home, variables: [:])
        try write(".claude.json", #"{"mcpServers":{"docs":{"command":"docs"}}}"#)
        try await lib.apply(lib.previewAdoption(entry(lib, "docs", .claude)))
        let removal = try await lib.previewRemoval(entry(lib, "docs", .claude))
        let raced = #"{"mcpServers":{"docs":{"command":"docs"}},"tipsHistory":{}}"#
        let config = path(".claude.json")
        await lib.setBeforeSwap { url in if url.path == config { try? Data(raced.utf8).write(to: url, options: .atomic) } }
        await rejects { try await lib.apply(removal) }
        XCTAssertEqual(try text(".claude.json"), raced)
        let removals = await lib.removals()
        XCTAssertTrue(removals.isEmpty, "配置没改成时不应出现可恢复记录")
    }

    // MARK: 登录 shell 环境

    func testLoginShellVariablesRelocateConfiguration() async throws {
        let shell = home.appendingPathComponent("fake-shell")
        try Data("#!/bin/sh\nprintf 'prompt noise\\n'\nprintf '__AIUSAGE_ENV_BEGIN__'\nprintf 'CODEX_HOME=%s\\0SECRET=ignored\\0' \"$FIXTURE_CODEX\"\n".utf8).write(to: shell)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)
        setenv("FIXTURE_CODEX", path("custom-codex"), 1)
        defer { unsetenv("FIXTURE_CODEX") }
        let lib = ToolLibrary(home: home, variables: [:], loginShell: shell)
        let destination = await lib.destination(.codex, kind: .mcp, name: "x")
        XCTAssertEqual(destination, path("custom-codex/config.toml"))
        let values = LoginShellEnvironment.read(["CODEX_HOME", "SECRET"], shell: shell)
        XCTAssertEqual(values["CODEX_HOME"], path("custom-codex"))
        let hanging = home.appendingPathComponent("hanging-shell")
        try Data("#!/bin/sh\nsleep 30\n".utf8).write(to: hanging)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hanging.path)
        let start = Date()
        XCTAssertTrue(LoginShellEnvironment.read(["CODEX_HOME"], shell: hanging, timeout: 0.5).isEmpty)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3, "卡住的 shell 不能拖住清单")
    }

    // MARK: 恢复

    func testRemovedMCPEntriesRestoreExactlyInEveryFormat() async throws {
        let lib = ToolLibrary(home: home, variables: [:])
        try write(".claude.json", #"{"keep":1,"mcpServers":{"github":{"type":"http","url":"https://api.example.com/mcp","headers":{"Authorization":"Bearer x"}}}}"#)
        let toml = "[mcp_servers.docs]\ncommand = \"docs\"\nargs = [\"--port\", \"1\"]\n[mcp_servers.docs.env]\nTOKEN = \"t\"\n"
        try write(".codex/config.toml", "model = \"x\"\n" + toml)
        try write(".config/opencode/opencode.json", "{ // keep\n" + #" "mcp": {"files": {"type": "local", "command": ["fs", "--root", "/tmp"]}}}"#)
        for (name, agent) in [("github", ToolAgent.claude), ("docs", .codex), ("files", .openCode)] {
            let original = try await entry(lib, name, agent)
            let before = try Data(contentsOf: URL(fileURLWithPath: original.path))
            try await lib.apply(lib.previewAdoption(original))
            try await lib.apply(lib.previewRemoval(entry(lib, name, agent)))
            let removals = await lib.removals()
            let removal = try XCTUnwrap(removals.first { $0.name == name })
            XCTAssertEqual(removal.agent, agent)
            let restore = try await lib.previewRestore(removal)
            XCTAssertEqual(restore.action, .restore)
            try await lib.apply(restore)
            let restored = try await entry(lib, name, agent)
            XCTAssertEqual(restored.state, .managed)
            XCTAssertEqual(restored.summary, original.summary)
            if agent == .codex { XCTAssertEqual(try text(".codex/config.toml"), "model = \"x\"\n" + toml, "TOML 逐字还原") }
            if agent == .claude {
                let root = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: original.path))) as? [String: Any]
                let github = (root?["mcpServers"] as? [String: Any])?["github"] as? [String: Any]
                XCTAssertEqual((github?["headers"] as? [String: String])?["Authorization"], "Bearer x")
                XCTAssertEqual(root?["keep"] as? Int, 1)
            }
            if agent == .openCode { XCTAssertTrue(try text(".config/opencode/opencode.json").contains("// keep")) }
            let remaining = await lib.removals()
            XCTAssertFalse(remaining.contains { $0.id == removal.id }, "恢复后记录随之删除")
            XCTAssertFalse(fm.fileExists(atPath: path(".config/aiusage/tool-library/Removed/\(removal.id.uuidString)")))
            _ = before
            // 恢复后的条目照常可以再次卸载。
            try await lib.apply(lib.previewRemoval(restored))
        }
    }

    func testRemovedSkillsRestoreToTheirFolderOrLink() async throws {
        let lib = ToolLibrary(home: home, variables: [:])
        try write(".claude/skills/notes/SKILL.md", "---\nname: notes\ndescription: n\n---\n")
        try write(".claude/skills/notes/refs/a.md", "A")
        try write("source/linked/SKILL.md", "linked")
        try fm.createDirectory(at: home.appendingPathComponent(".agents/skills"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: path(".agents/skills/linked"), withDestinationPath: "../../source/linked")
        for (name, agent) in [("notes", ToolAgent.claude), ("linked", .codex)] {
            try await lib.apply(lib.previewAdoption(entry(lib, name, agent)))
            try await lib.apply(lib.previewRemoval(entry(lib, name, agent)))
            let removals = await lib.removals()
            let removal = try XCTUnwrap(removals.first { $0.name == name })
            let restore = try await lib.previewRestore(removal)
            XCTAssertEqual(Set(restore.affectedAgents), agent == .claude ? [.claude, .openCode] : agent == .harness ? [.harness] : [.codex, .openCode, .harness])
            try await lib.apply(restore)
            let restored = try await entry(lib, name, agent)
            XCTAssertEqual(restored.state, .managed)
        }
        XCTAssertEqual(try text(".claude/skills/notes/refs/a.md"), "A")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: path(".agents/skills/linked")), "../../source/linked")
        XCTAssertEqual(try text(".agents/skills/linked/SKILL.md"), "linked")
    }

    func testRestoreRefusesWhenTheNameIsTakenAgain() async throws {
        let lib = ToolLibrary(home: home, variables: [:])
        try write(".claude.json", #"{"mcpServers":{"docs":{"command":"old"}}}"#)
        try await lib.apply(lib.previewAdoption(entry(lib, "docs", .claude)))
        try await lib.apply(lib.previewRemoval(entry(lib, "docs", .claude)))
        let newer = #"{"mcpServers":{"docs":{"command":"new"}}}"#
        try write(".claude.json", newer)
        let removals = await lib.removals()
        let removal = try XCTUnwrap(removals.first)
        await rejects { _ = try await lib.previewRestore(removal) }
        XCTAssertEqual(try text(".claude.json"), newer)
        let still = await lib.removals()
        XCTAssertEqual(still.map(\.id), [removal.id], "被拒绝的恢复保留记录，之后仍可再试")
    }
}
