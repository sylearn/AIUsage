import XCTest
import QuotaBackend
@testable import AgentTools

/// Pi / OpenClaw / Hermes 的模型配置：只改动到的键，注释与其他设置原样保留。
final class AgentProfileTests: XCTestCase {
    private var home: String!
    private var environment: SessionEnvironment { SessionEnvironment(homeDirectory: home, variables: [:]) }

    override func setUpWithError() throws {
        home = NSTemporaryDirectory() + "agent-profile-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: home) }

    private func write(_ text: String, _ path: String) throws {
        let url = URL(fileURLWithPath: home + "/" + path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ path: String) -> String { (try? String(contentsOfFile: home + "/" + path, encoding: .utf8)) ?? "" }

    private func draft(id: String = "", _ name: String = "DeepSeek", api: AgentNode.API = .chat, url: String = "https://api.deepseek.com/v1") -> AgentNode {
        AgentNode(id: id, name: name, api: api, baseURL: url, models: [
            .init(id: "deepseek-v4-pro", contextWindow: 1_000_000, price: .init(input: 1, output: 2, cacheRead: 0.1, cacheWrite: 0)), .init(id: "deepseek/flash:free")])
    }

    // MARK: Pi

    func testPiKeepsCommentsAndRestoresTheOldDefault() throws {
        try write("{\n  // my own endpoint\n  \"providers\": {\n    \"local\": { \"baseUrl\": \"http://localhost:1/v1\", \"api\": \"openai-completions\", \"models\": [{ \"id\": \"qwen\" }] }\n  }\n}\n", ".pi/agent/models.json")
        try write("{\n  \"theme\": \"dark\",\n  \"defaultProvider\": \"anthropic\",\n  \"defaultModel\": \"claude-opus-5\"\n}\n", ".pi/agent/settings.json")
        var profile = try AgentProfile(.pi, environment: environment)
        XCTAssertEqual(profile.nodes.map(\.id), ["local"])
        XCTAssertFalse(profile.nodes[0].isManaged)
        XCTAssertEqual(profile.defaultProvider, "anthropic")

        let id = try profile.save(draft(), key: "sk-$ab", select: "deepseek-v4-pro")
        XCTAssertEqual(id, "aiusage-deepseek")
        XCTAssertTrue(read(".pi/agent/models.json").contains("// my own endpoint"))
        XCTAssertTrue(read(".pi/agent/models.json").contains("\"apiKey\": \"sk-$$ab\""), "Pi 会展开 $，要转义")
        XCTAssertTrue(read(".pi/agent/settings.json").contains("\"theme\": \"dark\""))
        profile = try AgentProfile(.pi, environment: environment)
        let node = try XCTUnwrap(profile.nodes.first { $0.id == id })
        XCTAssertEqual(profile.key(for: node), "sk-$ab")
        XCTAssertEqual(profile.defaultProvider, id)
        XCTAssertEqual(profile.defaultModel, "deepseek-v4-pro")
        XCTAssertEqual(node.models[0].price, .init(input: 1, output: 2, cacheRead: 0.1, cacheWrite: 0))

        try profile.remove(node)
        profile = try AgentProfile(.pi, environment: environment)
        XCTAssertEqual(profile.nodes.map(\.id), ["local"])
        XCTAssertEqual(profile.defaultProvider, "anthropic")
        XCTAssertEqual(profile.defaultModel, "claude-opus-5")
    }

    func testPiStartsFromNothing() throws {
        let profile = try AgentProfile(.pi, environment: environment)
        XCTAssertTrue(profile.nodes.isEmpty)
        try profile.save(draft(), key: "k", select: "deepseek-v4-pro")
        let saved = try AgentProfile(.pi, environment: environment)
        try saved.clearSelection()
        XCTAssertNil(try AgentProfile(.pi, environment: environment).defaultProvider)
        let mode = try FileManager.default.attributesOfItem(atPath: home + "/.pi/agent/models.json")[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600, "文件里有密钥")
    }

    // MARK: OpenClaw

    func testOpenClawReadsJSON5AndKeepsFallbacks() throws {
        try write("""
        {
          // set up by onboard
          gateway: { mode: 'local', port: 18789 },
          agents: { defaults: { model: { primary: 'anthropic/claude-opus-5', fallbacks: ['openai/gpt-5.5'] } } },
        }
        """, ".openclaw/openclaw.json")
        var profile = try AgentProfile(.openClaw, environment: environment)
        XCTAssertEqual(profile.defaultProvider, "anthropic")
        let id = try profile.save(draft(api: .messages, url: "https://api.deepseek.com/anthropic/v1/"), key: "k", select: "deepseek/flash:free")
        let text = read(".openclaw/openclaw.json")
        XCTAssertTrue(text.contains("// set up by onboard"))
        XCTAssertTrue(text.contains("gateway: { mode: 'local', port: 18789 }"), text)
        profile = try AgentProfile(.openClaw, environment: environment)
        XCTAssertEqual(profile.defaultProvider, id)
        XCTAssertEqual(profile.defaultModel, "deepseek/flash:free", "模型名里的斜杠不能当成提供商")
        XCTAssertEqual(profile.nodes.first?.baseURL, "https://api.deepseek.com/anthropic", "SDK 会自己拼 /v1/messages")
        try profile.clearSelection()
        XCTAssertTrue(read(".openclaw/openclaw.json").contains("anthropic/claude-opus-5"))
        XCTAssertTrue(read(".openclaw/openclaw.json").contains("openai/gpt-5.5"))
        XCTAssertEqual(try AgentProfile(.openClaw, environment: environment).nodes.count, 1, "关掉默认不会删节点")
    }

    // MARK: Hermes

    private let hermes = """
    # Hermes config
    model:
      # chosen in setup
      default: claude-opus-5
      provider: custom
      base_url: https://old.example/v1
      api_key: old-secret

    # Tools
    mcp_servers:
      railway:
        command: railway  # local
        args: [mcp]

    skills:
      creation_nudge_interval: 15

    """

    func testHermesKeepsEveryOtherLine() throws {
        try write(hermes, ".hermes/config.yaml")
        var profile = try AgentProfile(.hermes, environment: environment)
        XCTAssertEqual(profile.defaultModel, "claude-opus-5")
        let id = try profile.save(draft(api: .responses, url: "https://gw.example/v1"), key: "k", select: "deepseek-v4-pro")
        let text = read(".hermes/config.yaml")
        for line in ["# Hermes config", "# Tools", "    command: railway  # local", "    args: [mcp]", "  creation_nudge_interval: 15"] {
            XCTAssertTrue(text.contains(line + "\n"), line)
        }
        XCTAssertFalse(text.contains("old.example"), "旧地址会盖过提供商里的地址")
        profile = try AgentProfile(.hermes, environment: environment)
        XCTAssertEqual(profile.defaultProvider, id)
        XCTAssertEqual(profile.nodes.map(\.id), [AgentNode.inlineID, id], "切走之后，原来直接写在 model 里的接口仍然列着")
        let node = try XCTUnwrap(profile.nodes.first { $0.id == id })
        XCTAssertEqual(node.api, .responses)
        XCTAssertEqual(node.models.map(\.id), ["deepseek-v4-pro", "deepseek/flash:free"], "默认模型在前")
        XCTAssertTrue(profile.isCurrent(draft(id: id, api: .responses, url: "https://gw.example/v1"), key: "k"))
        XCTAssertFalse(profile.isCurrent(draft(id: id, api: .responses, url: "https://gw.example/v1"), key: "new"))
        // 模型列表空了或有重名时也只是「不一致」，不能崩溃。
        for models in [[], ["m", "m"]] {
            let broken = AgentNode(id: id, name: "Gateway", api: .responses, baseURL: "https://gw.example/v1", models: models.map { .init(id: $0) })
            XCTAssertFalse(profile.isCurrent(broken, key: "k"))
        }

        try profile.remove(node)
        let restored = read(".hermes/config.yaml")
        XCTAssertTrue(restored.contains("base_url: https://old.example/v1"))
        XCTAssertTrue(restored.contains("api_key: old-secret"))
        XCTAssertTrue(restored.contains("providers: {}"))
        XCTAssertEqual(try AgentProfile(.hermes, environment: environment).defaultModel, "claude-opus-5")
        XCTAssertThrowsError(try profile.save(draft(api: .gemini), key: "k"), "Hermes 的自定义接口没有这个协议") { XCTAssertEqual($0 as? AgentProfile.Problem, .invalid) }
    }

    // MARK: 共同规则

    func testRejectsUnsafeInputAndConcurrentEdits() throws {
        for client in AgentClient.allCases {
            try write(client == .hermes ? "a: 1\n" : "{}", client == .hermes ? ".hermes/config.yaml" : client == .pi ? ".pi/agent/models.json" : ".openclaw/openclaw.json")
            let profile = try AgentProfile(client, environment: environment)
            XCTAssertThrowsError(try profile.save(draft(url: "ftp://x"), key: "k"))
            XCTAssertThrowsError(try profile.save(draft(url: "https://user:pw@x/v1"), key: "k"))
            XCTAssertThrowsError(try profile.save(draft(), key: nil), "新节点必须给密钥")
            XCTAssertThrowsError(try profile.save(draft(), key: "a\nb"))
            XCTAssertThrowsError(try profile.save(draft(), key: "k", select: "missing"))
            let id = try profile.save(draft(), key: "k")
            XCTAssertThrowsError(try profile.save(draft(), key: "k"), "打开之后文件变过") { XCTAssertEqual($0 as? AgentProfile.Problem, .conflict) }
            let fresh = try AgentProfile(client, environment: environment)
            var node = try XCTUnwrap(fresh.nodes.first { $0.id == id })
            node.baseURL = "https://other.example/v1"
            XCTAssertThrowsError(try fresh.save(node, key: nil), "换地址不能沿用旧密钥")
        }
    }

    func testBrokenFilesAreReportedNotOverwritten() throws {
        try write("{ nope", ".pi/agent/models.json")
        XCTAssertThrowsError(try AgentProfile(.pi, environment: environment)) { XCTAssertEqual($0 as? AgentProfile.Problem, .unreadable) }
        try write("a: [1\n", ".hermes/config.yaml")
        XCTAssertThrowsError(try AgentProfile(.hermes, environment: environment))
        XCTAssertEqual(read(".pi/agent/models.json"), "{ nope")
    }

    func testIDsAreReadableAndUnique() {
        XCTAssertEqual(AgentNode.makeID(name: "My API (EU)", baseURL: "", taken: []), "aiusage-my-api-eu")
        XCTAssertEqual(AgentNode.makeID(name: "智谱", baseURL: "", taken: []), "aiusage-zhi-pu")
        XCTAssertEqual(AgentNode.makeID(name: "🚀", baseURL: "https://api.x.ai/v1", taken: []), "aiusage-api-x-ai")
        XCTAssertEqual(AgentNode.makeID(name: "x", baseURL: "", taken: ["aiusage-x", "aiusage-x-2"]), "aiusage-x-3")
    }

    func testSymlinkedConfigIsWrittenThrough() throws {
        try write("{}", "dotfiles/models.json")
        try FileManager.default.createDirectory(atPath: home + "/.pi/agent", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: home + "/.pi/agent/models.json", withDestinationPath: home + "/dotfiles/models.json")
        try AgentProfile(.pi, environment: environment).save(draft(), key: "k")
        XCTAssertTrue(read("dotfiles/models.json").contains("aiusage-deepseek"))
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: home + "/.pi/agent/models.json"))
    }

