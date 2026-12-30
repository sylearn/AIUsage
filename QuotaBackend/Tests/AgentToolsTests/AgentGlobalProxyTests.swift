import QuotaBackend
import XCTest
@testable import AgentTools

/// 全局代理的固定入口、模型白名单，以及客户端自己的账号和接口。
final class AgentGlobalProxyTests: XCTestCase {
    private var home: String!
    private var environment: SessionEnvironment { SessionEnvironment(homeDirectory: home, variables: [:]) }

    override func setUpWithError() throws {
        home = NSTemporaryDirectory() + "agent-global-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: home) }

    private func write(_ text: String, _ path: String) throws {
        let url = URL(fileURLWithPath: home + "/" + path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ path: String) -> String { (try? String(contentsOfFile: home + "/" + path, encoding: .utf8)) ?? "" }
    private func json(_ path: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(read(path).utf8)) as? [String: Any])
    }
    private func profile(_ client: AgentClient) throws -> AgentProfile { try AgentProfile(client, environment: environment) }
    private func enable(_ client: AgentClient, model: String = "LLM", port: Int = 14406) throws {
        try profile(client).activateGlobal(name: "AIUsage", api: .chat, baseURL: "http://127.0.0.1:\(port)/v1", key: "client", model: .init(id: model, contextWindow: 200_000, images: true))
    }
    private let node = AgentNode(name: "Demo", api: .chat, baseURL: "https://demo.example/v1", models: [.init(id: "large"), .init(id: "small")])

    // MARK: 模型白名单

