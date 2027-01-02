import XCTest
@testable import QuotaBackend

/// 走全局代理的请求只算一次：客户端的会话里不计，改从代理归档里按真实模型计。
final class AgentGlobalUsageTests: XCTestCase {
    private var home: String!
    private let zone = TimeZone(identifier: "UTC")!

    override func setUpWithError() throws {
        home = NSTemporaryDirectory() + "agent-global-usage-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: home + "/.config/aiusage/usage-archive", withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: home) }

    private func write(_ text: String, _ path: String) throws {
        let url = URL(fileURLWithPath: home + "/" + path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func reply(_ provider: String, _ model: String, input: Int, cost: Double = 0) -> String {
        #"{"type":"message","id":"\#(UUID().uuidString)","timestamp":"2026-12-29T10:00:00.000Z","message":{"role":"assistant","provider":"\#(provider)","model":"\#(model)","content":[{"type":"toolCall","id":"\#(UUID().uuidString)","name":"bash","arguments":{}}],"usage":{"input":\#(input),"output":10,"cacheRead":0,"cacheWrite":0,"cost":{"total":\#(cost)}}}}"#
    }

    func testPiCountsGlobalTrafficOnceUnderTheRealModel() throws {
        let lines = [#"{"type":"session","version":3,"id":"s1","timestamp":"2026-12-29T09:59:00.000Z","cwd":"/tmp"}"#,
                     reply("aiusage-demo", "large", input: 100, cost: 0.5), reply("aiusage", "LLM", input: 1000)]
        try write(lines.joined(separator: "\n") + "\n", ".pi/agent/sessions/--tmp--/2026-12-29T09-59-00-000Z_s1.jsonl")
        try write(#"{"version":1,"updatedAt":"2026-12-29T10:00:00Z","days":{"2026-12-29":{"models":{"real-model":{"inputTokens":1000,"outputTokens":10,"cacheReadTokens":0,"cacheCreateTokens":0,"costUSD":0.25,"requests":2,"pricingResolvedRequests":1}}}}}"#,
                  ".config/aiusage/usage-archive/proxy-usage-pi-v1.json")
        let ledger = AgentUsageLedger(.pi, homeDirectory: home, environment: [:], timeZone: zone)
        let snapshot = ledger.refresh()
        var prices = HarnessPriceBook()
        let own = snapshot.usageDays(prices: prices)
        XCTAssertEqual(own["2026-12-29"]?.models.keys.sorted(), ["large"], "固定入口的请求不在客户端的账里计")
        XCTAssertEqual(snapshot.sessions.flatMap(\.days.values).flatMap(\.calls.values).reduce(0) { $0 + $1.count }, 2, "工具调用照常统计")

        XCTAssertEqual(HarnessPriceBook.routes(in: ledger), [.init(provider: "aiusage", model: "real-model")], "没有价格的模型要去查价，LLM 不用")
        prices.record(.init(input: 100, output: 0, cacheRead: 0, cacheWrite: 0), for: .init(provider: "aiusage", model: "real-model"))
        let days = ProxyArchiveReader.merge(AgentGlobalRoute.days(of: .pi, homeDirectory: home, prices: prices), into: own)
        let day = try XCTUnwrap(days["2026-12-29"])
        XCTAssertEqual(day.totalTokens, 110 + 1010)
        XCTAssertEqual(day.usageRows, 3)
        // 一半请求已有价格，另一半按价目表补：0.25 + 0.1 / 2。
        XCTAssertEqual(try XCTUnwrap(day.models["real-model"]).estimatedCostUsd, 0.30, accuracy: 0.0001)
        XCTAssertEqual(day.models["real-model"]?.unpricedRequests, 0)

        let nodes = snapshot.usageByProvider(prices: prices)
        let demo = try XCTUnwrap(nodes["aiusage-demo"])
        XCTAssertEqual([demo.requests, demo.tokens, demo.input, demo.output, demo.succeeded, demo.failed], [1, 110, 100, 10, 1, 0])
        XCTAssertEqual(demo.cost, 0.5)
        XCTAssertEqual(demo.lastDay, "2026-12-29")
        XCTAssertNil(nodes["aiusage"])
    }

    /// 失败的请求没有用量，成功率要把它们算进去；被用户打断的两边都不算。
    func testPiOutcomesIncludingLedgersWrittenBefore() throws {
        func ended(_ reason: String, output: Int = 0) -> String {
            #"{"type":"message","id":"\#(UUID().uuidString)","timestamp":"2026-12-29T11:00:00.000Z","message":{"role":"assistant","provider":"n","model":"m","content":[],"stopReason":"\#(reason)","usage":{"input":0,"output":\#(output),"cacheRead":0,"cacheWrite":0}}}"#
        }
        let file = ".pi/agent/sessions/--tmp--/2026-12-29T09-59-00-000Z_s1.jsonl"
        let first = [#"{"type":"session","version":3,"id":"s1","timestamp":"2026-12-29T09:59:00.000Z","cwd":"/tmp"}"#, ended("stop", output: 5), ended("error"), ended("aborted"), ended("stop")]
        try write(first.joined(separator: "\n") + "\n", file)
        func usage() -> AgentNodeUsage? { AgentUsageLedger(.pi, homeDirectory: home, environment: [:], timeZone: zone).refresh().usageByProvider(prices: .init())["n"] }
        func numbers() -> [Int?] { [usage()?.requests, usage()?.succeeded, usage()?.failed] }
        XCTAssertEqual(numbers(), [2, 2, 1], "没报用量的成功请求也算成功")
        XCTAssertEqual(numbers(), [2, 2, 1], "重新打开不重复数")

        // 装成旧版本写的账本：没有成败。
        let path = home + "/.config/aiusage/usage-archive/pi-ledger-v1.json"
        var archive = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any])
        var sessions = try XCTUnwrap(archive["sessions"] as? [String: [String: Any]])
        for id in sessions.keys {
            sessions[id]?["hasOutcomes"] = nil
            var record = try XCTUnwrap(sessions[id]?["record"] as? [String: Any]), days = try XCTUnwrap(record["days"] as? [String: [String: Any]])
            for day in days.keys { XCTAssertNotNil(days[day]?.removeValue(forKey: "outcomes")) }
            record["days"] = days
            sessions[id]?["record"] = record
        }
        archive["sessions"] = sessions
        try JSONSerialization.data(withJSONObject: archive).write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(numbers(), [2, 2, 1], "旧账本补数一遍，用量不重复")
        try write((first + [ended("error")]).joined(separator: "\n") + "\n", file)
        XCTAssertEqual(numbers(), [3, 2, 2])
    }

    func testHermesRecognisesTheEntryByAddressEvenAfterThePortChanges() throws {
        try write(#"{"port":14408}"#, ".config/aiusage/global-proxy-hermes.json")
        XCTAssertEqual(AgentGlobalRoute.address(of: .hermes, homeDirectory: home), "127.0.0.1:14408")
        let db = home + "/.hermes/state.db"
        try FileManager.default.createDirectory(atPath: home + "/.hermes", withIntermediateDirectories: true)
        func sql(_ text: String) throws {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
            task.arguments = [db, text]
            try task.run()
            task.waitUntilExit()
            XCTAssertEqual(task.terminationStatus, 0)
        }
        try sql("""
        CREATE TABLE sessions (id TEXT PRIMARY KEY, source TEXT, started_at REAL, ended_at REAL, parent_session_id TEXT, message_count INTEGER);
        CREATE TABLE messages (id INTEGER PRIMARY KEY, session_id TEXT, role TEXT, content TEXT, timestamp REAL);
        CREATE TABLE session_model_usage (session_id TEXT, model TEXT, billing_provider TEXT, billing_base_url TEXT, input_tokens INTEGER, output_tokens INTEGER, cache_read_tokens INTEGER, cache_write_tokens INTEGER, api_call_count INTEGER, last_seen REAL);
        INSERT INTO sessions VALUES ('a','cli',1798538400,NULL,NULL,2);
        INSERT INTO session_model_usage VALUES ('a','LLM','custom','http://127.0.0.1:14408/v1',500,5,0,0,1,1798538400);
        INSERT INTO session_model_usage VALUES ('a','own','custom','http://10.0.0.2:14420/v1',70,7,0,0,1,1798538400);
        """)
        let ledger = AgentUsageLedger(.hermes, homeDirectory: home, environment: [:], timeZone: zone)
        XCTAssertEqual(ledger.refresh().usageByProvider(prices: .init()).keys.sorted(), ["http://10.0.0.2:14420/v1"])
        // 换了端口，旧会话的累计不能突然冒出来。
        try write(#"{"port":15000}"#, ".config/aiusage/global-proxy-hermes.json")
        try sql("UPDATE session_model_usage SET input_tokens = 600 WHERE model = 'LLM'")
        let reopened = AgentUsageLedger(.hermes, homeDirectory: home, environment: [:], timeZone: zone)
        XCTAssertEqual(reopened.refresh().usageByProvider(prices: .init()).keys.sorted(), ["http://10.0.0.2:14420/v1"])
    }
}
