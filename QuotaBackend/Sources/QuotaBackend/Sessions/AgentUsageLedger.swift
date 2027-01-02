import Foundation

// MARK: - Pi / OpenClaw / Hermes 用量与调用账本
// 与 HarnessUsageLedger 做同样的事：从会话里记下每天的 token、金额和工具调用，「用量统计」和「调用分析」读同一份账。
// 会话被删除后，已经记下的仍然保留；有变化时只补读新增的部分。
//   • Pi、OpenClaw：每条回答都带用量和客户端算好的金额（没配价格时为 0，改由价目表估算）。
//   • Hermes：库里只有每个会话、每个模型的累计值。两次读取之间的增量，按这段时间里各天的回答条数分摊。
// 不重复计：分叉出来的会话带着原会话的历史，早于自己创建时间的内容属于原会话；重写历史时再写一遍的消息也跳过。
// OpenClaw 借 Claude Code、Codex 的命令行完成的回答，已经记在它们自己的日志里，不再计用量。
// 存放位置：~/.config/aiusage/usage-archive/<工具>-ledger-v1.json。

public final class AgentUsageLedger: @unchecked Sendable {
    public static let tools: [SessionTool] = [.pi, .openclaw, .hermes]
    public static let all = tools.map { AgentUsageLedger($0) }
    public static func shared(_ tool: SessionTool) -> AgentUsageLedger? { all.first { $0.tool == tool } }

    typealias Tokens = HarnessUsageLedger.Tokens
    typealias Route = HarnessUsageLedger.Route
    typealias Call = HarnessUsageLedger.Call
    typealias Record = HarnessUsageLedger.Record

    fileprivate struct Session: Codable {
        var record = Record()
        /// 早于这一刻的内容是从别的会话带过来的。
        var ownSince: Double = 0
        var open: [String: OpenCall] = [:]
        /// Pi：读到的文件位置。
        var path = "", inode: UInt64 = 0, size: UInt64 = 0, modified: Int64 = 0, offset: UInt64 = 0
        /// OpenClaw：读到的事件序号。
        var sequence: Int64 = -1
        /// Hermes：已经记过的最新一条回答的时间。压缩上下文时保留的消息会带着原来的时间再写一遍，靠它跳过。
        var newest: Double = 0
        /// Pi、OpenClaw：成败已经从头数过。旧账本没记，第一次读到时补数一遍。
        var hasOutcomes: Bool?
        /// Hermes：上次看到的累计值，按模型来源分开。
        var totals: [String: Tokens] = [:]

        struct OpenCall: Codable { let day: String, call: Call, time: Double }
    }

    private struct Archive: Codable {
        var version = 1
        var sessions: [String: Session] = [:]
        /// Hermes：每个库已经读到的消息编号。
        var messages: [String: Int64] = [:]
        /// Hermes：全局代理用过的入口地址。改了端口之后，旧会话仍要认得出来。
        var globalAddresses: Set<String>?
    }

    public let tool: SessionTool
    let homeDirectory: String
    private let environment: SessionEnvironment
    private let timeZone: TimeZone?
    private let lock = NSLock()
    private var archive: Archive?
    private var keys: [String: [FileFingerprint?]] = [:]

    /// timeZone 为 nil 时跟随系统。
    public init(_ tool: SessionTool, homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
                environment: [String: String] = ProcessInfo.processInfo.environment, timeZone: TimeZone? = nil) {
        self.tool = tool
        self.homeDirectory = homeDirectory
        self.environment = SessionEnvironment(homeDirectory: homeDirectory, variables: environment)
        self.timeZone = timeZone
    }

    /// 补读有变化的会话，返回全部会话的记录（含已删除的）。读文件，不要在主线程调用。
    func refresh() -> HarnessUsageLedger.Snapshot {
        lock.lock()
        defer { lock.unlock() }
        // 换了时区不重算：旧日子已经按当时的时区记下，删掉的会话也没法重读。
        let clock = CallAnalyticsClock(timeZone: timeZone ?? .current)
        var archive = self.archive ?? load() ?? Archive()
        let available: Bool, changed: Bool
        switch tool {
        case .openclaw: (available, changed) = readOpenClaw(&archive, clock)
        case .hermes: (available, changed) = readHermes(&archive, clock)
        default: (available, changed) = readFiles(PiSessionSource.files(environment), &archive, clock)
        }
        self.archive = archive
        if changed { save(archive) }
        return .init(source: source, isAvailable: available, sessions: archive.sessions.values.map(\.record))
    }

