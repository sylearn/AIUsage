import CryptoKit
import XCTest
@testable import QuotaBackend

/// 会话中心：DeepSeek Harness 的会话文件（多帧 Zstandard JSONL）。
/// 压缩内容用官方 zstd 工具生成的样本核对，其余用不压缩的帧在测试里现场构造。
final class HarnessSessionTests: XCTestCase {
    private var home: String!

    override func setUpWithError() throws {
        home = NSTemporaryDirectory() + "harness-session-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: home)
    }

    // MARK: Zstandard

    /// `zstd --ultra -19` 的输出：含 Huffman 字面量、FSE 序列、重复偏移与校验和。
    func testDecodesOfficialZstdOutput() throws {
        let text = try decode(Self.compressed)
        XCTAssertEqual(text.count, 8358)
        XCTAssertEqual(SHA256.hash(data: text).map { String(format: "%02x", $0) }.joined(),
                       "e0d78ab8eabfecd86132182666d9fff15664726cdf13052fe42dffd6a9ee0333")
    }

    func testDecodesFramesInSequenceAndSkipsSkippableOnes() throws {
        let skippable = Data([0x50, 0x2A, 0x4D, 0x18, 3, 0, 0, 0, 1, 2, 3])
        let text = try decode(frame("one\n") + skippable + frame("") + frame("two\n"))
        XCTAssertEqual(String(decoding: text, as: UTF8.self), "one\ntwo\n")
    }

    /// 坏掉任何一个字节，要么报错，要么内容不受影响（改到了不使用的填充位），不能给出错误的内容。
    func testDamagedFrameNeverYieldsWrongContent() throws {
        let original = try decode(Self.compressed)
        var rejected = 0
        for index in Self.compressed.indices {
            var data = Self.compressed
            data[index] ^= UInt8(truncatingIfNeeded: index * 37 | 1)
            if let content = try? decode(data) {
                XCTAssertEqual(content, original, "byte \(index)")
            } else {
                rejected += 1
            }
        }
        XCTAssertGreaterThan(rejected, Self.compressed.count * 9 / 10)
        XCTAssertThrowsError(try decode(Data("not zstd".utf8)))
    }

    func testChecksumMatchesReferenceValues() {
        func hash(_ text: String) -> UInt64 {
            var hash = XXHash64()
            // 分两块累加，覆盖跨块的缓冲。
            let bytes = Array(text.utf8)
            bytes[..<(bytes.count / 3)].withUnsafeBytes { hash.update($0) }
            bytes[(bytes.count / 3)...].withUnsafeBytes { hash.update($0) }
            return hash.digest()
        }
        XCTAssertEqual(hash(""), 0xEF46_DB37_51D8_E999)
        XCTAssertEqual(hash("abc"), 0x44BC_2CF5_AD77_0999)
    }

    // MARK: Sessions

