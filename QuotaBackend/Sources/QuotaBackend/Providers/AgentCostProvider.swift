import Foundation

// MARK: - Pi / OpenClaw / Hermes 用量
// token 与金额来自 AgentUsageLedger；客户端没有记下金额的请求按价目表估算。走全局代理的请求来自代理归档。

public struct AgentCostProvider: ProviderFetcher {
    public let id: String
    public let displayName: String
    public let description: String

    private let homeDirectory: String
    private let timeZone: TimeZone
    private let ledger: AgentUsageLedger

    public init(_ tool: SessionTool) {
        self.init(ledger: AgentUsageLedger.shared(tool)!, homeDirectory: FileManager.default.homeDirectoryForCurrentUser.path, timeZone: .current)
    }

    init(ledger: AgentUsageLedger, homeDirectory: String, timeZone: TimeZone) {
        self.ledger = ledger
        self.homeDirectory = homeDirectory
        self.timeZone = timeZone
        id = ledger.tool.rawValue + "-cost"
        displayName = ledger.tool.displayName
        description = "Local \(ledger.tool.displayName) sessions: tokens and cost"
    }

    public func fetchUsage() async throws -> ProviderUsage {
        let snapshot = ledger.refresh()
        let prices = HarnessPriceBook.load(homeDirectory: homeDirectory)
        let days = ProxyArchiveReader.merge(AgentGlobalRoute.days(of: ledger.tool, homeDirectory: homeDirectory, prices: prices), into: snapshot.usageDays(prices: prices))
        guard !days.isEmpty else { throw ProviderError("no_usage_data", "No \(displayName) usage recorded") }
        let encoder = OpenCodeCostProvider(homeDirectory: homeDirectory, timeZone: timeZone)
        let extra = encoder.usageExtra(days: days, sessionCount: snapshot.sessions.filter { $0.startedDay != nil && !$0.isSubagent }.count, now: Date())
        var usage = ProviderUsage(provider: id, label: displayName, extra: extra)
        usage.source = SourceInfo(mode: "auto", type: ledger.tool.rawValue + "-session-logs")
        return usage
    }
}
