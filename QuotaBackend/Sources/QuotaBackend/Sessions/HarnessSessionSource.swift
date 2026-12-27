import Darwin
import Foundation

// MARK: - Session Center · DeepSeek Harness
// 数据来源：$DSH_HOME 或 ~/.dsh 下的 sessions/<项目>/<会话>/session[.vN].jsonl[.zstd]。
// 每次升级格式都会另存一份新文件并保留旧的，只读 N 最大的那份；v0–v4 的事件写法差别不大，这里一并兼容。
// 每行一个事件。用户消息按 source.kind 区分：只有 user 是人写的，其余（运行环境、技能、子代理回报等）是注入内容。
// 子代理与旁支会话不列出，已归档的也不列出，与 Harness 自己的侧边栏一致；置顶与归档记在 storages/workspace.json。
// 「进行中」：最后一轮有开始没有结束，且 30 分钟内有动静（崩溃会留下没有结束的旧轮次）。

final class HarnessSessionSource {
    private let environment: SessionEnvironment
    private var cache: [String: SummaryEntry] = [:]
    private var listsKey: FileFingerprint?
    private var lists = Lists()

    private struct SummaryEntry {
        let fingerprint: FileFingerprint
        let offset: UInt64
        let state: SummaryState
        let summary: SessionSummary?
    }

    private struct Lists {
        var pinned: Set<String> = []
        var archived: Set<String> = []
    }

    init(environment: SessionEnvironment) {
        self.environment = environment
    }

    func scan(now: Date = Date()) -> [SessionSummary] {
        let root = (environment.harnessRoot as NSString).appendingPathComponent("sessions")
        var fresh: [String: SummaryEntry] = [:]
        for project in Self.entries(of: root) {
            for session in Self.entries(of: project) {
                guard let path = Self.newestLog(in: session), let fingerprint = FileFingerprint(path: path) else { continue }
                let cached = cache[path]
                // 子代理的归属写在文件头里，不会再变，不必跟着它的每次追加重读。
                if let cached, cached.fingerprint == fingerprint || cached.state.isHidden {
                    fresh[path] = cached
                } else {
                    fresh[path] = summarize(path: path, fingerprint: fingerprint, previous: cached)
                }
            }
        }
        cache = fresh
        guard !fresh.isEmpty else { return [] }

        reloadLists()
        return fresh.values.compactMap { entry in
            guard var summary = entry.summary, !lists.archived.contains(summary.sessionID) else { return nil }
            summary.isPinned = lists.pinned.contains(summary.sessionID)
            if entry.state.hasOpenTurn, now.timeIntervalSince(summary.updatedAt) < SessionText.activityWindow {
                summary.activity = .working
            }
            return summary
        }
    }

    // MARK: Files

