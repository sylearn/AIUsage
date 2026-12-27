import Foundation

// MARK: - Session Center · Pi 记录格式
// Pi 与 OpenClaw 同源，会话都是一串带 id / parentId 的条目，消息、工具调用、用量的写法一致；
// 区别只在存放位置：Pi 是 JSONL 文件，OpenClaw 是 SQLite。这里是两家共用的解析。
// 条目构成一棵树：回到前面重新提问会长出新的分支，最后写入的那条所在的分支才是当前对话。

enum PiRecords {
    static func text(_ content: Any?) -> String {
        if let text = content as? String { return text }
        return (content as? [[String: Any]] ?? []).compactMap { block -> String? in
            switch block["type"] as? String {
            case "text": return block["text"] as? String
            case "image": return "[image]"
            default: return nil
            }
        }.joined(separator: "\n")
    }

    /// 人写的提问。别的会话转来的、系统自己发起的（OpenClaw 记在 provenance）返回 nil。
    static func prompt(in message: [String: Any]) -> String? {
        guard message["role"] as? String == "user" else { return nil }
        if let kind = (message["provenance"] as? [String: Any])?["kind"] as? String, kind != "external_user" { return nil }
        return ClaudeSessionSource.nonEmpty(SessionText.clean(collapsingSkill(text(message["content"]))))
    }

    /// `/skill:名称` 会被展开成整份说明，还原成用户输入的样子。
    static func collapsingSkill(_ text: String) -> String {
        guard let name = expandedSkill(text), let end = text.range(of: "</skill>") else { return text }
        let rest = text[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return "/skill:\(name)" + (rest.isEmpty ? "" : " " + rest)
    }

    static func expandedSkill(_ text: String) -> String? {
        guard text.hasPrefix("<skill name=\""), let end = text.dropFirst(13).firstIndex(of: "\"") else { return nil }
        return String(text.dropFirst(13)[..<end])
    }

    /// OpenClaw 的 MCP 工具叫 `服务__工具`，统一成 `mcp__服务__工具`。
    static func toolName(_ name: String, tool: SessionTool) -> String {
        tool == .openclaw && name.contains("__") && !name.hasPrefix("mcp__") ? "mcp__" + name : name
    }

    /// 失败原因；成功返回 nil。命令以非 0 退出时 OpenClaw 不算出错，只在 details 里留退出码。
    static func failure(_ message: [String: Any]) -> String? {
        let code = SessionJSON.int((message["details"] as? [String: Any])?["exitCode"]) ?? 0
        guard message["isError"] as? Bool == true || code != 0 else { return nil }
        let output = text(message["content"])
        // OpenClaw 的部分工具把错误包成 JSON。
        if let error = SessionJSON.object(output)?["error"] as? String { return SessionText.oneLine(error, limit: 200) }
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("Command exited with code") && !$0.hasPrefix("(Command exited with code") }
        return SessionText.oneLine(lines.last ?? (code != 0 ? "exit \(code)" : "failed"), limit: 200)
    }

    static func date(_ record: [String: Any]) -> Date? {
        SessionText.date(epoch: (record["message"] as? [String: Any])?["timestamp"]) ?? SessionText.date(iso: record["timestamp"] as? String)
    }

    /// 四项互不重叠；output 已含思考。
    static func tokens(_ usage: Any?) -> Int {
        guard let usage = usage as? [String: Any] else { return 0 }
        return ["input", "output", "cacheRead", "cacheWrite"].compactMap { SessionJSON.int(usage[$0]) }.reduce(0, +)
    }

    /// 当前分支上的条目 id，从最后写入的一条往上走。
    static func activePath(leaf: String?, parents: [String: String?]) -> Set<String> {
        var path = Set<String>(), next = leaf
        while let id = next, path.insert(id).inserted { next = parents[id] ?? nil }
        return path
    }
}

// MARK: - 列表摘要

struct PiSummaryState {
    private(set) var hasOpenTurn = false
    private(set) var sessionID: String?
    private(set) var directory: String?
    private(set) var createdAt: Date?
    private(set) var lastDate: Date?
    private(set) var name: String?
    private(set) var firstPrompt: String?
    private(set) var prompts = 0
    private(set) var model: String?
    private(set) var tokens = 0
    private(set) var search = SessionText.SearchBuffer()

    /// 工具结果往往很大，又只说明「这一轮还没完」，不值得解析。
    mutating func toolFinished(at date: Date?) {
        lastDate = date ?? lastDate
        hasOpenTurn = true
    }

