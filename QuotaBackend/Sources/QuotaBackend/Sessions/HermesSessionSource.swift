import Foundation

// MARK: - Session Center · Hermes
// 数据来源：$HERMES_HOME 或 ~/.hermes 的 state.db，以及 profiles/<名称>/state.db（每个命名代理各一份）。只读。
//   • sessions：标题、目录、模型、token 合计、置顶与归档
//   • messages：逐条消息；工具调用在 tool_calls（OpenAI 写法的 JSON），结果是 role = tool 的行
// 上下文压缩后 Hermes 会结束旧会话、另开一条接着聊，这里连成一个。子代理、定时任务、内部会话和已归档的不列出。
// 消息只按编号往后补读，库再大也不必每次重读。

final class HermesSessionSource {
    private let environment: SessionEnvironment
    private var databases: [String: Database] = [:]

    private struct Database {
        var key: [FileFingerprint?] = []
        var lastMessage: Int64 = 0
        var prompts: [String: Prompts] = [:]
        var summaries: [(summary: SessionSummary, open: Bool)] = []
    }

    private struct Prompts {
        var count = 0, first: String?, search = SessionText.SearchBuffer(), seen: Set<Double> = []
    }

    init(environment: SessionEnvironment) { self.environment = environment }

    struct Store { let database: String, profile: String? }

    static func stores(_ environment: SessionEnvironment) -> [Store] {
        let root = environment.root(of: .hermes)
        return ([Store(database: root + "/state.db", profile: nil)] + HarnessSessionSource.entries(of: root + "/profiles").map {
            Store(database: $0 + "/state.db", profile: ($0 as NSString).lastPathComponent)
        }).filter { FileManager.default.fileExists(atPath: $0.database) }
    }

    func scan(now: Date = Date()) -> [SessionSummary] {
        var fresh: [String: Database] = [:], result: [SessionSummary] = []
        for store in Self.stores(environment) {
            var database = databases[store.database] ?? Database()
            let key = SessionSQLite.fingerprint(store.database)
            if key != database.key, refresh(&database, store: store, now: now) { database.key = key }
            fresh[store.database] = database
            result += database.summaries.map { item in
                var summary = item.summary
                if item.open, now.timeIntervalSince(summary.updatedAt) < SessionText.activityWindow { summary.activity = .working }
                return summary
            }
        }
        databases = fresh
        return result
    }

    // MARK: Rows

    struct Row {
        let id: String, source: String, parent: String?, endReason: String?, key: String?
        let started: Double, ended: Double?, active: Double?
        let title: String?, model: String?, directory: String?, branch: String?
        let tokens: Int, pinned: Bool, hidden: Bool
        let branched: Bool, delegated: Bool, reset: Bool
    }

    /// 旧版本缺的列按没有值处理。
    static func rows(_ db: SessionSQLite) -> [String: Row] {
        let columns = db.columns(of: "sessions")
        guard columns.contains("id"), columns.contains("started_at") else { return [:] }
        func marker(_ name: String) -> String {
            columns.contains("model_config")
                ? "CASE WHEN json_valid(model_config) THEN json_extract(model_config, '$.\(name)') END IS NOT NULL AS \(name)" : "0 AS \(name)"
        }
        let wanted = ["id", "source", "parent_session_id", "end_reason", "session_key", "started_at", "ended_at", "last_activity_at", "title",
                      "display_name", "model", "cwd", "git_branch", "input_tokens", "output_tokens", "cache_read_tokens", "cache_write_tokens",
                      "pinned", "archived", "hidden"].filter(columns.contains)
        var rows: [String: Row] = [:]
        db.query("SELECT \((wanted + ["_branched_from", "_delegate_from", "_reset_from"].map(marker)).joined(separator: ", ")) FROM sessions") { row in
            guard let id = row.string("id") else { return }
            func text(_ name: String) -> String? { row.string(name).flatMap(ClaudeSessionSource.nonEmpty) }
            rows[id] = Row(
                id: id, source: text("source") ?? "", parent: text("parent_session_id"), endReason: text("end_reason"), key: text("session_key"),
                started: row.double("started_at") ?? 0, ended: row.double("ended_at"), active: row.double("last_activity_at"),
                title: text("title"), model: text("model"), directory: text("cwd"), branch: text("git_branch"),
                tokens: ["input_tokens", "output_tokens", "cache_read_tokens", "cache_write_tokens"].compactMap { row.int64($0) }.reduce(0) { $0 + Int($1) },
                pinned: row.int64("pinned") == 1, hidden: row.int64("hidden") == 1 || row.int64("archived") == 1,
                branched: row.int64("_branched_from") == 1, delegated: row.int64("_delegate_from") == 1, reset: row.int64("_reset_from") == 1)
        }
        return rows
    }

    private static let resetReasons: Set<String> = ["session_reset", "session_switch", "idle", "daily", "suspended", "resume_pending_expired"]

    enum Relation { case own, continuation, internalRun }

