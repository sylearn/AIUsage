import SwiftUI
import QuotaBackend

// MARK: - OpenCode Stats Sections
// 管理页的统计区块（与 Claude/Codex 页同一套视觉语言）：
// 1. OpenCodeOverviewStrip —— 顶部汇总条（节点数/已激活/总请求/成功率/总 Tokens/总费用）。
// 2. OpenCodeNodeStatisticsSection —— 选中节点卡片下方内联的「统计信息」网格。
// 3. 明细由 OpenCodeNodeAvailabilitySection 展示，代理日志与 db 分开，避免重复。
// 用量/费用来自 opencode.db 节点归因（直连/代理都有）；成功/失败计数来自
// 代理日志（仅代理模式有数据，缺失时显示 —）。

// MARK: - Overview Strip

struct OpenCodeOverviewStrip: View {
    @ObservedObject var store: OpenCodeNodeStore
    @ObservedObject var statsStore: OpenCodeNodeStatsStore
    @ObservedObject var proxyRuntime: OpenCodeProxyRuntime
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let totals = aggregateTotals()
        let names = Dictionary(store.nodes.map { ($0.id, $0.displayName) }, uniquingKeysWith: { a, _ in a })
        let logs = proxyRuntime.requestLogs.filter { names[$0.configId] != nil }
        let success = logs.isEmpty ? nil : Double(logs.filter(\.success).count) * 100 / Double(logs.count)
        let latest = logs.first.map { $0.traffic(route: names[$0.configId] ?? "OpenCode", fallbackClient: "OpenCode") }
        ProxyOverviewBand(nodeCount: store.nodes.count, active: store.activeNodeIds.count, requests: totals.requests,
                          success: success, cache: totals.eligible > 0 ? Double(totals.cached) * 100 / Double(totals.eligible) : nil, tokens: totals.tokens, cost: totals.cost, latest: latest)
    }

    /// 只统计当前列表里节点的归因数据（已删除节点的历史归因不计入，避免对不上）。
    /// db（直连/路线 B）+ 全局统一代理永久累计两源相加（来源互斥，不双计）。
    private func aggregateTotals() -> (requests: Int, tokens: Int, cost: Double, cached: Int, eligible: Int) {
        var requests = 0
        var cached = 0
        var eligible = 0
        var tokens = 0
        var cost: Double = 0
        for node in store.nodes {
            if let stats = statsStore.stats(for: node) {
                requests += stats.requestCount
                tokens += stats.totalTokens
                cost += stats.costUsd
                cached += stats.cacheReadTokens
                eligible += stats.inputTokens + stats.cacheReadTokens + stats.cacheCreateTokens
            }
            if let global = proxyRuntime.globalStats(forNodeId: node.id) {
                requests += global.requestCount
                tokens += global.totalTokens
                cost += global.costUsd
                cached += global.cacheReadTokens
                eligible += global.inputTokens + global.cacheReadTokens + global.cacheCreateTokens
            }
        }
        return (requests, tokens, cost, cached, eligible)
    }

}

// MARK: - Statistics Section (inline under selected card)

struct OpenCodeNodeStatisticsSection: View {
    let node: OpenCodeNode
    @ObservedObject var statsStore: OpenCodeNodeStatsStore
    @ObservedObject var proxyRuntime: OpenCodeProxyRuntime
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dbStats = statsStore.stats(for: node)
        let global = proxyRuntime.globalStats(forNodeId: node.id)

        // 直连/路线 B 用量来自 opencode.db；全局统一代理用量来自代理日志的永久累计（按节点定价）。
        // 两者来源互斥（db 已排除全局 provider），相加即该节点的真实总用量。
        let hasUsage = dbStats != nil || global != nil
        let totalRequests = (dbStats?.requestCount ?? 0) + (global?.requestCount ?? 0)
        let inputTokens = (dbStats?.inputTokens ?? 0) + (global?.inputTokens ?? 0)
        let outputTokens = (dbStats?.outputTokens ?? 0) + (global?.outputTokens ?? 0)
        let cacheReadTokens = (dbStats?.cacheReadTokens ?? 0) + (global?.cacheReadTokens ?? 0)
        let cacheCreateTokens = (dbStats?.cacheCreateTokens ?? 0) + (global?.cacheCreateTokens ?? 0)
        let totalCost = (dbStats?.costUsd ?? 0) + (global?.costUsd ?? 0)

        if hasUsage {
            ProxyLedger(requests: totalRequests, input: inputTokens, output: outputTokens,
                        read: cacheReadTokens, write: cacheCreateTokens, cost: totalCost,
                        successes: nil, first: nil, refresh: { statsStore.refresh() }, isRefreshing: statsStore.isLoading)
        } else {
            HStack(spacing: AppSpace.s) {
                Text(statsStore.isLoading ? L("Reading usage…", "正在读取用量…") : L("No usage yet", "还没有用量")).font(AppFont.body).foregroundStyle(.secondary)
                Button { statsStore.refresh() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).disabled(statsStore.isLoading)
                    .help(L("Read again", "重新读取")).accessibilityLabel(L("Read again", "重新读取"))
            }
        }
    }
}
