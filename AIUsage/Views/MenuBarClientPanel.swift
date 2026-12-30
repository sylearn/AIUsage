import QuotaBackend
import SwiftUI

/// 菜单栏里某个客户端的面板：换节点、账号和模型。
/// 只有打开时才存在，所以可以放心订阅各条轨道的运行状态。
struct MenuBarClientPanel: View {
    let client: MenuBarClient
    let close: () -> Void
    /// 操作失败的原因。面板随操作收起，不说一声就像没点到。
    let report: (String) -> Void
    private let appState = AppState.shared
    @ObservedObject private var proxyVM = ProxyViewModel.shared
    @ObservedObject private var openCodeStore = OpenCodeNodeStore.shared
    @ObservedObject private var globalCodex = GlobalProxyManager.codex
    @ObservedObject private var globalClaude = GlobalProxyManager.claude
    @ObservedObject private var globalOpenCode = GlobalProxyManager.opencode
    @ObservedObject private var activation = ProviderActivationManager.shared

    var body: some View {
        switch client {
        case .codex: codexClaudePanel(family: .codex)
        case .claude: codexClaudePanel(family: .claude)
        case .opencode: openCodePanel()
        case .harness: MenuBarAgentPanel(track: .harness, icon: "dsh", tint: ProxyTint.harness, close: close, report: report)
        case .pi, .openclaw, .hermes:
            if let agent = client.agent { MenuBarAgentPanel(track: agent.track, icon: agent.icon, tint: agent.tint, close: close, report: report).id(agent) }
        }
    }

    // MARK: - Claude / Codex 面板

    private func codexClaudePanel(family: ProxyNodeFamily) -> some View {
        let manager = family.isCodex ? globalCodex : globalClaude
        let globalEnabled = manager.isEnabled
        let routeManaged = globalEnabled
        let globalNodes = manager.availableNodes()
        let activeId = proxyVM.activatedId(isCodex: family.isCodex)
        let familyNodes = proxyVM.configurations.filter { family.contains($0.nodeType) }
        let title = family.isCodex ? "Codex" : "Claude Code"
        let brandAsset = family.isCodex ? "codex" : "claude"
        let accent = family.isCodex ? ProxyTint.codex : ProxyTint.anthropic

        var sections: [MenuBarTrackPanelSection] = []
        var onDeactivate: (() -> Void)?

        if routeManaged {
            sections = [hotSwapSection(manager: manager, nodes: globalNodes)]
        } else if family.isCodex {
            let subEntries = codexSubscriptionEntries(family: family)
            if !subEntries.isEmpty {
                sections.append(MenuBarTrackPanelSection(
                    id: "sub", title: L("Subscription", "订阅账号"),
                    rows: subEntries.map { entry in
                        let isActive = activeId == nil
                            && ProviderActivationManager.shared.isActiveAccount(entry)
                        let viewOnly = ProviderActivationManager.shared.isRemoteViewOnly(entry)
                        return MenuBarTrackPanelRow(id: entry.id, name: entry.accountPrimaryLabel,
                                                    subtitle: viewOnly ? ProviderActivationManager.remoteViewOnlyLabel : entry.liveProvider?.membershipLabel,
                                                    isActive: isActive, isDisabled: viewOnly) {
                            close()
                            do { try ProviderActivationManager.shared.activateAccount(entry: entry) } catch { fail(error) }
                        }
                    }))
            }
            if !familyNodes.isEmpty {
                sections.append(MenuBarTrackPanelSection(
                    id: "nodes", title: L("API Nodes", "API 节点"),
                    rows: familyNodes.map { perNodeRow($0) }))
            }
            onDeactivate = deactivateProxyClosure(activeId: activeId)
        } else {
            let mode = manager.config.effectiveClaudeCodeCatalogMode
            sections = [MenuBarTrackPanelSection(
                id: "code-gateway",
                title: mode == .smartRoutes
                    ? L("Code route · hot-switch", "Code 路由 · 热切换")
                    : L("Code route · restart required", "Code 路由 · 需重启"),
                rows: globalNodes.map { node in
                    MenuBarTrackPanelRow(
                        id: node.id,
                        name: node.name,
                        isActive: manager.activeNodeId == node.id && manager.isEnabled
                    ) {
                        run(manager) {
                            if manager.isEnabled {
                                await manager.switchActiveNode(to: node.id)
                            } else {
                                await manager.enable(activeNodeId: node.id)
                            }
                        }
                        close()
                    }
                }
            )]
            onDeactivate = nil
        }
        if sections.isEmpty {
            sections = [MenuBarTrackPanelSection(id: "empty", rows: [])]
        }

        let preferred = manager.activeNodeId ?? activeId ?? globalNodes.first?.id
        let picker: MenuBarModelPicker?
        if family.isCodex {
            picker = routeManaged
                ? globalRouteModelPicker(manager: manager)
                : codexNodeModelPicker(activeId: activeId)
        } else {
            picker = claudeCodeModelPicker(manager: manager)
        }
        return MenuBarTrackPanel(
            title: title, brandAsset: brandAsset, accent: accent, manager: manager,
            canEnableGlobal: !globalNodes.isEmpty,
            sections: sections,
            onDeactivateActiveNode: onDeactivate,
            onEnableGlobal: { guard let id = preferred else { return }
                run(manager) { await manager.enable(activeNodeId: id) } },
            onDisableGlobal: { run(manager) { await manager.disable() } },
            modelPicker: picker
        )
    }

