import Foundation
import QuotaBackend

extension ProxyViewModel {

    // MARK: - Family Scoping
    // 代理实测统计支持按家族（Claude 代理 / Codex 代理）聚合；nil 表示全部家族。

    /// 属于 Codex 家族的节点 id 集合，用于按家族过滤日志。configurations 数量很小，
    /// 每次聚合调用现算一次即可，避免维护额外的可变缓存。
    private var codexConfigIdSet: Set<String> {
        Set(configurations.filter { $0.nodeType.isCodex }.map(\.id))
    }

    private func configIdMatchesFamily(_ configId: String, family: ProxyNodeFamily?, codexIds: Set<String>) -> Bool {
        guard let family else { return true }
        let isCodex = codexIds.contains(configId)
        return family.isCodex == isCodex
    }

    // MARK: - 近期日志聚合

    func allLogs(nodeFilter: String?, modelFilter: String?, family: ProxyNodeFamily? = nil) -> [ProxyRequestLog] {
        let key = LogCacheKey(nodeFilter: nodeFilter, modelFilter: modelFilter, family: family)
        if let cached = _logCache[key] { return cached }

        let codexIds = codexConfigIdSet
        var result: [ProxyRequestLog] = []
        for (configId, logs) in recentLogs {
            if let node = nodeFilter, node != configId { continue }
            if !configIdMatchesFamily(configId, family: family, codexIds: codexIds) { continue }
            for log in logs {
                if let model = modelFilter, log.upstreamModel != model { continue }
                result.append(log)
            }
        }
        let sorted = result.sorted { $0.timestamp < $1.timestamp }
        _logCache[key] = sorted
        return sorted
    }

    struct OverallStats {
        var cost: Double
        var tokens: Int
        var requests: Int
        var successRate: Double
        var inputTokens: Int
        var outputTokens: Int
        var cacheReadTokens: Int
        var cacheCreationTokens: Int

        var cacheTokens: Int { cacheReadTokens + cacheCreationTokens }

        /// cache_read / (input + cache_read + cache_creation). 0 when no cache-eligible traffic yet.
        var cacheHitRate: Double {
            let denom = inputTokens + cacheReadTokens + cacheCreationTokens
            guard denom > 0 else { return 0 }
            return Double(cacheReadTokens) / Double(denom) * 100
        }
    }

    func overallStats(nodeFilter: String?, modelFilter: String?, family: ProxyNodeFamily? = nil) -> OverallStats {
        overallStats(nodeFilter: nodeFilter, modelFilter: modelFilter, since: nil, family: family)
    }

    func overallStats(nodeFilter: String?, modelFilter: String?, since: Date?, family: ProxyNodeFamily? = nil) -> OverallStats {
        let cacheKey = AggregateKey(nodeFilter: nodeFilter, modelFilter: modelFilter, since: since, family: family)
        if let cached = _overallStatsCache[cacheKey] as? OverallStats {
            return cached
        }

        var logs = allLogs(nodeFilter: nodeFilter, modelFilter: modelFilter, family: family)
        if let since { logs = logs.filter { $0.timestamp >= since } }

        var cost = 0.0, tokens = 0, input = 0, output = 0
        var cacheRead = 0, cacheCreate = 0, successCount = 0
        for log in logs {
            cost += log.estimatedCostUSD
            let logTokens = log.tokensInput + log.tokensOutput + log.tokensCache
            tokens += logTokens
            input += log.tokensInput
            output += log.tokensOutput
            cacheRead += log.tokensCacheRead
            cacheCreate += log.tokensCacheCreation
            if log.success { successCount += 1 }
        }
        let rate = logs.isEmpty ? 0.0 : Double(successCount) / Double(logs.count) * 100
        let result = OverallStats(
            cost: cost,
            tokens: tokens,
            requests: logs.count,
            successRate: rate,
            inputTokens: input,
            outputTokens: output,
            cacheReadTokens: cacheRead,
            cacheCreationTokens: cacheCreate
        )
        _overallStatsCache[cacheKey] = result
        return result
    }
}