    /// 只更新账本，供后台定时记录。
    public func sync() { _ = refresh() }

    private var source: CallSourceKind {
        switch tool {
        case .openclaw: .openclaw
        case .hermes: .hermes
        default: .pi
        }
    }

    // MARK: Pi

    private static let needles = ["session", "usage", "compaction", "branch_summary", "message"].map { Data("\"type\":\"\($0)\"".utf8) }

    private func readFiles(_ files: [String], _ archive: inout Archive, _ clock: CallAnalyticsClock) -> (Bool, Bool) {
        var changed = false
        for path in files {
            guard let new = FileFingerprint(path: path) else { continue }
            // 文件名里有会话 ID，移动目录后还是同一个。
            let id = (path as NSString).lastPathComponent
            let old = archive.sessions[id]
            let seen = old.map { FileFingerprint(inode: $0.inode, size: $0.size, modified: $0.modified) }
            guard old?.path != path || seen != new || old?.hasOutcomes != true else { continue }
            var session = Session()
            if let old, let seen, old.path == path, ClaudeSessionSource.canContinue(from: seen, offset: old.offset, to: new, path: path) { session = old }
            let counted = session.hasOutcomes == true || session.offset == 0
            if !counted {
                _ = SessionLineReader.read(path: path, from: 0, needles: Self.needles, maxLineBytes: PiSessionSource.maxLineBytes) { line in
                    guard let record = SessionJSON.object(line) else { return false }
                    session.judge(record, clock: clock)
                    return true
                }
            }
            let end = SessionLineReader.read(path: path, from: session.offset, needles: Self.needles, maxLineBytes: PiSessionSource.maxLineBytes) { line in
                guard let record = SessionJSON.object(line) else { return false }
                session.consume(record, tool: tool, clock: clock)
                if counted { session.judge(record, clock: clock) }
                return true
            }
            session.hasOutcomes = true
            session.path = path; session.inode = new.inode; session.size = new.size; session.modified = new.modified; session.offset = end ?? 0
            archive.sessions[id] = session
            changed = true
        }
        return (!files.isEmpty, changed)
    }

    // MARK: OpenClaw

    private func readOpenClaw(_ archive: inout Archive, _ clock: CallAnalyticsClock) -> (Bool, Bool) {
        var available = false, changed = false, old: [String] = []
        for agent in OpenClawSessionSource.agents(environment) {
            guard FileManager.default.fileExists(atPath: agent.database) else {
                old += HarnessSessionSource.entries(of: agent.sessions).filter { $0.hasSuffix(".jsonl") }
                continue
            }
            available = true
            let key = SessionSQLite.fingerprint(agent.database)
            guard keys[agent.database] != key, let db = SessionSQLite(path: agent.database), db.tableExists("transcript_events") else { continue }
            let events = OpenClawEvents(db: db, database: agent.database)
            var ids: [(id: String, key: String?)] = []
            // 一个会话键换过几次会话时，每一段都要算。
            let windows = db.tableExists("session_windows")
            let read = db.query(windows ? "SELECT session_id, session_key FROM session_windows" : "SELECT DISTINCT session_id FROM transcript_events") { row in
                if let id = row.string("session_id") { ids.append((id, row.string("session_key"))) }
            }
            for item in ids {
                let id = agent.name + "/" + item.id
                var session = archive.sessions[id] ?? Session()
                var sequence = session.sequence
                // 序号倒退说明历史被清理过；已经记下的不作废，也不重读剩下的，免得重复。
                let counted = session.hasOutcomes == true || sequence < 0
                if !counted {
                    var start: Int64 = -1
                    events.read(item.id, after: &start, restart: {}) { session.judge($0, clock: clock) }
                }
                events.read(item.id, after: &sequence, restart: { session.open = [:]; session.ownSince = .infinity }) {
                    session.consume($0, tool: tool, clock: clock)
                    if counted { session.judge($0, clock: clock) }
                }
                guard session.sequence != sequence || session.hasOutcomes != true else { continue }
                session.hasOutcomes = true
                session.sequence = sequence
                if session.ownSince == .infinity { session.ownSince = Date().timeIntervalSince1970 * 1000 }
                if let key = item.key { session.record.isSubagent = key.contains(":subagent:") }
                archive.sessions[id] = session
                changed = true
            }
            if read { keys[agent.database] = key }
        }
        let files = readFiles(old, &archive, clock)
        return (available || files.0, changed || files.1)
    }

