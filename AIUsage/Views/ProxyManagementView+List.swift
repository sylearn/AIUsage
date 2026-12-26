import SwiftUI
import QuotaBackend

// MARK: - ProxyManagementView Node List
// 节点列表（展开时内联统计与最近请求）、搜索和排序提交。

extension ProxyManagementView {

    // MARK: - Configurations List

    private var visibleConfigs: [ProxyConfiguration] {
        guard let query = nodeSearch.nilIfBlank else { return displayConfigs }
        return displayConfigs.filter { config in
            ([config.name, config.upstreamBaseURL, config.anthropicBaseURL] + config.modelCatalog.models)
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var configurationsList: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Claude 节点页的页头已经是「节点」，条目多到需要搜索时才再出现列表标题。
            if family.isCodex || displayConfigs.count >= ProxySectionHeaderMetrics.searchThreshold {
                ProxySectionHeader(title: family.isCodex ? L("API nodes", "API 节点") : L("All nodes", "全部节点"),
                                   count: displayConfigs.count, search: $nodeSearch)
            }
            if visibleConfigs.isEmpty {
                ProxyNoMatches { nodeSearch = "" }
            } else {
                NodeReorderList(
                    items: visibleConfigs,
                    isEnabled: nodeSearch.nilIfBlank == nil,
                    onBegin: { selectedConfigId = nil },
                    onReorder: reorder
                ) { config, handle in
                    VStack(spacing: 8) {
                        card(for: config, handle: handle).equatable()
                        if selectedConfigId == config.id, config.needsProxyProcess {
                            statisticsSection(for: config)
                        }
                    }
                }
            }
        }
    }

    private func card(for config: ProxyConfiguration, handle: NodeDragHandle) -> ConfigurationCardView {
        let stats = viewModel.statistics[config.id] ?? .empty
        return ConfigurationCardView(
            config: config,
            isActive: nodeIsRoutedToClient(config),
            isProxyOnlyRunning: showsActivationControl
                ? viewModel.proxyOnlyRunningIds.contains(config.id)
                : viewModel.isNodeRuntimeRunning(config.id),
            isRuntimeManuallyHeld: viewModel.proxyOnlyRunningIds.contains(config.id),
            showsActivationControl: showsActivationControl,
            isBusy: viewModel.isOperationInProgress(config.id) || isManagedRuntimeBusy(nodeID: config.id),
            isActivationManaged: !family.isCodex && claudeGateway.isEnabled,
            claudeUsage: claudeNodeUsage(for: config.id),
            codexUsage: codexNodeUsage(for: config.id),
            deletionBlockReason: viewModel.managedRuntimeDeletionBlockReason(for: config.id),
            isSelected: selectedConfigId == config.id,
            statsRequests: stats.totalRequests,
            statsSuccessRate: stats.successRate,
            recentRate: viewModel.recentLogs[config.id]?.last?.outputRate,
            lastRequestAt: stats.lastRequestAt,
            connectivityState: viewModel.connectivityTestStates[config.id],
            handle: handle,
            onToggleActivation: { toggleRoute(for: config) },
            onToggleProxyOnly: {
                Task {
                    if showsActivationControl {
                        await viewModel.toggleProxyOnly(config.id)
                    } else {
                        await viewModel.toggleNodeRuntimeManually(config.id)
                    }
                }
            },
            onCopyLaunchCommand: { viewModel.copyLaunchCommand(for: config.id) },
            onTestConnectivity: { Task { await viewModel.testConnectivity(config.id) } },
            onEdit: {
                if let profile = viewModel.profileStore.profile(for: config.id) {
                    editingProfile = profile
                } else {
                    editingConfig = config
                }
            },
            onDelete: { pendingDeletionConfig = config },
            onDuplicate: { duplicateConfig(config) },
            onSelectDefaultModel: { model in switchDefaultModel(config, to: model) },
            onToggleSelection: {
                withAnimation(.easeInOut(duration: 0.2)) {
                    selectedConfigId = selectedConfigId == config.id ? nil : config.id
                }
            }
        )
    }

