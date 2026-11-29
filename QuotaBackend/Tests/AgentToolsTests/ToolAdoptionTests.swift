import XCTest
@testable import AgentTools

final class ToolAdoptionTests: XCTestCase {
    var home: URL!
    var library: ToolLibrary { ToolLibrary(home: home, variables: [:]) }

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: home) }
    private func write(_ path: String, _ text: String) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    private func entry(_ name: String, _ agent: ToolAgent, in lib: ToolLibrary? = nil) async throws -> ToolInstall {
        let snapshot = await (lib ?? library).inventory()
        return try XCTUnwrap(snapshot.entries.first { $0.agent == agent && $0.name == name })
    }
    private func rejects(_ action: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do { try await action(); XCTFail("Expected refusal", file: file, line: line) } catch {}
    }

    func testClaudeAndOpenCodeAdoptInPlaceWithoutRecordingSecrets() async throws {
        for agent in [ToolAgent.claude, .openCode] {
            let name = "my.docs", lib = library, key = agent == .claude ? "mcpServers" : "mcp"
            let path = await lib.destination(agent, kind: .mcp, name: name)
            let text = "{\n  \"\(key)\": { \"my.docs\": {\"command\":\"original\", \"env\":{\"TOKEN\":\"secret-in-existing-config\"}}, \"other\":{\"command\":\"keep-this\"} }, \"unrelated\":123\n}"
            try write(path, text)
            let item = try await entry(name, agent)
            XCTAssertEqual(item.state, .external)
            let preview = try await lib.previewAdoption(item)
            XCTAssertEqual(preview.action, .adopt)
            XCTAssertEqual(preview.details, ["original"])
            if agent == .claude { XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/aiusage/tool-library/receipts").path)) }
            try await lib.apply(preview)
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), Data(text.utf8))
            let receipts = home.appendingPathComponent(".config/aiusage/tool-library/receipts")
            for url in try FileManager.default.contentsOfDirectory(at: receipts, includingPropertiesForKeys: nil) {
                XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("secret-in-existing-config"))
            }
            let adopted = try await entry(name, agent)
            XCTAssertEqual(adopted.state, .managed); XCTAssertTrue(adopted.adopted)
            await rejects { try await lib.apply(preview) }
            try await lib.apply(lib.previewRemoval(adopted))
            let remaining = try String(contentsOfFile: path, encoding: .utf8)
            XCTAssertTrue(remaining.contains("keep-this")); XCTAssertTrue(remaining.contains("123"))
            XCTAssertFalse(remaining.contains("my.docs"))
        }
    }

    func testCodexAdoptsQuotedTablesAndDottedAssignmentsPreservingOtherText() async throws {
        let lib = library, path = await lib.destination(.codex, kind: .mcp, name: "old.tool")
        let before = "model = \"example\"\n# base\nsummary = '''\n[mcp_servers.'old.tool']\nnot really a header\n'''\n"
        let body = "[mcp_servers.\"old.tool\"]\ncommand = \"original\"\nargs = [\n  \"a\", \"b\"\n]\n[mcp_servers.\"old.tool\".env]\nTOKEN=\"private\"\n"
        let after = "# keep note\n[mcp_servers.other]\nurl = \"https://example.org\"\n"
        for (base, external) in [(before, body), (before, "mcp_servers.'old.tool'.url='https://example.org'\n"),
                                 (before + "[mcp_servers]\n", "'old.tool' = {command='original'}\n")] {
            let text = base + external + after; try write(path, text)
            try await lib.apply(lib.previewAdoption(try await entry("old.tool", .codex)))
            XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), text)
            try await lib.apply(lib.previewRemoval(try await entry("old.tool", .codex)))
            XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), base + after)
        }
    }

    func testAdoptionDisclosesOnlyHostAndRejectsDuplicateConfigurationKeys() async throws {
        let lib = library, path = await lib.destination(.claude, kind: .mcp, name: "docs")
        try write(path, #"{"mcpServers":{"docs":{"url":"https://user:pass@example.org/private?token=secret","headers":{"Authorization":"secret"}}}}"#)
        let plan = try await lib.previewAdoption(try await entry("docs", .claude))
        XCTAssertEqual(plan.details, ["example.org"])
        let duplicate = #"{"mcpServers":{"docs":{"command":"first"},"docs":{"command":"second"}}}"#
        try write(path, duplicate)
        await rejects { _ = try await lib.previewAdoption(try await self.entry("docs", .claude)) }
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), duplicate)
    }

    func testSharedSkillCanBeAdoptedFromEitherClientAndRemovalArchivesAllFiles() async throws {
        let lib = library, path = home.appendingPathComponent(".claude/skills/my.skill").path
        try write(path + "/SKILL.md", "# Pre-existing skill with no YAML")
        try write(path + "/.resources/note", "Hidden support file")
        let preview = try await lib.previewAdoption(try await entry("my.skill", .openCode))
        XCTAssertEqual(Set(preview.affectedAgents), [.claude, .openCode])
        try await lib.apply(preview)
        for agent in [ToolAgent.claude, .openCode] {
            let item = try await entry("my.skill", agent)
            XCTAssertEqual(item.state, .managed); XCTAssertTrue(item.adopted)
        }
        let remove = try await lib.previewRemoval(try await entry("my.skill", .claude))
        try await lib.apply(remove)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        let archive = home.appendingPathComponent(".config/aiusage/tool-library/Removed/\(remove.id)/my.skill/.resources/note")
        XCTAssertEqual(try String(contentsOf: archive, encoding: .utf8), "Hidden support file")
    }

    func testRemovingAdoptedLinkLeavesOriginalUntouchedAndDetectsRetarget() async throws {
        let lib = library, path = home.appendingPathComponent(".codex/skills/linked")
        for source in ["one", "two"] { try write(home.appendingPathComponent(source + "/SKILL.md").path, source) }
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: path.path, withDestinationPath: "../../one")
        let original = try await entry("linked", .codex)
        let plan = try await lib.previewAdoption(original)
        XCTAssertTrue(plan.linkedSkill)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createSymbolicLink(atPath: path.path, withDestinationPath: "../../two")
        await rejects { try await lib.apply(plan) }
        try await lib.apply(lib.previewAdoption(original))
        let remove = try await lib.previewRemoval(try await entry("linked", .codex))
        try await lib.apply(remove)
        for source in ["one", "two"] {
            XCTAssertEqual(try String(contentsOf: home.appendingPathComponent(source + "/SKILL.md"), encoding: .utf8), source)
        }
        XCTAssertThrowsError(try FileManager.default.destinationOfSymbolicLink(atPath: path.path))
    }

    func testStalePreviewAndLaterThirdPartyEditsAreProtected() async throws {
        let lib = library, path = await lib.destination(.claude, kind: .mcp, name: "sample")
        func config(_ n: Int) -> String { "{\"mcpServers\":{\"sample\":{\"command\":\"run-\(n)\"}}}" }
        try write(path, config(1))
        let external = try await entry("sample", .claude), before = try await lib.previewAdoption(external)
        try write(path, config(2)); await rejects { try await lib.apply(before) }
        try await lib.apply(lib.previewAdoption(external))
        let managed = try await entry("sample", .claude), removal = try await lib.previewRemoval(managed)
        try write(path, config(3)); await rejects { try await lib.apply(removal) }
        let modified = try await entry("sample", .claude)
        XCTAssertEqual(modified.state, .modified)
        await rejects { _ = try await lib.previewAdoption(modified) }; await rejects { _ = try await lib.previewRemoval(managed) }
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), config(3))
    }

    func testAdoptionRefusesUnsupportedCompoundInlineTablesAndOverlays() async throws {
        let lib = library, path = await lib.destination(.codex, kind: .mcp, name: "sample")
        let mixed = "mcp_servers = {sample={command='a'}, other={command='b'}}"
        try write(path, mixed)
        await rejects { _ = try await lib.previewAdoption(try await self.entry("sample", .codex)) }
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), mixed)
        let layered = ToolLibrary(home: home, variables: ["OPENCODE_CONFIG_CONTENT": "{\"mcp\":{\"sample\":{\"type\":\"remote\",\"url\":\"https://example.org\"}}}"])
        await rejects { _ = try await layered.previewAdoption(try await self.entry("sample", .openCode, in: layered)) }
    }
}

