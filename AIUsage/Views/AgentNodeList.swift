import AgentTools
import QuotaBackend
import SwiftUI

// MARK: - 节点列表
// Harness、Pi、OpenClaw、Hermes 共用。开关表示「客户端正在用它」：平时写进客户端的默认设置，全局代理开着时直接在代理里切换。
// 每个节点记着自己选的模型，换模型不必先打开它。

struct AgentNodeList: View {
    let track: GlobalProxyTrack
    let tint: Color
    let nodes: [AgentRouteNode]
    /// 客户端配置里写着的默认来源和模型。Harness 按页面上选的配置档来。
    let provider: String?
    let model: String?
    var profile: String?
    let config: URL
    let footnote: String
    let linkedProvider: (AgentRouteNode) -> String?
    let edit: (AgentRouteNode) -> Void
    let duplicate: (AgentRouteNode) -> Void
    let remove: (AgentRouteNode) -> Void
    /// 打开客户端，管理它自己保存的密钥。
    let manage: () -> Void
    /// 关掉现在用的来源后，有没有之前的选择可以恢复。
    let canClear: Bool
    let clear: () throws -> Void
    /// 有改动时通知页面重新读取；带一句说明。
    let didChange: (String) -> Void
    let didFail: (String) -> Void

    @State private var search = ""
    @State private var expandedID: String?
    @State private var connectivity: [String: ProxyConnectivityTestState] = [:]
    @State private var busyID: String?
    @ObservedObject private var manager: GlobalProxyManager
    @ObservedObject private var usage = AgentProxyUsageStore.shared
    @ObservedObject private var lists = ClientModelLists.shared

    init(track: GlobalProxyTrack, tint: Color, nodes: [AgentRouteNode], provider: String?, model: String?, profile: String? = nil, config: URL, footnote: String,
         linkedProvider: @escaping (AgentRouteNode) -> String?, edit: @escaping (AgentRouteNode) -> Void, duplicate: @escaping (AgentRouteNode) -> Void,
         remove: @escaping (AgentRouteNode) -> Void, manage: @escaping () -> Void, canClear: Bool, clear: @escaping () throws -> Void, didChange: @escaping (String) -> Void, didFail: @escaping (String) -> Void) {
        self.track = track; self.tint = tint; self.nodes = nodes; self.provider = provider; self.model = model; self.profile = profile
        self.config = config; self.footnote = footnote; self.linkedProvider = linkedProvider; self.edit = edit; self.duplicate = duplicate
        self.remove = remove; self.manage = manage; self.canClear = canClear; self.clear = clear; self.didChange = didChange; self.didFail = didFail
        _manager = ObservedObject(wrappedValue: AgentRouter.manager(track))
    }

    private var visible: [AgentRouteNode] {
        guard let query = search.nilIfBlank else { return nodes }
        return nodes.filter { node in ([node.name, node.baseURL] + node.models.map(\.id)).contains { $0.localizedCaseInsensitiveContains(query) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProxySectionHeader(title: L("Nodes", "节点"), count: nodes.count, search: $search)
            if visible.isEmpty { ProxyNoMatches { search = "" } }
            NodeReorderList(items: visible, isEnabled: search.nilIfBlank == nil, onBegin: { expandedID = nil }, onReorder: { ids, _ in
                AgentNodeOrder.save(ids, track)
                didChange("")
            }) { node, handle in row(node, handle) }
            Label(footnote, systemImage: manager.isEnabled ? "bolt" : "lock").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4).padding(.top, 4)
        }
        .task(id: track) { await usage.refresh(track) }
    }

    private func isOn(_ node: AgentRouteNode) -> Bool { manager.isEnabled ? manager.activeNodeId == node.id : provider == node.id }

