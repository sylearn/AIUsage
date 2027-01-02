import Foundation

// MARK: - DeepSeek Harness 用量与调用账本
// 会话日志里既有每次请求的 token，也有每次工具调用，扫一遍同时记下两样：「用量统计」和「调用分析」读同一份账。
// 按会话保存每天的合计。会话被删除后，已经记下的仍然保留；日志变化时从上次停下的位置接着读。
// 分叉出来的会话会带上父会话的历史，`session/end-seed` 之前的内容属于父会话，不重复计。
// 存放位置：~/.config/aiusage/usage-archive/harness-ledger-v1.json。

public final class HarnessUsageLedger: @unchecked Sendable {
    public static let shared = HarnessUsageLedger()

    struct Tokens: Codable, Equatable {
        var input = 0, output = 0, cacheRead = 0, cacheWrite = 0, requests = 0
        /// 客户端自己记下的金额（美元）。Harness 不记，恒为 nil。
        var cost: Double?
        var total: Int { input + output + cacheRead + cacheWrite }

        static func += (lhs: inout Tokens, rhs: Tokens) {
            lhs.input += rhs.input; lhs.output += rhs.output
            lhs.cacheRead += rhs.cacheRead; lhs.cacheWrite += rhs.cacheWrite; lhs.requests += rhs.requests
            if let cost = rhs.cost { lhs.cost = (lhs.cost ?? 0) + cost }
        }
    }

    struct Route: Codable, Hashable {
        let provider: String, model: String
        /// 有金额的请求单独归一条，免得和没有金额、要估价的混在一起。
        var isPriced: Bool?
    }
    struct Call: Codable, Hashable { let kind: CallKind, name: String }
    struct Tally: Codable, Equatable { var count = 0, known = 0, succeeded = 0, timed = 0, milliseconds = 0.0 }

    /// 请求的成败。没有返回用量的成功请求也算，所以和 Tokens.requests 分开记。
    struct Outcome: Codable, Equatable { var succeeded = 0, failed = 0 }

    struct Day: Codable {
        var usage: [Route: Tokens] = [:]
        var calls: [Call: Tally] = [:]
        /// 旧账本里没有。
        var outcomes: [Route: Outcome]?

        mutating func record(_ route: Route, failed: Bool) {
            var all = outcomes ?? [:], one = all[route] ?? .init()
            if failed { one.failed += 1 } else { one.succeeded += 1 }
            all[route] = one
            outcomes = all
        }
    }

    struct Snapshot {
        var source = CallSourceKind.harness
        var isAvailable = false
        var sessions: [Record] = []
    }

    /// 一个会话已经记下的用量与调用。
    struct Record: Codable {
        var days: [String: Day] = [:]
        /// 子代理会话；它的调用单独归到子代理名下。
        var isSubagent = false
        var preset: String?
        /// 会话开始的那天。没有请求过模型的空会话为 nil。
        var startedDay: String?
    }

    struct Session: Codable {
        var days: [String: Day] = [:]
        /// 子代理会话；它的调用单独归到子代理名下。
        var isSubagent = false
        var preset: String?
        /// 会话开始的那天。没有请求过模型的空会话为 nil。
        var startedDay: String?

        fileprivate var path = ""
        fileprivate var inode: UInt64 = 0, size: UInt64 = 0, modified: Int64 = 0, offset: UInt64 = 0
        fileprivate var createdDay: String?
        /// 最近一次请求发给谁。失败的记录里没写，从这里补上。
        fileprivate var target: Route?
        fileprivate var open: [String: OpenCall] = [:]

        fileprivate struct OpenCall: Codable {
            let day: String, call: Call, time: Double
            /// 等过用户批准的调用，耗时里混着等待，不计入平均。
            var waited = false
        }
    }

    private struct Archive: Codable {
        var version = 1
        var timeZone: String
        /// 0.21.9 起记成败。
        var hasOutcomes: Bool?
        var sessions: [String: Session] = [:]
    }

