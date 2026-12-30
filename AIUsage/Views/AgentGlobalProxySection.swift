import AgentTools
import QuotaBackend
import SwiftUI

// MARK: - Harness / Pi / OpenClaw / Hermes 的全局代理卡片
// 与 Codex、OpenCode 用同一个外壳。客户端只认一个固定的入口和模型名，节点与真实模型在这里换，已经打开的会话立即生效。

struct AgentGlobalProxySection: View {
    let track: GlobalProxyTrack
    let tint: Color
    @ObservedObject private var manager: GlobalProxyManager
    @ObservedObject private var runtime: GlobalProxyRuntime
    @ObservedObject private var catalog = AgentNodeCatalog.shared
    @ObservedObject private var lists = ClientModelLists.shared
    @State private var chosenID = ""

    init(track: GlobalProxyTrack, tint: Color) {
        self.track = track; self.tint = tint
        _manager = ObservedObject(wrappedValue: .agent(track))
        _runtime = ObservedObject(wrappedValue: .instance(for: track))
    }

    private var nodes: [GlobalProxyNodeRef] { manager.availableNodes() }
    private var interface: OpenCodeProtocol { manager.config.agentInterface(track) }
    private var title: String { track.agentTitle }

    /// 启用时是代理里的节点；没启用时是用户选的，默认取客户端正在用的那个。
    private var nodeID: String {
        if manager.isEnabled { return manager.activeNodeId ?? "" }
        let current = catalog.state(track).provider
        return [chosenID, current ?? "", manager.activeNodeId ?? ""].first { id in nodes.contains { $0.id == id } } ?? nodes.first?.id ?? ""
    }

    var body: some View {
        GlobalProxySectionScaffold(
            brand: tint, title: L("Global Proxy", "全局代理"),
            subtitle: L("Switch nodes and models in sessions that are already open", "已经打开的 \(title) 会话也能随时换节点和模型"),
            isEnabled: manager.isEnabled, isRunning: runtime.isRunning, isRuntimeOwnedByAnotherConsumer: false, otherConsumerStatus: nil, isBusy: manager.isBusy,
            port: manager.config.port, bindHost: manager.config.displayBindHost,
            allowLAN: Binding(get: { manager.config.effectiveAllowLAN }, set: { manager.updateAllowLAN($0) }),
            hasNodes: !nodes.isEmpty, showsDedicatedRoute: true, emptyHint: emptyHint, errorText: manager.operationError,
            toggle: Binding(get: { manager.isEnabled }, set: { $0 ? enable() : disable() }),
            nodeControl: { route }, config: { settings }, runningSummary: { summary }
        )
    }

    private var emptyHint: String {
        guard catalog.nodes(track).contains(where: \.canBeRouted) else { return L("Add a node below first.", "请先在下面添加一个节点。") }
        return L("No node speaks \(interface.displayName). Choose another interface.", "没有使用「\(interface.displayName)」协议的节点，请换一种接口。")
    }

    private func enable() {
        let id = nodeID
        guard !id.isEmpty else { return }
        Task {
            // 启用前正在用的模型不变。
            let state = catalog.state(track)
            if state.provider == id, let model = state.model { _ = await manager.switchRoutedModel(to: model, for: id) }
            if let node = catalog.node(id, in: track) { await ModelFacts.shared.prepare(node.models.map(\.id)) }
            await manager.enable(activeNodeId: id)
        }
    }

    private func pick(_ model: String, for id: String) {
        guard let node = catalog.node(id, in: track) else { return }
        Task {
            do { _ = try await AgentRouter.add(model, to: node, in: track) } catch { return manager.operationError = error.localizedDescription }
            await manager.switchRoutedModel(to: model, for: id)
        }
    }

    private func disable() { Task { await manager.disable() } }

