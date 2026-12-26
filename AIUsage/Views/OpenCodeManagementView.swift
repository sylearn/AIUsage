import SwiftUI
import UniformTypeIdentifiers
import QuotaBackend

// MARK: - OpenCode Management View
// 「OpenCode 代理」主视图，与 Claude/Codex 节点管理页同一套骨架：
// 页头 → 告警 → 全局代理 → 概览 → 节点 → 通用配置。
// 单击节点卡片内联展开：配置明细（卡片内）+ 统计信息 + 最近请求（卡片下方）。
// 直连模式: 激活即把节点写入受管 provider 块，停用即整文还原。
// 代理模式（路线 B）: 激活同时拉起本地透传进程，opencode.json 指向 127.0.0.1。
// 用量/费用来自 opencode.db 节点归因（直连/代理都有）；成功率/失败明细来自代理日志。

struct OpenCodeManagementView: View {
    // 注：部分成员为 internal（去掉 private），以便横幅/工具栏拆分到
    // OpenCodeManagementView+Toolbar.swift 后仍可访问（Swift private 为文件级）。
    @ObservedObject var store = OpenCodeNodeStore.shared
    @ObservedObject var proxyRuntime = OpenCodeProxyRuntime.shared
    @ObservedObject var statsStore = OpenCodeNodeStatsStore.shared
    @Environment(\.colorScheme) var colorScheme

    @State var editingNode: OpenCodeNode?
    @State private var pendingDeletion: OpenCodeNode?
    @State var actionError: String?
    @State var importSummary: String?
    @State var isSyncingCCSwitch = false
    /// AIUsage 管理的 OpenCode 全局层内嵌编辑器（语法高亮，与 Claude 页同款）。
    @State var showConfigFileEditor = false
    @State private var activationInProgress = false
    /// 单击展开详情的节点 id（再次单击收起）。
    @State private var selectedNodeId: String?
    /// 节点连通性测试状态（与 Claude/Codex 节点同构，会话内有效）。
    @State private var connectivityStates: [String: ProxyConnectivityTestState] = [:]

    @State private var nodeSearch = ""

    static let brand = ProxyTint.openCode

    var body: some View {
        bodyContent
            .modelSyncFlashOverlay()
    }

