import Foundation

// MARK: - Session Center · OpenClaw
// 数据来源：$OPENCLAW_STATE_DIR 或 ~/.openclaw 下每个代理一个 agents/<代理>/agent/openclaw-agent.sqlite。
//   • session_nodes：会话键（如 agent:main:main）、名称、置顶与归档
//   • transcript_events：逐条事件，写法与 Pi 相同；大的条目存成 Zstandard（event_zstd）
//   • session_transcript_cold_archives：超过 30 天没动的会话会搬到 sessions/cold/<哈希>.jsonl.zst，库里只剩目录
// 还没换成 SQLite 的旧版把会话放在 agents/<代理>/sessions/*.jsonl，没有数据库时读它们。
// 定时任务、子代理和内部会话不列出，只计入用量。

final class OpenClawSessionSource {
    private let environment: SessionEnvironment
    private let legacy: PiSessionSource
    private var databases: [String: Database] = [:]

    private struct Database {
        var key: [FileFingerprint?] = []
        var sessions: [String: Session] = [:]
        var summaries: [(summary: SessionSummary, open: Bool)] = []
    }

    private struct Session { var lastSequence: Int64 = -1, state = PiSummaryState() }

    init(environment: SessionEnvironment) {
        self.environment = environment
        legacy = PiSessionSource(environment: environment)
    }

    struct Agent { let name: String, database: String, sessions: String }

    static func agents(_ environment: SessionEnvironment) -> [Agent] {
        HarnessSessionSource.entries(of: environment.root(of: .openclaw) + "/agents").map {
            Agent(name: ($0 as NSString).lastPathComponent, database: $0 + "/agent/openclaw-agent.sqlite", sessions: $0 + "/sessions")
        }
    }

    func scan(now: Date = Date()) -> [SessionSummary] {
        var result: [SessionSummary] = [], old: [String] = [], fresh: [String: Database] = [:]
        for agent in Self.agents(environment) {
            guard FileManager.default.fileExists(atPath: agent.database) else {
                old += HarnessSessionSource.entries(of: agent.sessions).filter { $0.hasSuffix(".jsonl") }
                continue
            }
            var database = databases[agent.database] ?? Database()
            let key = SessionSQLite.fingerprint(agent.database)
            // 读不开时保留上次的结果，下次再试。
            if key != database.key, refresh(&database, path: agent.database) { database.key = key }
            fresh[agent.database] = database
            result += database.summaries.map { item in
                var summary = item.summary
                if item.open, now.timeIntervalSince(summary.updatedAt) < SessionText.activityWindow { summary.activity = .working }
                return summary
            }
        }
        databases = fresh
        return result + legacy.scan(files: old, tool: .openclaw, now: now)
    }

    /// 会话键的后半段说明它怎么来的：cron、subagent、hook 等都不是用户自己开的对话。
    static func isInternal(key: String, createdVia: String?) -> Bool {
        if ["spawn", "cron", "internal"].contains(createdVia) { return true }
        let parts = key.split(separator: ":")
        let kind = parts.first == "agent" ? parts.dropFirst(2).first : parts.first
        return ["cron", "subagent", "hook", "acp"].contains(kind.map(String.init) ?? "") || key.contains(":heartbeat")
    }