    /// 展示列表只是全局数组的一部分：把条目插到它在新顺序里的后一个节点之前。
    private func reorder(_ ids: [String], moved id: String) {
        let next = ids.firstIndex(of: id).map { ids.index(after: $0) }.flatMap { ids.indices.contains($0) ? ids[$0] : nil }
        let configurations = viewModel.configurations
        let slot: Int
        if let next, let index = configurations.firstIndex(where: { $0.id == next }) {
            slot = index
        } else {
            slot = (configurations.lastIndex { family.contains($0.nodeType) } ?? configurations.count - 1) + 1
        }
        viewModel.moveConfiguration(fromId: id, toIndex: slot)
    }

    private func nodeIsRoutedToClient(_ config: ProxyConfiguration) -> Bool {
        if family.isCodex {
            if codexGateway.isEnabled {
                return codexGateway.activeNodeId == config.id
            }
            return viewModel.isNodeActivated(config.id)
        }
        guard showsActivationControl else { return false }
        return viewModel.isNodeActivated(config.id)
    }

    private func claudeNodeUsage(for nodeID: String) -> ClaudeNodeUsage {
        guard !family.isCodex else { return .none }
        let directCode = viewModel.isNodeActivated(nodeID)
        let gatewayCode = claudeGateway.isEnabled && claudeGateway.activeNodeId == nodeID
        let node = viewModel.configurations.first(where: { $0.id == nodeID })
        let directCodeRunning = directCode && (node?.needsProxyProcess != true || viewModel.isProxyRunning(nodeID))
        let gatewayRunning = claudeGatewayRuntime.isProcessRunning
        let desktop = desktopGateway.isEnabled && desktopGateway.activeNodeId == nodeID
        let science = scienceProxy.isEnabled && scienceProxy.activeNodeId == nodeID
        return ClaudeNodeUsage(
            codeRoute: gatewayCode ? .gateway : (directCode ? .direct : nil),
            codeRunning: gatewayCode ? gatewayRunning : directCodeRunning,
            desktop: desktop,
            desktopRunning: desktop && desktopGatewayRuntime.isClaudeDesktopListenerRunning,
            science: science,
            scienceRunning: science && scienceProxy.isProxyRunning && scienceProxy.sandboxHealthy
        )
    }

    private func codexNodeUsage(for nodeID: String) -> CodexNodeUsage {
        guard family.isCodex else { return .none }
        if codexGateway.isEnabled, codexGateway.activeNodeId == nodeID {
            return CodexNodeUsage(route: .gateway, running: codexGatewayRuntime.isRunning)
        }
        if viewModel.isNodeActivated(nodeID) {
            let node = viewModel.configurations.first { $0.id == nodeID }
            let running = node?.needsProxyProcess != true || viewModel.isProxyRunning(nodeID)
            return CodexNodeUsage(route: .direct, running: running)
        }
        return .none
    }

    private func isManagedRuntimeBusy(nodeID: String) -> Bool {
        if codexGateway.activeNodeId == nodeID, codexGateway.isBusy { return true }
        if claudeGateway.activeNodeId == nodeID, claudeGateway.isBusy { return true }
        if desktopGateway.activeNodeId == nodeID, desktopGateway.isBusy { return true }
        if scienceProxy.activeNodeId == nodeID, scienceProxy.isBusy { return true }
        if openCodeGateway.activeNodeId == nodeID, openCodeGateway.isBusy { return true }
        return false
    }

    private func toggleRoute(for config: ProxyConfiguration) {
        Task {
            if family.isCodex { await toggleCodexRoute(config) } else { await viewModel.toggleActivation(config.id) }
        }
    }

    /// 全局代理开着时，节点开关热切换上游；关掉当前节点则停用全局代理。未开全局代理时走每节点接入。
    private func toggleCodexRoute(_ config: ProxyConfiguration) async {
        if codexGateway.isEnabled {
            if codexGateway.activeNodeId == config.id {
                await codexGateway.disable()
            } else {
                await viewModel.activateConfiguration(config.id)
            }
            if let failure = codexGateway.operationError {
                viewModel.operationErrorMessage = failure
            }
            return
        }
        await viewModel.toggleActivation(config.id)
    }

    // MARK: - Model Quick Switch

    /// 卡片上的默认模型快速切换：从模型目录点选 → 写入 profile 并走滚动重载。
    /// 激活中节点自动断开→保存→重新接入；费用规则按真实模型名独立匹配。
    func switchDefaultModel(_ config: ProxyConfiguration, to model: String) {
        Task { await viewModel.switchDefaultModel(nodeID: config.id, to: model) }
    }
}