    private var bodyContent: some View {
        VStack(spacing: 0) {
            if store.nodes.isEmpty {
                configStateBanner.padding([.horizontal, .top], 20)
                emptyState
            } else {
                ProxyPageScroll {
                    pageHeader
                    configStateBanner
                    proxyErrorBanner
                    OpenCodeGlobalProxySection()
                    OpenCodeOverviewStrip(store: store, statsStore: statsStore, proxyRuntime: proxyRuntime)
                    nodeListSection
                    OpenCodeGlobalConfigSection(store: store)
                }
            }
        }
        .appPageChrome(colorScheme)
        .onAppear {
            statsStore.refreshIfStale()
            statsStore.startPolling()
        }
        .onDisappear {
            statsStore.stopPolling()
        }
        .sheet(item: $editingNode) { node in
            OpenCodeNodeEditorView(node: node) { saved in
                store.upsert(saved)
            }
        }
        .sheet(isPresented: $showConfigFileEditor) {
            LocalSettingsEditorView(
                filePath: store.configPath,
                displayTitle: store.configDisplayPath,
                subtitle: L("Global configuration layer managed by AIUsage", "AIUsage 管理的 OpenCode 全局配置层"),
                onSaved: { handleSavedLiveConfig() }
            )
        }
        .alert(
            L("Import Finished", "导入完成"),
            isPresented: Binding(get: { importSummary != nil }, set: { if !$0 { importSummary = nil } })
        ) {
            Button("OK") { importSummary = nil }
        } message: {
            Text(importSummary ?? "")
        }
        .alert(
            L("Delete this node?", "删除该节点？"),
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })
        ) {
            Button(L("Delete", "删除"), role: .destructive) {
                if let node = pendingDeletion {
                    do {
                        try store.delete(node)
                        if selectedNodeId == node.id { selectedNodeId = nil }
                    } catch {
                        actionError = error.localizedDescription
                    }
                }
                pendingDeletion = nil
            }
            Button(L("Cancel", "取消"), role: .cancel) { pendingDeletion = nil }
        } message: {
            Text(L(
                "The node and its API key will be removed. If it is active, the OpenCode configuration will be restored first.",
                "节点及其 API Key 将被移除。若该节点正在生效，将先还原 OpenCode 配置。"
            ))
        }
        .alert(
            L("Operation Failed", "操作失败"),
            isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })
        ) {
            Button("OK") { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
    }

    // MARK: - Node List

    private var visibleNodes: [OpenCodeNode] {
        guard let query = nodeSearch.nilIfBlank else { return store.nodes }
        return store.nodes.filter { node in
            ([node.displayName, node.baseURL] + node.models).contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private var nodeListSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProxySectionHeader(title: L("Nodes", "节点"), count: store.nodes.count, search: $nodeSearch) {
                // 只有多个节点同时接入时，才需要决定顶层 model 跟随谁。
                if store.activeNodeIds.count > 1 { OpenCodeDefaultModelNodeSection(store: store) }
            }
            if visibleNodes.isEmpty {
                ProxyNoMatches { nodeSearch = "" }
            } else {
                NodeReorderList(
                    items: visibleNodes,
                    isEnabled: nodeSearch.nilIfBlank == nil,
                    onBegin: { selectedNodeId = nil },
                    onReorder: { ids, _ in store.applyOrder(ids: ids) }
                ) { node, handle in
                    nodeRow(node, handle: handle)
                }
            }
        }
    }

    /// 单个节点行：卡片 + 选中态的内联统计/最近请求。
    /// 拆成独立函数避免 ForEach 内的巨型表达式（编译器类型检查超时）。
    @ViewBuilder
    private func nodeRow(_ node: OpenCodeNode, handle: NodeDragHandle) -> some View {
        let isSelected = selectedNodeId == node.id
        let stats = statsStore.stats(for: node)
        VStack(spacing: 0) {
            nodeCard(node, handle: handle, isSelected: isSelected, stats: stats)
                .equatable()

            if isSelected {
                OpenCodeNodeStatisticsSection(
                    node: node,
                    statsStore: statsStore,
                    proxyRuntime: proxyRuntime
                )
                .padding(.top, 8)
                .padding(.bottom, 4)
                OpenCodeNodeAvailabilitySection(
                    node: node,
                    statsStore: statsStore,
                    proxyRuntime: proxyRuntime
                )
                .padding(.bottom, 4)
            }
        }
    }

    private func nodeCard(
        _ node: OpenCodeNode,
        handle: NodeDragHandle,
        isSelected: Bool,
        stats: OpenCodeNodeStatsFetcher.NodeStats?
    ) -> OpenCodeNodeCard {
        // pills = opencode.db 节点归因（直连/路线B）+ 全局统一代理永久累计（按节点定价）。
        // 两源互斥（db 已排除裸 aiusage 全局流量），相加即该节点真实总量，全局代理下也持续更新。
        let global = proxyRuntime.globalStats(forNodeId: node.id)
        let mergedRequests = (stats?.requestCount ?? 0) + (global?.requestCount ?? 0)
        let mergedCost = (stats?.costUsd ?? 0) + (global?.costUsd ?? 0)
        let mergedLastUsed = [stats?.lastUsedAt, global?.lastRequestAt].compactMap { $0 }.max()
        return OpenCodeNodeCard(
            node: node,
            isActive: store.activeNodeIds.contains(node.id),
            isProxyOnlyRunning: store.proxyOnlyNodeIds.contains(node.id),
            isSelected: isSelected,
            isBusy: activationInProgress,
            activationDisabled: !node.isComplete,
            statsRequests: mergedRequests,
            statsCostUsd: mergedCost,
            recentRate: proxyRuntime.requestLogs.first(where: { $0.configId == node.id })?.outputRate,
            lastRequestAt: mergedLastUsed,
            connectivityState: connectivityStates[node.id],
            handle: handle,
            onToggleActivation: { toggleActivation(node) },
            onToggleProxyMode: { toggleProxyMode(node) },
            onToggleProxyOnly: { toggleProxyOnly(node) },
            onTestConnectivity: { testConnectivity(node) },
            onCopyLaunchCommand: { copyLaunchCommand(node) },
            onSelectDefaultModel: { selectDefaultModel(node, model: $0) },
            onEdit: { editingNode = node },
            onDuplicate: { store.duplicate(node) },
            onDelete: { pendingDeletion = node },
            onToggleSelection: {
                withAnimation(.easeInOut(duration: 0.2)) {
                    selectedNodeId = isSelected ? nil : node.id
                }
            }
        )
    }

    // MARK: - Empty State

    private var emptyState: some View {
        ProxyEmptyState(
            icon: "opencode",
            title: L("Connect OpenCode to your first model", "为 OpenCode 接入第一个模型"),
            message: L(
                "Add an OpenAI-compatible, Anthropic or Responses endpoint. Turning a node on writes it into \(store.configFileName).",
                "添加 OpenAI 兼容、Anthropic 或 Responses 接口。打开节点开关后会写入 \(store.configFileName)。"
            )
        ) {
            ProxyNewNodeButton { editingNode = OpenCodeNode() }
            Button(isSyncingCCSwitch ? L("Importing…", "正在导入…") : L("Import from cc-switch", "从 cc-switch 导入"),
                   action: syncCCSwitch)
                .disabled(isSyncingCCSwitch)
        }
    }

    // MARK: - Actions

    private func toggleActivation(_ node: OpenCodeNode) {
        if store.activeNodeIds.contains(node.id) {
            do {
                try store.deactivate(node)
                statsStore.refresh()
            } catch {
                store.refreshConfigContext()
                actionError = error.localizedDescription
            }
        } else {
            activate(node)
        }
    }

    private func activate(_ node: OpenCodeNode) {
        guard !activationInProgress else { return }
        activationInProgress = true
        Task {
            defer { activationInProgress = false }
            do {
                try await store.activate(node)
                statsStore.refresh()
            } catch {
                store.refreshConfigContext()
                actionError = error.localizedDescription
            }
        }
    }

    func deactivate() {
        do {
            try store.deactivate()
            statsStore.refresh()
        } catch {
            store.refreshConfigContext()
            actionError = error.localizedDescription
        }
    }

    /// Saving from AIUsage's own editor is already an explicit review action,
    /// so rebase and reapply immediately instead of showing an extra drift alert.
    func handleSavedLiveConfig() {
        Task { @MainActor in
            store.refreshConfigContext()
            guard store.configManagementState == .externallyModified else { return }
            await keepExternalConfigChanges()
        }
    }

    func keepExternalConfigChanges() async {
        do {
            try store.acceptExternalConfigChanges()
            if GlobalProxyManager.opencode.isEnabled {
                try GlobalProxyManager.opencode.reapplyCLIConfig()
            } else if let node = store.activeNode {
                try await store.activate(node)
            }
            store.refreshConfigContext()
        } catch {
            store.refreshConfigContext()
            actionError = error.localizedDescription
        }
    }

    func keepMissingConfigDeletion() async {
        do {
            try store.acceptExternalConfigChanges()
            if GlobalProxyManager.opencode.isEnabled {
                await GlobalProxyManager.opencode.disableDiscardingExternalConfigChanges()
                if let error = GlobalProxyManager.opencode.operationError {
                    throw NSError(domain: "AIUsage.OpenCode", code: 1, userInfo: [NSLocalizedDescriptionKey: error])
                }
            } else {
                try store.discardExternalConfigChanges()
            }
            store.refreshConfigContext()
        } catch {
            store.refreshConfigContext()
            actionError = error.localizedDescription
        }
    }

    func switchToPreferredConfig() async {
        guard !activationInProgress else { return }
        activationInProgress = true
        defer { activationInProgress = false }
        do {
            if GlobalProxyManager.opencode.isEnabled {
                let nodeId = GlobalProxyManager.opencode.activeNodeId
                await GlobalProxyManager.opencode.disable()
                if let error = GlobalProxyManager.opencode.operationError {
                    throw NSError(domain: "AIUsage.OpenCode", code: 2, userInfo: [NSLocalizedDescriptionKey: error])
                }
                if let nodeId {
                    await GlobalProxyManager.opencode.enable(activeNodeId: nodeId)
                    if let error = GlobalProxyManager.opencode.operationError {
                        throw NSError(domain: "AIUsage.OpenCode", code: 3, userInfo: [NSLocalizedDescriptionKey: error])
                    }
                }
            } else if let node = store.activeNode {
                try store.deactivate()
                try await store.activate(node)
            } else {
                try store.deactivate()
            }
            store.refreshConfigContext()
        } catch {
            store.refreshConfigContext()
            actionError = error.localizedDescription
        }
    }

    /// 切换节点的代理模式开关；若该节点正在生效，upsert 会自动按新模式重新激活。
    private func toggleProxyMode(_ node: OpenCodeNode) {
        var updated = node
        updated.proxyEnabled.toggle()
        if !(1...65_535).contains(updated.proxyPort) {
            updated.proxyPort = OpenCodeNode.defaultProxyPort
        }
        store.upsert(updated)
    }

    /// 「仅代理」启停：拉起/停止本地透传进程但不接管 opencode.json（配合启动命令使用）。
    private func toggleProxyOnly(_ node: OpenCodeNode) {
        guard !activationInProgress else { return }
        activationInProgress = true
        Task {
            defer { activationInProgress = false }
            do {
                try await store.toggleProxyOnly(node)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    /// 卡片上的默认模型快速切换：保存即生效（激活中节点由 upsert 自动重写 opencode.json）。
    private func selectDefaultModel(_ node: OpenCodeNode, model: String) {
        guard node.models.contains(model), node.defaultModel != model else { return }
        var updated = node
        updated.defaultModel = model
        store.upsert(updated)
    }

    private func testConnectivity(_ node: OpenCodeNode) {
        guard connectivityStates[node.id]?.isTesting != true else { return }
        var state = connectivityStates[node.id] ?? ProxyConnectivityTestState()
        state.isTesting = true
        connectivityStates[node.id] = state
        Task {
            let result = await OpenCodeConnectivityTester.test(node: node)
            connectivityStates[node.id] = result
        }
    }

    /// 复制「不改全局配置即可启动」的命令（OPENCODE_CONFIG 指向导出的独立配置）。
    private func copyLaunchCommand(_ node: OpenCodeNode) {
        do {
            let command = try OpenCodeConfigManager.shared.makeLaunchCommand(
                node: node,
                commonSettings: store.commonSettings(for: node)
            )
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(command, forType: .string)
        } catch {
            actionError = error.localizedDescription
        }
    }

}

#Preview {
    OpenCodeManagementView()
        .frame(width: 900, height: 700)
}
