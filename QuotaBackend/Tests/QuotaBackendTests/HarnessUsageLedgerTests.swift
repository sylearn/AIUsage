import XCTest
@testable import QuotaBackend

final class HarnessUsageLedgerTests: XCTestCase {
    private var home = ""
    private let zone = TimeZone(identifier: "Asia/Shanghai")!
    /// 2026-12-20 23:59:00 上海时间。
    private let start = 1_797_782_340_000.0

    override func setUpWithError() throws {
        home = NSTemporaryDirectory() + "harness-ledger-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: home) }

    private func ledger() -> HarnessUsageLedger { HarnessUsageLedger(homeDirectory: home, environment: [:], timeZone: zone) }
    private func path(_ id: String, _ file: String = "session.v4.jsonl") -> String { home + "/.dsh/sessions/--work--/\(id)/\(file)" }

    private func write(_ id: String, _ lines: [String], file: String = "session.v4.jsonl", append: Bool = false) throws {
        let url = URL(fileURLWithPath: path(id, file))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = lines.joined(separator: "\n") + "\n"
        if append {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
        } else { try text.write(to: url, atomically: true, encoding: .utf8) }
    }

    private func header(_ id: String, _ extra: String = "") -> String {
        #"{"type":"session","version":4,"id":"\#(id)","createdAt":\#(Int(start)),"cwd":"/work"\#(extra)}"#
    }
    private func event(_ type: String, _ seconds: Double, _ data: String) -> String {
        #"{"type":"\#(type)","seq":1,"time":\#(Int(start + seconds * 1000)),"data":\#(data)}"#
    }
    private func reply(_ seconds: Double, provider: String = "deepseek-official", model: String = "deepseek-v4-pro",
                       input: Int, output: Int, cached: Int) -> String {
        event("assistant/message", seconds, #"{"message":{"role":"assistant","content":[],"source":{"kind":"model","provider":"\#(provider)","model":"\#(model)"}},"usage":{"inputTokens":\#(input),"outputTokens":\#(output),"cacheReadTokens":\#(cached),"reasoningTokens":3}}"#)
    }
    private func call(_ seconds: Double, _ id: String, _ name: String, _ arguments: String = "{}") -> String {
        event("tool/call", seconds, #"{"turn":1,"callId":"\#(id)","name":"\#(name)","arguments":\#(String(reflecting: arguments))}"#)
    }
    private func result(_ seconds: Double, _ id: String, failed: Bool = false) -> String {
        event("tool/result", seconds, #"{"message":{"role":"tool","toolCallId":"\#(id)","content":[],"isError":\#(failed)}}"#)
    }

    private func entry(_ days: [String: CallAnalyticsDayBucket], _ day: String, _ name: String) -> CallAnalyticsEntry? {
        days[day]?.entries.first { $0.name == name }
    }

    func testFailedAttemptsCountAgainstTheirNode() throws {
        func attempt(_ seconds: Double, _ kind: String) -> String {
            event("assistant/attempt", seconds, #"{"turn":1,"step":1,"stream":[{"type":"chunk","chunk":{"type":"usage","usage":{"inputTokens":0}}},{"type":"chunk","chunk":{"type":"finish","reason":{"kind":"\#(kind)"}}}]}"#)
        }
        let target = event("request/context", 1, #"{"provider":"node-a","model":"m"}"#)
        try write("s1", [header("s1"), target, attempt(2, "error"), attempt(3, "aborted"), reply(4, provider: "node-a", model: "m", input: 5, output: 1, cached: 0)])
        let node = try XCTUnwrap(ledger().refresh().usageByProvider(prices: .init())["node-a"])
        XCTAssertEqual([node.requests, node.succeeded, node.failed], [2, 1, 1])
        // 接着写的内容里没有再说发给谁。
        try write("s1", [attempt(5, "error")], append: true)
        let later = try XCTUnwrap(ledger().refresh().usageByProvider(prices: .init())["node-a"])
        XCTAssertEqual([later.requests, later.succeeded, later.failed], [3, 1, 2])
    }

    func testTokensSplitByLocalDayAndCallsAreClassified() throws {
        try write("session-a", [
            header("session-a"), event("turn/start", 0, "{}"),
            reply(1, input: 100, output: 20, cached: 900),
            call(2, "c1", "mcp__github__create_issue"), result(3, "c1"),
            call(4, "c2", "skill", #"{"name":"swiftui"}"#), result(4.5, "c2"),
            call(5, "c3", "bash"), result(6, "c3", failed: true),
            call(7, "c4", "web_search"),
            // 过了零点，记到第二天。
            reply(70, model: "deepseek-flash", input: 10, output: 5, cached: 0),
            event("compaction/summary", 71, #"{"provider":"deepseek-official","model":"deepseek-flash","usage":{"inputTokens":7,"outputTokens":3}}"#)
        ])
        let snapshot = ledger().refresh()
        let days = snapshot.usageDays(prices: .init())
        XCTAssertEqual(days["2026-12-20"]?.models["deepseek-v4-pro"]?.totalTokens, 1020)
        XCTAssertEqual(days["2026-12-20"]?.models["deepseek-v4-pro"]?.cacheReadTokens, 900)
        XCTAssertEqual(days["2026-12-21"]?.models["deepseek-flash"]?.totalTokens, 25)

        let calls = snapshot.callDays()
        let issue = try XCTUnwrap(entry(calls, "2026-12-20", "github/create_issue"))
        XCTAssertEqual(issue.kind, .mcp)
        XCTAssertEqual(issue.server, "github")
        XCTAssertEqual(issue.successRate, 1)
        XCTAssertEqual(issue.avgDurationMs, 1000)
        XCTAssertEqual(entry(calls, "2026-12-20", "swiftui")?.kind, .skill)
        XCTAssertEqual(entry(calls, "2026-12-20", "bash")?.successRate, 0)
        XCTAssertEqual(entry(calls, "2026-12-20", "web_search")?.kind, .webSearch)
        XCTAssertNil(entry(calls, "2026-12-20", "web_search")?.successRate, "还没有结果，不计入成功率")
        XCTAssertEqual(calls["2026-12-20"]?.agentInvocations.first?.agent, "main")
    }

    func testInheritedHistoryBelongsToTheParent() throws {
        let history = [reply(1, input: 100, output: 0, cached: 0), call(2, "c1", "bash"), result(3, "c1")]
        try write("session-parent", [header("session-parent")] + history)
        try write("session-fork", [header("session-fork", #","isSeeded":true,"parentSession":"session-parent""#)] + history
            + [event("session/end-seed", 4, #"{"inherited":true}"#), reply(5, input: 7, output: 0, cached: 0), call(6, "c2", "bash")])
        let snapshot = ledger().refresh()
        XCTAssertEqual(snapshot.usageDays(prices: .init())["2026-12-20"]?.totalTokens, 107)
        XCTAssertEqual(entry(snapshot.callDays(), "2026-12-20", "bash")?.count, 2)
    }

    func testAppendsContinueAcrossRestartsAndDeletedSessionsAreKept() throws {
        try write("session-a", [header("session-a"), reply(1, input: 10, output: 0, cached: 0), call(2, "c1", "bash")])
        XCTAssertEqual(ledger().refresh().usageDays(prices: .init())["2026-12-20"]?.totalTokens, 10)
        try write("session-a", [result(5, "c1"), reply(6, input: 5, output: 0, cached: 0)], append: true)
        // 新实例从磁盘接着读：旧内容不重复计，跨次的调用仍能配上结果。
        let snapshot = ledger().refresh()
        XCTAssertEqual(snapshot.usageDays(prices: .init())["2026-12-20"]?.totalTokens, 15)
        XCTAssertEqual(entry(snapshot.callDays(), "2026-12-20", "bash")?.avgDurationMs, 3000)
        // 升级格式会另存一份新文件，内容相同，只算一次。
        let text = try String(contentsOfFile: path("session-a"), encoding: .utf8)
        try write("session-a", text.split(separator: "\n").map(String.init), file: "session.v5.jsonl")
        XCTAssertEqual(ledger().refresh().usageDays(prices: .init())["2026-12-20"]?.totalTokens, 15)
        try FileManager.default.removeItem(atPath: home + "/.dsh/sessions/--work--/session-a")
        XCTAssertEqual(ledger().refresh().usageDays(prices: .init())["2026-12-20"]?.totalTokens, 15)
    }

    func testApprovalWaitIsLeftOutOfDurationsAndSubagentsAreSeparate() throws {
        try write("session-child", [
            header("session-child", #","origin":"subagent","delegationDepth":1,"agentPreset":"reviewer""#),
            reply(0, input: 1, output: 1, cached: 0),
            call(1, "c1", "bash"), event("approval/asked", 2, #"{"id":"x","toolName":"bash","callId":"c1"}"#), result(600, "c1"),
            event("tool/ptc-dispatch-start", 601, #"{"rootCallId":"r","subCallId":"r:1","name":"mcp__docs__search","arguments":{}}"#),
            event("tool/ptc-dispatch", 602, #"{"rootCallId":"r","subCallId":"r:1","name":"mcp__docs__search","isError":true}"#)
        ])
        let days = ledger().refresh().callDays()
        let bash = try XCTUnwrap(entry(days, "2026-12-20", "bash"))
        XCTAssertEqual(bash.agent, "subagent")
        XCTAssertEqual(bash.successRate, 1)
        XCTAssertNil(bash.avgDurationMs)
        XCTAssertEqual(days.values.flatMap(\.agentInvocations).first?.agent, "reviewer")
        XCTAssertEqual(days.values.flatMap(\.entries).first { $0.name == "docs/search" }?.successRate, 0)
    }

    func testPriceChangesDoNotRewriteHistory() throws {
        try write("session-a", [
            header("session-a"), reply(1, input: 1_000_000, output: 1_000_000, cached: 1_000_000), reply(70, input: 1_000_000, output: 0, cached: 0),
            reply(80, provider: "other", input: 1_000_000, output: 0, cached: 0)
        ])
        var prices = HarnessPriceBook()
        let route = HarnessPriceBook.Route(provider: "deepseek-official", model: "deepseek-v4-pro")
        prices.record(.init(from: "2026-12-20", input: 1, output: 2, cacheRead: 0.1, cacheWrite: 0), for: route)
        prices.record(.init(from: "2026-12-21", input: 1, output: 2, cacheRead: 0.1, cacheWrite: 0), for: route)
        prices.record(.init(from: "2026-12-21", input: 4, output: 2, cacheRead: 0.1, cacheWrite: 0), for: route)
        try prices.save(homeDirectory: home)
        let ledger = ledger()
        let days = ledger.refresh().usageDays(prices: .load(homeDirectory: home))
        XCTAssertEqual(try XCTUnwrap(days["2026-12-20"]).estimatedCostUsd, 3.1, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(days["2026-12-21"]).estimatedCostUsd, 4, accuracy: 1e-9)
        XCTAssertEqual(days["2026-12-21"]?.models["deepseek-v4-pro"]?.unpricedRequests, 1)
        XCTAssertEqual(HarnessPriceBook.routes(in: ledger), [route, .init(provider: "other", model: "deepseek-v4-pro")])
    }

    func testCostSourceAndCallAnalyticsReadTheSameLedger() async throws {
        let now = Date().timeIntervalSince1970 * 1000
        try write("session-a", [header("session-a"), reply((now - start) / 1000, input: 40, output: 2, cached: 0), call((now - start) / 1000, "c", "bash")])
        let ledger = ledger()
        let provider = HarnessCostProvider(homeDirectory: home, timeZone: zone, ledger: ledger)
        let summary = UsageNormalizer.normalize(provider: provider, usage: try await provider.fetchUsage())
        XCTAssertEqual(summary.category, ProviderCategory.localCost)
        XCTAssertEqual(summary.costSummary?.today?.tokens, 42)
        XCTAssertEqual(summary.costSummary?.modelBreakdownToday?.first?.model, "deepseek-v4-pro")

        let engine = CallAnalyticsEngine(homeDirectory: home, timeZone: zone, environment: [:], harnessLedger: ledger)
        let calls = await engine.computeSnapshot(rangeKey: "all", cutoff: nil)
        XCTAssertEqual(calls.entries.filter { $0.source == .harness }.map(\.name), ["bash"])
        XCTAssertEqual(calls.sources.first { $0.source == .harness }?.eventCount, 1)
        let none = HarnessCostProvider(homeDirectory: home + "/none", timeZone: zone, ledger: HarnessUsageLedger(homeDirectory: home + "/none", environment: [:]))
        await XCTAssertThrowsErrorAsync(try await none.fetchUsage())
    }
}

private func XCTAssertThrowsErrorAsync<T>(_ expression: @autoclosure () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
    do { _ = try await expression(); XCTFail("应当抛出错误", file: file, line: line) } catch {}
}
