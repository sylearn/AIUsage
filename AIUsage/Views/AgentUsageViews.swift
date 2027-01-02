import AgentTools
import QuotaBackend
import SwiftUI

// MARK: - Harness / Pi / OpenClaw / Hermes 的用量
// 和 Codex、Claude、OpenCode 页同一套：顶部一条汇总，展开节点后是它自己的累计。
// 数字来自客户端自己的会话记录，加上经过全局代理的请求，两边不重复。

/// 顶部汇总：已激活、请求、成功率、缓存、token、费用和最近一次请求。
struct AgentOverviewStrip: View {
    let track: GlobalProxyTrack
    let nodes: [AgentRouteNode]
    /// 登录的账号在客户端里的提供商名。
    let accounts: [String]
    /// 客户端配置里写着的默认来源。
    let provider: String?

    @ObservedObject private var manager: GlobalProxyManager
    @ObservedObject private var usage = AgentProxyUsageStore.shared

    init(track: GlobalProxyTrack, nodes: [AgentRouteNode], accounts: [String], provider: String?) {
        self.track = track; self.nodes = nodes; self.accounts = accounts; self.provider = provider
        _manager = ObservedObject(wrappedValue: AgentRouter.manager(track))
    }

    private var isActive: Bool { manager.isEnabled || provider.map { id in nodes.contains { $0.id == id } || accounts.contains(id) } ?? false }

    var body: some View {
        let sum = usage.total(of: track)
        ProxyOverviewBand(nodeCount: nodes.count + accounts.count, active: isActive ? 1 : 0, requests: sum.requests, success: sum.successRate,
                          cache: sum.cacheRate, tokens: sum.tokens, cost: sum.cost, latest: latest, successNote: successNote(sum))
            .task(id: track) { await usage.refresh(track) }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await usage.refresh(track) } }
    }

    private var latest: ProxyTraffic? {
        let names = Dictionary(nodes.map { ($0.id, $0.name) }) { first, _ in first }
        return usage.logs[track]?.first { names[$0.configId] != nil }.map { $0.traffic(route: names[$0.configId] ?? "", fallbackClient: track.agentTitle) }
    }

    private func successNote(_ sum: AgentProxyUsageStore.NodeUsage) -> String {
        guard sum.successRate == nil else { return L("\(formatNumber(sum.failed)) of \(formatNumber(sum.succeeded + sum.failed)) requests failed", "\(formatNumber(sum.succeeded + sum.failed)) 次请求里失败 \(formatNumber(sum.failed)) 次") }
        return track == .hermes ? L("Hermes doesn't record failed requests. Use the global proxy to see the success rate.", "Hermes 不记录失败的请求，经过全局代理时才有成功率。")
            : L("No requests yet", "还没有请求")
    }
}

/// 展开节点后的累计用量。
struct AgentUsageLedgerView: View {
    let track: GlobalProxyTrack
    let usage: AgentProxyUsageStore.NodeUsage
    @State private var isRefreshing = false

    var body: some View {
        if usage.requests > 0 {
            ProxyLedger(requests: usage.requests, input: usage.input, output: usage.output, read: usage.cacheRead, write: usage.cacheWrite, cost: usage.cost,
                        successes: nil, success: usage.successRate, first: nil, refresh: refresh, isRefreshing: isRefreshing)
        } else {
            HStack(spacing: AppSpace.s) {
                Text(L("No usage yet", "还没有用量")).font(AppFont.body).foregroundStyle(.secondary)
                Button(action: refresh) { Image(systemName: "arrow.clockwise") }.buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).disabled(isRefreshing)
                    .help(L("Read again", "重新读取")).accessibilityLabel(L("Read again", "重新读取"))
            }
        }
    }

    private func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task {
            await AgentProxyUsageStore.shared.refresh(track)
            isRefreshing = false
        }
    }
}

extension AgentProxyUsageStore.NodeUsage {
    /// 节点行右侧的数值。窄窗口从后往前收起。
    @MainActor var metrics: [ProxyNodeMetric] {
        guard requests > 0 else { return [] }
        let last = lastUsed.map { "\n" + L("Last used: ", "最近使用：") + formatRelativeRefreshTime($0, language: AppSettings.shared.language) } ?? ""
        let all = ProxyNodeMetric(value: formatCompactNumber(Double(tokens)), label: "tokens",
                                  help: L("Tokens in total", "累计 token") + (cacheRate.map { "\n" + L("Cache hits: ", "缓存命中：") + percent($0) } ?? ""))
        return [
            .init(value: formatCompactNumber(Double(requests)), label: L("requests", "请求"), help: L("Requests in total", "累计请求数") + last),
            .init(value: formatProxyCurrency(cost), label: L("cost", "费用"), help: L("Estimated cost in total", "累计费用（估算）")),
            successRate.map { .init(value: percent($0), label: L("success", "成功率"), tint: $0 >= 90 ? .primary : $0 >= 50 ? .orange : .red,
                                    help: L("\(formatNumber(failed)) of \(formatNumber(succeeded + failed)) requests failed", "\(formatNumber(succeeded + failed)) 次请求里失败 \(formatNumber(failed)) 次")) } ?? all
        ]
    }

    private func percent(_ value: Double) -> String { String(format: value >= 99.95 ? "%.0f%%" : "%.1f%%", value) }
}