    private static func entries(of directory: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [])
            .filter { !$0.hasPrefix(".") }
            .map { (directory as NSString).appendingPathComponent($0) }
    }

    /// 会话目录里版本号最大的记录文件。
    static func newestLog(in directory: String) -> String? {
        entries(of: directory)
            .compactMap { path in logVersion((path as NSString).lastPathComponent).map { (path, $0) } }
            .max { $0.1 < $1.1 }?.0
    }

    /// `session.jsonl` 是第 0 版，之后是 `session.v<N>.jsonl`；压缩时再加 `.zstd`。其余文件名返回 nil。
    static func logVersion(_ name: String) -> Int? {
        var name = name[...]
        if name.hasSuffix(".zstd") { name = name.dropLast(5) }
        guard name.hasPrefix("session."), name.hasSuffix(".jsonl") else { return nil }
        let middle = name.dropFirst(7).dropLast(6)
        if middle.isEmpty { return 0 }
        guard middle.hasPrefix(".v"), let version = Int(middle.dropFirst(2)), version > 0 else { return nil }
        return version
    }

    private func reloadLists() {
        let path = (environment.harnessRoot as NSString).appendingPathComponent("storages/workspace.json")
        let key = FileFingerprint(path: path)
        guard key != listsKey || key == nil else { return }
        listsKey = key
        let global = SessionJSON.object(atPath: path)?["global"] as? [String: Any]
        lists = Lists(pinned: Set(global?["pinnedSessionIds"] as? [String] ?? []),
                      archived: Set(global?["archivedSessionIds"] as? [String] ?? []))
    }

    // MARK: Summary

    private static let summaryTypes: Set<String> = [
        "session", "session/title", "user/message", "assistant/message", "request/header", "turn/start", "turn/end"
    ]

    private func summarize(path: String, fingerprint: FileFingerprint, previous: SummaryEntry?) -> SummaryEntry {
        var state = SummaryState()
        var offset: UInt64 = 0
        if let previous, HarnessLogReader.canContinue(from: previous.fingerprint, offset: previous.offset, to: fingerprint, path: path) {
            state = previous.state
            offset = previous.offset
        }
        // 读到坏数据时返回 nil：保留已经读到的内容，文件再变时从头读。
        let end = HarnessLogReader.read(path: path, from: offset, types: Self.summaryTypes) { record in
            state.consume(record)
            return !state.isHidden
        } ?? 0
        let modified = Date(timeIntervalSince1970: Double(fingerprint.modified) / 1_000_000_000)
        return SummaryEntry(fingerprint: fingerprint, offset: end, state: state,
                            summary: state.summary(path: path, modified: modified))
    }

    struct SummaryState {
        private(set) var isHidden = false
        private(set) var hasOpenTurn = false
        private var sessionID: String?
        private var directory: String?
        private var createdAt: Date?
        private var lastDate: Date?
        private var title: String?
        private var firstPrompt: String?
        private var prompts = 0
        private var model: String?
        private var tokens = 0
        private var search = SessionText.SearchBuffer()

        mutating func consume(_ record: [String: Any]) {
            let data = record["data"] as? [String: Any] ?? [:]
            if let date = SessionText.date(epoch: record["time"]) { lastDate = date }
            switch record["type"] as? String {
            case "session":
                sessionID = record["id"] as? String
                directory = (record["cwd"] as? String).flatMap(ClaudeSessionSource.nonEmpty)
                createdAt = SessionText.date(epoch: record["createdAt"])
                isHidden = ["subagent", "side"].contains(record["origin"] as? String)
                    || (SessionJSON.int(record["delegationDepth"]) ?? 0) > 0
            case "session/title":
                // fallback 只截了提问开头的几个词，不如直接用第一句提问。
                guard (data["source"] as? [String: Any])?["kind"] as? String != "fallback" else { return }
                title = (data["title"] as? String).flatMap(ClaudeSessionSource.nonEmpty) ?? title
            case "user/message":
                guard let text = HarnessSessionSource.prompt(in: data) else { return }
                prompts += 1
                firstPrompt = firstPrompt ?? text
                search.append(text)
            case "assistant/message":
                let usage = data["usage"] as? [String: Any] ?? [:]
                // 四项互不重叠：inputTokens 不含缓存读写。
                tokens += ["inputTokens", "outputTokens", "cacheReadTokens", "cacheWriteTokens"]
                    .compactMap { SessionJSON.int(usage[$0]) }.reduce(0, +)
            case "request/header":
                let config = (data["header"] as? [String: Any])?["config"] as? [String: Any]
                model = (config?["model"] as? String).flatMap(ClaudeSessionSource.nonEmpty) ?? model
            case "turn/start":
                hasOpenTurn = true
            case "turn/end":
                hasOpenTurn = false
            default:
                break
            }
        }

        func summary(path: String, modified: Date) -> SessionSummary? {
            guard !isHidden, prompts > 0, let sessionID, !sessionID.isEmpty else { return nil }
            let title = SessionText.title(fromPrompt: title ?? firstPrompt ?? "")
            var searchText = SessionText.SearchBuffer()
            searchText.append([title, directory, sessionID].compactMap { $0 }.joined(separator: " "))
            searchText.append(search.text)
            // 一轮还没结束时，工具调用等事件不在摘要里，以文件的写入时间为准。
            let updatedAt = hasOpenTurn ? max(lastDate ?? modified, modified) : lastDate ?? modified
            return SessionSummary(
                tool: .harness,
                sessionID: sessionID,
                title: title.isEmpty ? sessionID : title,
                directory: directory,
                gitBranch: nil,
                model: model,
                createdAt: createdAt,
                updatedAt: updatedAt,
                promptCount: prompts,
                tokens: tokens > 0 ? tokens : nil,
                isPinned: false,
                hasTranscript: true,
                resumeBlocker: nil,
                searchText: searchText.text,
                locator: .harnessLog(path)
            )
        }
    }

    // MARK: Transcript

    private static let transcriptTypes: Set<String> = [
        "session", "user/message", "assistant/message", "tool/call", "tool/result", "compaction/end", "turn/end",
        "tool/ptc-dispatch-start", "tool/ptc-dispatch", "tool/code-dispatch-start", "tool/code-dispatch"
    ]

    static func transcript(path: String, home: String, limit: Int) throws -> SessionTranscript {
        var state = TranscriptState()
        let end = HarnessLogReader.read(path: path, types: transcriptTypes) { record in
            state.consume(record, home: home)
            return true
        }
        guard end != nil else { throw SessionTranscriptError.unreadable }
        return state.builder.build(limit: limit)
    }

    struct TranscriptState {
        var builder = TranscriptBuilder()
        private var directory: String?
        /// 命令类调用：结果末尾的退出码标记只对它们有意义。
        private var commands: Set<String> = []

        mutating func consume(_ record: [String: Any], home: String) {
            let data = record["data"] as? [String: Any] ?? [:]
            let date = SessionText.date(epoch: record["time"])
            switch record["type"] as? String {
            case "session":
                directory = record["cwd"] as? String
            case "user/message":
                if let text = HarnessSessionSource.prompt(in: data) { builder.prompt(text, date: date) }
            case "assistant/message":
                let content = (data["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
                for block in content where block["type"] as? String == "text" {
                    builder.reply(SessionText.clean(block["text"] as? String ?? ""), date: date)
                }
            case "tool/call":
                call(id: data["callId"], data, date: date, home: home)
            case "tool/ptc-dispatch-start", "tool/code-dispatch-start":
                // 模型写的一段代码里调用的工具，和直接调用一样列成步骤。
                call(id: data["subCallId"], data, date: date, home: home)
            case "tool/result":
                let message = data["message"] as? [String: Any] ?? [:]
                // v3 及以前把结果包在一个 tool-result 块里，v4 直接写在消息上。
                let result = (message["content"] as? [[String: Any]])?.first { $0["type"] as? String == "tool-result" } ?? message
                let reason = (data["error"] as? [String: Any])?["reason"] as? String
                settle(id: result["toolCallId"], result, reason: reason)
            case "tool/ptc-dispatch", "tool/code-dispatch":
                settle(id: data["subCallId"], data, reason: nil)
            case "compaction/end":
                if data["error"] == nil { builder.notice(.contextCompacted, date: date) }
            case "turn/end":
                let kind = (data["reason"] as? [String: Any])?["kind"] as? String
                if ["aborted", "interrupted", "error"].contains(kind) { builder.notice(.interrupted, date: date) }
            default:
                break
            }
        }

        private mutating func call(id: Any?, _ data: [String: Any], date: Date?, home: String) {
            let arguments = data["arguments"] as? [String: Any] ?? SessionJSON.object(data["arguments"] as? String) ?? [:]
            let step = HarnessSessionSource.step(name: data["name"] as? String ?? "", arguments: arguments, base: directory, home: home)
            builder.step(step, callID: id as? String, date: date)
            if step.kind == .command, let id = id as? String { commands.insert(id) }
        }

        private mutating func settle(id: Any?, _ result: [String: Any], reason: String?) {
            guard let id = id as? String else { return }
            let text = HarnessSessionSource.text(result["content"])
            if result["isError"] as? Bool == true {
                builder.markFailed(callID: id, note: SessionText.oneLine(reason ?? text, limit: 200))
            } else if commands.contains(id), let note = HarnessSessionSource.exitFailure(text) {
                builder.markFailed(callID: id, note: note)
            }
        }
    }

    // MARK: Record helpers

    /// 人写的提问；注入的上下文返回 nil。到点执行的定时消息也是用户写的，取出其中的提示词。
    static func prompt(in message: [String: Any]) -> String? {
        let text = text(message["content"])
        switch (message["source"] as? [String: Any])?["kind"] as? String {
        case "user":
            return ClaudeSessionSource.nonEmpty(SessionText.clean(text))
        case "schedule":
            let marker = "reminder_prompt_json: "
            let line = text.split(separator: "\n").first { $0.hasPrefix(marker) }?.dropFirst(marker.count)
            let value = line.flatMap { try? JSONDecoder().decode(String.self, from: Data($0.utf8)) }
            return ClaudeSessionSource.nonEmpty(SessionText.clean(value ?? text))
        default:
            return nil
        }
    }

    private static func text(_ content: Any?) -> String {
        (content as? [[String: Any]] ?? []).compactMap { block -> String? in
            switch block["type"] as? String {
            case "text": return block["text"] as? String
            case "image": return "[image]"
            case "file": return "[file]"
            default: return nil
            }
        }.joined(separator: "\n")
    }

    /// 命令以非 0 退出时，结果最后一行是 `[exit code: N]`；返回输出的最后一行作为原因。
    static func exitFailure(_ text: String) -> String? {
        var lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let marker = lines.popLast(), marker.hasPrefix("[exit code: "), marker.hasSuffix("]") else { return nil }
        let code = marker.dropFirst(12).dropLast()
        guard code != "0" else { return nil }
        return SessionText.oneLine(lines.last { $0 != "[stderr]" && $0 != "(no output)" } ?? "exit \(code)", limit: 200)
    }

    static func step(name: String, arguments: [String: Any], base: String?, home: String) -> ToolStep {
        func make(_ kind: ToolStep.Kind, _ detail: String?, paths: [String] = []) -> ToolStep {
            ToolStep(name: name, detail: SessionText.oneLine(detail ?? "", limit: 160), kind: kind,
                     failed: false, failureNote: nil, paths: paths)
        }
        switch name {
        case "apply_patch":
            let paths = (arguments["input"] as? String ?? "").split(separator: "\n").compactMap { line in
                ["*** Update File: ", "*** Add File: ", "*** Delete File: "].first(where: line.hasPrefix)
                    .map { line.dropFirst($0.count).trimmingCharacters(in: .whitespaces) }
            }
            let first = paths.first.map { SessionText.displayPath($0, base: base, home: home) }
            return make(.edit, first.map { paths.count > 1 ? "\($0) +\(paths.count - 1)" : $0 }, paths: paths)
        case "run_code", "cua_run_code":
            return make(.command, arguments["description"] as? String ?? arguments["code"] as? String)
        case "web_search":
            return make(.web, (arguments["queries"] as? [String])?.joined(separator: ", ") ?? arguments["query"] as? String)
        case _ where name == "subagent" || name.hasPrefix("subagent_"):
            return make(.agent, arguments["description"] as? String ?? arguments["prompt"] as? String)
        default:
            return ToolStepFactory.make(name: name, input: arguments, base: base, home: home)
        }
    }
}

// MARK: - Log reader

/// 逐条读取 Harness 会话事件，并返回下次接着读的位置。压缩文件每次追加都是完整的一帧，停在帧边界上；
/// 末尾没写完的帧（或没有换行的半行）留到下次。
enum HarnessLogReader {
    private static let maxLineBytes = 16 * 1024 * 1024
    private static let frameMagic: UInt32 = 0xFD2F_B528

    /// 只解析 types 里的事件；onRecord 返回 false 时提前停下。文件打不开或内容损坏时返回 nil。
    static func read(
        path: String,
        from offset: UInt64 = 0,
        types: Set<String>,
        onRecord: ([String: Any]) -> Bool
    ) -> UInt64? {
        guard path.hasSuffix(".zstd") else {
            let needles = types.map { Data("{\"type\":\"\($0)\"".utf8) }
            var active = true
            return SessionLineReader.read(path: path, from: offset, needles: needles, maxLineBytes: maxLineBytes) { line in
                guard let record = SessionJSON.object(line) else { return false }
                if active { active = onRecord(record) }
                return true
            }
        }

        guard let data = contents(of: path, from: offset) else { return nil }
        let decoder = ZstdDecoder()
        return data.withUnsafeBytes { raw -> UInt64? in
            var position = 0
            var lines = LineSplitter(types: types, limit: maxLineBytes)
            var active = true
            func deliver(_ line: Data) {
                guard active else { return }
                autoreleasepool {
                    if let record = SessionJSON.object(line) { active = onRecord(record) }
                }
            }
            do {
                while active, let length = try ZstdDecoder.frameLength(in: raw, at: position) {
                    let frame = UnsafeRawBufferPointer(rebasing: raw[position..<position + length])
                    try decoder.decode(frame) { lines.append($0, onLine: deliver) }
                    lines.finish(onLine: deliver)
                    position += length
                }
            } catch {
                return nil
            }
            return offset + UInt64(position)
        }
    }

    /// 文件只追加过，且上次停下的位置仍是一帧（或一行）的开头。
    static func canContinue(from old: FileFingerprint, offset: UInt64, to new: FileFingerprint, path: String) -> Bool {
        guard path.hasSuffix(".zstd") else {
            return ClaudeSessionSource.canContinue(from: old, offset: offset, to: new, path: path)
        }
        guard offset > 0, old.inode == new.inode, new.size >= offset else { return false }
        guard new.size >= offset + 4 else { return true }
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var word: UInt32 = 0
        return pread(fd, &word, 4, off_t(offset)) == 4 && word.littleEndian == frameMagic
    }

    /// 不用内存映射：Harness 写入失败时会截短文件，映射着的页会让进程崩溃。
    private static func contents(of path: String, from offset: UInt64) -> [UInt8]? {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, UInt64(max(0, info.st_size)) >= offset else { return nil }
        let size = Int(UInt64(info.st_size) - offset)
        return [UInt8](unsafeUninitializedCapacity: size) { buffer, count in
            while count < size {
                let read = pread(fd, buffer.baseAddress! + count, size - count, off_t(offset) + off_t(count))
                guard read > 0 else { break }
                count += read
            }
        }
    }

    /// 把解压出的字节拼成行。每行以 `{"type":"…"` 开头，不需要的事件不拷贝成 Data，也不解析。
    private struct LineSplitter {
        private static let prefix = Array("{\"type\":\"".utf8)
        private let types: Set<String>
        private let limit: Int
        private var line: [UInt8] = []

        init(types: Set<String>, limit: Int) {
            self.types = types
            self.limit = limit
        }

        mutating func append(_ bytes: UnsafeRawBufferPointer, onLine: (Data) -> Void) {
            guard let base = bytes.baseAddress else { return }
            var index = 0
            while index < bytes.count {
                let end = memchr(base + index, 0x0A, bytes.count - index).map { base.distance(to: UnsafeRawPointer($0)) }
                let stop = end ?? bytes.count
                if line.count < limit { line.append(contentsOf: bytes[index..<min(stop, index + limit - line.count)]) }
                guard end != nil else { return }
                finish(onLine: onLine)
                index = stop + 1
            }
        }

        mutating func finish(onLine: (Data) -> Void) {
            defer { line.removeAll(keepingCapacity: true) }
            guard isWanted else { return }
            onLine(Data(line))
        }

        private var isWanted: Bool {
            guard line.starts(with: Self.prefix) else { return false }
            let name = line[Self.prefix.count...].prefix(64).prefix { $0 != UInt8(ascii: "\"") }
            return types.contains(String(decoding: name, as: UTF8.self))
        }
    }
}