    // MARK: Hermes

    private func readHermes(_ archive: inout Archive, _ clock: CallAnalyticsClock) -> (Bool, Bool) {
        let stores = HermesSessionSource.stores(environment)
        var changed = false
        if let address = AgentGlobalRoute.address(of: .hermes, homeDirectory: homeDirectory), archive.globalAddresses?.contains(address) != true {
            archive.globalAddresses = (archive.globalAddresses ?? []).union([address])
            changed = true
        }
        for store in stores {
            let key = SessionSQLite.fingerprint(store.database)
            guard keys[store.database] != key, let db = SessionSQLite(path: store.database), db.tableExists("sessions"), db.tableExists("messages") else { continue }
            let prefix = (store.profile ?? "") + "/", rows = HermesSessionSource.rows(db)
            var newest: Int64 = 0, last = archive.messages[store.database] ?? 0
            db.query("SELECT max(id) AS id FROM messages") { newest = $0.int64("id") ?? 0 }
            if newest < last { last = newest }
            var replies: [String: [String: Int]] = [:], touched: [String: Session] = [:]
            func session(_ id: String) -> Session {
                if let known = touched[id] ?? archive.sessions[prefix + id] { return known }
                var new = Session()
                if let row = rows[id] {
                    let relation = HermesSessionSource.relation(row, in: rows)
                    new.record.isSubagent = relation == .internalRun && row.parent != nil
                    // 压缩后另开的那条是同一个对话，不另算一个会话。
                    if relation != .continuation, row.started > 0 { new.record.startedDay = clock.dayKey(Date(timeIntervalSince1970: row.started)) }
                }
                return new
            }
            HermesMessages.query(db, where: "id > \(last) AND role IN ('assistant', 'tool')") { message in
                let day = clock.dayKey(Date(timeIntervalSince1970: message.time))
                if message.role == "assistant" {
                    var item = session(message.session)
                    guard message.time > item.newest else { return }
                    item.newest = message.time
                    replies[message.session, default: [:]][day, default: 0] += 1
                    for call in message.calls { item.begin(id: call.id, name: call.name, arguments: call.arguments, tool: tool, day: day, time: message.time * 1000) }
                    touched[message.session] = item
                } else if let id = message.callID {
                    var item = session(message.session)
                    item.finish(id: id, failed: message.failure != nil, time: message.time * 1000, duration: nil)
                    touched[message.session] = item
                }
            }
            for (id, routes) in Self.hermesTotals(db, globalAddresses: archive.globalAddresses ?? []) {
                var item = session(id)
                guard item.apply(routes, replies: replies[id] ?? [:], clock: clock) else { continue }
                touched[id] = item
            }
            for (id, item) in touched { archive.sessions[prefix + id] = item }
            archive.messages[store.database] = newest
            keys[store.database] = key
            changed = changed || !touched.isEmpty || newest != last
        }
        return (!stores.isEmpty, changed)
    }

    fileprivate struct HermesTotal { let route: Route, tokens: Tokens, lastSeen: Double }

