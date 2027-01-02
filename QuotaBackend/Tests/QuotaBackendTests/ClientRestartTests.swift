import XCTest
@testable import QuotaBackend

/// 改完配置后，谁还在用旧的。规则来自用真程序试出来的结果，见 ClientConfigHistory。
final class ClientRestartTests: XCTestCase {
    private var home: URL!
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("restart-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        suite = "restart-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: home)
        defaults.removePersistentDomain(forName: suite)
    }

    private func history() -> ClientConfigHistory {
        let history = ClientConfigHistory()
        history.start(defaults: defaults, environment: SessionEnvironment(homeDirectory: home.path, variables: [:]))
        return history
    }

    private func write(_ path: String, _ text: String) throws {
        let file = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func change(_ history: ClientConfigHistory, _ client: RestartClient, _ path: String, _ text: String) throws {
        history.begin(client)
        defer { history.end(client) }
        try write(path, text)
    }

    private let long = Date(timeIntervalSinceNow: -3600)

    func testCodexKeepsOldRouteUntilRestart() throws {
        try write(".codex/config.toml", "model = \"gpt-5\"\n[projects.\"/a\"]\ntrust_level = \"trusted\"\n")
        let history = history()
        XCTAssertEqual(.current, history.standing(.codex, startedAt: long), "没改过就没有旧的")
        try change(history, .codex, ".codex/config.toml", "model = \"gpt-5\"\nopenai_base_url = \"http://127.0.0.1:1/v1\"\n")
        XCTAssertEqual(.restart, history.standing(.codex, startedAt: long))
        XCTAssertEqual(.current, history.standing(.codex, startedAt: Date()), "改完之后才打开的已经是新的")
        XCTAssertNotNil(history.lastChange(.codex))
    }

    func testCodexIgnoresWhatNewSessionsReadThemselves() throws {
        try write(".codex/config.toml", "model = \"a\"\nopenai_base_url = \"http://127.0.0.1:1/v1\"\n")
        let history = history()
        try change(history, .codex, ".codex/config.toml", "# 说明\nmodel = \"b\"\nopenai_base_url = \"http://127.0.0.1:1/v1\"\n[mcp_servers.x]\ncommand = \"y\"\n")
        XCTAssertEqual(.current, history.standing(.codex, startedAt: long))
        XCTAssertNil(history.lastChange(.codex))
    }

    func testCodexCatalogContentCounts() throws {
        let catalog = home.appendingPathComponent(".codex/catalog.json").path
        try write(".codex/catalog.json", "one")
        try write(".codex/config.toml", "model_catalog_json = \"\(catalog)\"\n")
        let history = history()
        try change(history, .codex, ".codex/catalog.json", "two")
        XCTAssertEqual(.restart, history.standing(.codex, startedAt: long))
    }

    func testRefreshedTokenIsNotANewAccount() throws {
        func login(_ account: String, _ token: String) -> String {
            #"{"tokens":{"access_token":"\#(token)","refresh_token":"r-\#(token)","account_id":"\#(account)"},"email":"\#(account)@example.com"}"#
        }
        try write(".codex/auth.json", login("one", "t1"))
        let history = history()
        try change(history, .codex, ".codex/auth.json", login("one", "t2"))
        XCTAssertEqual(.current, history.standing(.codex, startedAt: long))
        try change(history, .codex, ".codex/auth.json", login("two", "t3"))
        XCTAssertEqual(.restart, history.standing(.codex, startedAt: long))
    }

    func testTurningItBackOffNeedsNoRestart() throws {
        try write(".codex/config.toml", "model = \"a\"\n")
        let history = history()
        try change(history, .codex, ".codex/config.toml", "openai_base_url = \"x\"\n")
        let between = Date()
        try change(history, .codex, ".codex/config.toml", "model = \"a\"\n")
        XCTAssertEqual(.current, history.standing(.codex, startedAt: long), "改回原样，一直开着的那个没受影响")
        XCTAssertEqual(.restart, history.standing(.codex, startedAt: between), "中间打开的读到的是已经撤掉的那份")
    }

    func testClaudeAppliesNewVariablesButKeepsRemovedOnes() throws {
        let plain = #"{"env":{"OTHER":"1"}}"#
        try write(".claude/settings.json", plain)
        let history = history()
        try change(history, .claude, ".claude/settings.json", #"{"env":{"OTHER":"1","ANTHROPIC_BASE_URL":"http://a","ANTHROPIC_AUTH_TOKEN":"k"}}"#)
        XCTAssertEqual(.current, history.standing(.claude, startedAt: long), "新增的变量会热更新")
        try change(history, .claude, ".claude/settings.json", #"{"env":{"OTHER":"1","ANTHROPIC_BASE_URL":"http://b","ANTHROPIC_AUTH_TOKEN":"k"}}"#)
        XCTAssertEqual(.current, history.standing(.claude, startedAt: long), "改掉的也会")
        try change(history, .claude, ".claude/settings.json", plain)
        XCTAssertEqual(.restart, history.standing(.claude, startedAt: long), "去掉的不会，请求还发往旧地址")
    }

    func testClaudeModelAndEffortNeedRestart() throws {
        try write(".claude/settings.json", #"{"model":"a"}"#)
        let history = history()
        try change(history, .claude, ".claude/settings.json", #"{"model":"b"}"#)
        XCTAssertEqual(.restart, history.standing(.claude, startedAt: long))
        try change(history, .claude, ".claude/settings.json", #"{"model":"a","permissions":{"allow":["x"]}}"#)
        XCTAssertEqual(.current, history.standing(.claude, startedAt: long))
        try change(history, .claude, ".claude/settings.json", #"{"model":"a","effortLevel":"high"}"#)
        XCTAssertEqual(.restart, history.standing(.claude, startedAt: long))
    }

    func testChangesMadeElsewhereAreNotOurs() throws {
        try write(".claude/settings.json", #"{"model":"a"}"#)
        let history = history()
        try change(history, .claude, ".claude/settings.json", #"{"model":"b"}"#)
        // 用户在 Claude Code 里用 /model 换了一个，随后我们改了无关的东西。
        try write(".claude/settings.json", #"{"model":"c"}"#)
        try change(history, .claude, ".claude/settings.json", #"{"model":"c","env":{"A":"1"}}"#)
        XCTAssertEqual(.current, history.standing(.claude, startedAt: Date()))
    }

    func testOpenCodeCommentsAndOrderDoNotCount() throws {
        try write(".config/opencode/opencode.jsonc", "{ // 注释\n \"model\": \"a\", \"provider\": {\"x\": {\"b\": 1, \"a\": 2}} }")
        let history = history()
        try change(history, .opencode, ".config/opencode/opencode.jsonc", "{\"provider\": {\"x\": {\"a\": 2, \"b\": 1}}, \"model\": \"a\"}")
        XCTAssertEqual(.current, history.standing(.opencode, startedAt: long))
        try change(history, .opencode, ".config/opencode/opencode.jsonc", "{\"provider\": {\"x\": {\"a\": 2, \"b\": 1}}, \"model\": \"b\"}")
        XCTAssertEqual(.restart, history.standing(.opencode, startedAt: long))
    }

    func testHermesOnlyWatchesModelSections() throws {
        try write(".hermes/config.yaml", "model:\n  default: a\n  provider: x\nui:\n  theme: dark\n")
        let history = history()
        try change(history, .hermes, ".hermes/config.yaml", "model:\n  default: a\n  provider: x\nui:\n  theme: light\n")
        XCTAssertEqual(.current, history.standing(.hermes, startedAt: long))
        try change(history, .hermes, ".hermes/config.yaml", "model:\n  default: b\n  provider: x\nui:\n  theme: light\n")
        XCTAssertEqual(.restart, history.standing(.hermes, startedAt: long))
    }

    /// 全局代理运行中换节点，只是窗口大小跟着变：已经走代理的不用重启，打开代理之前的照旧要重启。
    func testSwitchingBehindTheProxyIsNotAChange() throws {
        func config(_ provider: String, window: Int) -> String { "model:\n  default: m\n  provider: \(provider)\nproviders:\n  aiusage:\n    models:\n      m:\n        context_length: \(window)\n" }
        try write(".hermes/config.yaml", config("own", window: 1))
        let history = history()
        try change(history, .hermes, ".hermes/config.yaml", config("aiusage", window: 1))
        let turnedOn = try XCTUnwrap(history.lastChange(.hermes)), proxied = Date()
        let posted = expectation(forNotification: ClientConfigHistory.didChange, object: nil); posted.isInverted = true
        try history.quietly(.hermes) { try change(history, .hermes, ".hermes/config.yaml", config("aiusage", window: 2)) }
        wait(for: [posted], timeout: 0.2)
        XCTAssertEqual(history.lastChange(.hermes), turnedOn)
        XCTAssertEqual(history.standing(.hermes, startedAt: proxied), .current)
        XCTAssertEqual(history.standing(.hermes, startedAt: long), .restart)
        // 关掉代理是真的改动，走代理的那些要重启；更早打开的正好回到原样。
        try change(history, .hermes, ".hermes/config.yaml", config("own", window: 1))
        XCTAssertEqual(history.standing(.hermes, startedAt: proxied), .restart)
        XCTAssertEqual(history.standing(.hermes, startedAt: long), .current)
        // 没写成也不能卡在「改到一半」。
        struct Broken: Error {}
        XCTAssertThrowsError(try history.quietly(.hermes) { throw Broken() })
        try change(history, .hermes, ".hermes/config.yaml", config("aiusage", window: 3))
        XCTAssertEqual(history.standing(.hermes, startedAt: long), .restart)
    }

    func testHermesLoginOrder() throws {
        func pool(_ first: String, _ token: String) -> String {
            #"{"credential_pool":{"openai-codex":[{"id":"a","priority":\#(first == "a" ? 0 : 1),"access_token":"\#(token)"},{"id":"b","priority":\#(first == "a" ? 1 : 0)}]}}"#
        }
        try write(".hermes/auth.json", pool("a", "t1"))
        let history = history()
        try change(history, .hermes, ".hermes/auth.json", pool("a", "t2"))
        XCTAssertNil(history.lastChange(.hermes), "令牌刷新不算")
        try change(history, .hermes, ".hermes/auth.json", pool("b", "t2"))
        XCTAssertEqual(history.standing(.hermes, startedAt: long), .restart)
    }

    func testClaudeDefaultModelVariableNeedsRestart() throws {
        try write(".claude/settings.json", #"{"env":{"ANTHROPIC_MODEL":"a","ANTHROPIC_BASE_URL":"http://a"}}"#)
        let history = history()
        try change(history, .claude, ".claude/settings.json", #"{"env":{"ANTHROPIC_MODEL":"a","ANTHROPIC_BASE_URL":"http://b","ANTHROPIC_DEFAULT_OPUS_MODEL":"x"}}"#)
        XCTAssertEqual(history.standing(.claude, startedAt: long), .current, "地址和各档模型马上生效")
        try change(history, .claude, ".claude/settings.json", #"{"env":{"ANTHROPIC_MODEL":"b","ANTHROPIC_BASE_URL":"http://b"}}"#)
        XCTAssertEqual(history.standing(.claude, startedAt: long), .restart, "/clear 之后也还是旧模型")
    }

    func testOpenCode2ReloadsByItself() throws {
        try write(".config/opencode/opencode.json", #"{"model":"x/a"}"#)
        try write(".local/share/opencode/auth.json", #"{"x":{"type":"api","key":"1"}}"#)
        let history = history()
        try change(history, .opencode, ".local/share/opencode/auth.json", #"{"x":{"type":"api","key":"2"}}"#)
        XCTAssertEqual(history.standing(.opencode, startedAt: long, reloads: true), .current)
        XCTAssertEqual(history.standing(.opencode, startedAt: long), .restart)
        try change(history, .opencode, ".config/opencode/opencode.json", #"{"model":"y/b"}"#)
        XCTAssertEqual(history.standing(.opencode, startedAt: long, reloads: true), .newSession)
        XCTAssertEqual(history.standing(.opencode, startedAt: long), .restart)
    }

    func testHarnessSelectionNeedsNewConversation() throws {
        func patch(_ provider: String, _ url: String) -> String {
            "- id: llm-pi-ai\n  config:\n    providers:\n      n:\n        baseURL: \(url)\n- config:\n    model: \"m\"\n    provider: \(provider)\n  id: \"agent-default-model\"\n"
        }
        try write(".dsh/profiles/web/cordis.patch.yml", patch("n", "http://a"))
        let history = history()
        try change(history, .harness, ".dsh/profiles/web/cordis.patch.yml", patch("n", "http://b"))
        XCTAssertNotNil(history.lastChange(.harness))
        XCTAssertEqual(history.standing(.harness, startedAt: long), .current, "地址改了，开着的对话也跟着换")
        try change(history, .harness, ".dsh/.credentials.yaml", "version: 1\n")
        XCTAssertEqual(history.standing(.harness, startedAt: long), .current)
        try change(history, .harness, ".dsh/profiles/web/cordis.patch.yml", patch("other", "http://b"))
        XCTAssertEqual(history.standing(.harness, startedAt: long), .newSession)
    }

    func testOpenClawFollowsItsConfig() throws {
        try write(".openclaw/openclaw.json", "{ agents: { defaults: { model: 'a/x' } } }")
        let history = history()
        try change(history, .openclaw, ".openclaw/openclaw.json", "{ agents: { defaults: { model: 'b/y' } } }")
        XCTAssertNotNil(history.lastChange(.openclaw))
        XCTAssertEqual(history.standing(.openclaw, startedAt: long), .current)
    }

    func testNestedChangesCountOnceAndSurviveRelaunch() throws {
        try write(".pi/agent/settings.json", #"{"defaultModel":"a"}"#)
        let first = history()
        first.begin(.pi)
        try change(first, .pi, ".pi/agent/settings.json", #"{"defaultModel":"b"}"#)
        XCTAssertNil(first.lastChange(.pi), "外层还没结束")
        first.end(.pi)
        XCTAssertEqual(.newSession, first.standing(.pi, startedAt: long))
        XCTAssertEqual(.newSession, history().standing(.pi, startedAt: long), "AIUsage 重新打开后还记得")
    }

    func testStoresNoSecrets() throws {
        let history = history()
        try change(history, .claude, ".claude/settings.json", #"{"env":{"ANTHROPIC_AUTH_TOKEN":"sk-very-secret"}}"#)
        let stored = String(decoding: try XCTUnwrap(defaults.data(forKey: "clientConfigHistory")), as: UTF8.self)
        XCTAssertFalse(stored.contains("secret"))
    }

    func testDoesNothingBeforeStart() throws {
        let history = ClientConfigHistory()
        history.begin(.codex); history.end(.codex)
        XCTAssertNil(history.lastChange(.codex))
        XCTAssertEqual(.current, history.standing(.codex, startedAt: long))
    }

    // MARK: 进程

    private func found(_ items: [(pid: pid_t, parent: pid_t, tty: Bool, path: String, arguments: [String], environment: [String: String])], own: pid_t = 1000) -> [ClientProcess] {
        let launches = Dictionary(uniqueKeysWithValues: items.map { ($0.pid, ClientProcesses.Launch(path: $0.path, arguments: $0.arguments, environment: $0.environment)) })
        return ClientProcesses.list(items.map { .init(pid: $0.pid, parent: $0.parent, user: 501, started: long, hasTerminal: $0.tty) },
                                    home: "/Users/me", own: own, user: 501) { launches[$0] }
    }

    func testRecognizesClients() {
        let list = found([
            (10, 1, false, "/Applications/Ghostty.app/Contents/MacOS/ghostty", [], [:]),
            (11, 10, true, "/Users/me/.local/bin/claude", ["claude"], ["HOME": "/Users/me"]),
            (12, 10, true, "/Users/me/.local/share/claude/versions/2.1.100", ["claude", "-c"], [:]),
            (13, 10, true, "/opt/homebrew/bin/node", ["pi"], [:]),
            (14, 10, true, "/opt/homebrew/bin/node", ["node", "/opt/homebrew/lib/node_modules/@google/gemini-cli/bundle/gemini.js"], [:]),
            (15, 10, true, "/opt/homebrew/bin/node", ["node", "server.js"], [:]),
            (16, 10, true, "/Users/me/.hermes/venv/bin/python3", ["python3", "/Users/me/.local/bin/hermes", "chat"], [:]),
            (17, 1, false, "/Users/me/.hermes/venv/bin/python3", ["python3", "-m", "hermes_cli.main", "gateway", "run"], [:]),
            (18, 10, true, "/x/node_modules/.bin/.opencode", ["opencode"], [:]),
            (19, 10, true, "/Applications/Claude.app/Contents/MacOS/Claude", ["Claude"], [:]),
        ])
        XCTAssertEqual(list.map(\.pid), [11, 12, 13, 14, 16, 18])
        XCTAssertEqual(list.map(\.client), [.claude, .claude, .pi, .gemini, .hermes, .opencode])
        XCTAssertEqual(list.first?.ancestors, [10])
    }

    /// 路径都取自真实安装：npm 包里的程序在 Mac 上也叫 .exe。
    func testRecognizesPackageInstalls() {
        let list = found([
            (30, 1, false, "/Applications/iTerm.app/Contents/MacOS/iTerm2", [], [:]),
            (31, 30, true, "/opt/homebrew/lib/node_modules/opencode-ai/bin/opencode.exe", ["opencode"], [:]),
            (32, 30, true, "/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/bin/claude.exe", ["claude"], [:]),
            (33, 30, true, "/opt/homebrew/bin/node", ["node", "/opt/homebrew/bin/dsh", "web"], [:]),
            (34, 1, false, "/opt/homebrew/bin/node", ["node", "/opt/homebrew/lib/node_modules/openclaw/dist/index.js", "gateway"], [:]),
            (35, 30, true, "/opt/homebrew/bin/node", ["node", "/opt/homebrew/bin/openclaw", "gateway", "run"], [:]),
            (36, 30, true, "/opt/homebrew/bin/node", ["node", "/opt/homebrew/bin/dsh"], ["DSH_HOME": "/Users/me/other"]),
            (37, 1, false, "/Applications/OpenCode.app/Contents/Resources/opencode-cli", ["opencode-cli", "serve"], [:]),
        ])
        XCTAssertEqual(list.map(\.client), [.opencode, .claude, .harness, .openclaw, .openclaw, .opencode])
        XCTAssertEqual(list.map(\.pid), [31, 32, 33, 34, 35, 37])
    }

    func testOnlyOpenCodeCanReload() {
        let launch = ClientProcesses.Launch(path: "/x/opencode", arguments: [], environment: [:])
        let row = ClientProcesses.Row(pid: 5, parent: 1, user: 501, started: long, hasTerminal: true)
        XCTAssertEqual(ClientProcesses.list([row], home: "/Users/me", own: 1, user: 501, isReloading: { $0 == "/x/opencode" }) { _ in launch }.first?.reloads, true)
    }

    func testSkipsChildrenOwnCommandsAndSeparateConfigs() {
        let codex = "/x/bin/codex"
        let list = found([
            (20, 5, true, codex, ["codex"], [:]),
            (21, 20, true, codex, ["codex", "app-server"], [:]),
            (22, 1000, false, codex, ["codex", "login"], [:]),
            (23, 5, true, codex, ["codex"], ["CODEX_HOME": "/Users/me/.config/aiusage/codex-home/n"]),
            (24, 5, true, codex, ["codex"], ["CODEX_HOME": "/Users/me/.codex/"]),
            (25, 5, true, "/x/claude", ["claude", "--settings", "/a.json"], [:]),
            (26, 5, true, "/x/claude", ["claude"], ["CLAUDE_CONFIG_DIR": "/Users/me/.claude-work"]),
            (27, 5, true, "/x/opencode", ["opencode"], ["OPENCODE_CONFIG": "/a.json", "OPENCODE_CONFIG_CONTENT": ""]),
            (28, 5, true, codex, ["codex"], ["HOME": "/private/tmp/box"]),
        ])
        XCTAssertEqual(list.map(\.pid), [20, 24])
    }

    func testReadsRealProcesses() throws {
        // 用系统自带的程序冒充一个 codex：认路径、读参数和环境都走真的系统调用。
        let program = home.appendingPathComponent("codex")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: program)
        let process = Process()
        process.executableURL = program
        process.arguments = ["30"]
        let before = Date()
        try process.run()
        defer { process.terminate() }
        let mine = ClientProcesses.running(own: 0).first { $0.pid == process.processIdentifier }
        let client = try XCTUnwrap(mine)
        XCTAssertEqual(client.client, .codex)
        XCTAssertTrue(client.ancestors.contains(getpid()))
        XCTAssertLessThan(abs(client.started.timeIntervalSince(before)), 5)
        XCTAssertFalse(ClientProcesses.running().contains { $0.pid == process.processIdentifier }, "自己拉起的不算")
    }
}