    func testSummaryCountsHumanPromptsAndUsesGeneratedTitle() throws {
        try write([
            header(),
            title("Add dark", kind: "fallback"),
            user("Add dark mode"), injected("runtime-context", "Current working directory: /p"),
            #"{"type":"request/header","seq":3,"time":1790000003000,"data":{"header":{"config":{"provider":"deepseek-account","model":"deepseek-flash"}}}}"#,
            assistant("Done.", usage: #"{"inputTokens":10,"outputTokens":5,"cacheReadTokens":100,"cacheWriteTokens":2,"reasoningTokens":3}"#),
            title("Dark mode support", kind: "provider"),
            #"{"type":"turn/end","seq":9,"time":1790000009000,"data":{"turn":1,"reason":{"kind":"completed"}}}"#
        ])
        let session = try XCTUnwrap(catalog().scan().first)
        XCTAssertEqual(session.tool, .harness)
        XCTAssertEqual(session.id, "dsh:session-1")
        XCTAssertEqual(session.title, "Dark mode support")
        XCTAssertEqual(session.directory, "/p/app")
        XCTAssertEqual(session.model, "deepseek-flash")
        XCTAssertEqual(session.promptCount, 1, "注入的运行环境不算提问")
        XCTAssertEqual(session.tokens, 117, "reasoningTokens 已含在输出里")
        XCTAssertEqual(session.createdAt, Date(timeIntervalSince1970: 1_790_000_000))
        XCTAssertEqual(session.updatedAt, Date(timeIntervalSince1970: 1_790_000_009))
        XCTAssertNil(session.activity)
        XCTAssertNil(session.resumeBlocker)
        XCTAssertFalse(session.tool.resumesInTerminal)
        XCTAssertTrue(session.matches("dark app"))
        XCTAssertFalse(session.matches("working directory"))
    }

    func testFallbackTitleGivesWayToTheFirstPrompt() throws {
        try write([header(), title("Rename every", kind: "fallback"), user("Rename every helper in the parser module")])
        XCTAssertEqual(try XCTUnwrap(catalog().scan().first).title, "Rename every helper in the parser module")
    }

    func testTranscriptGroupsToolsAndReadsBothResultLayouts() throws {
        try write([
            header(),
            user("Fix it"),
            assistant("Looking."),
            call("c1", "read", #"{\"file_path\":\"/p/app/src/a.ts\"}"#),
            call("c2", "bash", #"{\"command\":\"npm test\"}"#),
            call("c3", "apply_patch", #"{\"input\":\"*** Begin Patch\\n*** Update File: src/a.ts\\n@@\\n*** Add File: src/b.ts\"}"#),
            // v4：结果直接写在消息上；bash 非 0 退出不算 isError。
            #"{"type":"tool/result","data":{"message":{"role":"tool","toolCallId":"c2","isError":false,"content":[{"type":"text","text":"2 failed\n[exit code: 1]"}]}}}"#,
            // v3 及以前：包在 tool-result 块里。
            #"{"type":"tool/result","data":{"message":{"role":"user","content":[{"type":"tool-result","toolCallId":"c3","isError":true,"content":[{"type":"text","text":"Error: patch rejected"}]}]}}}"#,
            #"{"type":"compaction/end","data":{"compactionId":"x","turn":1}}"#,
            injected("compact-checkpoint", "summary"),
            call("c4", "web_search", #"{\"queries\":[\"swift zstd\",\"rfc 8878\"]}"#),
            assistant("Stopped."),
            #"{"type":"turn/end","data":{"turn":1,"reason":{"kind":"aborted","reason":{"kind":"user"}}}}"#
        ])
        let catalog = catalog()
        let transcript = try catalog.transcript(for: XCTUnwrap(catalog.scan().first))
        XCTAssertEqual(transcript.items.map(\.entry), [
            .prompt("Fix it"),
            .reply("Looking."),
            .steps([
                step("read", "src/a.ts", .read, paths: ["/p/app/src/a.ts"]),
                step("bash", "npm test", .command, failure: "2 failed"),
                step("apply_patch", "src/a.ts +1", .edit, failure: "Error: patch rejected", paths: ["src/a.ts", "src/b.ts"])
            ]),
            .notice(.contextCompacted),
            .steps([step("web_search", "swift zstd, rfc 8878", .web)]),
            .reply("Stopped."),
            .notice(.interrupted)
        ])
        XCTAssertEqual(transcript.stats, TranscriptStats(prompts: 1, toolCalls: 4, failures: 2, filesChanged: 0))
    }

    func testListsTheNewestFormatAndHidesChildrenAndArchived() throws {
        try write([header(), user("old copy")], version: 3)
        try write([header(), user("current")], version: 4)
        try write([header(id: "session-child", extra: #","origin":"subagent","delegationDepth":1"#), user("child")], id: "session-child")
        try write([header(id: "session-side", extra: #","origin":"side""#), user("aside")], id: "session-side")
        try write([header(id: "session-blank")], id: "session-blank")
        try write([header(id: "session-old"), user("archived")], id: "session-old")
        try write([header(id: "session-pin"), user("pinned")], id: "session-pin", compressed: false)
        let lists = #"{"global":{"pinnedSessionIds":["session-pin"],"archivedSessionIds":["session-old"]}}"#
        try FileManager.default.createDirectory(atPath: home + "/.dsh/storages", withIntermediateDirectories: true)
        try Data(lists.utf8).write(to: URL(fileURLWithPath: home + "/.dsh/storages/workspace.json"))

        let sessions = catalog().scan().sorted { $0.sessionID < $1.sessionID }
        XCTAssertEqual(sessions.map(\.title), ["current", "pinned"])
        XCTAssertEqual(sessions.map(\.isPinned), [false, true])
    }

    func testAppendedFramesParseIncrementallyAndTornFrameWaits() throws {
        let file = try write([header(), user("first")])
        let catalog = catalog()
        XCTAssertEqual(catalog.scan().first?.promptCount, 1)

        // 第二批只写了一半：等它写完，不能丢也不能重复计数。
        let batch = frame(user("second") + "\n" + #"{"type":"turn/start","time":\#(Self.now),"data":{"turn":2}}"# + "\n")
        try append(batch.prefix(20), to: file)
        XCTAssertEqual(catalog.scan().first?.promptCount, 1)
        try append(batch.dropFirst(20), to: file)
        let session = try XCTUnwrap(catalog.scan().first)
        XCTAssertEqual(session.promptCount, 2)
        XCTAssertEqual(session.activity, .working, "一轮有开始没有结束")
        XCTAssertEqual(try catalog.transcript(for: session).stats.prompts, 2)

        try append(frame(#"{"type":"turn/end","time":\#(Self.now),"data":{"turn":2,"reason":{"kind":"completed"}}}"# + "\n"), to: file)
        XCTAssertNil(try XCTUnwrap(catalog.scan().first).activity)
    }

    func testDamagedLogStaysListedButTranscriptFails() throws {
        let file = try write([header(), user("first")])
        try append(Data("garbage".utf8), to: file)
        let catalog = catalog()
        let session = try XCTUnwrap(catalog.scan().first)
        XCTAssertEqual(session.promptCount, 1)
        XCTAssertThrowsError(try catalog.transcript(for: session)) { XCTAssertEqual($0 as? SessionTranscriptError, .unreadable) }
    }

    func testHomeOverrideAndLogNames() throws {
        XCTAssertEqual(SessionEnvironment(homeDirectory: "/h", variables: [:]).harnessRoot, "/h/.dsh")
        XCTAssertEqual(SessionEnvironment(homeDirectory: "/h", variables: ["DSH_HOME": "/data/dsh"]).harnessRoot, "/data/dsh")
        for (name, version) in ["session.jsonl": 0, "session.jsonl.zstd": 0, "session.v4.jsonl.zstd": 4, "session.v12.jsonl": 12] {
            XCTAssertEqual(HarnessSessionSource.logVersion(name), version)
        }
        for name in ["session.v4.jsonl.zstd.tmp", ".session.v4.jsonl", "session.vx.jsonl", "session.lock", "notes.jsonl"] {
            XCTAssertNil(HarnessSessionSource.logVersion(name), name)
        }
    }

    func testMonitorWatchesOnlySessionLogsAndLists() {
        let roots = SessionSourceMonitor.Roots(claude: "", codex: "", openCode: "", harness: "/h/.dsh")
        for path in ["sessions/--p--/s1/session.v4.jsonl.zstd", "sessions/--p--/s1", "storages/workspace.json"] {
            XCTAssertTrue(SessionSourceMonitor.isRelevant("/h/.dsh/" + path, roots: roots), path)
        }
        for path in [".credentials.yaml", "profiles/web/cordis.patch.yml", "storages/session_projcache/sessions/s1.json",
                     "sessions/--p--/s1/.session.tmp"] {
            XCTAssertFalse(SessionSourceMonitor.isRelevant("/h/.dsh/" + path, roots: roots), path)
        }
    }

    func testOpeningHarnessNeverPutsSessionTextInTheScript() throws {
        try write([header(id: "session-1;rm -rf"), user("x")])
        let session = try XCTUnwrap(catalog().scan().first)
        XCTAssertThrowsError(try SessionResumePlan.make(for: session, homeDirectory: home), "ID 含特殊字符时拒绝")
        let script = SessionResumePlan.openHarness(directory: "/p/it's here").script(shell: "/bin/zsh")
        XCTAssertTrue(script.contains(#"cd -- '/p/it'\''s here'"#))
        XCTAssertTrue(script.contains("exec dsh web; exec npx @deepseek-ai/dsh web"))
    }

    // MARK: Helpers

    private static let now = Int(Date().timeIntervalSince1970 * 1000)

    private func catalog() -> SessionCatalog {
        SessionCatalog(environment: SessionEnvironment(homeDirectory: home, variables: [:]))
    }

    private func header(id: String = "session-1", extra: String = "") -> String {
        #"{"type":"session","version":4,"id":"\#(id)","createdAt":1790000000000,"cwd":"/p/app","isSeeded":false\#(extra)}"#
    }

    private func user(_ text: String) -> String { injected("user", text) }

    private func injected(_ kind: String, _ text: String) -> String {
        #"{"type":"user/message","seq":1,"time":1790000001000,"data":{"content":[{"type":"text","text":"\#(text)"}],"source":{"kind":"\#(kind)"},"role":"user"},"surfaceOp":"append"}"#
    }

    private func assistant(_ text: String, usage: String = "{}") -> String {
        #"{"type":"assistant/message","seq":5,"time":1790000005000,"data":{"message":{"role":"assistant","content":[{"type":"reasoning","text":"thinking"},{"type":"text","text":"\#(text)"}]},"usage":\#(usage)}}"#
    }

    private func title(_ text: String, kind: String) -> String {
        #"{"type":"session/title","seq":2,"time":1790000002000,"data":{"title":"\#(text)","source":{"kind":"\#(kind)"}}}"#
    }

    private func call(_ id: String, _ name: String, _ arguments: String) -> String {
        #"{"type":"tool/call","data":{"turn":1,"step":1,"callId":"\#(id)","name":"\#(name)","arguments":"\#(arguments)"}}"#
    }

    private func step(_ name: String, _ detail: String, _ kind: ToolStep.Kind, failure: String? = nil, paths: [String] = []) -> ToolStep {
        ToolStep(name: name, detail: detail, kind: kind, failed: failure != nil, failureNote: failure, paths: paths)
    }

    /// 与 Harness 相同的写法：文件头单独一帧，其余每批一帧。
    @discardableResult
    private func write(_ lines: [String], id: String = "session-1", version: Int = 4, compressed: Bool = true) throws -> String {
        let directory = home + "/.dsh/sessions/--p-app--/" + id
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let path = directory + "/session.v\(version).jsonl" + (compressed ? ".zstd" : "")
        let rest = lines.dropFirst().map { $0 + "\n" }.joined()
        let data = compressed ? frame(lines[0] + "\n") + (rest.isEmpty ? Data() : frame(rest)) : Data((lines[0] + "\n" + rest).utf8)
        try data.write(to: URL(fileURLWithPath: path))
        return path
    }

    private func append(_ data: Data, to path: String) throws {
        let handle = try XCTUnwrap(FileHandle(forWritingAtPath: path))
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    /// 只含一个不压缩块、带校验和的帧。
    private func frame(_ text: String) -> Data {
        let content = Data(text.utf8)
        func bytes(_ value: Int, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        var hash = XXHash64()
        content.withUnsafeBytes { hash.update($0) }
        return Data([0x28, 0xB5, 0x2F, 0xFD, 0xA4] + bytes(content.count, 4) + bytes(content.count << 3 | 1, 3)) + content
            + Data(bytes(Int(truncatingIfNeeded: hash.digest() & 0xFFFF_FFFF), 4))
    }

    private func decode(_ data: Data) throws -> Data {
        let decoder = ZstdDecoder()
        var output = Data()
        try [UInt8](data).withUnsafeBytes { raw in
            var position = 0
            while position < raw.count {
                guard let length = try ZstdDecoder.frameLength(in: raw, at: position) else { throw ZstdDecoder.Failure.corrupted }
                try decoder.decode(UnsafeRawBufferPointer(rebasing: raw[position..<position + length])) { output.append(contentsOf: $0) }
                position += length
            }
        }
        return output
    }

    private static let compressed = Data(base64Encoded: """
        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
        """, options: .ignoreUnknownCharacters)!
}