    // MARK: - 模型选择（面板底部「模型」区）

    /// Codex / OpenCode 全局代理：在常驻代理里热替换上游真实模型，CLI 侧入口名不变。
    private func globalRouteModelPicker(manager: GlobalProxyManager) -> MenuBarModelPicker? {
        guard manager.isEnabled,
              let nodeId = manager.activeNodeId,
              let node = manager.node(for: nodeId) else { return nil }
        let models = manager.availableModels(for: nodeId)
        guard models.count > 1 else { return nil }
        return MenuBarModelPicker(
            nodeName: node.name,
            models: models,
            current: manager.routedModel(for: nodeId),
            note: L("Hot-swapped · running sessions keep working", "热切换 · 运行中的会话不受影响"),
            onSelect: { _, model in
                run(manager) { await manager.switchRoutedModel(to: model, for: nodeId) }
            }
        )
    }

    /// Codex 每节点接入：改节点模型并重写 config.toml，新开的 Codex 会话生效。
    private func codexNodeModelPicker(activeId: String?) -> MenuBarModelPicker? {
        guard let activeId,
              let node = proxyVM.configurations.first(where: { $0.id == activeId }) else { return nil }
        let models = node.runtimeModelCatalog
        guard models.count > 1 else { return nil }
        return MenuBarModelPicker(
            nodeName: node.name,
            models: models,
            current: node.modelMapping.bigModel.name,
            note: L("Applies to new Codex sessions", "新开的 Codex 会话生效"),
            onSelect: { _, model in
                runNode { await proxyVM.switchDefaultModel(nodeID: activeId, to: model) }
            }
        )
    }

    /// Claude Code Gateway：按「默认 / Opus / Sonnet / Haiku」四条路由分别覆盖当前节点的模型。
    /// 选回节点自身的默认值会移除覆盖，之后节点编辑仍会自动生效。
    private func claudeCodeModelPicker(manager: GlobalProxyManager) -> MenuBarModelPicker? {
        guard manager.isEnabled,
              let nodeId = manager.activeNodeId,
              let node = proxyVM.configurations.first(where: { $0.id == nodeId }) else { return nil }
        let models = node.runtimeModelCatalog
        guard models.count > 1 else { return nil }
        let resolved = manager.config.effectiveClaudeCodeModels(for: node)
        let routes = ClaudeAppModelRoute.allCases.map { route in
            MenuBarModelPicker.Route(
                id: route.rawValue,
                title: route == .defaultModel ? L("Default", "默认") : route.title,
                current: resolved.model(for: route)
            )
        }
        let hotSwitch = manager.config.effectiveClaudeCodeCatalogMode == .smartRoutes
        return MenuBarModelPicker(
            nodeName: node.name,
            models: models,
            routes: routes,
            note: hotSwitch
                ? L("Smart routes · applies immediately", "智能路由 · 立即生效")
                : L("Node catalog · restart Claude Code to apply", "节点目录 · 重启 Claude Code 后生效"),
            onSelect: { routeID, model in
                guard let route = routeID.flatMap(ClaudeAppModelRoute.init(rawValue:)) else { return }
                run(manager) { await manager.updateClaudeCodeModelOverride(nodeID: nodeId, route: route, model: model) }
            }
        )
    }

    /// OpenCode 每节点接入：改「默认模型节点」的默认模型（即 opencode.json 顶层 model）。
    /// 节点解析与 OpenCodeNodeStore.rewriteManagedConfig 一致：手选的默认节点优先，否则取列表中第一个激活节点。
    private func openCodeNodeModelPicker() -> MenuBarModelPicker? {
        let activeIds = Set(openCodeStore.activeNodeIds)
        let chosen = openCodeStore.openCodeDefaultNodeId.flatMap { id in
            activeIds.contains(id) ? openCodeStore.nodes.first { $0.id == id } : nil
        }
        guard let node = chosen ?? openCodeStore.nodes.first(where: { activeIds.contains($0.id) }) else { return nil }
        let models = node.models
        guard models.count > 1 else { return nil }
        return MenuBarModelPicker(
            nodeName: node.displayName,
            models: models,
            current: node.effectiveDefaultModel,
            note: L("Applies to new OpenCode sessions", "新开的 OpenCode 会话生效"),
            onSelect: { _, model in
                guard let latest = openCodeStore.nodes.first(where: { $0.id == node.id }),
                      latest.models.contains(model), latest.defaultModel != model else { return }
                var updated = latest
                updated.defaultModel = model
                openCodeStore.upsert(updated)
            }
        )
    }