    private func row(_ node: AgentRouteNode, _ handle: NodeDragHandle) -> some View {
        let isOn = isOn(node), models = node.models.map(\.id), linked = linkedProvider(node)
        // 全局代理开着、但这个节点转发不了：开关不能用，悬停说明原因。
        let blocked = manager.isEnabled && manager.node(for: node.id) == nil
        var badges: [ProxyNodeBadge] = []
        if linked != nil { badges = [.init(text: L("Linked", "已链接"), tint: .secondary, help: L("Follows the API provider", "内容跟随 API 提供商"))] }
        if !node.isManaged {
            badges = [.init(text: L("Added in \(track.agentTitle)", "在 \(track.agentTitle) 里添加"), tint: .secondary,
                            help: node.isKeyOnly ? L("\(track.agentTitle) keeps the key", "密钥由 \(track.agentTitle) 保存") : L("Edit it in \(track.agentTitle)'s configuration", "请在 \(track.agentTitle) 的配置里修改"))]
        }
        let canTest = probe(node) != nil, hasNoModel = models.isEmpty && !isOn
        // 没有更早的选择可以恢复时，开关只能靠打开别的节点来关。
        let isStuck = manager.isEnabled ? isOn : isOn && !canClear
        let endpoint: String = node.baseURL.isEmpty ? L("Address provided by \(track.agentTitle)", "地址由 \(track.agentTitle) 提供") : proxyHostLabel(node.baseURL)
        let protocolName: String = node.api?.shortName ?? (node.isKeyOnly ? "API Key" : L("Other", "其他"))
        let current: String? = isOn && !manager.isEnabled ? model : AgentRouter.preferredModel(of: node, in: track)
        let help: String = blocked || hasNoModel ? AgentRouter.reason(node, in: track) : toggleHelp(isOn, isStuck: isStuck)
        var fetch: (() async throws -> Void)?
        if linked == nil, AgentRouter.canPickMore(node, in: track) { fetch = { try await lists.readOffers(track, node) } }
        return ProxyNodeRow(
            content: .init(
                name: node.name, upstream: node.baseURL, endpoint: endpoint, protocolName: protocolName, protocolTint: node.api?.tint ?? .secondary,
                badges: badges, metrics: metrics(node), models: models, offeredModels: lists.offered(track, node), currentModel: current, tint: tint,
                isOn: isOn, isBusy: busyID == node.id || manager.isBusy, isToggleDisabled: blocked || isStuck || hasNoModel,
                toggleHelp: help, connectivity: connectivity[node.id], balance: balance(node), isExpanded: expandedID == node.id),
            handle: handle,
            onToggle: { toggle(node, isOn: isOn) },
            onSelectModel: { choose($0, node, isOn: isOn) },
            fetchModels: fetch,
            onTest: canTest ? { test(node) } : nil,
            onEdit: node.isManaged ? { edit(node) } : nil,
            onExpand: { withAnimation(.easeInOut(duration: 0.2)) { expandedID = expandedID == node.id ? nil : node.id } },
            menu: { rowMenu(node, linked: linked, canTest: canTest) },
            detail: { detail(node) })
    }

    // 和上面分开写：合在一起时，旧一点的编译器推断不出类型。
    @ViewBuilder
    private func rowMenu(_ node: AgentRouteNode, linked: String?, canTest: Bool) -> some View {
        NodeBalanceMenu(target: balance(node))
        if canTest { Button(L("Test connectivity", "测试连通性"), systemImage: "bolt.horizontal.circle") { test(node) } }
        if node.isManaged { Button(editTitle(linked), systemImage: "square.and.pencil") { edit(node) } }
        if node.isKeyOnly {
            Button(L("Reload models", "重新读取模型"), systemImage: "arrow.clockwise") { reloadModels(node) }
            Button(L("Manage in \(track.agentTitle)", "在 \(track.agentTitle) 里管理"), systemImage: "terminal", action: manage)
        }
        if !node.baseURL.isEmpty {
            Button(node.isManaged ? L("Duplicate…", "复制一份…") : L("Copy as a new node…", "复制成新节点…"), systemImage: "plus.square.on.square") { duplicate(node) }
        }
        Divider()
        if node.isManaged {
            Button(L("Remove…", "移除…"), systemImage: "trash", role: .destructive) { confirmRemoval(node) }
        } else {
            Button(L("Show Configuration in Finder", "在访达中显示配置"), systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([config]) }
        }
    }

    private func editTitle(_ linked: String?) -> String {
        guard let linked else { return L("Edit…", "编辑…") }
        return linked == CLIProxyGatewayManager.managedProviderID ? L("Open CPA Gateway", "打开 CPA 网关") : L("Edit in API Providers", "在 API 提供商中编辑")
    }

    private func reloadModels(_ node: AgentRouteNode) {
        Task {
            await AgentNodeCatalog.shared.loadModels(track, only: node.id)
            didChange("")
        }
    }

    private func confirmRemoval(_ node: AgentRouteNode) {
        if let reason = AgentRouter.removalBlock(node.id, in: track) { didFail(reason) } else { remove(node) }
    }

    private func toggleHelp(_ isOn: Bool, isStuck: Bool) -> String {
        if isStuck { return L("In use. Choose another node to switch.", "正在使用。打开别的节点就会换过去。") }
        if manager.isEnabled { return L("Switch to this node now", "立即换到这个节点") }
        return isOn ? L("Go back to the previous model", "恢复成之前的模型") : L("Use for new sessions", "用于新会话")
    }

