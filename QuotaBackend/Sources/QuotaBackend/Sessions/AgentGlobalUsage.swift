import Foundation

// MARK: - 全局代理的用量归属
// 走全局代理时，客户端的会话里只有固定的入口名和模型名（aiusage / LLM），看不出真正用了哪个节点的哪个模型。
// 这部分改用代理日志的归档（App 侧按节点写出），客户端账本里的同一批请求不再计用量；工具调用照常从会话里统计。
// 数据来源：~/.config/aiusage/usage-archive/proxy-usage-<客户端>-v1.json。

public enum AgentGlobalRoute {
    /// Pi、OpenClaw、Hermes 里固定入口的提供商名。
    public static let provider = "aiusage"
    /// Harness 的提供商名必须带 UUID。
    public static let harnessProvider = "aiusage-c9a00000-0000-4000-8000-000000014405"

    static func matches(_ provider: String) -> Bool { provider == Self.provider || provider == harnessProvider }

    /// Hermes 只记接口地址。返回这个客户端现在的固定入口，形如 127.0.0.1:14408。
    static func address(of tool: SessionTool, homeDirectory: String) -> String? {
        struct Config: Decodable { let port: Int }
        let path = homeDirectory + "/.config/aiusage/global-proxy-\(tool.rawValue).json"
        guard let data = FileManager.default.contents(atPath: path), let config = try? JSONDecoder().decode(Config.self, from: data) else { return nil }
        return "127.0.0.1:\(config.port)"
    }

    /// 代理归档，按天、按真实模型。金额在请求发生时已经算好；当时没有价格的，用价目表补上。
    static func days(of tool: SessionTool, homeDirectory: String, prices: HarnessPriceBook) -> [String: CodexAggregateBucket] {
        ProxyArchiveReader.days(family: tool.rawValue, homeDirectory: homeDirectory) { model, day, tokens in
            prices.price(provider: provider, model: model, day: day)?.cost(tokens)
        }
    }

    /// 归档里没有价格的模型，供 App 去查公开价格。
    static func unpricedRoutes(of tool: SessionTool, homeDirectory: String) -> Set<HarnessPriceBook.Route> {
        let days = ProxyArchiveReader.days(family: tool.rawValue, homeDirectory: homeDirectory)
        return Set(days.values.flatMap { $0.models.values }.filter { $0.unpricedRequests > 0 }.map { .init(provider: provider, model: $0.model) })
    }
}

/// 一个节点在客户端会话里留下的累计用量。
public struct AgentNodeUsage: Equatable, Sendable {
    public var input = 0, output = 0, cacheRead = 0, cacheWrite = 0, cost = 0.0
    /// 有用量的请求数，加上失败的。
    public var requests = 0
    /// 知道成败的请求。Hermes 不记录失败的请求，恒为 0。
    public var succeeded = 0, failed = 0
    /// 最近用到的那天（yyyy-MM-dd）。
    public var lastDay: String?
    public var tokens: Int { input + output + cacheRead + cacheWrite }

    public init() {}

    /// 按来源合计：Pi、OpenClaw、Harness 的来源是节点名，Hermes 的来源是接口地址。读文件，不要在主线程调用。
    public static func load(_ tool: SessionTool, homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path) -> [String: AgentNodeUsage] {
        let snapshot = tool == .harness ? HarnessUsageLedger.shared.refresh() : AgentUsageLedger.shared(tool)?.refresh()
        return snapshot?.usageByProvider(prices: .load(homeDirectory: homeDirectory)) ?? [:]
    }
}

extension HarnessUsageLedger.Snapshot {
    func usageByProvider(prices: HarnessPriceBook) -> [String: AgentNodeUsage] {
        var result: [String: AgentNodeUsage] = [:]
        for session in sessions {
            for (day, value) in session.days {
                for (route, tokens) in value.usage where !AgentGlobalRoute.matches(route.provider) {
                    var sum = result[route.provider] ?? .init()
                    sum.requests += tokens.requests
                    sum.input += tokens.input; sum.output += tokens.output
                    sum.cacheRead += tokens.cacheRead; sum.cacheWrite += tokens.cacheWrite
                    sum.cost += tokens.cost ?? prices.price(provider: route.provider, model: route.model, day: day)?.cost(tokens) ?? 0
                    sum.lastDay = max(sum.lastDay ?? day, day)
                    result[route.provider] = sum
                }
                for (route, outcome) in value.outcomes ?? [:] where !AgentGlobalRoute.matches(route.provider) {
                    var sum = result[route.provider] ?? .init()
                    sum.requests += outcome.failed
                    sum.succeeded += outcome.succeeded; sum.failed += outcome.failed
                    sum.lastDay = max(sum.lastDay ?? day, day)
                    result[route.provider] = sum
                }
            }
        }
        return result
    }
}

