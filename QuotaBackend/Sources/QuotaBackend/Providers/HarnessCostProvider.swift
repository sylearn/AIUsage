import Foundation

// MARK: - DeepSeek Harness 用量
// token 来自 HarnessUsageLedger；日志里没有金额，按价目表估算。走全局代理的请求来自代理归档。

public struct HarnessCostProvider: ProviderFetcher {
    public let id = "harness-cost"
    public let displayName = "DeepSeek Harness"
    public let description = "Local DeepSeek Harness session logs: tokens and estimated cost"

    private let homeDirectory: String
    private let timeZone: TimeZone
    private let ledger: HarnessUsageLedger

    public init() {
        self.init(homeDirectory: FileManager.default.homeDirectoryForCurrentUser.path, timeZone: .current, ledger: .shared)
    }

    init(homeDirectory: String, timeZone: TimeZone, ledger: HarnessUsageLedger) {
        self.homeDirectory = homeDirectory
        self.timeZone = timeZone
        self.ledger = ledger
    }

    public func fetchUsage() async throws -> ProviderUsage {
        let snapshot = ledger.refresh()
        let prices = HarnessPriceBook.load(homeDirectory: homeDirectory)
        let days = ProxyArchiveReader.merge(AgentGlobalRoute.days(of: .harness, homeDirectory: homeDirectory, prices: prices), into: snapshot.usageDays(prices: prices))
        guard !days.isEmpty else { throw ProviderError("no_usage_data", "No DeepSeek Harness usage recorded") }
        let encoder = OpenCodeCostProvider(homeDirectory: homeDirectory, timeZone: timeZone)
        let extra = encoder.usageExtra(days: days, sessionCount: snapshot.sessions.filter { $0.startedDay != nil && !$0.isSubagent }.count, now: Date())
        var usage = ProviderUsage(provider: id, label: displayName, extra: extra)
        usage.source = SourceInfo(mode: "auto", type: "harness-session-logs")
        return usage
    }
}

extension HarnessUsageLedger.Snapshot {
    /// 按天、按模型名合计；同一个模型从不同来源调用时，各按各的价格算完再合并。走全局代理的不在内，见 AgentGlobalRoute。
    func usageDays(prices: HarnessPriceBook) -> [String: CodexAggregateBucket] {
        var result: [String: CodexAggregateBucket] = [:]
        for session in sessions {
            for (day, value) in session.days {
                for (route, tokens) in value.usage where !AgentGlobalRoute.matches(route.provider) {
                    let price = prices.price(provider: route.provider, model: route.model, day: day)
                    let cost = tokens.cost ?? price?.cost(tokens) ?? 0
                    var bucket = result[day] ?? .empty
                    var model = bucket.models[route.model] ?? CodexModelAggregate(model: route.model)
                    model.inputTokens += tokens.input
                    model.outputTokens += tokens.output
                    model.cacheReadTokens += tokens.cacheRead
                    model.cacheCreateTokens += tokens.cacheWrite
                    model.totalTokens += tokens.total
                    model.estimatedCostUsd += cost
                    if tokens.cost == nil, price == nil { model.unpricedRequests += tokens.requests }
                    bucket.models[route.model] = model
                    bucket.usageRows += tokens.requests
                    bucket.totalTokens += tokens.total
                    bucket.estimatedCostUsd += cost
                    result[day] = bucket
                }
            }
        }
        return result
    }
}

// MARK: - 价目表

/// Harness 等客户端用过、又没有自己记下金额的模型各自的单价（美元 / 百万 token），由 App 从公开价目或提供商设置写入。
/// 涨价降价时追加一条带起始日的记录，过去的用量仍按当时的价格算。
public struct HarnessPriceBook: Codable, Equatable, Sendable {
    public struct Price: Codable, Equatable, Sendable {
        public var from: String
        public var input: Double, output: Double, cacheRead: Double, cacheWrite: Double

        public init(from: String = "", input: Double, output: Double, cacheRead: Double, cacheWrite: Double) {
            self.from = from; self.input = input; self.output = output; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite
        }

        func cost(_ tokens: HarnessUsageLedger.Tokens) -> Double {
            (Double(tokens.input) * input + Double(tokens.output) * output
                + Double(tokens.cacheRead) * cacheRead + Double(tokens.cacheWrite) * cacheWrite) / 1_000_000
        }

        fileprivate func sameRates(as other: Price) -> Bool {
            input == other.input && output == other.output && cacheRead == other.cacheRead && cacheWrite == other.cacheWrite
        }
    }

    public struct Route: Hashable, Sendable {
        public let provider: String, model: String
        public init(provider: String, model: String) { self.provider = provider; self.model = model }
        fileprivate var key: String { "\(provider)/\(model)" }
    }

    private var version = 1
    private var prices: [String: [Price]] = [:]

    public init() {}

    public func hasPrice(for route: Route) -> Bool { prices[route.key]?.isEmpty == false }

    func price(provider: String, model: String, day: String) -> Price? {
        let history = prices[Route(provider: provider, model: model).key] ?? []
        // 第一次查到价格之前的用量，按最早的那条算。
        return history.last { $0.from <= day } ?? history.first
    }

    /// 价格没变时不记。
    public mutating func record(_ price: Price, for route: Route) {
        let history = prices[route.key] ?? []
        if let last = history.last, last.sameRates(as: price) { return }
        prices[route.key] = history.filter { $0.from != price.from } + [price]
    }

    private static func url(_ homeDirectory: String) -> URL {
        URL(fileURLWithPath: homeDirectory).appendingPathComponent(".config/aiusage/usage-archive/harness-prices-v1.json")
    }

    public static func load(homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path) -> HarnessPriceBook {
        (try? Data(contentsOf: url(homeDirectory))).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? .init()
    }

    public func save(homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path) throws {
        let url = Self.url(homeDirectory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    /// 账本里出现过、需要估价的全部模型及其来源。读文件，不要在主线程调用。
    public static func routes(in ledger: HarnessUsageLedger = .shared) -> Set<Route> {
        routes(in: ledger.refresh()).union(AgentGlobalRoute.unpricedRoutes(of: .harness, homeDirectory: ledger.homeDirectory))
    }
    public static func routes(in ledger: AgentUsageLedger) -> Set<Route> {
        routes(in: ledger.refresh()).union(AgentGlobalRoute.unpricedRoutes(of: ledger.tool, homeDirectory: ledger.homeDirectory))
    }

    private static func routes(in snapshot: HarnessUsageLedger.Snapshot) -> Set<Route> {
        Set(snapshot.sessions.flatMap { $0.days.values.flatMap { day in
            day.usage.keys.filter { $0.isPriced != true && !AgentGlobalRoute.matches($0.provider) }.map { Route(provider: $0.provider, model: $0.model) }
        } })
    }
}