    // MARK: - OpenCode 面板

    private func openCodePanel() -> some View {
        let manager = globalOpenCode
        let globalEnabled = manager.isEnabled
        let globalNodes = manager.availableNodes()
        let accent = ProxyTint.openCode
        let activeId = openCodeStore.activeNodeIds.last

        var sections: [MenuBarTrackPanelSection] = []
        var onDeactivate: (() -> Void)?

        if globalEnabled {
            sections = [hotSwapSection(manager: manager, nodes: globalNodes)]
        } else {
            let rows = openCodeStore.nodes.map { node -> MenuBarTrackPanelRow in
                let isActive = openCodeStore.activeNodeIds.contains(node.id)
                return MenuBarTrackPanelRow(
                    id: node.id, name: node.displayName, subtitle: node.effectiveDefaultModel.nilIfBlank, isActive: isActive,
                    isDisabled: !node.isComplete
                ) {
                    close()
                    Task {
                        do {
                            if isActive { try openCodeStore.deactivate(node) } else { try await openCodeStore.activate(node) }
                        } catch { fail(error) }
                    }
                }
            }
            sections = [MenuBarTrackPanelSection(id: "nodes", rows: rows)]
            if !openCodeStore.activeNodeIds.isEmpty {
                onDeactivate = {
                    close()
                    do { try openCodeStore.deactivate() } catch { fail(error) }
                }
            }
        }

        let preferred = manager.activeNodeId ?? activeId ?? globalNodes.first?.id
        return MenuBarTrackPanel(
            title: "OpenCode", brandAsset: "opencode", accent: accent, manager: manager,
            canEnableGlobal: !globalNodes.isEmpty,
            sections: sections,
            onDeactivateActiveNode: onDeactivate,
            onEnableGlobal: { guard let id = preferred else { return }
                run(manager) { await manager.enable(activeNodeId: id) } },
            onDisableGlobal: { run(manager) { await manager.disable() } },
            modelPicker: globalEnabled
                ? globalRouteModelPicker(manager: manager)
                : openCodeNodeModelPicker()
        )
    }

    // MARK: - Section / Row 构造

    /// 全局代理 ON 时的「激活节点 · 热切换」分区。
    private func hotSwapSection(manager: GlobalProxyManager,
                                nodes: [GlobalProxyNodeRef]) -> MenuBarTrackPanelSection {
        let title = manager.track == .claude
            && manager.config.effectiveClaudeCodeCatalogMode == .fullNodeCatalog
            ? L("Active node · restart Code", "激活节点 · 需重启 Code")
            : L("Active node · hot-swap", "激活节点 · 热切换")
        return MenuBarTrackPanelSection(
            id: "hotswap",
            title: title,
            rows: nodes.map { node in
                MenuBarTrackPanelRow(id: node.id, name: node.name,
                                     isActive: manager.activeNodeId == node.id) {
                    run(manager) { await manager.switchActiveNode(to: node.id) }
                    close()
                }
            })
    }

    /// 每节点激活模式下的代理节点行（点击 = 写 CLI 配置激活 / 停用）。
    private func perNodeRow(_ config: ProxyConfiguration) -> MenuBarTrackPanelRow {
        MenuBarTrackPanelRow(id: config.id, name: config.name, subtitle: config.defaultModel.nilIfBlank,
                             isActive: proxyVM.isNodeActivated(config.id)) {
            runNode { await proxyVM.toggleActivation(config.id) }
            close()
        }
    }

    private func deactivateProxyClosure(activeId: String?) -> (() -> Void)? {
        guard let activeId else { return nil }
        return { runNode { await proxyVM.deactivateConfiguration(activeId) }; close() }
    }

    // MARK: - 结果

    private func fail(_ error: Error) { report(ProviderActivationManager.reason(for: error)) }

    private func run(_ manager: GlobalProxyManager, _ action: @escaping () async -> Void) {
        // 清掉上一次的原因，免得把旧错误当成这次的结果。
        if manager.operationError != nil { manager.operationError = nil }
        Task {
            await action()
            if let reason = manager.operationError { report(reason) }
        }
    }

    private func runNode(_ action: @escaping () async -> Void) {
        if proxyVM.operationErrorMessage != nil { proxyVM.operationErrorMessage = nil }
        Task {
            await action()
            if let reason = proxyVM.operationErrorMessage { report(reason) }
        }
    }

    private func codexSubscriptionEntries(family: ProxyNodeFamily) -> [ProviderAccountEntry] {
        guard family.isCodex else { return [] }
        return CodexSubscriptionOrderStore.shared.ordered(
            appState.providerAccountGroups.first { $0.providerId == "codex" }?.accounts ?? [])
    }
}