    let homeDirectory: String
    private let environment: [String: String]
    private let timeZone: TimeZone?
    private let lock = NSLock()
    private var archive: Archive?

    /// timeZone 为 nil 时跟随系统。
    public init(homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
                environment: [String: String] = ProcessInfo.processInfo.environment, timeZone: TimeZone? = nil) {
        self.homeDirectory = homeDirectory
        self.environment = environment
        self.timeZone = timeZone
    }

    /// 补读有变化的会话，返回全部会话的记录（含已删除的）。读文件，不要在主线程调用。
    func refresh() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        let zone = timeZone ?? .current
        var archive = self.archive ?? load() ?? Archive(timeZone: zone.identifier)
        var changed = false
        if archive.timeZone != zone.identifier || archive.hasOutcomes != true {
            // 日期按本地时区划分，换了时区就把还在的会话重读一遍；旧账本没记成败，也要补读一次。
            archive.timeZone = zone.identifier
            archive.hasOutcomes = true
            for id in archive.sessions.keys { archive.sessions[id]?.modified = 0; archive.sessions[id]?.offset = 0 }
            changed = true
        }
        let root = (SessionEnvironment(homeDirectory: homeDirectory, variables: environment).harnessRoot as NSString)
            .appendingPathComponent("sessions")
        let clock = CallAnalyticsClock(timeZone: zone)
        for (id, file) in Self.logs(under: root) {
            let previous = archive.sessions[id]
            guard previous?.path != file.path || previous?.fingerprint != file.fingerprint else { continue }
            archive.sessions[id] = Self.read(file.path, file.fingerprint, previous: previous, clock: clock)
            changed = true
        }
        self.archive = archive
        if changed { save(archive) }
        return Snapshot(isAvailable: FileManager.default.fileExists(atPath: root), sessions: archive.sessions.values.map(\.record))
    }

    /// 只更新账本，供后台定时记录。
    public func sync() { _ = refresh() }

    // MARK: Files

    private static func logs(under root: String) -> [String: (path: String, fingerprint: FileFingerprint)] {
        var result: [String: (path: String, fingerprint: FileFingerprint)] = [:]
        for project in HarnessSessionSource.entries(of: root) {
            for session in HarnessSessionSource.entries(of: project) {
                guard let path = HarnessSessionSource.newestLog(in: session), let fingerprint = FileFingerprint(path: path) else { continue }
                let id = (session as NSString).lastPathComponent
                if let known = result[id], known.fingerprint.modified >= fingerprint.modified { continue }
                result[id] = (path, fingerprint)
            }
        }
        return result
    }

    private static func read(_ path: String, _ fingerprint: FileFingerprint, previous: Session?, clock: CallAnalyticsClock) -> Session {
        var session = Session()
        if let previous, previous.path == path, let old = previous.fingerprint,
           HarnessLogReader.canContinue(from: old, offset: previous.offset, to: fingerprint, path: path) {
            session = previous
        }
        let end = HarnessLogReader.read(path: path, from: session.offset, types: Session.types) { record in
            session.consume(record, clock: clock)
            return true
        }
        session.path = path
        session.inode = fingerprint.inode
        session.size = fingerprint.size
        session.modified = fingerprint.modified
        // 读到损坏的内容时保留已经读出的部分，文件再变就从头读。
        session.offset = end ?? 0
        return session
    }

    private var url: URL {
        URL(fileURLWithPath: homeDirectory).appendingPathComponent(".config/aiusage/usage-archive/harness-ledger-v1.json")
    }

    private func load() -> Archive? {
        guard let data = try? Data(contentsOf: url), let archive = try? JSONDecoder().decode(Archive.self, from: data),
              archive.version == 1 else { return nil }
        return archive
    }

    private func save(_ archive: Archive) {
        guard let data = try? JSONEncoder().encode(archive) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

extension HarnessUsageLedger.Session {
    fileprivate static let types: Set<String> = [
        "session", "session/end-seed", "assistant/message", "assistant/attempt", "request/context", "compaction/summary", "turn/start", "approval/asked",
        "tool/call", "tool/result",
        "tool/ptc-dispatch-start", "tool/ptc-dispatch", "tool/code-dispatch-start", "tool/code-dispatch"
    ]

    fileprivate var record: HarnessUsageLedger.Record {
        .init(days: days, isSubagent: isSubagent, preset: preset, startedDay: startedDay)
    }

    fileprivate var fingerprint: FileFingerprint? {
        modified == 0 ? nil : FileFingerprint(inode: inode, size: size, modified: modified)
    }

    fileprivate mutating func consume(_ record: [String: Any], clock: CallAnalyticsClock) {
        let data = record["data"] as? [String: Any] ?? [:]
        let time = SessionJSON.double(record["time"]) ?? 0
        let day = SessionText.date(epoch: record["time"]).map(clock.dayKey)
        switch record["type"] as? String {
        case "session":
            isSubagent = record["origin"] as? String == "subagent" || (SessionJSON.int(record["delegationDepth"]) ?? 0) > 0
            preset = (record["agentPreset"] as? String).flatMap(ClaudeSessionSource.nonEmpty)
            createdDay = SessionText.date(epoch: record["createdAt"]).map(clock.dayKey)
        case "session/end-seed":
            days = [:]
            open = [:]
            startedDay = nil
        case "assistant/message":
            let source = (data["message"] as? [String: Any])?["source"] as? [String: Any] ?? [:]
            use(data["usage"], provider: source["provider"], model: source["model"], day: day)
            if let day, let route = Self.route(source) { days[day, default: .init()].record(route, failed: false) }
            startedDay = startedDay ?? createdDay ?? day
        case "request/context":
            target = Self.route(data)
        case "assistant/attempt":
            // 没有成功的请求。用户自己打断的不算失败。
            let chunks = (data["stream"] as? [[String: Any]] ?? []).compactMap { $0["chunk"] as? [String: Any] }
            let reason = chunks.last { $0["type"] as? String == "finish" }?["reason"] as? [String: Any]
            if reason?["kind"] as? String == "error", let day, let target { days[day, default: .init()].record(target, failed: true) }
        case "compaction/summary":
            use(data["usage"], provider: data["provider"], model: data["model"], day: day)
        case "turn/start":
            open = [:]
        case "approval/asked":
            if let id = data["callId"] as? String { open[id]?.waited = true }
        case "tool/call":
            begin(id: data["callId"], data, day: day, time: time)
        case "tool/ptc-dispatch-start", "tool/code-dispatch-start":
            begin(id: data["subCallId"], data, day: day, time: time)
        case "tool/result":
            let message = data["message"] as? [String: Any] ?? [:]
            // v3 及以前把结果包在 tool-result 块里，v4 直接写在消息上。
            let result = (message["content"] as? [[String: Any]])?.first { $0["type"] as? String == "tool-result" } ?? message
            finish(id: result["toolCallId"], failed: result["isError"] as? Bool == true, time: time)
        case "tool/ptc-dispatch", "tool/code-dispatch":
            finish(id: data["subCallId"], failed: data["isError"] as? Bool == true, time: time)
        default:
            break
        }
    }

    private static func route(_ source: [String: Any]) -> HarnessUsageLedger.Route? {
        (source["model"] as? String).flatMap(ClaudeSessionSource.nonEmpty).map { .init(provider: source["provider"] as? String ?? "", model: $0) }
    }

    private mutating func use(_ usage: Any?, provider: Any?, model: Any?, day: String?) {
        guard let day, let usage = usage as? [String: Any], let model = (model as? String).flatMap(ClaudeSessionSource.nonEmpty) else { return }
        func value(_ key: String) -> Int { max(0, SessionJSON.int(usage[key]) ?? 0) }
        // 四项互不重叠：inputTokens 不含缓存读写，reasoningTokens 已含在 outputTokens 里。
        let tokens = HarnessUsageLedger.Tokens(input: value("inputTokens"), output: value("outputTokens"),
                                               cacheRead: value("cacheReadTokens"), cacheWrite: value("cacheWriteTokens"), requests: 1)
        guard tokens.total > 0 else { return }
        days[day, default: .init()].usage[.init(provider: provider as? String ?? "", model: model), default: .init()] += tokens
    }

    private mutating func begin(id: Any?, _ data: [String: Any], day: String?, time: Double) {
        guard let day, let name = (data["name"] as? String).flatMap(ClaudeSessionSource.nonEmpty) else { return }
        let call: HarnessUsageLedger.Call
        if let mcp = CallAnalyticsNaming.parseClaudeMCP(name) {
            call = .init(kind: .mcp, name: CallAnalyticsNaming.mcpDisplayName(server: mcp.server, tool: mcp.tool))
        } else if name == "skill" {
            let arguments = data["arguments"] as? [String: Any] ?? SessionJSON.object(data["arguments"] as? String) ?? [:]
            guard let skill = (arguments["name"] as? String).flatMap(ClaudeSessionSource.nonEmpty) else { return }
            call = .init(kind: .skill, name: skill)
        } else {
            call = .init(kind: ["web_search", "web_fetch"].contains(name) ? .webSearch : .builtin, name: name)
        }
        days[day, default: .init()].calls[call, default: .init()].count += 1
        if let id = id as? String { open[id] = OpenCall(day: day, call: call, time: time) }
    }

    private mutating func finish(id: Any?, failed: Bool, time: Double) {
        guard let id = id as? String, let started = open.removeValue(forKey: id) else { return }
        var tally = days[started.day]?.calls[started.call] ?? .init()
        tally.known += 1
        if !failed { tally.succeeded += 1 }
        if !started.waited, time >= started.time, started.time > 0 {
            tally.timed += 1
            tally.milliseconds += time - started.time
        }
        days[started.day]?.calls[started.call] = tally
    }
}

// MARK: - 调用分析

extension HarnessUsageLedger.Snapshot {
    func callDays() -> [String: CallAnalyticsDayBucket] {
        var tallies: [String: [HarnessAgentCall: HarnessUsageLedger.Tally]] = [:]
        var invocations: [String: [String: Int]] = [:]
        for session in sessions {
            let agent = session.isSubagent ? "subagent" : "main"
            for (day, value) in session.days {
                for (call, tally) in value.calls {
                    var total = tallies[day]?[.init(call: call, agent: agent)] ?? .init()
                    total.count += tally.count; total.known += tally.known; total.succeeded += tally.succeeded
                    total.timed += tally.timed; total.milliseconds += tally.milliseconds
                    tallies[day, default: [:]][.init(call: call, agent: agent)] = total
                }
            }
            if let day = session.startedDay {
                invocations[day, default: [:]][session.isSubagent ? session.preset ?? "subagent" : "main", default: 0] += 1
            }
        }
        var result: [String: CallAnalyticsDayBucket] = [:]
        for (day, calls) in tallies {
            result[day, default: .empty].entries = calls.map { key, tally in
                CallAnalyticsEntry(source: source, kind: key.call.kind, name: key.call.name,
                                   server: key.call.kind == .mcp ? key.call.name.split(separator: "/").first.map(String.init) : nil,
                                   agent: key.agent, dayKey: day, count: tally.count, outcomeKnownCount: tally.known,
                                   successCount: tally.succeeded, durationSampleCount: tally.timed, durationMsTotal: tally.milliseconds)
            }
        }
        for (day, agents) in invocations {
            result[day, default: .empty].agentInvocations = agents.map { .init(source: source, agent: $0.key, count: $0.value) }
        }
        return result
    }
}

private struct HarnessAgentCall: Hashable { let call: HarnessUsageLedger.Call, agent: String }