    /// Pi 设过 /scoped-models 之后，默认模型不在名单里就会被忽略，永远用名单里的第一个。
    func testPiSelectionJoinsTheScopedModels() throws {
        try write(#"{"defaultProvider":"anthropic","defaultModel":"claude-opus-5","enabledModels":["anthropic/*","openai/gpt-6.2-sol:high"]}"#, ".pi/agent/settings.json")
        let id = try profile(.pi).save(node, key: "k", select: "large")
        XCTAssertEqual(try json(".pi/agent/settings.json")["enabledModels"] as? [String], ["anthropic/*", "openai/gpt-6.2-sol:high", "\(id)/large"])

        var loaded = try profile(.pi)
        try loaded.select(try XCTUnwrap(loaded.nodes.first), model: "small")
        XCTAssertEqual(try json(".pi/agent/settings.json")["enabledModels"] as? [String], ["anthropic/*", "openai/gpt-6.2-sol:high", "\(id)/small"], "换模型时不留下上一个")

        loaded = try profile(.pi)
        try loaded.select(provider: "openai", model: "gpt-6.2-sol")
        XCTAssertEqual(try json(".pi/agent/settings.json")["enabledModels"] as? [String], ["anthropic/*", "openai/gpt-6.2-sol:high"], "已经在名单里的不重复补")

        loaded = try profile(.pi)
        try loaded.select(try XCTUnwrap(loaded.nodes.first), model: "large")
        try profile(.pi).clearSelection()
        XCTAssertEqual(try json(".pi/agent/settings.json")["enabledModels"] as? [String], ["anthropic/*", "openai/gpt-6.2-sol:high"], "恢复后和原来一样")
    }

    func testSelectionLeavesAnUnusedScopeAlone() throws {
        try profile(.pi).save(node, key: "k", select: "large")
        XCTAssertNil(try json(".pi/agent/settings.json")["enabledModels"], "没有名单就是全部可用，不要凭空造一个")
        try write(#"{"enabledModels":[]}"#, ".pi/agent/settings.json")
        let loaded = try profile(.pi)
        try loaded.select(try XCTUnwrap(loaded.nodes.first), model: "small")
        XCTAssertEqual(try json(".pi/agent/settings.json")["enabledModels"] as? [String], [])
    }

    func testOpenClawSelectionJoinsTheAllowlist() throws {
        try write("{\n  // policy\n  agents: { defaults: { model: 'mine/a', modelPolicy: { allow: ['mine/*'] } }, entries: { ops: { model: 'mine/b' }, main: {} } },\n}\n", ".openclaw/openclaw.json")
        let id = try profile(.openClaw).save(node, key: "k", select: "large")
        var loaded = try profile(.openClaw)
        XCTAssertEqual(loaded.agentsWithOwnModel, ["ops"])
        XCTAssertTrue(read(".openclaw/openclaw.json").contains("\(id)/large"))
        XCTAssertTrue(read(".openclaw/openclaw.json").contains("// policy"))
        try loaded.clearSelection()
        loaded = try profile(.openClaw)
        XCTAssertEqual([loaded.defaultProvider, loaded.defaultModel], ["mine", "a"])
        XCTAssertFalse(read(".openclaw/openclaw.json").contains("\(id)/large"))
        XCTAssertTrue(AgentProfile.scope("aiusage-*", covers: "\(id)/large", client: .openClaw))
    }

    // MARK: 全局代理

    func testGlobalEntryReplacesAndRestoresTheSelection() throws {
        try write(#"{"defaultProvider":"anthropic","defaultModel":"claude-opus-5","enabledModels":["anthropic/*"]}"#, ".pi/agent/settings.json")
        let id = try profile(.pi).save(node, key: "k", select: "small")
        try enable(.pi)
        var loaded = try profile(.pi)
        XCTAssertTrue(loaded.usesGlobal)
        XCTAssertEqual(loaded.nodes.map(\.id), [id], "固定入口不能当成节点列出来")
        XCTAssertEqual(try json(".pi/agent/settings.json")["enabledModels"] as? [String], ["anthropic/*", "aiusage/LLM"])
        let providers = try XCTUnwrap(json(".pi/agent/models.json")["providers"] as? [String: Any])
        let entry = try XCTUnwrap(providers["aiusage"] as? [String: Any]), model = try XCTUnwrap((entry["models"] as? [[String: Any]])?.first)
        XCTAssertEqual(model["input"] as? [String], ["text", "image"])
        XCTAssertEqual(model["contextWindow"] as? Int, 200_000)

        // 重复启用（每次启动都会做）不能把「启用之前」记成固定入口自己。
        try enable(.pi)
        try profile(.pi).deactivateGlobal()
        loaded = try profile(.pi)
        XCTAssertEqual([loaded.defaultProvider, loaded.defaultModel], [id, "small"], "回到启用之前用的节点")
        XCTAssertNil((try json(".pi/agent/models.json")["providers"] as? [String: Any])?["aiusage"])
        XCTAssertEqual(try json(".pi/agent/settings.json")["enabledModels"] as? [String], ["anthropic/*", "\(id)/small"])
        try loaded.clearSelection()
        XCTAssertEqual(try profile(.pi).defaultProvider, "anthropic", "用户最早的设置还在")
    }

    /// 端口被占用等原因没启用成功时，回滚不能动正在用的节点。
    func testUndoingAFailedStartChangesNothing() throws {
        try write(#"{"defaultProvider":"anthropic","defaultModel":"claude-opus-5","enabledModels":["anthropic/*"]}"#, ".pi/agent/settings.json")
        try profile(.pi).save(node, key: "k", select: "large")
        let settings = read(".pi/agent/settings.json"), models = read(".pi/agent/models.json")
        try profile(.pi).deactivateGlobal()
        XCTAssertEqual(read(".pi/agent/settings.json"), settings)
        XCTAssertEqual(read(".pi/agent/models.json"), models)
    }

    func testGlobalKeepsAChoiceMadeInTheClientMeanwhile() throws {
        try write(#"{"defaultProvider":"anthropic","defaultModel":"claude-opus-5"}"#, ".pi/agent/settings.json")
        try enable(.pi)
        try write(#"{"defaultProvider":"openai","defaultModel":"gpt-6.2-sol"}"#, ".pi/agent/settings.json")
        try profile(.pi).deactivateGlobal()
        XCTAssertEqual(try profile(.pi).defaultProvider, "openai")
    }

    func testGlobalFallsBackWhenTheEarlierNodeIsGone() throws {
        try write(#"{"defaultProvider":"anthropic","defaultModel":"claude-opus-5"}"#, ".pi/agent/settings.json")
        let id = try profile(.pi).save(node, key: "k", select: "large")
        try enable(.pi)
        let loaded = try profile(.pi)
        try loaded.remove(try XCTUnwrap(loaded.nodes.first { $0.id == id }))
        XCTAssertTrue(try profile(.pi).usesGlobal, "移除别的节点不影响全局代理")
        try profile(.pi).deactivateGlobal()
        XCTAssertEqual(try profile(.pi).defaultProvider, "anthropic")
    }

    func testGlobalFromNothingLeavesNothingBehind() throws {
        for client in AgentClient.allCases {
            try enable(client)
            XCTAssertTrue(try profile(client).usesGlobal, client.rawValue)
            try profile(client).deactivateGlobal()
            let after = try profile(client)
            XCTAssertNil(after.defaultProvider, client.rawValue)
            XCTAssertNil(after.defaultModel, client.rawValue)
        }
    }

    // MARK: Hermes 直接写在 model 里的接口

    private let inline = """
    # mine
    model:
      default: gpt-6.1-sol
      provider: custom
      base_url: http://10.0.0.2:14420/v1
      api_mode: codex_responses
      api_key: sk-inline
    display:
      compact: true

    """

    func testHermesInlineEndpointIsListedAndSurvivesSwitching() throws {
        try write(inline, ".hermes/config.yaml")
        var loaded = try profile(.hermes)
        let own = try XCTUnwrap(loaded.nodes.first)
        XCTAssertEqual([own.id, own.name, own.baseURL, own.models.first?.id], ["custom", "10.0.0.2", "http://10.0.0.2:14420/v1", "gpt-6.1-sol"])
        XCTAssertEqual(own.api, .responses)
        XCTAssertFalse(own.isManaged)
        XCTAssertEqual(loaded.key(for: own), "sk-inline")
        XCTAssertEqual(loaded.defaultProvider, own.id)

        let id = try loaded.save(node, key: "k", select: "large")
        loaded = try profile(.hermes)
        XCTAssertEqual(loaded.defaultProvider, id)
        XCTAssertEqual(loaded.nodes.map(\.id), ["custom", id], "切走之后仍然列着，能换回来")
        try loaded.select(try XCTUnwrap(loaded.nodes.first), model: "gpt-6.1-sol")
        XCTAssertTrue(read(".hermes/config.yaml").contains("sk-inline"))
        XCTAssertTrue(read(".hermes/config.yaml").contains("# mine"))

        try enable(.hermes)
        XCTAssertFalse(read(".hermes/config.yaml").contains("10.0.0.2"), "残留的地址会盖过固定入口")
        try profile(.hermes).deactivateGlobal()
        loaded = try profile(.hermes)
        XCTAssertEqual([loaded.defaultProvider, loaded.defaultModel], ["custom", "gpt-6.1-sol"])
        XCTAssertTrue(read(".hermes/config.yaml").contains("base_url: http://10.0.0.2:14420/v1"))
    }

    func testHermesInlineEndpointIsNotLostWhenAnAccountIsChosen() throws {
        try write(inline, ".hermes/config.yaml")
        try profile(.hermes).select(provider: "openrouter", model: "moonshotai/kimi-k2.7")
        let loaded = try profile(.hermes)
        XCTAssertEqual([loaded.defaultProvider, loaded.defaultModel], ["openrouter", "moonshotai/kimi-k2.7"])
        XCTAssertFalse(read(".hermes/config.yaml").contains("10.0.0.2"))
        XCTAssertEqual(loaded.nodes.first.flatMap { loaded.key(for: $0) }, "sk-inline")
    }

    // MARK: 模型能力

    func testModelFactsAreWrittenOnlyWhenKnown() throws {
        var draft = node
        draft.api = .messages
        draft.baseURL = "https://demo.example"
        draft.models = [.init(id: "claude-opus-5-6", images: true, thinking: true), .init(id: "claude-sonnet-4-5", thinking: true), .init(id: "plain")]
        try profile(.pi).save(draft, key: "k")
        let providers = try XCTUnwrap(json(".pi/agent/models.json")["providers"] as? [String: Any])
        let models = try XCTUnwrap((providers["aiusage-demo"] as? [String: Any])?["models"] as? [[String: Any]])
        XCTAssertEqual((models[0]["compat"] as? [String: Any])?["forceAdaptiveThinking"] as? Bool, true)
        XCTAssertNil(models[1]["compat"], "旧模型仍用预算写法")
        XCTAssertNil(models[2]["reasoning"])
        XCTAssertNil(models[2]["input"])
        let loaded = try profile(.pi)
        XCTAssertEqual(loaded.nodes.first?.models.first?.images, true)
        XCTAssertEqual(loaded.nodes.first?.models.first?.thinking, true)

        // OpenClaw 的配置检查很严，不写它不认识的键。
        try profile(.openClaw).save(draft, key: "k")
        XCTAssertFalse(read(".openclaw/openclaw.json").contains("forceAdaptiveThinking"))
    }

    func testAdaptiveThinkingRule() {
        for id in ["claude-opus-4-6", "claude-opus-4.7", "claude-sonnet-5", "anthropic/claude-sonnet-5-6", "claude-haiku-5-5", "claude-fable-5-2", "claude-opus-4-6-20260203"] {
            XCTAssertTrue(AgentProfile.needsAdaptiveThinking(id), id)
        }
        for id in ["claude-opus-4-5", "claude-opus-4-5-20251101", "claude-haiku-4-5", "claude-sonnet-4", "claude-3-5-sonnet-20241022", "gpt-6.2-sol", "opus"] {
            XCTAssertFalse(AgentProfile.needsAdaptiveThinking(id), id)
        }
    }

    // MARK: 账号

    func testAccountsAreReadWithoutSecrets() throws {
        let claims = Data(#"{"https://api.openai.com/profile":{"email":"me@example.com"}}"#.utf8).base64EncodedString()
        try write(#"{"openai-codex":{"type":"oauth","access":"h.\#(claims).s","refresh":"r"},"deepseek":{"type":"api_key","key":"sk"},"broken":{"type":"oauth"}}"#, ".pi/agent/auth.json")
        let pi = try profile(.pi).accounts(environment)
        XCTAssertEqual(pi.map(\.provider), ["deepseek", "openai-codex"])
        XCTAssertEqual(pi.map(\.kind), [.key, .login])
        XCTAssertEqual(pi[1].label, "me@example.com")
        XCTAssertFalse("\(pi)".contains("sk"))

        try write("{\"credential_pool\":{\"openrouter\":[{\"id\":\"b\",\"label\":\"work\",\"priority\":1},{\"id\":\"a\",\"label\":\"home\",\"priority\":0,\"last_status\":\"dead\"}],\"custom:x\":[{\"id\":\"c\"}]}}", ".hermes/auth.json")
        let hermes = try profile(.hermes).accounts(environment)
        XCTAssertEqual(hermes.map(\.label), ["home", "work"])
        XCTAssertEqual(hermes.map(\.isPreferred), [true, false])
        XCTAssertEqual(hermes.map(\.isBroken), [true, false])

        try write("{ auth: { profiles: { 'openai:a': { provider: 'openai', mode: 'oauth', email: 'a@x.y' }, 'openai:b': { provider: 'openai', mode: 'oauth' } }, order: { openai: ['openai:b'] } } }", ".openclaw/openclaw.json")
        let claw = try profile(.openClaw).accounts(environment)
        XCTAssertEqual(claw.map(\.key), ["openai:b", "openai:a"])
        XCTAssertEqual(claw.map(\.label), ["b", "a@x.y"])

        // 用命令排过的顺序存在库里，优先于配置文件。
        try FileManager.default.createDirectory(atPath: home + "/.openclaw/agents/main/agent", withIntermediateDirectories: true)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        task.arguments = [home + "/.openclaw/agents/main/agent/openclaw-agent.sqlite", """
        CREATE TABLE auth_profile_state (state_key TEXT NOT NULL PRIMARY KEY, state_json TEXT NOT NULL, updated_at INTEGER NOT NULL);
        INSERT INTO auth_profile_state VALUES ('primary', '{"version":1,"order":{"openai":["openai:a","openai:b"]}}', 1);
        """]
        try task.run()
        task.waitUntilExit()
        XCTAssertEqual(try profile(.openClaw).accounts(environment).map(\.key), ["openai:a", "openai:b"])
    }

    // MARK: Harness

    private func harness() throws -> HarnessProfile { try HarnessProfile(home: URL(fileURLWithPath: home + "/dsh"), name: "web") }

    func testHarnessGlobalRestoresTheSelectionWithItsEffort() throws {
        try write("""
        - id: llm-pi-ai
          config:
            providers:
              acme:
                displayName: Acme
                api: openai-completions
                baseURL: https://acme.example/v1
                apiKeyEnv: ACME_KEY
                models:
                  - id: acme-think
                    contextWindow: 262144
              openai:
                apiKeyEnv: OPENAI_API_KEY
        - id: agent-default-model
          config:
            provider: acme
            model: acme-think
            reasoningEffort: high
        """, "dsh/profiles/web/cordis.patch.yml")
        try write("version: 1\nrefs:\n  ACME_KEY: sk-acme\n", "dsh/.credentials.yaml")
        var loaded = try harness()
        let own = try XCTUnwrap(loaded.nodes.first)
        XCTAssertEqual([own.id, own.name], ["acme", "Acme"])
        XCTAssertFalse(own.isManaged)
        XCTAssertEqual(loaded.key(for: own), "sk-acme")
        XCTAssertEqual(loaded.builtInProviders, ["openai"])
        XCTAssertThrowsError(try loaded.save(own, key: "x", select: nil), "用户自己加的不改")
        XCTAssertThrowsError(try loaded.remove(own))

        func enable() throws {
            try harness().activateGlobal(name: "AIUsage", api: .chat, baseURL: "http://127.0.0.1:14405/v1", key: "client", model: .init(id: "LLM", contextWindow: 128_000))
        }
        try enable()
        try enable()
        loaded = try harness()
        XCTAssertTrue(loaded.usesGlobal)
        XCTAssertEqual(loaded.nodes.map(\.id), ["acme"])
        XCTAssertTrue(read("dsh/profiles/web/cordis.patch.yml").contains("contextWindow: 128000"))
        try loaded.deactivateGlobal()
        loaded = try harness()
        XCTAssertEqual([loaded.defaultProvider, loaded.defaultModel], ["acme", "acme-think"])
        XCTAssertTrue(read("dsh/profiles/web/cordis.patch.yml").contains("reasoningEffort: high"))
        XCTAssertFalse(read("dsh/.credentials.yaml").contains("client"))
        XCTAssertTrue(read("dsh/.credentials.yaml").contains("sk-acme"))
    }

    func testHarnessGlobalFromThePresetGoesBackToThePreset() throws {
        try harness().activateGlobal(name: "AIUsage", api: .responses, baseURL: "http://127.0.0.1:14405/v1", key: "client", model: .init(id: "LLM"))
        try harness().deactivateGlobal()
        XCTAssertNil(try harness().defaultProvider)
    }

    func testHarnessDetailsOnlyFillWhatIsMissing() throws {
        var draft = HarnessNode(name: "Demo", baseURL: "https://demo.example/v1", models: ["a"])
        try harness().save(draft, key: "k", select: nil)
        XCTAssertEqual(try harness().nodes, [draft])
        draft.details = ["a": .init(id: "a", contextWindow: 200_000, images: true)]
        XCTAssertTrue(try XCTUnwrap(harness().nodes.first).lacksDetails(of: draft))
        try harness().save(draft, key: "k", select: nil)
        XCTAssertFalse(try XCTUnwrap(harness().nodes.first).lacksDetails(of: draft))
        draft.details = ["a": .init(id: "a", contextWindow: 1)]
        try harness().save(draft, key: "k", select: nil)
        XCTAssertTrue(read("dsh/profiles/web/cordis.patch.yml").contains("contextWindow: 200000"), "已经写着的不改")
    }
}