// MARK: - 归档读取

/// 读 App 写出的代理用量归档，转成统计页用的每日合计。OpenCode 与 Pi、OpenClaw、Hermes、Harness 共用。
enum ProxyArchiveReader {
    private struct Model: Decodable {
        let inputTokens: Int, outputTokens: Int, cacheReadTokens: Int, cacheCreateTokens: Int
        let costUSD: Double
        let requests: Int
        let pricingResolvedRequests: Int?
    }
    private struct Day: Decodable { let models: [String: Model] }
    private struct Archive: Decodable { let version: Int, updatedAt: String, days: [String: Day] }

    static let version = 1

    static func path(family: String, homeDirectory: String) -> String {
        (homeDirectory as NSString).appendingPathComponent(".config/aiusage/usage-archive/proxy-usage-\(family)-v\(version).json")
    }

    /// estimate：没有价格的那部分请求按 (模型, 日期, 全部 token) 估价；返回 nil 表示估不出。
    static func days(family: String, homeDirectory: String,
                     estimate: ((String, String, HarnessUsageLedger.Tokens) -> Double?)? = nil) -> [String: CodexAggregateBucket] {
        guard let data = FileManager.default.contents(atPath: path(family: family, homeDirectory: homeDirectory)),
              let archive = try? JSONDecoder().decode(Archive.self, from: data) else { return [:] }
        var result: [String: CodexAggregateBucket] = [:]
        for (day, value) in archive.days {
            var bucket = CodexAggregateBucket.empty
            for (name, agg) in value.models {
                let total = agg.inputTokens + agg.outputTokens + agg.cacheReadTokens + agg.cacheCreateTokens
                guard total > 0 else { continue }
                let requests = max(agg.requests, 0)
                let resolved = agg.pricingResolvedRequests ?? (agg.costUSD > 0 ? requests : 0)
                var unpriced = max(0, requests - resolved), cost = agg.costUSD
                if unpriced > 0, let full = estimate?(name, day, .init(input: agg.inputTokens, output: agg.outputTokens, cacheRead: agg.cacheReadTokens,
                                                                        cacheWrite: agg.cacheCreateTokens, requests: requests)) {
                    cost += full * Double(unpriced) / Double(requests)
                    unpriced = 0
                }
                var model = CodexModelAggregate(model: name)
                model.inputTokens = agg.inputTokens
                model.outputTokens = agg.outputTokens
                model.cacheReadTokens = agg.cacheReadTokens
                model.cacheCreateTokens = agg.cacheCreateTokens
                model.totalTokens = total
                model.estimatedCostUsd = cost
                model.unpricedRequests = unpriced
                bucket.models[name] = model
                bucket.usageRows += requests
                bucket.totalTokens += total
                bucket.estimatedCostUsd += cost
            }
            if !bucket.models.isEmpty { result[day] = bucket }
        }
        return result
    }

    /// 两边是互斥的两批请求，直接相加。
    static func merge(_ added: [String: CodexAggregateBucket], into days: [String: CodexAggregateBucket]) -> [String: CodexAggregateBucket] {
        var merged = days
        for (day, extra) in added {
            var bucket = merged[day] ?? .empty
            bucket.usageRows += extra.usageRows
            bucket.totalTokens += extra.totalTokens
            bucket.estimatedCostUsd += extra.estimatedCostUsd
            for (model, value) in extra.models {
                var existing = bucket.models[model] ?? CodexModelAggregate(model: model)
                existing.merge(value)
                bucket.models[model] = existing
            }
            merged[day] = bucket
        }
        return merged
    }
}
