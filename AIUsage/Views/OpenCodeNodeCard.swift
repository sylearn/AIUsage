import QuotaBackend
import SwiftUI

// MARK: - OpenCode Node Card
// 把 OpenCode 节点映射到共用的 ProxyNodeRow。用量为 opencode.db 归因与全局代理累计之和。
// Equatable 化：输入不变的行跳过重渲染（选中态切换只重渲染两行）。

struct OpenCodeNodeCard: View, Equatable {
    let node: OpenCodeNode
    let isActive: Bool
    /// 「仅代理」运行中（本地代理进程在跑但未接管 opencode.json）。
    let isProxyOnlyRunning: Bool
    let isSelected: Bool
    let isBusy: Bool
    let activationDisabled: Bool
    let statsRequests: Int
    let statsCostUsd: Double
    let recentRate: OutputRate?
    let lastRequestAt: Date?
    let connectivityState: ProxyConnectivityTestState?

    var handle: NodeDragHandle?
    var onToggleActivation: () -> Void = {}
    var onToggleProxyMode: () -> Void = {}
    var onToggleProxyOnly: () -> Void = {}
    var onTestConnectivity: () -> Void = {}
    var onCopyLaunchCommand: () -> Void = {}
    var onSelectDefaultModel: (String) -> Void = { _ in }
    var onEdit: () -> Void = {}
    var onDuplicate: () -> Void = {}
    var onDelete: () -> Void = {}
    var onToggleSelection: () -> Void = {}

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.node == rhs.node &&
        lhs.handle?.isEnabled == rhs.handle?.isEnabled &&
        lhs.isActive == rhs.isActive &&
        lhs.isProxyOnlyRunning == rhs.isProxyOnlyRunning &&
        lhs.isSelected == rhs.isSelected &&
        lhs.isBusy == rhs.isBusy &&
        lhs.activationDisabled == rhs.activationDisabled &&
        lhs.statsRequests == rhs.statsRequests &&
        lhs.statsCostUsd == rhs.statsCostUsd &&
        lhs.recentRate == rhs.recentRate &&
        lhs.lastRequestAt == rhs.lastRequestAt &&
        lhs.connectivityState == rhs.connectivityState
    }

    private var balanceTarget: APIKeyBalanceTarget? {
        APIKeyBalanceTarget(baseURL: node.baseURL, apiKey: node.apiKey)
    }

    private var protocolTint: Color {
        switch node.protocolType {
        case .openAICompatible: ProxyTint.openAI
        case .anthropic: ProxyTint.anthropic
        case .openAIResponses: ProxyTint.codex
        }
    }

    private var protocolName: String {
        switch node.protocolType {
        case .openAICompatible: ProxyProtocolName.chat
        case .anthropic: ProxyProtocolName.anthropic
        case .openAIResponses: ProxyProtocolName.responses
        }
    }

    private var toggleHelp: String {
        if !isActive, activationDisabled { return L("Add an address and a model first", "请先填写地址和模型") }
        return isActive ? L("Restore OpenCode configuration", "还原 OpenCode 配置") : L("Apply to OpenCode", "接入 OpenCode")
    }

    var body: some View {
        ProxyNodeRow(
            content: .init(
                name: node.displayName,
                upstream: node.baseURL,
                endpoint: proxyHostLabel(node.baseURL),
                protocolName: protocolName,
                protocolTint: protocolTint,
                badges: badges,
                metrics: metrics,
                models: node.models,
                currentModel: node.effectiveDefaultModel,
                tint: ProxyTint.openCode,
                status: isActive || isProxyOnlyRunning ? .green : nil,
                isOn: isActive,
                isBusy: isBusy,
                isToggleDisabled: !isActive && activationDisabled,
                toggleHelp: toggleHelp,
                connectivity: connectivityState,
                balance: balanceTarget,
                isExpanded: isSelected
            ),
            handle: handle,
            onToggle: onToggleActivation,
            onSelectModel: onSelectDefaultModel,
            onTest: onTestConnectivity,
            onEdit: onEdit,
            onExpand: onToggleSelection,
            menu: { menuItems },
            detail: { ProxyDetailGrid(rows: detailRows) }
        )
    }

    private var badges: [ProxyNodeBadge] {
        if isProxyOnlyRunning, !isActive {
            return [.init(text: L("Proxy only", "仅代理"), tint: .teal,
                          help: L("The local proxy runs without changing OpenCode", "本地代理运行中，未接管 OpenCode"))]
        }
        guard node.proxyEnabled else { return [] }
        return [.init(text: L("Via proxy", "经代理"), tint: .secondary,
                      help: L("Requests go through 127.0.0.1:\(String(node.proxyPort)) and are logged", "请求经 127.0.0.1:\(String(node.proxyPort)) 转发并记录"))]
    }

    private var metrics: [ProxyNodeMetric] {
        guard statsRequests > 0 else { return [] }
        var items = [
            ProxyNodeMetric(value: formatCompactNumber(Double(statsRequests)), label: L("requests", "请求"),
                            help: L("Total requests (opencode.db + global proxy)", "累计请求（opencode.db + 全局代理）")),
            ProxyNodeMetric(value: formatProxyCurrency(statsCostUsd), label: L("cost", "费用"),
                            help: L("Total cost (opencode.db + global proxy)", "累计费用（opencode.db + 全局代理）"))
        ]
        if let rate = recentRate, rate.value != nil {
            items.append(ProxyNodeMetric(value: rate.text, label: "tok/s", help: L("Last request · output speed", "最近一次请求的输出速率")))
        }
        return items
    }

    // MARK: - Menu

    @ViewBuilder
    private var menuItems: some View {
        Button(isActive ? L("Restore OpenCode configuration", "还原 OpenCode 配置") : L("Apply to OpenCode", "接入 OpenCode"),
               systemImage: isActive ? "stop.circle" : "power", action: onToggleActivation)
            .disabled(isBusy || (!isActive && activationDisabled))
        if node.proxyEnabled {
            Button(isProxyOnlyRunning ? L("Stop local proxy", "停止本地代理") : L("Start local proxy only", "仅启动本地代理"),
                   systemImage: "antenna.radiowaves.left.and.right", action: onToggleProxyOnly)
                .disabled(isBusy || isActive)
        }
        Button(node.proxyEnabled ? L("Switch to direct", "改为直连") : L("Route through local proxy", "改为经本地代理"),
               systemImage: node.proxyEnabled ? "arrow.right" : "arrow.triangle.branch", action: onToggleProxyMode)
            .disabled(isBusy)
        Button(L("Copy launch command", "复制启动命令"), systemImage: "terminal", action: onCopyLaunchCommand)
            .disabled(!node.isComplete)
        Divider()
        Button(L("Test connectivity", "测试连通性"), systemImage: "bolt.horizontal.circle", action: onTestConnectivity)
            .disabled(isBusy || connectivityState?.isTesting == true)
        Button(L("Update models & prices", "更新模型与价格"), systemImage: "arrow.down.circle") {
            ModelAutoSyncCoordinator.shared.syncNow(.openCode(node.id))
        }
        .disabled(node.baseURL.nilIfBlank == nil)
        NodeBalanceMenu(target: balanceTarget)
        Button(L("Edit…", "编辑…"), systemImage: "square.and.pencil", action: onEdit).disabled(isBusy)
        Button(L("Duplicate", "创建副本"), systemImage: "plus.square.on.square", action: onDuplicate)
        Divider()
        Button(L("Delete…", "删除…"), systemImage: "trash", role: .destructive, action: onDelete).disabled(isBusy)
    }

    // MARK: - Detail

    private var detailRows: [(label: String, value: String)] {
        var rows: [(label: String, value: String)] = [
            ("Base URL", node.baseURL.nilIfBlank ?? "—"),
            (L("Protocol", "协议"), "\(node.protocolType.displayName) (\(node.protocolType.requestPath))"),
            ("Provider ID", node.managedProviderId),
            (L("Pricing", "定价"), pricingSummary)
        ]
        if node.proxyEnabled { rows.append((L("Local address", "本地地址"), "http://127.0.0.1:\(String(node.proxyPort))")) }
        if let date = lastRequestAt ?? node.lastUsedAt {
            rows.append((L("Last Used", "最后使用"), formatRelativeRefreshTime(date, language: AppSettings.shared.language)))
        }
        return rows
    }

    /// 定价摘要：默认模型的单价 + 已计价模型数。
    private var pricingSummary: String {
        guard node.pricingCurrency != .none else {
            return L("Unpriced (cost stays $0)", "未计价（费用恒为 $0）")
        }
        let symbol = node.pricingCurrency == .cny ? "¥" : "$"
        let pricedCount = node.modelEntries.filter(\.hasPricing).count
        if let defaultEntry = node.modelEntries.first(where: { $0.id == node.effectiveDefaultModel }),
           defaultEntry.hasPricing {
            return L(
                "\(symbol)\(Self.priceText(defaultEntry.priceInputPerMillion)) in / \(symbol)\(Self.priceText(defaultEntry.priceOutputPerMillion)) out per M (\(pricedCount)/\(node.modelEntries.count) priced)",
                "默认模型 输入 \(symbol)\(Self.priceText(defaultEntry.priceInputPerMillion)) / 输出 \(symbol)\(Self.priceText(defaultEntry.priceOutputPerMillion)) 每百万（\(pricedCount)/\(node.modelEntries.count) 个已计价）"
            )
        }
        return L("\(pricedCount)/\(node.modelEntries.count) models priced", "\(pricedCount)/\(node.modelEntries.count) 个模型已计价")
    }

    /// 单价展示：去掉无意义的尾零（如 3.0 → 3，0.14 → 0.14）。
    private static func priceText(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...4)))
    }
}