    /// 与上一条会话的关系，规则取自 Hermes 自己的列表。
    static func relation(_ row: Row, in rows: [String: Row]) -> Relation {
        if row.delegated { return .internalRun }
        guard let parent = row.parent.flatMap({ rows[$0] }) else { return .own }
        if row.branched || parent.endReason == "branched" && row.started >= parent.ended ?? .infinity { return .own }
        if row.reset || resetReasons.contains(parent.endReason ?? "") && row.key != nil && row.key == parent.key { return .own }
        return parent.endReason == "compression" && row.source != "tool" ? .continuation : .internalRun
    }

    /// 不是用户自己聊的。
    static let internalSources: Set<String> = ["cron", "subagent", "kanban", "tool"]
    /// 在本机直接开的，其余（telegram、slack…）是聊天渠道。
    private static let localSources: Set<String> = ["", "cli", "tui", "local", "desktop", "web", "webui", "api", "api_server", "acp", "oneshot", "gateway"]

    private func refresh(_ database: inout Database, store: Store, now: Date) -> Bool {
        guard let db = SessionSQLite(path: store.database), db.tableExists("sessions"), db.tableExists("messages") else { return false }
        let rows = Self.rows(db)
        readPrompts(&database, db)

        var next: [String: Row] = [:]
        for row in rows.values.sorted(by: { $0.started < $1.started }) where Self.relation(row, in: rows) == .continuation {
            if let parent = row.parent { next[parent] = row }
        }
        database.summaries = rows.values.compactMap { root in
            guard Self.relation(root, in: rows) == .own, !Self.internalSources.contains(root.source) else { return nil }
            var chain = [root]
            while let following = next[chain.last!.id], !chain.contains(where: { $0.id == following.id }) { chain.append(following) }
            let tip = chain.last!
            // 归档与隐藏以正在用的那一条为准。
            guard !tip.hidden else { return nil }
            let prompts = chain.compactMap { database.prompts[$0.id] }
            let count = prompts.reduce(0) { $0 + $1.count }
            guard count > 0 else { return nil }
            let title = SessionText.title(fromPrompt: chain.reversed().compactMap(\.title).first ?? prompts.compactMap(\.first).first ?? "")
            var search = SessionText.SearchBuffer()
            search.append([title, tip.directory, tip.branch, tip.id].compactMap { $0 }.joined(separator: " "))
            for item in prompts { search.append(item.search.text) }
            let updated = Date(timeIntervalSince1970: [tip.active, tip.ended, tip.started].compactMap { $0 }.max() ?? 0)
            let tokens = chain.reduce(0) { $0 + $1.tokens }
            var summary = SessionSummary(
                tool: .hermes, sessionID: tip.id, title: title.isEmpty ? tip.id : title, directory: tip.directory, gitBranch: tip.branch,
                model: tip.model, createdAt: Date(timeIntervalSince1970: root.started), updatedAt: updated, promptCount: count,
                tokens: tokens > 0 ? tokens : nil, isPinned: chain.contains(where: \.pinned), hasTranscript: true, resumeBlocker: nil,
                searchText: search.text, locator: .hermes(database: store.database, chain: chain.map(\.id)))
            summary.resumeKey = store.profile
            summary.channel = Self.localSources.contains(tip.source) ? nil : tip.source
            let recent = now.timeIntervalSince(updated) < SessionText.activityWindow
            return (summary, recent && tip.ended == nil && Self.hasOpenTurn(tip.id, db))
        }
        return true
    }

    private func readPrompts(_ database: inout Database, _ db: SessionSQLite) {
        var newest: Int64 = 0
        db.query("SELECT max(id) AS id FROM messages") { newest = $0.int64("id") ?? 0 }
        // 编号倒退说明库被换过或压缩重建过，从头来。
        if newest < database.lastMessage { database.lastMessage = 0; database.prompts = [:] }
        guard newest > database.lastMessage else { return }
        var prompts = database.prompts
        HermesMessages.query(db, where: "id > \(database.lastMessage) AND role = 'user'") { message in
            guard let text = message.prompt else { return }
            var item = prompts[message.session] ?? Prompts()
            // 压缩上下文时保留的消息会原样再写一遍。
            guard item.seen.insert(message.time).inserted else { return }
            item.count += 1
            item.first = item.first ?? text
            item.search.append(text)
            prompts[message.session] = item
        }
        database.prompts = prompts
        database.lastMessage = newest
    }

    private static func hasOpenTurn(_ session: String, _ db: SessionSQLite) -> Bool {
        var open = false
        db.query("SELECT role, tool_calls FROM messages WHERE session_id = ? AND active = 1 ORDER BY id DESC LIMIT 1", [.text(session)]) { row in
            open = row.string("role") != "assistant" || (row.string("tool_calls") ?? "[]").count > 2
        }
        return open
    }

    // MARK: Transcript