    private func refresh(_ database: inout Database, path: String) -> Bool {
        guard let db = SessionSQLite(path: path), db.tableExists("session_nodes"), db.tableExists("transcript_events") else { return false }
        let columns = db.columns(of: "session_nodes")
        let wanted = ["session_key", "current_session_id", "entry_json", "updated_at", "created_via", "label", "display_name",
                      "pinned_at", "archived_at", "last_activity_at"].filter(columns.contains)
        let events = OpenClawEvents(db: db, database: path)
        var sessions: [String: Session] = [:]
        var summaries: [(summary: SessionSummary, open: Bool)] = []
        let read = db.query("SELECT \(wanted.joined(separator: ", ")) FROM session_nodes") { row in
            guard let key = row.string("session_key"), let id = row.string("current_session_id"),
                  !Self.isInternal(key: key, createdVia: row.string("created_via")), row.int64("archived_at") == nil else { return }
            var session = database.sessions[id] ?? Session()
            events.read(id, after: &session.lastSequence, restart: { session.state = PiSummaryState() }) { session.state.consume($0) }
            sessions[id] = session
            let entry = SessionJSON.object(row.string("entry_json")) ?? [:]
            let title = [row.string("label") ?? entry["label"] as? String, row.string("display_name") ?? entry["displayName"] as? String]
                .compactMap { $0.flatMap(ClaudeSessionSource.nonEmpty) }.first
            let modified = SessionText.date(epoch: row.int64("last_activity_at") ?? row.int64("updated_at")) ?? .distantPast
            guard var summary = session.state.summary(tool: .openclaw, title: title, locator: .openClaw(database: path), modified: modified) else { return }
            summary.isPinned = row.int64("pinned_at") != nil
            summary.resumeKey = key
            summary.channel = Self.channel(key)
            summaries.append((summary, session.state.hasOpenTurn))
        }
        guard read else { return false }
        database.sessions = sessions
        database.summaries = summaries
        return true
    }

    /// `agent:main:telegram:direct:123` → telegram；本机对话返回 nil。
    static func channel(_ key: String) -> String? {
        let parts = key.split(separator: ":")
        guard parts.first == "agent", parts.count > 3 else { return nil }
        let name = String(parts[2])
        return ["main", "explicit", "dashboard", "tui", "web"].contains(name) ? nil : name
    }

    static func transcript(sessionID: String, database: String, home: String, limit: Int) throws -> SessionTranscript {
        guard let db = SessionSQLite(path: database) else { throw SessionTranscriptError.unreadable }
        let events = OpenClawEvents(db: db, database: database)
        var parents: [String: String?] = [:], leaf: String?
        db.query("SELECT event_id, parent_id FROM transcript_event_identities WHERE session_id = ? ORDER BY seq", [.text(sessionID)]) { row in
            guard let id = row.string("event_id") else { return }
            parents[id] = row.string("parent_id")
            leaf = id
        }
        var last: Int64 = -1, records: [[String: Any]] = []
        events.read(sessionID, after: &last, restart: {}) { records.append($0) }
        guard !records.isEmpty else { throw SessionTranscriptError.unavailable }
        // 冷归档的会话把编号一起搬走了，归档里的条目是全的，直接从条目取。
        if parents.isEmpty {
            for record in records where record["type"] as? String != "session" {
                guard let id = record["id"] as? String else { continue }
                parents[id] = record["parentId"] as? String
                leaf = id
            }
        }
        let active = PiRecords.activePath(leaf: leaf, parents: parents)
        var state = PiTranscriptState(tool: .openclaw, home: home)
        for record in records {
            if let id = record["id"] as? String, record["type"] as? String != "session", !active.contains(id) { continue }
            state.consume(record)
        }
        return state.builder.build(limit: limit)
    }
}

/// 按顺序读一个会话的事件，自动处理压缩条目和冷归档。
struct OpenClawEvents {
    let db: SessionSQLite
    let database: String
    private let decoder = ZstdDecoder()
    private let columns: Set<String>
    private let hasArchives: Bool
    private static let kinds = ["session", "session_info", "model_change", "message", "compaction", "branch_summary", "usage"]

    init(db: SessionSQLite, database: String) {
        self.db = db
        self.database = database
        columns = db.columns(of: "transcript_events")
        hasArchives = db.tableExists("session_transcript_cold_archives")
    }

