import SwiftUI
import QuotaBackend

// MARK: - ProxyManagementView Toolbar & Summary
// 页头（当前去向、配置文件、导入导出、新建）、告警与节点汇总条。
// 与主视图分离以控制单文件规模；依赖主视图的 @State 与过滤属性（family-scoped）。

extension ProxyManagementView {

    // MARK: - Page Header

    private var routeStatus: ProxyRouteStatus {
        guard family.isCodex else {
            let running = displayConfigs.filter { viewModel.isNodeRuntimeRunning($0.id) }.count
            return .init(phase: running > 0 ? .live : .idle,
                         text: L("\(running) of \(displayConfigs.count) running · shared by Code, Desktop and Science",
                                 "\(running) / \(displayConfigs.count) 个运行中 · 供 Code、Desktop 与 Science 共用"))
        }
        if codexGateway.isEnabled {
            let id = codexGateway.activeNodeId ?? ""
            let name = displayConfigs.first { $0.id == id }?.name
            let route = [name, codexGateway.routedModel(for: id)].compactMap { $0 }.joined(separator: "  ›  ")
            return .init(phase: codexGatewayRuntime.isRunning ? .live : .pending,
                         text: L("Global proxy  ›  \(route)", "全局代理  ›  \(route)"))
        }
        if let id = familyActivatedId, let node = displayConfigs.first(where: { $0.id == id }) {
            let live = !node.needsProxyProcess || viewModel.isProxyRunning(id)
            return .init(phase: live ? .live : .pending,
                         text: [node.name, node.codexModel.nilIfBlank].compactMap { $0 }.joined(separator: "  ›  "))
        }
        if let account = codexSubscriptionEntries.first(where: ProviderActivationManager.shared.isActiveAccount) {
            let plan = account.liveProvider?.membershipLabel?.nilIfBlank
            return .init(phase: .live, text: L("Subscription  ›  ", "订阅账号  ›  ")
                         + [account.accountPrimaryLabel, plan].compactMap { $0 }.joined(separator: " · "))
        }
        return .init(phase: .idle, text: L("Using Codex's own configuration", "使用 Codex 自身的配置"))
    }

    var pageHeader: some View {
        ProxyPageHeader(icon: family.isCodex ? "codex" : nil, title: family.isCodex ? "Codex" : L("Nodes", "节点"),
                        status: routeStatus) {
            if family.isCodex {
                Button { showingSettingsEditor = true } label: { Label("config.toml", systemImage: "doc.text") }
                    .buttonStyle(ProxyToolbarButtonStyle())
                    .help(L("Open the live Codex config.toml", "打开 Codex 当前生效的 config.toml"))
            }
            ProxyMoreMenu(isBusy: isSyncingCCSwitch) {
                Button(L("Import from cc-switch", "从 cc-switch 导入"), systemImage: "arrow.triangle.2.circlepath", action: syncCCSwitch)
                    .disabled(isSyncingCCSwitch)
                Divider()
                Button(L("Import nodes…", "导入节点…"), systemImage: "square.and.arrow.down") { showingImporter = true }
                Button(L("Export nodes…", "导出节点…"), systemImage: "square.and.arrow.up") {
                    exportSelectedIds = Set(displayConfigs.map(\.id))
                    showingExporter = true
                }
                .disabled(displayConfigs.isEmpty)
            }
            ProxyNewNodeButton { showingNewConfigEditor = true }
        }
    }

    func syncCCSwitch() {
        guard !isSyncingCCSwitch else { return }
        isSyncingCCSwitch = true
        let isCodex = family.isCodex
        Task { @MainActor in
            let result = isCodex
                ? await viewModel.profileStore.importCCSwitchCodexProfiles()
                : await viewModel.profileStore.importCCSwitchClaudeProfiles()
            importResult = result
            showImportResult = true
            viewModel.loadConfigurations()
            isSyncingCCSwitch = false
        }
    }

    // MARK: - Summary Strip

    var summaryStrip: some View {
        let agg = aggregatedStats
        let latest = displayConfigs.compactMap { config -> ProxyTraffic? in
            viewModel.recentLogs[config.id]?.last?.traffic(route: config.name, fallbackClient: family.isCodex ? "Codex" : "Claude")
        }.max { $0.date < $1.date }
        let showsActive = showsActivationControl
        let count = showsActive ? (familyHasActiveRoute ? 1 : 0) : displayConfigs.filter { viewModel.isNodeRuntimeRunning($0.id) }.count
        return ProxyOverviewBand(nodeCount: displayConfigs.count, active: count, requests: agg.requests,
            success: agg.requests > 0 ? agg.successRate : nil, cache: agg.cacheRate, tokens: agg.tokens, cost: agg.cost, latest: latest,
            activeLabel: showsActive ? L("Active", "已激活") : L("Running", "运行中"))
    }

    private struct AggregatedStats {
        var requests: Int = 0
        var successful: Int = 0
        var tokens: Int = 0
        var cost: Double = 0
        var cached: Int = 0
        /// 输入、读缓存、写缓存之和。
        var eligible: Int = 0

        var cacheRate: Double? { eligible > 0 ? Double(cached) * 100 / Double(eligible) : nil }
        var successRate: Double {
            guard requests > 0 else { return 0 }
            return Double(successful) / Double(requests) * 100
        }
    }

    private var aggregatedStats: AggregatedStats {
        var agg = AggregatedStats()
        let familyIds = Set(displayConfigs.map(\.id))
        for (id, s) in viewModel.statistics where familyIds.contains(id) {
            agg.requests += s.totalRequests
            agg.successful += s.successfulRequests
            agg.tokens += s.totalTokens
            agg.cached += s.totalTokensCacheRead
            agg.eligible += s.totalTokensInput + s.totalTokensCacheRead + s.totalTokensCacheCreation
            agg.cost += s.estimatedCostUSD
        }
        return agg
    }

    // MARK: - Proxy Runtime Down Banner（与 OpenCode 同款，三轨对齐）
    // 自动重启耗尽后的 fail-loud 提示：激活态保留，横幅持久提示 + 手动重启，避免静默停用让用户无感失败。

    /// 本家族中被标记为 down（代理进程未在运行、需手动重启）的激活节点。
    private var familyDownNodes: [ProxyConfiguration] {
        viewModel.proxyRuntimeDownConfigIds.compactMap { id in
            viewModel.configurations.first { $0.id == id && family.contains($0.nodeType) }
        }
    }

    @ViewBuilder
    var proxyRuntimeDownBanner: some View {
        let down = familyDownNodes
        if !down.isEmpty {
            let ports = down.map { "127.0.0.1:\(String($0.port))" }.joined(separator: ", ")
            ProxyNotice(
                icon: "bolt.trianglebadge.exclamationmark.fill",
                tint: .orange,
                title: L("Local proxy is not running", "本地代理未在运行"),
                message: L("Requests via \(ports) will fail until the proxy is restarted.", "重启代理前，经 \(ports) 的请求将失败。")
            ) {
                Button(L("Restart Proxy", "重启代理")) {
                    let ids = Set(down.map(\.id))
                    Task { await viewModel.restartDownProxyRuntime(ids: ids) }
                }
            }
        }
    }
}