    /// 每个会话按模型的累计用量。旧版本没有明细表时退回会话上的合计。
    private static func hermesTotals(_ db: SessionSQLite, globalAddresses: Set<String>) -> [String: [HermesTotal]] {
        let detailed = db.tableExists("session_model_usage"), table = detailed ? "session_model_usage" : "sessions"
        let columns = db.columns(of: table)
        let wanted = ["id", "session_id", "model", "billing_provider", "billing_base_url", "input_tokens", "output_tokens", "cache_read_tokens",
                      "cache_write_tokens", "api_call_count", "estimated_cost_usd", "actual_cost_usd", "last_seen", "ended_at", "started_at"].filter(columns.contains)
        var result: [String: [HermesTotal]] = [:]
        db.query("SELECT \(wanted.joined(separator: ", ")) FROM \(table)") { row in
            guard let id = row.string(detailed ? "session_id" : "id"), let model = row.string("model").flatMap(ClaudeSessionSource.nonEmpty) else { return }
            func value(_ name: String) -> Int { max(0, Int(row.int64(name) ?? 0)) }
            let actual = row.double("actual_cost_usd") ?? 0, estimated = row.double("estimated_cost_usd") ?? 0
            let cost = actual > 0 ? actual : estimated > 0 ? estimated : nil
            let tokens = Tokens(input: value("input_tokens"), output: value("output_tokens"), cacheRead: value("cache_read_tokens"),
                                cacheWrite: value("cache_write_tokens"), requests: value("api_call_count"), cost: cost)
            guard tokens.total > 0 else { return }
            // 自定义接口统一记成 custom，用地址才分得清是哪一家。
            let name = row.string("billing_provider") ?? "", address = row.string("billing_base_url") ?? ""
            let isGlobal = globalAddresses.contains { address.contains("://\($0)") }
            let provider = isGlobal ? AgentGlobalRoute.provider : ["", "custom"].contains(name) && !address.isEmpty ? address : name
            result[id, default: []].append(.init(route: Route(provider: provider, model: model, isPriced: cost == nil ? nil : true), tokens: tokens,
                                                 lastSeen: row.double("last_seen") ?? row.double("ended_at") ?? row.double("started_at") ?? 0))
        }
        return result
    }

    // MARK: Archive

