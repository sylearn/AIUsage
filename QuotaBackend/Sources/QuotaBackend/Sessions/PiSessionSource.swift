import Foundation

// MARK: - Session Center · Pi
// 数据来源：$PI_CODING_AGENT_DIR 或 ~/.pi/agent 下的 sessions/--<目录>--/<时间>_<会话 ID>.jsonl，只会追加。
// 会话目录可以用 PI_CODING_AGENT_SESSION_DIR 或 settings.json 的 sessionDir 改到别处。
// 旧版 OpenClaw（还没换成 SQLite 时）的会话文件是同一种格式，也由这里读。
// 「进行中」：最后一轮还没有收到回答，且 30 分钟内有动静。

final class PiSessionSource {
    private let environment: SessionEnvironment
    private var cache: [String: Entry] = [:]

    private struct Entry {
        let fingerprint: FileFingerprint, offset: UInt64, state: PiSummaryState
    }

    init(environment: SessionEnvironment) { self.environment = environment }

    func scan(now: Date = Date()) -> [SessionSummary] {
        let files = Self.files(environment)
        return scan(files: files, now: now)
    }

    func scan(files: [String], tool: SessionTool = .pi, now: Date) -> [SessionSummary] {
        var fresh: [String: Entry] = [:]
        for path in files {
            guard let fingerprint = FileFingerprint(path: path) else { continue }
            if let cached = cache[path], cached.fingerprint == fingerprint { fresh[path] = cached; continue }
            fresh[path] = Self.read(path, fingerprint, previous: cache[path])
        }
        cache = fresh
        return fresh.compactMap { path, entry in
            let modified = Date(timeIntervalSince1970: Double(entry.fingerprint.modified) / 1_000_000_000)
            guard var summary = entry.state.summary(tool: tool, title: nil, locator: .piLog(path), modified: modified) else { return nil }
            if entry.state.hasOpenTurn, now.timeIntervalSince(max(modified, summary.updatedAt)) < SessionText.activityWindow { summary.activity = .working }
            return summary
        }
    }

    static func directory(_ environment: SessionEnvironment) -> String {
        func expand(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value.hasPrefix("~/") ? environment.homeDirectory + value.dropFirst() : value.hasPrefix("/") ? value : nil
        }
        let root = environment.root(of: .pi)
        let settings = FileManager.default.contents(atPath: root + "/settings.json").flatMap { String(data: $0, encoding: .utf8) }
            .flatMap { JSONCEditor.parseObject($0) }
        return expand(environment.variables["PI_CODING_AGENT_SESSION_DIR"]) ?? expand(settings?["sessionDir"] as? String) ?? root + "/sessions"
    }

    /// 默认按项目目录分一层；自定义目录可能直接放在里面。
    static func files(_ environment: SessionEnvironment) -> [String] {
        HarnessSessionSource.entries(of: directory(environment)).flatMap { path in
            path.hasSuffix(".jsonl") ? [path] : HarnessSessionSource.entries(of: path).filter { $0.hasSuffix(".jsonl") }
        }
    }

    // MARK: Files

    static let maxLineBytes = 16 * 1024 * 1024
    private static let toolResult = Data("\"role\":\"toolResult\"".utf8)
    private static let needles = ["session", "session_info", "model_change", "usage", "compaction", "branch_summary", "message"]
        .map { Data("\"type\":\"\($0)\"".utf8) }

    private static func read(_ path: String, _ fingerprint: FileFingerprint, previous: Entry?) -> Entry {
        var state = PiSummaryState(), offset: UInt64 = 0
        if let previous, ClaudeSessionSource.canContinue(from: previous.fingerprint, offset: previous.offset, to: fingerprint, path: path) {
            state = previous.state
            offset = previous.offset
        }
        let end = SessionLineReader.read(path: path, from: offset, needles: needles, maxLineBytes: maxLineBytes) { line in
            // 角色写在消息开头，前 400 字节里一定有。
            let head = line.prefix(400)
            if head.range(of: toolResult) != nil {
                guard line.last == UInt8(ascii: "}") else { return false }
                state.toolFinished(at: timestamp(in: head))
                return true
            }
            guard let record = SessionJSON.object(line) else { return false }
            state.consume(record)
            return true
        }
        return Entry(fingerprint: fingerprint, offset: end ?? 0, state: state)
    }

    private static let timestampKey = Data("\"timestamp\":\"".utf8)

    private static func timestamp(in head: Data) -> Date? {
        guard let key = head.range(of: timestampKey), let end = head[key.upperBound...].firstIndex(of: UInt8(ascii: "\"")) else { return nil }
        return SessionText.date(iso: String(data: head[key.upperBound..<end], encoding: .utf8))
    }

    static func transcript(path: String, tool: SessionTool = .pi, home: String, limit: Int) throws -> SessionTranscript {
        var parents: [String: String?] = [:], leaf: String?
        // 先只看编号，找出当前分支；再读一遍内容，不必把所有分支都留在内存里。
        let first = SessionLineReader.read(path: path, needles: [], maxLineBytes: maxLineBytes) { line in
            guard let record = SessionJSON.object(line) else { return false }
            if let id = record["id"] as? String, record["type"] as? String != "session" {
                parents[id] = record["parentId"] as? String
                leaf = id
            }
            return true
        }
        guard first != nil else { throw SessionTranscriptError.unreadable }
        let active = PiRecords.activePath(leaf: leaf, parents: parents)
        var state = PiTranscriptState(tool: tool, home: home)
        _ = SessionLineReader.read(path: path, needles: [], maxLineBytes: maxLineBytes) { line in
            guard let record = SessionJSON.object(line) else { return false }
            // 最早的格式没有编号，全部算数。
            if let id = record["id"] as? String, record["type"] as? String != "session", !active.contains(id) { return true }
            state.consume(record)
            return true
        }
        return state.builder.build(limit: limit)
    }
}
