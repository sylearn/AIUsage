import XCTest
@testable import AgentTools

final class HarnessToolTests: XCTestCase {
    private var home: URL!
    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: home) }

    private func patch(_ profile: String) -> URL { home.appendingPathComponent(".dsh/profiles/\(profile)/cordis.patch.yml") }
    private func write(_ profile: String, _ text: String) throws {
        try FileManager.default.createDirectory(at: patch(profile).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: patch(profile))
    }
    private func text(_ profile: String) throws -> String { try String(contentsOf: patch(profile), encoding: .utf8) }
    private var library: ToolLibrary { .init(home: home, variables: [:]) }
    private func tool(_ name: String = "docs") -> LibraryTool {
        .init(name, title: name, summary: "", source: "fixture", kind: .mcp, payload: .stdio("npx", ["-y", "docs-mcp@1.0.0"]))
    }

    func testReadsEveryWayOfDeclaringAServer() async throws {
        try write("web", """
        - id: mcp
          config:
            servers:
              github:
                transport: stdio
                command: npx
                args: ['-y', server]
                env: {GITHUB_TOKEN: '${credential:GITHUB_TOKEN}'}
        - insert:
            - id: mcp-server-web
              name: '@deepseek-ai/dsh-mcp-manager/server'
              config: {serverName: web, transport: streamable-http, url: 'https://example.org/mcp', headers: {A: b}}
            - id: timer
              name: other-plugin
        - id: plain
          name: '@deepseek-ai/dsh-mcp-client'
          config: {serverName: plain, transport: stdio, command: node}
        """)
        try write("desktop", "- insert:\n  - {id: x, name: '@deepseek-ai/dsh-mcp-manager/server', config: {serverName: only-desktop, transport: stdio, command: deno}}\n")
        let entries = await library.inventory().entries.filter { $0.agent == .harness }
        XCTAssertEqual(entries.map(\.name), ["github", "only-desktop", "plain", "web"])
        let github = entries[0]
        XCTAssertEqual(github.summary.endpoint, "npx")
        XCTAssertEqual(github.summary.arguments, 2)
        XCTAssertEqual(github.summary.environment, 1)
        XCTAssertEqual(entries[3].summary.endpoint, "example.org")
        XCTAssertEqual(entries[3].summary.headers, 1)
        guard case .unavailable = entries[1].nextAction else { return XCTFail("非默认配置档只列出，不改写") }
        guard case .adopt = github.nextAction else { return XCTFail("默认配置档里的服务可以登记") }
    }

    func testInstallWritesAnIndependentRowAndKeepsTheRest() async throws {
        let before = "# 说明\n- id: llm-pi-ai\n  config:\n    providers: {}\n"
        try write("web", before)
        let library = library
        try await library.apply(library.preview(tool(), agent: .harness))
        let after = try text("web")
        XCTAssertTrue(after.hasPrefix(before))
        XCTAssertTrue(after.contains("@deepseek-ai/dsh-mcp-manager/server"))
        XCTAssertTrue(after.contains("serverName: docs"))
        XCTAssertTrue(after.contains("transport: stdio"))
        // 节点管理改写同一份文件会重排格式；工具库仍认得自己装的服务，也能卸载。
        var profile = try HarnessProfile(home: home.appendingPathComponent(".dsh"), name: "web")
        try profile.save(HarnessNode(name: "Node", baseURL: "https://example.org/v1", models: ["m"]), key: "k", select: "m")
        profile = try HarnessProfile(home: home.appendingPathComponent(".dsh"), name: "web")
        XCTAssertEqual(profile.nodes.count, 1)
        let entry = try await XCTUnwrapAsync(await library.inventory().entries.first { $0.agent == .harness })
        XCTAssertEqual(entry.state, .managed)
        try await library.apply(library.previewRemoval(entry))
        let removed = try text("web")
        XCTAssertFalse(removed.contains("docs"))
        XCTAssertTrue(removed.contains("https://example.org/v1"))
    }

    func testAdoptRemoveAndRestoreAServerFromTheSettingsPage() async throws {
        try write("web", "# 保留\n- id: mcp-manager\n  config:\n    servers:\n      a: {transport: stdio, command: one, enabled: false}\n      b: {transport: stdio, command: two}\n")
        let library = library
        let entry = try await XCTUnwrapAsync(await library.inventory().entries.first { $0.name == "a" })
        try await library.apply(library.previewAdoption(entry))
        let managed = try await XCTUnwrapAsync(await library.inventory().entries.first { $0.name == "a" })
        try await library.apply(library.previewRemoval(managed))
        let names = await library.inventory().entries.map(\.name)
        XCTAssertEqual(names, ["b"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: patch("web").path + ".aiusage-original"), "重写会丢注释，先留一份原文")
        let removal = try await XCTUnwrapAsync(await library.removals().first)
        try await library.apply(library.previewRestore(removal))
        let restored = try text("web")
        XCTAssertTrue(restored.contains("disabled: true"), "停用状态一并恢复")
        let back = await library.inventory().entries.first { $0.name == "a" }
        XCTAssertEqual(back?.state, .managed)
    }

    func testRefusesWithoutAProfileAndWithNamesHarnessRejects() async throws {
        let library = library
        do { _ = try await library.preview(tool(), agent: .harness); XCTFail("没有配置档时不应写入") } catch {}
        try write("desktop", "[]\n")
        do { _ = try await library.preview(tool(String(repeating: "a", count: 33)), agent: .harness); XCTFail("服务名过长") } catch {}
        try await library.apply(library.preview(tool(), agent: .harness))
        XCTAssertTrue(try text("desktop").contains("serverName: docs"))
        try write("desktop", "key: value\n")
        let notices = await library.inventory().notices
        XCTAssertEqual(notices.map(\.agent), [.harness])
    }

    func testSkillsInTheSharedFolderAreReadByHarnessToo() async throws {
        let shared = home.appendingPathComponent(".agents/skills/review")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        try Data("---\nname: review\ndescription: d\n---\n".utf8).write(to: shared.appendingPathComponent("SKILL.md"))
        let inventory = await library.inventory()
        XCTAssertEqual(Set(inventory.locations.first?.readers ?? []), [.codex, .openCode, .harness])
    }
}

private func XCTUnwrapAsync<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
    try XCTUnwrap(value, file: file, line: line)
}