    private func metrics(_ node: AgentRouteNode) -> [ProxyNodeMetric] {
        let sum = usage.usage(of: node, in: track)
        guard sum.requests > 0 else { return [] }
        let last = sum.lastUsed.map { "\n" + L("Last used: ", "最近使用：") + formatRelativeRefreshTime($0, language: AppSettings.shared.language) } ?? ""
        return [
            .init(value: formatCompactNumber(Double(sum.requests)), label: L("requests", "请求"), help: L("Requests in total", "累计请求数") + last),
            .init(value: formatProxyCurrency(sum.cost), label: L("cost", "费用"), help: L("Estimated cost in total", "累计费用（估算）")),
            .init(value: formatCompactNumber(Double(sum.tokens)), label: "tokens", help: L("Tokens in total", "累计 token"))
        ]
    }

    private func balance(_ node: AgentRouteNode) -> APIKeyBalanceTarget? { node.key.flatMap { APIKeyBalanceTarget(baseURL: node.baseURL, apiKey: $0) } }

    @ViewBuilder
    private func detail(_ node: AgentRouteNode) -> some View {
        let records = usage.logs(of: node.id, in: track).map { $0.traffic(route: node.name, fallbackClient: track.agentTitle) }
        VStack(alignment: .leading, spacing: 12) {
            ProxyDetailGrid(rows: [
                ("Base URL", node.baseURL), (L("Protocol", "协议"), node.api?.title ?? L("Other", "其他")),
                (L("Models", "模型"), node.models.map(describe).joined(separator: ", ")),
                (L("Name in \(track.agentTitle)", "在 \(track.agentTitle) 里的名字"), node.id), (L("Config file", "配置文件"), (config.path as NSString).abbreviatingWithTildeInPath)
            ])
            if !records.isEmpty { ProxyTrafficBoard(records: records) }
        }
    }

    private func describe(_ model: AgentNode.Model) -> String {
        let parts = [model.contextWindow > 0 ? formatCompactNumber(Double(model.contextWindow)) : nil, model.images == true ? L("images", "看图") : nil, model.thinking == true ? L("thinking", "思考") : nil]
            .compactMap { $0 }
        return parts.isEmpty ? model.id : "\(model.id) (\(parts.joined(separator: " · ")))"
    }

    // MARK: Actions

    private func toggle(_ node: AgentRouteNode, isOn: Bool) {
        guard isOn else { return use(node, nil) }
        do {
            try clear()
            didChange(L("Restored the previous model", "已恢复成之前的模型"))
        } catch { didFail(track.agentClient.map { agentMessage(error, $0) } ?? harnessMessage(error)) }
    }

    private func use(_ node: AgentRouteNode, _ model: String?) {
        guard busyID == nil else { return }
        busyID = node.id
        Task {
            defer { busyID = nil }
            do {
                var node = node
                if let model { node = try await AgentRouter.add(model, to: node, in: track, profile: profile) }
                try await AgentRouter.use(node, model: model, in: track, profile: profile)
                let used = model ?? AgentRouter.preferredModel(of: node, in: track) ?? node.name
                didChange(manager.isEnabled ? L("Now using \(used)", "已换到 \(used)") : L("New sessions use \(used)", "新会话将使用 \(used)"))
            } catch { didFail(error.localizedDescription) }
        }
    }

    /// 没在用的节点只记下选择，不会因此开始用它。
    private func choose(_ model: String, _ node: AgentRouteNode, isOn: Bool) {
        guard !isOn else { return use(node, model) }
        guard busyID == nil else { return }
        busyID = node.id
        Task {
            defer { busyID = nil }
            do {
                _ = try await AgentRouter.add(model, to: node, in: track, profile: profile)
                manager.rememberModel(model, for: node.id)
                didChange(L("\(node.name) will use \(model)", "\(node.name) 打开后使用 \(model)"))
            } catch { didFail(error.localizedDescription) }
        }
    }

    private func probe(_ node: AgentRouteNode) -> OpenCodeNode? {
        guard let kind = node.api?.probeProtocol, !node.baseURL.isEmpty, !node.models.isEmpty else { return nil }
        return OpenCodeNode(id: node.id, name: node.name, baseURL: node.baseURL, apiKey: node.key ?? "", protocolType: kind,
                            modelEntries: node.models.map { .init(id: $0.id) }, defaultModel: (isOn(node) && !manager.isEnabled ? model : nil) ?? AgentRouter.preferredModel(of: node, in: track) ?? "")
    }

    private func test(_ node: AgentRouteNode) {
        guard let probe = probe(node), connectivity[node.id]?.isTesting != true else { return }
        connectivity[node.id, default: .init()].isTesting = true
        Task { connectivity[node.id] = await OpenCodeConnectivityTester.test(node: probe) }
    }
}