    mutating func consume(_ record: [String: Any]) {
        if let date = PiRecords.date(record) { lastDate = max(lastDate ?? date, date) }
        switch record["type"] as? String {
        case "session":
            sessionID = record["id"] as? String
            directory = (record["cwd"] as? String).flatMap(ClaudeSessionSource.nonEmpty)
            createdAt = SessionText.date(iso: record["timestamp"] as? String)
        case "session_info":
            name = (record["name"] as? String).flatMap(ClaudeSessionSource.nonEmpty)
        case "model_change":
            model = record["modelId"] as? String ?? model
        case "usage", "compaction", "branch_summary":
            tokens += PiRecords.tokens(record["usage"])
        case "message":
            guard let message = record["message"] as? [String: Any] else { return }
            switch message["role"] as? String {
            case "user":
                hasOpenTurn = true
                guard let text = PiRecords.prompt(in: message) else { return }
                prompts += 1
                firstPrompt = firstPrompt ?? text
                search.append(text)
            case "assistant":
                // 重写历史时（如截短工具输出）会把后面的消息再写一遍，不重复计。
                if record["supersedesEntryId"] == nil { tokens += PiRecords.tokens(message["usage"]) }
                model = (message["model"] as? String).flatMap(ClaudeSessionSource.nonEmpty) ?? model
                hasOpenTurn = message["stopReason"] as? String == "toolUse"
            case "toolResult":
                hasOpenTurn = true
            default:
                break
            }
        default:
            break
        }
    }

    func summary(tool: SessionTool, title: String?, locator: SessionLocator, modified: Date) -> SessionSummary? {
        guard prompts > 0, let sessionID, !sessionID.isEmpty else { return nil }
        let title = SessionText.title(fromPrompt: title ?? name ?? firstPrompt ?? "")
        var searchText = SessionText.SearchBuffer()
        searchText.append([title, directory, sessionID].compactMap { $0 }.joined(separator: " "))
        searchText.append(search.text)
        return SessionSummary(
            tool: tool, sessionID: sessionID, title: title.isEmpty ? sessionID : title, directory: directory,
            gitBranch: nil, model: model, createdAt: createdAt, updatedAt: lastDate ?? modified, promptCount: prompts,
            tokens: tokens > 0 ? tokens : nil, isPinned: false, hasTranscript: true,
            resumeBlocker: tool == .pi && directory.map { FileManager.default.fileExists(atPath: $0) } != true ? .directoryMissing : nil,
            searchText: searchText.text, locator: locator)
    }
}

// MARK: - 正文

struct PiTranscriptState {
    let tool: SessionTool
    let home: String
    var builder = TranscriptBuilder()
    private var directory: String?

    init(tool: SessionTool, home: String) { self.tool = tool; self.home = home }

    mutating func consume(_ record: [String: Any]) {
        let date = PiRecords.date(record)
        switch record["type"] as? String {
        case "session":
            directory = record["cwd"] as? String
        case "compaction":
            builder.notice(.contextCompacted, date: date)
        case "message":
            guard let message = record["message"] as? [String: Any] else { return }
            switch message["role"] as? String {
            case "user":
                if let text = PiRecords.prompt(in: message) { builder.prompt(text, date: date) }
            case "assistant":
                for block in message["content"] as? [[String: Any]] ?? [] {
                    switch block["type"] as? String {
                    case "text": builder.reply(SessionText.clean(block["text"] as? String ?? ""), date: date)
                    case "toolCall":
                        let name = PiRecords.toolName(block["name"] as? String ?? "", tool: tool)
                        builder.step(ToolStepFactory.make(name: name, input: block["arguments"] as? [String: Any] ?? [:], base: directory, home: home),
                                     callID: block["id"] as? String, date: date)
                    default: break
                    }
                }
                if ["aborted", "error"].contains(message["stopReason"] as? String) { builder.notice(.interrupted, date: date) }
            case "toolResult":
                if let id = message["toolCallId"] as? String, let note = PiRecords.failure(message) { builder.markFailed(callID: id, note: note) }
                // 脚本里调用的工具，和直接调用一样列成步骤。
                for call in (message["nestedCalls"] as? [String: Any])?["calls"] as? [[String: Any]] ?? [] {
                    guard let name = call["name"] as? String else { continue }
                    let id = (message["toolCallId"] as? String ?? "") + "/" + (call["id"] as? String ?? "")
                    builder.step(ToolStepFactory.make(name: PiRecords.toolName(name, tool: tool), input: call["arguments"] as? [String: Any] ?? [:],
                                                      base: directory, home: home), callID: id, date: date)
                    if call["status"] as? String == "error" {
                        builder.markFailed(callID: id, note: SessionText.oneLine(call["error"] as? String ?? "failed", limit: 200))
                    }
                }
            default:
                break
            }
        default:
            break
        }
    }
}
