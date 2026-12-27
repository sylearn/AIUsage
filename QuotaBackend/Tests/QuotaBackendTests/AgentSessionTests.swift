import SQLite3
import XCTest
@testable import QuotaBackend

/// Pi / OpenClaw / Hermes 的会话与账本。样本按三家正式版（1.12.0、2026.12.21、1.1.1）实际写出的记录精简而来。
final class AgentSessionTests: XCTestCase {
    private var home: String!
    private let zone = TimeZone(identifier: "Asia/Seoul")!
    private var environment: SessionEnvironment { SessionEnvironment(homeDirectory: home, variables: [:]) }

    override func setUpWithError() throws {
        home = NSTemporaryDirectory() + "agent-session-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: home + "/work", withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: home) }

    private func ledger(_ tool: SessionTool) -> AgentUsageLedger { AgentUsageLedger(tool, homeDirectory: home, environment: [:], timeZone: zone) }

    // MARK: 记录

    private func entry(_ id: String, _ parent: String?, _ time: String, _ message: String, extra: String = "") -> String {
        "{\"type\":\"message\",\"id\":\"\(id)\",\"parentId\":\(parent.map { "\"\($0)\"" } ?? "null"),\"timestamp\":\"\(time)\"\(extra),\"message\":\(message)}"
    }
    private func user(_ text: String) -> String { "{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"\(text)\"}]}" }
    private func assistant(_ content: String, cost: Double = 0.5, stop: String = "stop", api: String = "openai-completions", provider: String = "openai") -> String {
        "{\"role\":\"assistant\",\"content\":[\(content)],\"api\":\"\(api)\",\"provider\":\"\(provider)\",\"model\":\"gpt-5.5\",\"usage\":{\"input\":100,\"output\":20,\"cacheRead\":50,\"cacheWrite\":0,\"totalTokens\":170,\"cost\":{\"total\":\(cost)}},\"stopReason\":\"\(stop)\"}"
    }
    private func call(_ id: String, _ name: String, _ arguments: String) -> String { "{\"type\":\"toolCall\",\"id\":\"\(id)\",\"name\":\"\(name)\",\"arguments\":\(arguments)}" }
    private func result(_ id: String, _ text: String, error: Bool = false, extra: String = "") -> String {
        "{\"role\":\"toolResult\",\"toolCallId\":\"\(id)\",\"toolName\":\"x\",\"content\":[{\"type\":\"text\",\"text\":\"\(text)\"}],\"isError\":\(error),\"durationMs\":40\(extra)}"
    }
    private func header(_ id: String, _ time: String = "2026-12-20T01:00:00.000Z", extra: String = "") -> String {
        "{\"type\":\"session\",\"version\":3,\"id\":\"\(id)\",\"timestamp\":\"\(time)\",\"cwd\":\"\(home!)/work\"\(extra)}"
    }

    @discardableResult
    private func writePi(_ id: String, _ lines: [String], partial: String = "") throws -> String {
        let path = home + "/.pi/agent/sessions/--work--/2026_\(id).jsonl"
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n" + partial).write(toFile: path, atomically: false, encoding: .utf8)
        return path
    }

    private var conversation: [String] {
        [header("s1"),
         entry("u1", nil, "2026-12-20T01:00:01.000Z", user("Fix the parser")),
         entry("a1", "u1", "2026-12-20T01:00:02.000Z", assistant(call("c1", "bash", "{\"command\":\"make\"}"), stop: "toolUse")),
         entry("r1", "a1", "2026-12-20T01:00:03.000Z", result("c1", "boom\\n\\nCommand exited with code 2", error: true)),
         entry("a2", "r1", "2026-12-20T01:00:04.000Z", assistant("{\"type\":\"text\",\"text\":\"Old answer\"}")),
         // 回到第一句重新提问，之前的回答成了旁支。
         entry("u2", nil, "2026-12-20T16:00:05.000Z", user("<skill name=\\\"tidy\\\" location=\\\"/x\\\">long</skill>\\n\\nnow")),
         entry("a3", "u2", "2026-12-20T16:00:06.000Z", assistant("{\"type\":\"text\",\"text\":\"New answer\"}"))]
    }

    // MARK: Pi

    func testPiListsReadsAndFollowsTheActiveBranch() throws {
        try writePi("s1", conversation)
        let catalog = SessionCatalog(environment: environment)
        let session = try XCTUnwrap(catalog.scan().first)
        XCTAssertEqual(session.tool, .pi)
        XCTAssertEqual(session.title, "Fix the parser")
        XCTAssertEqual(session.promptCount, 2)
        XCTAssertEqual(session.tokens, 510)
        XCTAssertNil(session.resumeBlocker)
        XCTAssertEqual(try SessionResumePlan.make(for: session).arguments, ["pi", "--session", "s1"])
        let items = try catalog.transcript(for: session).items.map(\.entry)
        XCTAssertEqual(items, [.prompt("/skill:tidy now"), .reply("New answer")])
    }

    func testPiFailureNoteAndNestedCalls() throws {
        let nested = ",\"nestedCalls\":{\"calls\":[{\"id\":\"n1\",\"name\":\"mcp__docs__search\",\"arguments\":{\"q\":\"x\"},\"status\":\"ok\",\"durationMs\":7},{\"id\":\"n2\",\"name\":\"mcp__docs__read\",\"status\":\"error\",\"error\":\"denied\"}],\"complete\":true}"
        try writePi("s2", Array(conversation.prefix(4)) + [
            entry("a9", "r1", "2026-12-20T01:00:05.000Z", assistant(call("c2", "codemode", "{\"code\":\"await api()\"}"), stop: "toolUse")),
            entry("r9", "a9", "2026-12-20T01:00:06.000Z", result("c2", "done", extra: nested))])
        let catalog = SessionCatalog(environment: environment)
        let transcript = try catalog.transcript(for: XCTUnwrap(catalog.scan().first))
        XCTAssertEqual(transcript.stats, TranscriptStats(prompts: 1, toolCalls: 4, failures: 2, filesChanged: 0))
        guard case .steps(let steps) = transcript.items[1].entry else { return XCTFail() }
        XCTAssertEqual(steps[0].failureNote, "boom")
        XCTAssertEqual(steps.map(\.kind), [.command, .command, .mcp, .mcp])
        let calls = ledger(.pi).refresh().callDays()["2026-12-20"]?.entries ?? []
        XCTAssertEqual(Set(calls.filter { $0.kind == .mcp }.map(\.name)), ["docs/search", "docs/read"])
        XCTAssertEqual(calls.first { $0.name == "docs/read" }?.successCount, 0)
        XCTAssertEqual(calls.first { $0.name == "bash" }?.avgDurationMs, 40)
    }

    func testPiContinuesFromWhereItStoppedAndMarksWork() throws {
        let path = try writePi("s1", Array(conversation.prefix(2)), partial: "{\"type\":\"mess")
        let source = PiSessionSource(environment: environment)
        XCTAssertEqual(source.scan().first?.promptCount, 1)
        XCTAssertEqual(source.scan().first?.activity, .working)
        XCTAssertNil(source.scan(now: Date().addingTimeInterval(3600)).first?.activity)
        let handle = try XCTUnwrap(FileHandle(forWritingAtPath: path))
        try handle.seek(toOffset: handle.seekToEndOfFile() - 13)
        handle.write(Data((conversation[2...].joined(separator: "\n") + "\n").utf8))
        try handle.close()
        XCTAssertEqual(source.scan().first?.promptCount, 2)
        XCTAssertNil(source.scan().first?.activity)
    }

    func testPiLedgerSplitsDaysAndIgnoresCopiedHistory() throws {
        try writePi("s1", conversation)
        // 分叉会带上原会话的全部记录，只有新增的那句属于它。
        let fork = [header("s3", "2026-12-21T01:00:00.000Z", extra: ",\"parentSession\":\"/x.jsonl\"")] + conversation.dropFirst()
            + [entry("u8", "a3", "2026-12-21T01:00:05.000Z", user("more")), entry("a8", "u8", "2026-12-21T01:00:06.000Z", assistant("{\"type\":\"text\",\"text\":\"ok\"}", cost: 0))]
        try writePi("s3", fork)
        let store = ledger(.pi)
        var days = store.refresh().usageDays(prices: .init())
        XCTAssertEqual(days["2026-12-20"]?.totalTokens, 340)
        XCTAssertEqual(days["2026-12-20"]?.estimatedCostUsd, 1)
        // UTC 16:00 已经是首尔的第二天；分叉里的那句没有价格，按价目表算。
        XCTAssertEqual(days["2026-12-21"]?.totalTokens, 340)
        XCTAssertEqual(days["2026-12-21"]?.models["gpt-5.5"]?.unpricedRequests, 1)
        XCTAssertEqual(HarnessPriceBook.routes(in: store), [.init(provider: "openai", model: "gpt-5.5")])
        var prices = HarnessPriceBook()
        prices.record(.init(input: 1_000_000, output: 0, cacheRead: 0, cacheWrite: 0), for: .init(provider: "openai", model: "gpt-5.5"))
        XCTAssertEqual(store.refresh().usageDays(prices: prices)["2026-12-21"]?.estimatedCostUsd, 100.5, "有金额的用金额，没有的才估算")
        // 会话删掉以后，记下的还在。
        try FileManager.default.removeItem(atPath: home + "/.pi")
        days = ledger(.pi).refresh().usageDays(prices: .init())
        XCTAssertEqual(days.values.reduce(0) { $0 + $1.totalTokens }, 680)
    }

    // MARK: OpenClaw

    private func openClaw(_ body: (OpaquePointer?) throws -> Void) throws {
        let directory = home + "/.openclaw/agents/main/agent"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(directory + "/openclaw-agent.sqlite", &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        run(db, """
        CREATE TABLE IF NOT EXISTS session_nodes (session_key TEXT PRIMARY KEY, current_session_id TEXT, entry_json TEXT, updated_at INTEGER, created_via TEXT,
          label TEXT, display_name TEXT, pinned_at INTEGER, archived_at INTEGER, last_activity_at INTEGER);
        CREATE TABLE IF NOT EXISTS session_windows (session_id TEXT PRIMARY KEY, session_key TEXT);
        CREATE TABLE IF NOT EXISTS transcript_events (session_id TEXT, seq INTEGER, event_json TEXT, event_zstd BLOB, navigation_type TEXT, PRIMARY KEY (session_id, seq));
        CREATE TABLE IF NOT EXISTS transcript_event_identities (session_id TEXT, event_id TEXT, seq INTEGER, parent_id TEXT);
        CREATE TABLE IF NOT EXISTS session_transcript_cold_archives (session_id TEXT PRIMARY KEY, archive_name TEXT, archive_blob BLOB);
        """)
        try body(db)
    }

    private func run(_ db: OpaquePointer?, _ sql: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(db)), file: file, line: line)
    }

    private func node(_ db: OpaquePointer?, _ key: String, _ id: String, via: String = "NULL", archived: String = "NULL", name: String = "NULL") {
        run(db, "INSERT INTO session_nodes VALUES ('\(key)','\(id)','{}',1766200000000,\(via),NULL,\(name),NULL,\(archived),1766200000000); INSERT INTO session_windows VALUES ('\(id)','\(key)')")
    }

    private func events(_ db: OpaquePointer?, _ id: String, _ lines: [String], from start: Int = 0) {
        for (index, line) in lines.enumerated() {
            let record = SessionJSON.object(line)!, seq = start + index
            run(db, "INSERT INTO transcript_events VALUES ('\(id)',\(seq),'\(line.replacingOccurrences(of: "'", with: "''"))',NULL,'\(record["type"]!)')")
            if record["type"] as? String != "session" {
                run(db, "INSERT INTO transcript_event_identities VALUES ('\(id)','\(record["id"]!)',\(seq),\((record["parentId"] as? String).map { "'\($0)'" } ?? "NULL"))")
            }
        }
    }

    func testOpenClawListsConversationsAndHidesInternalOnes() throws {
        try openClaw { db in
            node(db, "agent:main:telegram:direct:42", "s1", name: "'Parser fix'")
            events(db, "s1", conversation)
            node(db, "agent:main:cron:job", "s2", via: "'cron'"); events(db, "s2", conversation)
            node(db, "agent:main:subagent:x", "s4"); events(db, "s4", conversation)
            node(db, "agent:main:main", "s5", archived: "1"); events(db, "s5", conversation)
        }
        let catalog = SessionCatalog(environment: environment), sessions = catalog.scan()
        XCTAssertEqual(sessions.map(\.title), ["Parser fix"])
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.channel, "telegram")
        XCTAssertEqual(try SessionResumePlan.make(for: session).arguments, ["openclaw", "resume", "agent:main:telegram:direct:42"])
        XCTAssertEqual(try catalog.transcript(for: session).items.map(\.entry), [.prompt("/skill:tidy now"), .reply("New answer")])
        // 内部会话不列出，但用量照算；子代理的调用单独归类。
        let snapshot = ledger(.openclaw).refresh()
        XCTAssertEqual(snapshot.usageDays(prices: .init()).values.reduce(0) { $0 + $1.totalTokens }, 510 * 4)
        XCTAssertEqual(snapshot.sessions.filter(\.isSubagent).count, 1)
    }

    func testOpenClawReadsNewEventsOnceAndSkipsRewrites() throws {
        try openClaw { db in node(db, "agent:main:main", "s1"); events(db, "s1", Array(conversation.prefix(5))) }
        let source = OpenClawSessionSource(environment: environment), store = ledger(.openclaw)
        XCTAssertEqual(source.scan().first?.promptCount, 1)
        XCTAssertEqual(store.refresh().usageDays(prices: .init())["2026-12-20"]?.totalTokens, 340)
        try openClaw { db in
            events(db, "s1", [
                // 重写历史时把同一条回答又写了一遍。
                entry("a2b", "r1", "2026-12-20T01:00:07.000Z", assistant("{\"type\":\"text\",\"text\":\"Old answer\"}"), extra: ",\"supersedesEntryId\":\"a2\""),
                entry("u5", "a2b", "2026-12-20T01:00:08.000Z", "{\"role\":\"user\",\"content\":\"from another session\",\"provenance\":{\"kind\":\"inter_session\"}}"),
                // Claude Code 命令行完成的回答已经记在它自己的日志里。
                entry("a5", "u5", "2026-12-20T01:00:09.000Z", assistant("{\"type\":\"text\",\"text\":\"ok\"}", api: "cli", provider: "claude-cli")),
                entry("a6", "a5", "2026-12-20T01:00:10.000Z", assistant("{\"type\":\"text\",\"text\":\"ok\"}", api: "cli", provider: "anthropic")),
                // 直连 Anthropic 的照常算；Gemini CLI 的用量没有别处统计。
                entry("a7", "a6", "2026-12-20T01:00:11.000Z", assistant("{\"type\":\"text\",\"text\":\"ok\"}", api: "anthropic-messages", provider: "anthropic")),
                entry("a8", "a7", "2026-12-20T01:00:12.000Z", assistant("{\"type\":\"text\",\"text\":\"ok\"}", api: "cli", provider: "google-gemini-cli"))], from: 5)
        }
        XCTAssertEqual(source.scan().first?.promptCount, 1)
        XCTAssertEqual(store.refresh().usageDays(prices: .init())["2026-12-20"]?.totalTokens, 680)
    }

    /// 30 天没动的会话会搬进压缩归档，库里只剩占位。
    func testOpenClawReadsColdArchives() throws {
        let rows = conversation.enumerated().map { index, line in
            String(decoding: try! JSONSerialization.data(withJSONObject: ["kind": "event", "row": ["seq": index, "event_json": line, "created_at": 1]]), as: UTF8.self)
        }
        let archive = Data(("{\"kind\":\"header\",\"version\":1}\n" + rows.joined(separator: "\n") + "\n").utf8)
        let cold = home + "/.openclaw/agents/main/sessions/cold"
        try FileManager.default.createDirectory(atPath: cold, withIntermediateDirectories: true)
        try Self.storedFrame(archive).write(to: URL(fileURLWithPath: cold + "/abc.jsonl.zst"))
        try openClaw { db in
            node(db, "agent:main:main", "s1")
            run(db, "INSERT INTO session_transcript_cold_archives VALUES ('s1','abc.jsonl.zst',NULL); INSERT INTO transcript_events VALUES ('s1',6,NULL,NULL,'message')")
        }
        let catalog = SessionCatalog(environment: environment), session = try XCTUnwrap(catalog.scan().first)
        XCTAssertEqual(session.promptCount, 2)
        XCTAssertEqual(try catalog.transcript(for: session).items.count, 2)
        XCTAssertEqual(ledger(.openclaw).refresh().usageDays(prices: .init()).values.reduce(0) { $0 + $1.totalTokens }, 510)
    }

    /// 不压缩的 Zstandard 帧（原样存放的块）。
    static func storedFrame(_ data: Data) -> Data {
        var frame = Data([0x28, 0xB5, 0x2F, 0xFD, 0x80, 0x58])
        withUnsafeBytes(of: UInt32(data.count).littleEndian) { frame.append(contentsOf: $0) }
        let size = 100 * 1024
        for start in stride(from: 0, to: data.count, by: size) {
            let block = data[start..<min(start + size, data.count)], last = start + size >= data.count
            let head = UInt32(block.count) << 3 | (last ? 1 : 0)
            frame.append(contentsOf: [UInt8(truncatingIfNeeded: head), UInt8(truncatingIfNeeded: head >> 8), UInt8(truncatingIfNeeded: head >> 16)])
            frame.append(block)
        }
        return frame
    }

    func testOldOpenClawFilesAreRead() throws {
        let path = home + "/.openclaw/agents/main/sessions"
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try (conversation.joined(separator: "\n") + "\n").write(toFile: path + "/s1.jsonl", atomically: true, encoding: .utf8)
        let session = try XCTUnwrap(SessionCatalog(environment: environment).scan().first)
        XCTAssertEqual(session.tool, .openclaw)
        XCTAssertEqual(ledger(.openclaw).refresh().sessions.count, 1)
    }

    // MARK: Hermes

    private func hermes(_ sql: String) throws {
        try FileManager.default.createDirectory(atPath: home + "/.hermes", withIntermediateDirectories: true)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(home + "/.hermes/state.db", &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        run(db, """
        CREATE TABLE IF NOT EXISTS sessions (id TEXT PRIMARY KEY, source TEXT, session_key TEXT, model TEXT, model_config TEXT, parent_session_id TEXT, started_at REAL,
          ended_at REAL, end_reason TEXT, input_tokens INTEGER, output_tokens INTEGER, cache_read_tokens INTEGER, cwd TEXT, title TEXT, last_activity_at REAL,
          archived INTEGER DEFAULT 0, pinned INTEGER DEFAULT 0, hidden INTEGER DEFAULT 0);
        CREATE TABLE IF NOT EXISTS messages (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT, role TEXT, content TEXT, tool_call_id TEXT, tool_calls TEXT, timestamp REAL,
          active INTEGER DEFAULT 1, compacted INTEGER DEFAULT 0, _compressed_summary INTEGER DEFAULT 0, observed INTEGER DEFAULT 0, display_kind TEXT);
        CREATE TABLE IF NOT EXISTS session_model_usage (session_id TEXT, model TEXT, billing_provider TEXT, billing_base_url TEXT, task TEXT, api_call_count INTEGER,
          input_tokens INTEGER, output_tokens INTEGER, cache_read_tokens INTEGER, cache_write_tokens INTEGER, estimated_cost_usd REAL, actual_cost_usd REAL, last_seen REAL);
        \(sql)
        """)
    }

    private func session(_ id: String, _ source: String = "cli", parent: String? = nil, ended: String = "NULL", reason: String? = nil, config: String = "{}",
                         start: Double = 1_766_192_400, title: String? = nil) -> String {
        "INSERT INTO sessions (id,source,model,model_config,parent_session_id,started_at,ended_at,end_reason,input_tokens,output_tokens,cache_read_tokens,cwd,title,last_activity_at) VALUES ('\(id)','\(source)','gpt-5.5','\(config)',\(parent.map { "'\($0)'" } ?? "NULL"),\(start),\(ended),\(reason.map { "'\($0)'" } ?? "NULL"),100,20,50,'/gone',\(title.map { "'\($0)'" } ?? "NULL"),\(start + 60));"
    }

    private func message(_ session: String, _ role: String, _ content: String, _ time: Double, extra: (String, String)? = nil) -> String {
        "INSERT INTO messages (session_id,role,content,timestamp\(extra.map { "," + $0.0 } ?? "")) VALUES ('\(session)','\(role)',\(content.hasPrefix("X'") ? content : "'\(content)'"),\(time)\(extra.map { "," + $0.1 } ?? ""));"
    }

    func testHermesJoinsCompressedChainsAndHidesInternalRuns() throws {
        let t = 1_766_192_400.0
        try hermes([
            session("a", "telegram", ended: "\(t + 50)", reason: "compression", title: "Trip plan"),
            message("a", "user", "Plan a trip", t + 1),
            message("a", "assistant", "", t + 2, extra: ("tool_calls", "'[{\"id\":\"c1\",\"function\":{\"name\":\"terminal\",\"arguments\":\"{\\\"command\\\":\\\"ls\\\"}\"}}]'")),
            message("a", "tool", "{\"output\":\"line\\nno such file\",\"exit_code\":1,\"error\":null}", t + 3, extra: ("tool_call_id", "'c1'")),
            session("b", "telegram", parent: "a", start: t + 51),
            message("b", "user", "summary", t + 52, extra: ("_compressed_summary", "1")),
            message("b", "user", "Plan a trip", t + 1),
            message("b", "user", "process finished", t + 53, extra: ("display_kind", "'process_complete'")),
            // 图文混排的内容以 NUL 开头。
            message("b", "user", "X'006A736F6E3A5B7B2274797065223A2274657874222C2274657874223A2253656520746869732070686F746F227D2C7B2274797065223A22696D6167655F75726C227D5D'", t + 54),
            message("b", "user", "undone", t + 55, extra: ("active", "0")),
            message("b", "assistant", "Here it is", t + 56),
            session("sub", "cli", parent: "b", config: "{\"_delegate_from\":\"b\"}"), message("sub", "user", "do x", t + 5),
            session("job", "cron"), message("job", "user", "do y", t + 6),
        ].joined(separator: "\n"))
        let catalog = SessionCatalog(environment: environment), sessions = catalog.scan()
        XCTAssertEqual(sessions.map(\.sessionID), ["b"])
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.title, "Trip plan")
        XCTAssertEqual(session.channel, "telegram")
        XCTAssertEqual(session.promptCount, 3, "保留下来的提问会重复写一遍；另有一句带图")
        XCTAssertEqual(session.tokens, 340)
        XCTAssertEqual(try SessionResumePlan.make(for: session, homeDirectory: home).arguments, ["hermes", "--resume", "b"])
        let transcript = try catalog.transcript(for: session)
        XCTAssertEqual(transcript.items.map(\.entry).filter { if case .steps = $0 { false } else { true } },
                       [.prompt("Plan a trip"), .notice(.contextCompacted), .prompt("See this photo\n[image]"), .reply("Here it is")])
        XCTAssertEqual(transcript.stats.failures, 1)
        guard case .steps(let steps) = transcript.items[1].entry else { return XCTFail() }
        XCTAssertEqual(steps[0].failureNote, "no such file")
    }

    func testHermesSpreadsTotalsOverTheDaysTheyWereUsed() throws {
        let day = 1_766_192_400.0
        func usage(_ input: Int, cost: Double, at time: Double) -> String {
            "DELETE FROM session_model_usage; INSERT INTO session_model_usage VALUES ('a','gpt-5.5','custom','https://gw.example/v1','',4,\(input),0,0,0,\(cost),0,\(time));"
        }
        try hermes(session("a") + (0..<3).map { message("a", "assistant", "x", day + Double($0)) }.joined()
                   + message("a", "assistant", "x", day + 86_400) + usage(400, cost: 0, at: day + 86_400))
        let store = ledger(.hermes)
        var days = store.refresh().usageDays(prices: .init())
        XCTAssertEqual(days["2025-12-20"]?.totalTokens, 300)
        XCTAssertEqual(days["2025-12-21"]?.totalTokens, 100)
        XCTAssertEqual(HarnessPriceBook.routes(in: store), [.init(provider: "https://gw.example/v1", model: "gpt-5.5")])
        // 之后的增量只算到新的一天，旧日子不变；再读一次不会重复。
        try hermes(message("a", "assistant", "x", day + 172_800) + usage(1_000, cost: 0, at: day + 172_800))
        _ = store.refresh()
        days = ledger(.hermes).refresh().usageDays(prices: .init())
        XCTAssertEqual(days["2025-12-20"]?.totalTokens, 300)
        XCTAssertEqual(days["2025-12-22"]?.totalTokens, 600)
        XCTAssertEqual(days.values.reduce(0) { $0 + $1.totalTokens }, 1_000)
    }

    func testHermesCallsAndSkills() throws {
        let t = 1_766_192_400.0
        try hermes(session("a") + message("a", "assistant", "", t, extra: ("tool_calls", "'[{\"id\":\"c1\",\"function\":{\"name\":\"skill_view\",\"arguments\":\"{\\\"name\\\":\\\"research/arxiv\\\"}\"}},{\"id\":\"c2\",\"function\":{\"name\":\"mcp__railway__deploy\",\"arguments\":\"{}\"}}]'"))
                   + message("a", "tool", "{\"success\":true}", t + 2, extra: ("tool_call_id", "'c1'")) + message("a", "tool", "{\"error\":\"denied\"}", t + 4, extra: ("tool_call_id", "'c2'")))
        let calls = ledger(.hermes).refresh().callDays().values.flatMap(\.entries)
        let skill = try XCTUnwrap(calls.first { $0.kind == .skill }), mcp = try XCTUnwrap(calls.first { $0.kind == .mcp })
        XCTAssertEqual(skill.name, "arxiv"); XCTAssertEqual(skill.successRate, 1); XCTAssertEqual(skill.avgDurationMs, 2_000)
        XCTAssertEqual(mcp.name, "railway/deploy"); XCTAssertEqual(mcp.server, "railway"); XCTAssertEqual(mcp.successRate, 0)
        XCTAssertEqual(skill.source, .hermes)
    }

    // MARK: 共同规则

    func testAmountsSplitWithoutLosingAnything() {
        let value = AgentUsageLedger.Tokens(input: 100, output: 7, cacheRead: 1, cacheWrite: 0, requests: 3, cost: 1)
        let parts = AgentUsageLedger.split(value, by: ["1": 1, "2": 1, "3": 1])
        XCTAssertEqual(parts.values.reduce(0) { $0 + $1.total }, 108)
        XCTAssertEqual(parts.values.reduce(0) { $0 + ($1.cost ?? 0) }, 1, accuracy: 1e-9)
    }

    func testMonitorOnlyReactsToSessionFiles() {
        let roots = SessionSourceMonitor.Roots(claude: "", codex: "", openCode: "", harness: "", pi: "/p/sessions", openClaw: "/c", hermes: "/h")
        for path in ["/p/sessions/--x--/a.jsonl", "/c/agents/main/agent/openclaw-agent.sqlite-wal", "/h/state.db", "/h/profiles/work/state.db-wal"] {
            XCTAssertTrue(SessionSourceMonitor.isRelevant(path, roots: roots), path)
        }
        for path in ["/c/state/openclaw.sqlite", "/c/agents/main/agent/models.json", "/h/kanban.db", "/h/logs/agent.log", "/h/state.db-shm", "/h/profiles/work/config.yaml"] {
            XCTAssertFalse(SessionSourceMonitor.isRelevant(path, roots: roots), path)
        }
    }

    func testResumeRejectsUnsafeIdentifiers() {
        for id in ["-rf", "", "a b", "a\nb"] { XCTAssertFalse(SessionResumePlan.isValidSessionID(id, tool: .pi), id) }
        XCTAssertTrue(SessionResumePlan.isValidSessionID("local-dba3d5", tool: .hermes))
    }
}