    private var route: some View {
        let id = nodeID, model = manager.routedModel(for: id) ?? ""
        return HStack(spacing: 8) {
            GlobalProxyInlineLabel(text: L("Node", "节点"))
            GlobalProxyChipMenu(brand: tint, title: nodes.first { $0.id == id }?.name ?? L("Select", "选择"), systemImage: "bolt.fill", isDisabled: manager.isBusy,
                                items: nodes.map { .init(id: $0.id, name: $0.name) }, selectedId: id) { next in
                chosenID = next
                if manager.isEnabled { Task { await manager.switchActiveNode(to: next) } }
            }
            Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary).accessibilityHidden(true)
            GlobalProxyInlineLabel(text: L("Model", "模型"))
            GlobalProxyChipMenu(brand: tint, title: model.nilIfBlank ?? L("Select", "选择"), systemImage: "cpu", isDisabled: manager.isBusy || id.isEmpty,
                                items: (catalog.node(id, in: track).map { AgentRouter.choices($0, in: track) } ?? []).map { .init(id: $0, name: $0) }, selectedId: model,
                                onSelect: { pick($0, for: id) }, emptyMessage: L("No models available", "暂无可用模型"),
                                refresh: { if let node = catalog.node(id, in: track), AgentRouter.canPickMore(node, in: track) { try? await lists.readOffers(track, node) } })
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var summary: some View {
        GlobalProxySummaryChip(label: L("Interface", "接口"), value: interface.displayName)
        GlobalProxySummaryChip(label: L("Client Model", "客户端模型"), value: manager.config.virtualModel)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                GlobalProxyField(label: L("Interface", "接口")) {
                    GlobalProxyChipMenu(brand: tint, title: interface.displayName, systemImage: "arrow.left.arrow.right", isDisabled: manager.isEnabled || manager.isBusy,
                                        items: OpenCodeProtocol.allCases.map { .init(id: $0.rawValue, name: $0 == .anthropic ? $0.displayName + L(" · every node", " · 全部节点") : $0.displayName) },
                                        selectedId: interface.rawValue) { raw in OpenCodeProtocol(rawValue: raw).map(manager.updateOpenCodeInterface) }
                }
                GlobalProxyField(label: L("Client Model", "客户端模型")) {
                    GlobalProxyClientModelField(client: title, name: manager.config.virtualModel) { save(model: $0) }
                }
                GlobalProxyField(label: L("Port", "端口")) {
                    TextField("", value: Binding(get: { manager.config.port }, set: { save(port: $0) }), format: IntegerFormatStyle<Int>.number.grouping(.never))
                        .textFieldStyle(.roundedBorder).frame(width: 90)
                }
                Spacer(minLength: 0)
            }
            GlobalProxyRestartNotice(text: L(
                "Turning this on or off, or changing these settings, applies to new sessions. AIUsage must keep running while the proxy is on.",
                "启用、停用和修改这些设置，对新会话生效。启用期间需要让 AIUsage 保持运行。"))
        }
    }

    private func save(port: Int? = nil, model: String? = nil) {
        manager.updateSettings(port: port ?? manager.config.port, virtualModel: model ?? manager.config.virtualModel, clientKey: manager.config.clientKey)
    }
}

/// 全局代理开着，但用户在客户端里又选了别的模型：新会话不经过代理，说明一下并给出换回来的按钮。
struct AgentDriftNotice: View {
    let track: GlobalProxyTrack
    let isUsingGlobal: Bool
    let reload: () -> Void
    @ObservedObject private var manager: GlobalProxyManager

    init(track: GlobalProxyTrack, isUsingGlobal: Bool, reload: @escaping () -> Void) {
        self.track = track; self.isUsingGlobal = isUsingGlobal; self.reload = reload
        _manager = ObservedObject(wrappedValue: .agent(track))
    }

    var body: some View {
        if manager.isEnabled, !manager.isBusy, !isUsingGlobal {
            ProxyNotice(icon: "arrow.triangle.branch", tint: .orange, title: L("\(track.agentTitle) isn't using the global proxy", "\(track.agentTitle) 没有在用全局代理"),
                        message: L("Another model was chosen in \(track.agentTitle), so new sessions bypass the proxy.", "有人在 \(track.agentTitle) 里选了别的模型，新会话不会经过代理。")) {
                Button(L("Use the proxy", "改回全局代理")) {
                    do { try manager.reapplyCLIConfig() } catch { manager.operationError = error.localizedDescription }
                    reload()
                }
                Button(L("Turn it off", "停用代理")) { Task { await manager.disable(); reload() } }
            }
        }
    }
}