    static func transcript(database: String, chain: [String], directory: String?, home: String, limit: Int) throws -> SessionTranscript {
        guard let db = SessionSQLite(path: database) else { throw SessionTranscriptError.unreadable }
        var builder = TranscriptBuilder(), seen = Set<String>(), found = false
        for session in chain {
            HermesMessages.query(db, where: "session_id = ?", [.text(session)]) { message in
                guard seen.insert("\(message.role)\(message.time)\(message.callID ?? "")").inserted else { return }
                found = true
                let date = Date(timeIntervalSince1970: message.time)
                if message.isSummary { builder.notice(.contextCompacted, date: date); return }
                switch message.role {
                case "user":
                    if let text = message.prompt { builder.prompt(text, date: date) }
                case "assistant":
                    builder.reply(SessionText.clean(message.text), date: date)
                    for call in message.calls {
                        builder.step(ToolStepFactory.make(name: call.name, input: call.arguments, base: directory, home: home), callID: call.id, date: date)
                    }
                case "tool":
                    if let id = message.callID, let note = message.failure { builder.markFailed(callID: id, note: note) }
                default:
                    break
                }
            }
        }
        guard found else { throw SessionTranscriptError.unavailable }
        return builder.build(limit: limit)
    }
}

/// messages 表的一行。会话正文与用量账本共用。
struct HermesMessages {
    struct Call { let id: String?, name: String, arguments: [String: Any] }

    let id: Int64, session: String, role: String, time: Double
    let text: String
    let callID: String?
    let calls: [Call]
    let isSummary: Bool
    /// 人写的提问；系统代发的通知、只旁听没有点名的群消息返回 nil。
    let prompt: String?

    private static let promptKinds: Set<String> = ["", "steer", "skill_invocation", "plain"]
    private static let structured = Data("\0json:".utf8)

    /// 按编号升序。撤回的消息不返回，压缩前的历史保留。
    static func query(_ db: SessionSQLite, where condition: String, _ values: [BindValue] = [], onRow: (HermesMessages) -> Void) {
        let columns = db.columns(of: "messages")
        let wanted = ["id", "session_id", "role", "content", "tool_call_id", "tool_calls", "timestamp", "display_kind", "observed", "_compressed_summary"]
            .filter(columns.contains)
        let alive = columns.contains("active") ? " AND (active = 1\(columns.contains("compacted") ? " OR compacted = 1" : ""))" : ""
        db.query("SELECT \(wanted.joined(separator: ", ")) FROM messages WHERE \(condition)\(alive) ORDER BY id", values) { row in
            autoreleasepool {
                guard let session = row.string("session_id"), let role = row.string("role") else { return }
                let text = text(row.data("content"))
                let kind = row.string("display_kind") ?? "", isSummary = row.int64("_compressed_summary") == 1
                let isPrompt = role == "user" && !isSummary && row.int64("observed") != 1 && promptKinds.contains(kind)
                onRow(HermesMessages(
                    id: row.int64("id") ?? 0, session: session, role: role, time: row.double("timestamp") ?? 0, text: text,
                    callID: row.string("tool_call_id"), calls: calls(row.string("tool_calls")), isSummary: isSummary,
                    prompt: isPrompt ? ClaudeSessionSource.nonEmpty(SessionText.clean(text)) : nil))
            }
        }
    }

    /// 图文混排的内容存成带前缀的 JSON。
    private static func text(_ data: Data?) -> String {
        guard let data else { return "" }
        guard data.starts(with: structured) else { return String(decoding: data, as: UTF8.self) }
        let value = try? JSONSerialization.jsonObject(with: data.dropFirst(structured.count), options: .fragmentsAllowed)
        if let text = value as? String { return text }
        return (value as? [[String: Any]] ?? []).compactMap { part in
            (part["text"] as? String) ?? ((part["type"] as? String)?.contains("image") == true ? "[image]" : nil)
        }.joined(separator: "\n")
    }

    private static func calls(_ text: String?) -> [Call] {
        guard let data = text?.data(using: .utf8), let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            let function = item["function"] as? [String: Any] ?? item
            guard let name = function["name"] as? String, !name.isEmpty else { return nil }
            let arguments = function["arguments"] as? [String: Any] ?? SessionJSON.object(function["arguments"] as? String) ?? [:]
            return Call(id: (item["id"] ?? item["call_id"]) as? String, name: name, arguments: arguments)
        }
    }

    /// 工具结果是一段 JSON：命令带 exit_code，出错时带 error 或 success: false。
    var failure: String? {
        guard role == "tool", let result = SessionJSON.object(text) else { return nil }
        let error = (result["error"] as? String).flatMap(ClaudeSessionSource.nonEmpty)
        let code = SessionJSON.int(result["exit_code"]) ?? 0
        guard error != nil || code != 0 || result["success"] as? Bool == false else { return nil }
        let output = (result["output"] as? String).flatMap { SessionText.lastLine($0, limit: 200) }
        return SessionText.oneLine(error ?? output ?? (code != 0 ? "exit \(code)" : "failed"), limit: 200)
    }
}
