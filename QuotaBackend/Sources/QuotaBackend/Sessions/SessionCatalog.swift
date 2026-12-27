import Foundation

// MARK: - Session Center · Catalog
// 会话中心的唯一入口：并行扫描各个来源，增量缓存只在内存里，正文按需加载。
// 两个方法都是阻塞调用，请在后台线程调用。

public final class SessionCatalog: @unchecked Sendable {
    public static let shared = SessionCatalog()

    private let environment: SessionEnvironment
    private let claude: ClaudeSessionSource
    private let codex: CodexSessionSource
    private let openCode: OpenCodeSessionSource
    private let harness: HarnessSessionSource
    private let pi: PiSessionSource
    private let openClaw: OpenClawSessionSource
    private let hermes: HermesSessionSource
    /// 各来源的缓存只在扫描时读写；扫描串行化即可保证线程安全。
    private let scanLock = NSLock()

    public init(environment: SessionEnvironment = SessionEnvironment()) {
        self.environment = environment
        claude = ClaudeSessionSource(environment: environment)
        codex = CodexSessionSource(environment: environment)
        openCode = OpenCodeSessionSource(environment: environment)
        harness = HarnessSessionSource(environment: environment)
        pi = PiSessionSource(environment: environment)
        openClaw = OpenClawSessionSource(environment: environment)
        hermes = HermesSessionSource(environment: environment)
    }

    /// 全部会话，按最后活动时间倒序。
    public func scan() -> [SessionSummary] {
        scanLock.lock()
        defer { scanLock.unlock() }

        let tools = SessionTool.allCases
        var results = [[SessionSummary]](repeating: [], count: tools.count)
        let resultLock = NSLock()
        DispatchQueue.concurrentPerform(iterations: tools.count) { index in
            let found: [SessionSummary]
            switch tools[index] {
            case .claude: found = claude.scan()
            case .codex: found = codex.scan()
            case .opencode: found = openCode.scan()
            case .harness: found = harness.scan()
            case .pi: found = pi.scan()
            case .openclaw: found = openClaw.scan()
            case .hermes: found = hermes.scan()
            }
            resultLock.lock()
            results[index] = found
            resultLock.unlock()
        }
        return results.joined().sorted {
            $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id < $1.id
        }
    }

    /// 阅读视图用：最多 3 000 条，Claude Code 会话记住解析进度。
    public func transcript(for summary: SessionSummary) throws -> SessionTranscript {
        try transcript(for: summary, limit: TranscriptBuilder.renderLimit, cached: true)
    }

    func transcript(for summary: SessionSummary, limit: Int, cached: Bool) throws -> SessionTranscript {
        let home = environment.homeDirectory
        switch summary.locator {
        case .claudeFile(let path):
            return try claude.transcript(path: path, home: home, limit: limit, cached: cached)
        case .codexThread(let historyDatabase):
            return try CodexSessionSource.transcript(
                threadID: summary.sessionID, historyPath: historyDatabase, base: summary.directory, home: home, limit: limit)
        case .openCodeJSON, .openCodeDatabase:
            return try OpenCodeSessionSource.transcript(summary: summary, home: home, limit: limit)
        case .harnessLog(let path):
            return try HarnessSessionSource.transcript(path: path, home: home, limit: limit)
        case .piLog(let path):
            return try PiSessionSource.transcript(path: path, tool: summary.tool, home: home, limit: limit)
        case .openClaw(let database):
            return try OpenClawSessionSource.transcript(sessionID: summary.sessionID, database: database, home: home, limit: limit)
        case .hermes(let database, let chain):
            return try HermesSessionSource.transcript(database: database, chain: chain, directory: summary.directory, home: home, limit: limit)
        }
    }
}