    // MARK: YAML

    func testYAMLPatchTouchesOnlyItsKey() throws {
        func set(_ path: [String], _ value: Any?, _ text: String) throws -> String {
            try YAMLPatch.setting(path, to: value.map { try! YAMLPatch.compose("v: " + ($0 as! String))["v"]! }, in: text)
        }
        XCTAssertEqual(try set(["a"], "2", "a: 1 # x\nb: 3\n"), "a: 2\nb: 3\n")
        XCTAssertEqual(try set(["p", "x"], "1", "# head\np:\n    # note\n    y: 2\n\n# next\nq: 1\n"), "# head\np:\n    # note\n    y: 2\n    x: 1\n\n# next\nq: 1\n")
        XCTAssertEqual(try set(["p", "x"], nil, "p:\n  x: 1\n  y: 2\nq: 1\n"), "p:\n  y: 2\nq: 1\n")
        XCTAssertEqual(try set(["p", "x"], nil, "p:\n  x: 1\nq: 1\n"), "p: {}\nq: 1\n")
        XCTAssertEqual(try set(["p", "x"], "1", "p: {}\nq: 1\n"), "p:\n  x: 1\nq: 1\n")
        XCTAssertEqual(try set(["p", "x"], "1", ""), "p:\n  x: 1\n")
        XCTAssertEqual(try set(["p", "x"], "1", "# only a comment\n"), "# only a comment\np:\n  x: 1\n")
        XCTAssertEqual(try set(["p", "x"], "1", "p:\nq: 1\n"), "p:\n  x: 1\nq: 1\n")
        XCTAssertEqual(try set(["p"], nil, "p: 1\n"), "")
        XCTAssertThrowsError(try set(["p"], "1", "- a\n"))
    }
}
