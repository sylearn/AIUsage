import AgentTools
import QuotaBackend
import SwiftUI

/// 菜单栏里 Harness、Pi、OpenClaw、Hermes 的面板：全局代理开关、账号、节点和模型，与 Codex、OpenCode 同一种样子。
struct MenuBarAgentPanel: View {
    let track: GlobalProxyTrack
    let icon: String
    let tint: Color
    let close: () -> Void
    let report: (String) -> Void
    @ObservedObject private var manager: GlobalProxyManager
    @ObservedObject private var catalog = AgentNodeCatalog.shared
    @ObservedObject private var lists = ClientModelLists.shared
    @ObservedObject private var balances = NodeBalanceStore.shared
    /// Harness 自带的 DeepSeek 账号。
    @State private var deepSeek: (isSignedIn: Bool, balance: APIKeyBalanceTarget?)?

    init(track: GlobalProxyTrack, icon: String, tint: Color, close: @escaping () -> Void, report: @escaping (String) -> Void) {
        self.track = track; self.icon = icon; self.tint = tint; self.close = close; self.report = report
        _manager = ObservedObject(wrappedValue: .agent(track))
    }

    private var state: AgentRouteState { catalog.state(track) }
    private var activeNode: AgentRouteNode? { catalog.node(manager.isEnabled ? manager.activeNodeId : state.nodeID, in: track) }
    private var title: String { track == .harness ? "DeepSeek Harness" : track.agentTitle }

    var body: some View {
        let current = catalog.node(state.nodeID, in: track), routable = manager.availableNodes()
        MenuBarTrackPanel(
            title: title, brandAsset: icon, accent: tint, manager: manager, canEnableGlobal: !routable.isEmpty, sections: manager.isEnabled ? [hotSwap(routable)] : direct,
            onDeactivateActiveNode: !manager.isEnabled && current?.isManaged == true ? { perform(clear) } : nil,
            onEnableGlobal: { enable(routable) }, onDisableGlobal: { run { await manager.disable() } }, modelPicker: picker(current))
            .onAppear(perform: load)
            .task(id: state.logins.map(\.provider) + state.nodes.filter(\.isKeyOnly).map(\.id)) { await catalog.loadModels(track) }
            .task(id: activeNode?.id) {
                // 正在用的节点还没读过列表时读一次，菜单里才有得选。
                if let node = activeNode, AgentRouter.canPickMore(node, in: track), lists.offered(track, node).isEmpty { try? await lists.readOffers(track, node) }
            }
    }

    // MARK: Rows

    private func hotSwap(_ nodes: [GlobalProxyNodeRef]) -> MenuBarTrackPanelSection {
        .init(id: "hotswap", title: L("Active node · hot-swap", "激活节点 · 热切换"), rows: nodes.map { node in
            .init(id: node.id, name: node.name, subtitle: manager.routedModel(for: node.id), isActive: manager.activeNodeId == node.id) {
                run { await manager.switchActiveNode(to: node.id) }
                close()
            }
        })
    }

    private var direct: [MenuBarTrackPanelSection] {
        var sections: [MenuBarTrackPanelSection] = []
        var signedIn: [MenuBarTrackPanelRow] = []
        if let deepSeek {
            signedIn.append(.init(id: "deepseek-account", name: L("DeepSeek account", "DeepSeek 账号"), subtitle: balance(deepSeek), isActive: state.provider == HarnessAccount.provider,
                                  isDisabled: !deepSeek.isSignedIn && state.provider != HarnessAccount.provider) { choose(HarnessAccount.provider, HarnessAccount.models[0]) })
        }
        // 同一提供商的几份登录在主窗口里换先后，这里只列先用的那份。
        for account in state.logins where account.isPreferred {
            let model = preferredModel(account.provider)
            signedIn.append(.init(id: account.id, name: AgentProviderName.title(account.provider), subtitle: [account.label, model].compactMap { $0 }.joined(separator: " · ").nilIfBlank,
                                  isActive: state.provider == account.provider, isDisabled: model == nil || account.isBroken) { if let model { choose(account.provider, model) } })
        }
        // 正在用的来源不在上面任何一处（比如靠环境变量登录的），也要说明现在用谁。
        if let provider = state.provider, catalog.node(state.nodeID, in: track) == nil, !signedIn.contains(where: \.isActive), !state.usesGlobal {
            signedIn.append(.init(id: "own", name: AgentProviderName.title(provider), subtitle: state.model, isActive: true) {})
        }
        if state.provider == nil {
            signedIn.append(.init(id: "own", name: track == .harness ? L("Harness preset", "Harness 预设") : L("Chosen by \(title)", "由 \(title) 选择"),
                                  subtitle: L("Not managed by AIUsage", "不由 AIUsage 接管"), isActive: true) {})
        }
        if !signedIn.isEmpty { sections.append(.init(id: "accounts", title: L("Accounts", "账号"), rows: signedIn)) }
        sections.append(.init(id: "nodes", title: L("API Nodes", "API 节点"), rows: catalog.nodes(track).map { node in
            .init(id: node.id, name: node.name, subtitle: state.nodeID == node.id ? state.model : AgentRouter.preferredModel(of: node, in: track), isActive: state.nodeID == node.id,
                  isDisabled: node.models.isEmpty) {
                close()
                Task { do { try await AgentRouter.use(node, in: track) } catch { report(error.localizedDescription) } }
            }
        }))
        return sections
    }