    private var url: URL {
        URL(fileURLWithPath: homeDirectory).appendingPathComponent(".config/aiusage/usage-archive/\(tool.rawValue)-ledger-v1.json")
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

extension AgentUsageLedger.Session {
    /// Pi 与 OpenClaw 的一条记录。
    fileprivate mutating func consume(_ entry: [String: Any], tool: SessionTool, clock: CallAnalyticsClock) {
        let time = (SessionText.date(iso: entry["timestamp"] as? String)?.timeIntervalSince1970 ?? 0) * 1000
        if entry["type"] as? String == "session" {
            if entry["parentSession"] != nil { ownSince = time }
            record.startedDay = record.startedDay ?? (time > 0 ? clock.dayKey(Date(timeIntervalSince1970: time / 1000)) : nil)
            return
        }
        guard time >= ownSince, time > 0, entry["supersedesEntryId"] == nil else { return }
        let day = clock.dayKey(Date(timeIntervalSince1970: time / 1000))
        guard entry["type"] as? String == "message" else {
            use(entry["usage"], provider: entry["provider"], model: entry["model"], day: day)
            return
        }
        guard let message = entry["message"] as? [String: Any] else { return }
        switch message["role"] as? String {
        case "user":
            open = [:]
            if let skill = PiRecords.expandedSkill(PiRecords.text(message["content"])) { tally(.init(kind: .skill, name: skill), day: day) }
        case "assistant":
            if !Self.isLoggedElsewhere(message) {
                use(message["usage"], provider: message["provider"], model: message["responseModel"] ?? message["model"], day: day)
            }
            for block in message["content"] as? [[String: Any]] ?? [] where block["type"] as? String == "toolCall" {
                begin(id: block["id"] as? String, name: block["name"] as? String ?? "", arguments: block["arguments"] as? [String: Any] ?? [:],
                      tool: tool, day: day, time: SessionJSON.double(message["timestamp"]) ?? time)
            }
        case "toolResult":
            let duration = SessionJSON.double(message["durationMs"]) ?? SessionJSON.double((message["details"] as? [String: Any])?["durationMs"])
            finish(id: message["toolCallId"] as? String ?? "", failed: PiRecords.failure(message) != nil, time: time, duration: duration)
            // 脚本里调用的工具；结果直接写在记录里。
            for nested in (message["nestedCalls"] as? [String: Any])?["calls"] as? [[String: Any]] ?? [] {
                let id = "nested/" + (nested["id"] as? String ?? "")
                begin(id: id, name: nested["name"] as? String ?? "", arguments: nested["arguments"] as? [String: Any] ?? [:], tool: tool, day: day, time: time)
                if nested["status"] as? String == "unfinished" { open[id] = nil } else {
                    finish(id: id, failed: nested["status"] as? String == "error", time: 0, duration: SessionJSON.double(nested["durationMs"]))
                }
            }
        default:
            break
        }
    }

    /// 这条回答成没成。用户自己打断的不算失败。
    fileprivate mutating func judge(_ entry: [String: Any], clock: CallAnalyticsClock) {
        let time = (SessionText.date(iso: entry["timestamp"] as? String)?.timeIntervalSince1970 ?? 0) * 1000
        guard entry["type"] as? String == "message", time >= ownSince, time > 0, entry["supersedesEntryId"] == nil,
              let message = entry["message"] as? [String: Any], message["role"] as? String == "assistant", !Self.isLoggedElsewhere(message),
              let model = (message["model"] as? String).flatMap(ClaudeSessionSource.nonEmpty), message["stopReason"] as? String != "aborted" else { return }
        record.days[clock.dayKey(Date(timeIntervalSince1970: time / 1000)), default: .init()]
            .record(.init(provider: message["provider"] as? String ?? "", model: model), failed: message["stopReason"] as? String == "error")
    }

    /// OpenClaw 可以借别的命令行工具来回答，记成 `api: "cli"`。Claude Code 和 Codex 自己的日志里已经有这笔用量，
    /// 其余的（如 Gemini CLI）没有别处统计，照常计入。
    static func isLoggedElsewhere(_ message: [String: Any]) -> Bool {
        guard message["api"] as? String == "cli", let provider = message["provider"] as? String else { return false }
        return ["anthropic", "claude", "openai", "codex"].contains(where: provider.hasPrefix)
    }

    private mutating func use(_ usage: Any?, provider: Any?, model: Any?, day: String) {
        guard let usage = usage as? [String: Any], let model = (model as? String).flatMap(ClaudeSessionSource.nonEmpty) else { return }
        func value(_ key: String) -> Int { max(0, SessionJSON.int(usage[key]) ?? 0) }
        let cost = SessionJSON.double((usage["cost"] as? [String: Any])?["total"]).flatMap { $0 > 0 ? $0 : nil }
        let tokens = AgentUsageLedger.Tokens(input: value("input"), output: value("output"), cacheRead: value("cacheRead"),
                                             cacheWrite: value("cacheWrite"), requests: 1, cost: cost)
        guard tokens.total > 0 else { return }
        let route = AgentUsageLedger.Route(provider: provider as? String ?? "", model: model, isPriced: cost == nil ? nil : true)
        record.days[day, default: .init()].usage[route, default: .init()] += tokens
    }

    fileprivate mutating func begin(id: String?, name: String, arguments: [String: Any], tool: SessionTool, day: String, time: Double) {
        guard !name.isEmpty, id.map({ open[$0] == nil }) ?? true else { return }
        let call = Self.call(PiRecords.toolName(name, tool: tool), arguments)
        record.days[day, default: .init()].calls[call, default: .init()].count += 1
        if let id { open[id] = OpenCall(day: day, call: call, time: time) }
    }

    private mutating func tally(_ call: AgentUsageLedger.Call, day: String) {
        record.days[day, default: .init()].calls[call, default: .init()].count += 1
    }

    fileprivate mutating func finish(id: String, failed: Bool, time: Double, duration: Double?) {
        guard let started = open.removeValue(forKey: id) else { return }
        var tally = record.days[started.day]?.calls[started.call] ?? .init()
        tally.known += 1
        if !failed { tally.succeeded += 1 }
        // 工具自己计时的最准；否则用两条记录的间隔，其中可能包含等用户批准的时间，超过 10 分钟的不要。
        let elapsed = duration ?? (time > started.time ? time - started.time : nil)
        if let elapsed, elapsed >= 0, duration != nil || elapsed < 600_000 {
            tally.timed += 1
            tally.milliseconds += elapsed
        }
        record.days[started.day]?.calls[started.call] = tally
    }

    static func call(_ name: String, _ arguments: [String: Any]) -> AgentUsageLedger.Call {
        if let mcp = CallAnalyticsNaming.parseClaudeMCP(name) {
            return .init(kind: .mcp, name: CallAnalyticsNaming.mcpDisplayName(server: mcp.server, tool: mcp.tool))
        }
        if name == "skill_view", let skill = (arguments["name"] as? String).flatMap(ClaudeSessionSource.nonEmpty) {
            return .init(kind: .skill, name: skill.split(separator: "/").last.map(String.init) ?? skill)
        }
        // Pi 与 OpenClaw 没有专门的技能工具：读一份 SKILL.md 就是在用这个技能。
        if name == "read", let path = arguments["path"] as? String, path.hasSuffix("/SKILL.md") {
            return .init(kind: .skill, name: ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent)
        }
        let web: Set<String> = ["web_search", "web_fetch", "web_extract"]
        return .init(kind: web.contains(name) ? .webSearch : .builtin, name: name)
    }

    /// Hermes：把累计值的增量摊到这段时间里有回答的各天。返回有没有变化。
    fileprivate mutating func apply(_ routes: [AgentUsageLedger.HermesTotal], replies: [String: Int], clock: CallAnalyticsClock) -> Bool {
        var changed = false
        // 同一模型不同用途（对话、起标题…）各占一行，先合起来。
        var current: [AgentUsageLedger.Route: (tokens: AgentUsageLedger.Tokens, lastSeen: Double)] = [:]
        for item in routes {
            var sum = current[item.route] ?? (.init(), 0)
            sum.tokens += item.tokens
            sum.lastSeen = max(sum.lastSeen, item.lastSeen)
            current[item.route] = sum
        }
        for (route, value) in current {
            let key = "\(route.provider)\n\(route.model)\n\(route.isPriced == true)"
            let before = totals[key] ?? .init()
            guard value.tokens != before else { continue }
            totals[key] = value.tokens
            changed = true
            let delta = AgentUsageLedger.Tokens(
                input: value.tokens.input - before.input, output: value.tokens.output - before.output,
                cacheRead: value.tokens.cacheRead - before.cacheRead, cacheWrite: value.tokens.cacheWrite - before.cacheWrite,
                requests: value.tokens.requests - before.requests, cost: value.tokens.cost.map { max(0, $0 - (before.cost ?? 0)) })
            // 累计值变小说明 Hermes 重新计过，记住新值，不倒扣。
            guard delta.total > 0, delta.input >= 0, delta.output >= 0, delta.cacheRead >= 0, delta.cacheWrite >= 0 else { continue }
            let days = replies.isEmpty ? [clock.dayKey(Date(timeIntervalSince1970: value.lastSeen)): 1] : replies
            for (day, tokens) in AgentUsageLedger.split(delta, by: days) { record.days[day, default: .init()].usage[route, default: .init()] += tokens }
        }
        return changed
    }
}

extension AgentUsageLedger {
    /// 按权重拆开；取整的余数归最后一天，合计不变。
    static func split(_ value: AgentUsageLedger.Tokens, by weights: [String: Int]) -> [String: AgentUsageLedger.Tokens] {
        let days = weights.keys.sorted(), total = Double(max(1, weights.values.reduce(0, +)))
        var result: [String: AgentUsageLedger.Tokens] = [:], rest = value
        for day in days.dropLast() {
            let share = Double(weights[day] ?? 0) / total
            func part(_ value: Int) -> Int { Int(Double(value) * share) }
            let piece = AgentUsageLedger.Tokens(input: part(value.input), output: part(value.output), cacheRead: part(value.cacheRead),
                                                cacheWrite: part(value.cacheWrite), requests: part(value.requests), cost: value.cost.map { $0 * share })
            rest.input -= piece.input; rest.output -= piece.output; rest.cacheRead -= piece.cacheRead
            rest.cacheWrite -= piece.cacheWrite; rest.requests -= piece.requests
            rest.cost = rest.cost.map { $0 - (piece.cost ?? 0) }
            result[day] = piece
        }
        if let last = days.last { result[last] = rest }
        return result
    }
}