    /// 只读 last 之后的事件。会话被重置、归档或恢复过（序号倒退）时先调用 restart 再从头读。
    func read(_ session: String, after last: inout Int64, restart: () -> Void, onRecord: ([String: Any]) -> Void) {
        var newest: Int64 = -1
        db.query("SELECT max(seq) AS seq FROM transcript_events WHERE session_id = ?", [.text(session)]) { newest = $0.int64("seq") ?? -1 }
        if newest == last { return }
        var next = last
        if newest < last { restart(); next = -1 }
        if next < 0, hasArchives { readArchive(session, onRecord: onRecord) }
        var fields = ["seq", "event_json"], filter = ""
        if columns.contains("event_zstd") { fields.append("event_zstd") }
        // 系统提示词等占了大半体积又用不到，有类型列时直接跳过。
        if columns.contains("navigation_type") {
            filter = " AND (navigation_type IS NULL OR navigation_type IN (\(Self.kinds.map { "'\($0)'" }.joined(separator: ","))))"
        }
        db.query("SELECT \(fields.joined(separator: ", ")) FROM transcript_events WHERE session_id = ? AND seq > ?\(filter) ORDER BY seq",
                 [.text(session), .int64(next)]) { row in
            autoreleasepool {
                if let text = row.string("event_json") {
                    if let record = SessionJSON.object(text) { onRecord(record) }
                } else if let data = row.data("event_zstd"), let plain = Self.decompress(data, decoder), let record = SessionJSON.object(plain) {
                    onRecord(record)
                }
            }
        }
        last = newest
    }

    private func readArchive(_ session: String, onRecord: ([String: Any]) -> Void) {
        var files: [(name: String, blob: Data?)] = []
        for (table, order) in [("session_transcript_cold_archive_chunks", " ORDER BY chunk_index"), ("session_transcript_cold_archives", "")] where files.isEmpty {
            guard db.tableExists(table) else { continue }
            db.query("SELECT archive_name, archive_blob FROM \(table) WHERE session_id = ?\(order)", [.text(session)]) { row in
                if let name = row.string("archive_name"), !name.contains("/") { files.append((name, row.data("archive_blob"))) }
            }
        }
        // agents/<代理>/agent/库 旁边的 agents/<代理>/sessions/cold
        let directory = ((database as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent + "/sessions/cold/"
        for file in files {
            guard let packed = file.blob ?? FileManager.default.contents(atPath: directory + file.name),
                  let plain = Self.decompress(packed, decoder) else { continue }
            for line in plain.split(separator: UInt8(ascii: "\n")) {
                autoreleasepool {
                    guard let envelope = SessionJSON.object(Data(line)), envelope["kind"] as? String == "event" else { return }
                    if let event = SessionJSON.object((envelope["row"] as? [String: Any])?["event_json"] as? String) { onRecord(event) }
                }
            }
        }
    }

    static func decompress(_ data: Data, _ decoder: ZstdDecoder) -> Data? {
        [UInt8](data).withUnsafeBytes { raw -> Data? in
            var position = 0, plain = Data()
            while position < raw.count {
                guard let length = try? ZstdDecoder.frameLength(in: raw, at: position),
                      (try? decoder.decode(UnsafeRawBufferPointer(rebasing: raw[position..<position + length])) { plain.append(contentsOf: $0) }) != nil
                else { return nil }
                position += length
            }
            return plain
        }
    }
}

/// 同一提供商有几份登录时，OpenClaw 先用哪一份。`openclaw models auth order set` 把顺序存进默认智能体的库里，优先于配置文件。
public enum OpenClawAuthOrder {
    public static func stored(_ environment: SessionEnvironment) -> [String: [String]] {
        let agents = OpenClawSessionSource.agents(environment)
        guard let agent = agents.first(where: { $0.name == "main" }) ?? agents.first, let db = SessionSQLite(path: agent.database), db.tableExists("auth_profile_state") else { return [:] }
        var order: [String: [String]] = [:]
        db.query("SELECT state_json FROM auth_profile_state WHERE state_key = 'primary'") { row in
            guard let text = row.string("state_json"), let root = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return }
            order = root["order"] as? [String: [String]] ?? [:]
        }
        return order
    }
}