    private func balance(_ account: (isSignedIn: Bool, balance: APIKeyBalanceTarget?)) -> String {
        guard account.isSignedIn else { return L("Not signed in", "还没有登录") }
        let amounts = account.balance.flatMap { balances.results[$0.cacheKey]?.amounts } ?? []
        return amounts.isEmpty ? L("Billed to your balance", "从账户余额扣费") : amounts.map(NodeBalancePresentation.text).joined(separator: " · ")
    }

    // MARK: Models

    private func models(_ provider: String) -> [String] { provider == HarnessAccount.provider ? HarnessAccount.models : lists.models(track, provider) }

    private func preferredModel(_ provider: String) -> String? {
        if state.provider == provider { return state.model }
        let known = models(provider), chosen = manager.config.routedModelOverride(for: provider)
        return known.contains { $0 == chosen } ? chosen : known.first
    }

    private func picker(_ current: AgentRouteNode?) -> MenuBarModelPicker? {
        if manager.isEnabled {
            guard let id = manager.activeNodeId, let node = activeNode else { return nil }
            let models = AgentRouter.choices(node, in: track)
            guard models.count > 1 else { return nil }
            return .init(nodeName: node.name, models: models, current: manager.routedModel(for: id), note: L("Hot-swapped · running sessions keep working", "热切换 · 运行中的会话不受影响")) { _, model in pick(model, node) }
        }
        guard let provider = state.provider else { return nil }
        let known = current.map { AgentRouter.choices($0, in: track) } ?? models(provider), all = known + [state.model].compactMap { $0 }.filter { !known.contains($0) }
        guard all.count > 1 else { return nil }
        return .init(nodeName: "", models: all, current: state.model, note: L("Applies to new sessions", "新会话生效")) { _, model in
            if let current { pick(model, current) } else { choose(provider, model, closes: false) }
        }
    }

    // MARK: Actions

    private func pick(_ model: String, _ node: AgentRouteNode) {
        Task {
            do { try await AgentRouter.use(AgentRouter.add(model, to: node, in: track), model: model, in: track) } catch { report(error.localizedDescription) }
        }
    }

    private func choose(_ provider: String, _ model: String, closes: Bool = true) {
        guard state.provider != provider || state.model != model else { return }
        if closes { close() }
        manager.rememberModel(model, for: provider)
        perform {
            if let client = track.agentClient { try AgentProfile(client).select(provider: provider, model: model) } else {
                let profile = try HarnessProfile(name: HarnessLinkStore.primaryProfile)
                if provider == HarnessAccount.provider { try profile.selectAccount(model: model) } else { try profile.select(provider: provider, model: model) }
            }
        }
    }

    private func clear() throws {
        if let client = track.agentClient { try AgentProfile(client).clearSelection() } else { try HarnessProfile(name: HarnessLinkStore.primaryProfile).clearSelection() }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { report(track.agentClient.map { agentMessage(error, $0) } ?? harnessMessage(error)) }
        catalog.refresh(track)
    }

    private func enable(_ nodes: [GlobalProxyNodeRef]) {
        let wanted = [state.provider, manager.activeNodeId].compactMap { $0 }.first { id in nodes.contains { $0.id == id } } ?? nodes.first?.id
        guard let wanted else { return }
        run {
            // 启用前正在用的模型不变。
            if state.provider == wanted, let model = state.model { _ = await manager.switchRoutedModel(to: model, for: wanted) }
            await manager.enable(activeNodeId: wanted)
        }
    }

    private func run(_ action: @escaping () async -> Void) {
        manager.operationError = nil
        Task {
            await action()
            if let reason = manager.operationError { report(reason) }
        }
    }

    private func load() {
        catalog.refresh(track)
        if track == .harness, let profile = try? HarnessProfile(name: HarnessLinkStore.primaryProfile) {
            let target = profile.accountBalance()
            deepSeek = profile.isSignedIn() || profile.usesAccount ? (profile.isSignedIn(), target) : nil
            if let target { Task { await balances.refresh(target) } }
        }
    }
}
