import XCTest
@testable import AgentTools
import QuotaBackend

/// 用 API Key 的来源一律归到节点，一个来源只出现一次；客户端配置里没写的模型可以补进去。
final class AgentKeySourceTests: XCTestCase {
    private var home = ""
    private var environment: SessionEnvironment { SessionEnvironment(homeDirectory: home, variables: [:]) }

    override func setUpWithError() throws {
        home = NSTemporaryDirectory() + "agent-keys-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: home) }

    private func write(_ text: String, _ path: String) throws {
        let url = URL(fileURLWithPath: home + "/" + path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ path: String) -> String { (try? String(contentsOfFile: home + "/" + path, encoding: .utf8)) ?? "" }
    private func profile(_ client: AgentClient) throws -> AgentProfile { try AgentProfile(client, environment: environment) }
    private func keyNodes(_ client: AgentClient) throws -> [AgentNode] {
        let profile = try profile(client)
        return profile.keyNodes(profile.accounts(environment))
    }

    private let keys = #"{"openai":{"type":"api_key","key":"sk-openai"},"cpa":{"type":"api_key","key":"sk-cpa"},"anthropic":{"type":"oauth","access":"a","refresh":"r"}}"#

    /// 用户遇到的样子：CPA 的地址在 models.json，密钥在 auth.json，另存了一把 OpenAI 的 Key。
    func testPiEndpointAndItsStoredKeyAreOneNode() throws {
        try write(#"{"providers":{"cpa":{"name":"CPA","baseUrl":"http://10.0.0.2:14420/v1","api":"openai-responses","models":[{"id":"gpt-6.1-sol"}]}}}"#, ".pi/agent/models.json")
        try write(keys, ".pi/agent/auth.json")
        let pi = try profile(.pi), cpa = try XCTUnwrap(pi.nodes.first)
        XCTAssertEqual(pi.nodes.map(\.id), ["cpa"])
        XCTAssertEqual(pi.key(for: cpa), "sk-cpa", "密钥在凭据文件里，全局代理也要取得到")
        let extra = try keyNodes(.pi)
        XCTAssertEqual(extra.map(\.id), ["openai"], "CPA 已经是节点，不再出现一次；登录的账号不算节点")
        XCTAssertEqual(extra.first?.api, .responses)
        XCTAssertEqual(extra.first?.baseURL, "https://api.openai.com/v1")
        XCTAssertEqual(pi.key(for: extra[0]), "sk-openai")
        XCTAssertFalse(pi.canAddModels(to: extra[0]))
        XCTAssertTrue(pi.canAddModels(to: cpa))
    }

    func testPiKeysThatNeedAShellAreNotGuessed() throws {
        try write(#"{"openai":{"type":"api_key","key":"$MY_KEY"},"groq":{"type":"api_key","key":"!op read x"},"deepseek":{"type":"api_key","key":"a$$b"}}"#, ".pi/agent/auth.json")
        let pi = try profile(.pi)
        XCTAssertEqual(try keyNodes(.pi).map { pi.key(for: $0) }, ["a$b", nil, nil])
    }

    /// 只写了地址、没写模型：Pi 里一个模型都没有，要能从接口选一个补进去。
    func testModelIsAddedWithoutTouchingTheRest() throws {
        try write("""
        {
          "providers": {
            "cpa": { "baseUrl": "http://10.0.0.2:14420/v1", "api": "openai-completions", "headers": { "X-Team": "a" } }
          },
          "theme": "keep"
        }
        """, ".pi/agent/models.json")
        try write(keys, ".pi/agent/auth.json")
        let found = try keyNodes(.pi)
        XCTAssertEqual(found.map(\.id), ["cpa", "openai"])
        XCTAssertEqual(found[0].baseURL, "http://10.0.0.2:14420/v1")
        try profile(.pi).add(.init(id: "claude-opus-5-6", contextWindow: 200_000), to: found[0])
        var pi = try profile(.pi)
        XCTAssertEqual(pi.nodes.first?.models.map(\.id), ["claude-opus-5-6"])
        XCTAssertEqual(try keyNodes(.pi).map(\.id), ["openai"])
        let text = read(".pi/agent/models.json")
        XCTAssertTrue(text.contains("X-Team") && text.contains("\"theme\": \"keep\"") && !text.contains("sk-cpa"))
        try pi.add(.init(id: "claude-opus-5-6"), to: pi.nodes[0])
        XCTAssertEqual(read(".pi/agent/models.json"), text, "已经有的不重复写")
        try pi.select(pi.nodes[0], model: "claude-opus-5-6")
        pi = try profile(.pi)
        XCTAssertEqual([pi.defaultProvider, pi.defaultModel], ["cpa", "claude-opus-5-6"])
        XCTAssertThrowsError(try pi.add(.init(id: "a b"), to: pi.nodes[0]))
    }

    /// 给官方提供商只换了地址：模型还是官方那些，新加的模型要自己写明协议。
    func testOverriddenOfficialProviderKeepsItsAddress() throws {
        try write(#"{"providers":{"openai":{"baseUrl":"http://10.0.0.2:14420/v1"},"google":{"baseUrl":"http://10.0.0.3"}}}"#, ".pi/agent/models.json")
        try write(keys, ".pi/agent/auth.json")
        let found = try keyNodes(.pi)
        XCTAssertEqual(found.map(\.id), ["cpa", "openai"], "没有密钥的覆盖项不算一条线路")
        XCTAssertNil(found[0].api)
        XCTAssertEqual(found[1].baseURL, "http://10.0.0.2:14420/v1")
        try profile(.pi).add(.init(id: "my-model"), to: found[1])
        XCTAssertTrue(read(".pi/agent/models.json").contains("\"api\": \"openai-responses\""))
        // 补过模型之后仍是同一个来源：官方的模型还在，不能变成只有一个模型的独立节点。
        XCTAssertEqual(try profile(.pi).nodes, [])
        let after = try keyNodes(.pi)[1]
        XCTAssertEqual(after.models.map(\.id), ["my-model"])
        XCTAssertEqual(after.api, .responses)
        try profile(.pi).add(.init(id: "second"), to: after)
        XCTAssertEqual(try keyNodes(.pi)[1].models.map(\.id), ["my-model", "second"])
    }

    func testProviderInUseIsAlwaysListed() throws {
        try write(#"{"defaultProvider":"groq","defaultModel":"x"}"#, ".pi/agent/settings.json")
        XCTAssertEqual(try keyNodes(.pi).map(\.id), ["groq"], "密钥来自环境变量时也要看得见正在用谁")
        try write(#"{"defaultProvider":"anthropic","defaultModel":"x"}"#, ".pi/agent/settings.json")
        try write(keys, ".pi/agent/auth.json")
        XCTAssertEqual(try keyNodes(.pi).map(\.id), ["cpa", "openai"], "正在用登录的账号")
    }

    func testHermesKeysComeFromThePoolAndItsOwnEnvironment() throws {
        try write("""
        providers:
          team:
            base_url: https://team.example/v1
            key_env: TEAM_KEY
            models:
              a: {}
        model:
          provider: team
          default: a
        """, ".hermes/config.yaml")
        try write("# keys\nexport TEAM_KEY=\"sk-team\" # work\nOPENAI_API_KEY=sk-env # note\nEMPTY=\n", ".hermes/.env")
        try write(#"{"credential_pool":{"copilot":[{"id":"g","auth_type":"api_key","source":"gh_cli"}],"openai-api":[{"id":"e","auth_type":"api_key","source":"env:OPENAI_API_KEY"}],"openrouter":[{"id":"2","auth_type":"api_key","priority":1,"access_token":"sk-second"},{"id":"1","auth_type":"api_key","priority":0,"access_token":"sk-first","base_url":"https://openrouter.ai/api/v1"}],"custom:team":[{"id":"c"}]}}"#, ".hermes/auth.json")
        let hermes = try profile(.hermes)
        XCTAssertEqual(hermes.key(for: hermes.nodes[0]), "sk-team")
        XCTAssertEqual(hermes.accounts(environment).filter { $0.kind == .login }.map(\.provider), ["copilot"], "GitHub 的令牌是账号")
        let found = try keyNodes(.hermes)
        XCTAssertEqual(found.map(\.id), ["openai-api", "openrouter"])
        XCTAssertEqual(found.map { hermes.key(for: $0) }, ["sk-env", "sk-first"])
        try hermes.add(.init(id: "b", contextWindow: 1000), to: hermes.nodes[0])
        XCTAssertEqual(try profile(.hermes).nodes[0].models.map(\.id), ["a", "b"])
    }

    func testHermesInlineEndpointTakesAnyModel() throws {
        try write("model:\n  default: gpt-6.1-sol\n  provider: custom\n  base_url: http://10.0.0.2:14420/v1\n  api_key: sk-inline\n", ".hermes/config.yaml")
        let hermes = try profile(.hermes), node = try XCTUnwrap(hermes.nodes.first)
        XCTAssertFalse(hermes.canAddModels(to: node))
        XCTAssertEqual(try keyNodes(.hermes), [])
        try hermes.select(node, model: "claude-opus-5-6")
        let after = try profile(.hermes)
        XCTAssertEqual(after.nodes.first?.models.map(\.id), ["claude-opus-5-6"])
        XCTAssertEqual(after.key(for: node), "sk-inline")
    }

    /// 关掉正在用的来源：回到之前的选择；没有「之前」时什么都不能丢。
    func testTurningOffNeverDropsTheUsersOwnEndpoint() throws {
        let config = "model:\n  default: gpt-6.1-sol\n  provider: custom\n  base_url: http://10.0.0.2:14420/v1\n  api_key: sk-inline\n"
        try write(config, ".hermes/config.yaml")
        XCTAssertFalse(try profile(.hermes).canRestore)
        try profile(.hermes).clearSelection()
        XCTAssertEqual(read(".hermes/config.yaml"), config)

        try write(#"{"defaultProvider":"openai","defaultModel":"gpt-6.1-sol"}"#, ".pi/agent/settings.json")
        try write(keys, ".pi/agent/auth.json")
        try write(#"{"providers":{"cpa":{"baseUrl":"http://10.0.0.2:14420/v1","api":"openai-responses","models":[{"id":"a"},{"id":"b"}]}}}"#, ".pi/agent/models.json")
        for model in ["a", "b"] { let pi = try profile(.pi); try pi.select(pi.nodes[0], model: model) }
        try profile(.pi).activateGlobal(name: "AIUsage", api: .responses, baseURL: "http://127.0.0.1:14406/v1", key: "k", model: .init(id: "LLM"))
        try profile(.pi).deactivateGlobal()
        XCTAssertEqual(try profile(.pi).defaultModel, "b")
        XCTAssertTrue(try profile(.pi).canRestore, "开关一次全局代理，不忘记更早的选择")
        try profile(.pi).clearSelection()
        let pi = try profile(.pi)
        XCTAssertEqual([pi.defaultProvider, pi.defaultModel], ["openai", "gpt-6.1-sol"], "中间换过模型，也回到换节点之前")
        XCTAssertFalse(pi.canRestore, "已经是之前的选择，没有可以恢复的")
    }

    func testOpenClawKeysAndEndpointsAreNotListedTwice() throws {
        try write("{ auth: { profiles: { 'cpa:default': { provider: 'cpa', mode: 'api_key' }, 'openai:key': { provider: 'openai', mode: 'api_key' }, 'openai:me': { provider: 'openai', mode: 'oauth', email: 'a@x.y' } } }, models: { providers: { cpa: { baseUrl: 'http://10.0.0.2:14420/v1', api: 'openai-responses', models: [{ id: 'a' }] } } } }", ".openclaw/openclaw.json")
        let claw = try profile(.openClaw)
        XCTAssertEqual(claw.nodes.map(\.id), ["cpa"])
        XCTAssertEqual(try keyNodes(.openClaw).map(\.id), ["openai"])
        try claw.add(.init(id: "b"), to: claw.nodes[0])
        XCTAssertEqual(try profile(.openClaw).nodes[0].models.map(\.id), ["a", "b"])
    }

    func testHarnessModelIsAddedToAnEndpointTheUserMade() throws {
        try write("""
        - id: llm-pi-ai
          config:
            providers:
              acme:
                api: openai-completions
                baseURL: https://acme.example/v1
                apiKeyEnv: ACME_KEY
                models:
                  - id: one
              openai:
                apiKeyEnv: OPENAI_API_KEY
        """, "dsh/profiles/web/cordis.patch.yml")
        try write("version: 1\nrefs:\n  ACME_KEY: sk-acme\n  OPENAI_API_KEY: sk-openai\n", "dsh/.credentials.yaml")
        func harness() throws -> HarnessProfile { try HarnessProfile(home: URL(fileURLWithPath: home + "/dsh"), name: "web") }
        let loaded = try harness()
        XCTAssertEqual(loaded.key(forBuiltIn: "openai"), "sk-openai")
        XCTAssertNil(loaded.key(forBuiltIn: "none"))
        try loaded.add(.init(id: "two", contextWindow: 1000), to: loaded.nodes[0])
        let after = try harness()
        XCTAssertEqual(after.nodes[0].models, ["one", "two"])
        XCTAssertEqual(after.builtInProviders, ["openai"])
        XCTAssertEqual(after.key(for: after.nodes[0]), "sk-acme")
        try after.select(after.nodes[0], model: "two")
        XCTAssertEqual(try harness().defaultModel, "two")
    }
}
