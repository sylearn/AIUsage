import AgentTools
import QuotaBackend
import SwiftUI

// MARK: - Pi / OpenClaw / Hermes
// 三家共用一页：新会话用谁、有哪些节点、最近用了多少。节点写在客户端自己的配置文件里，
// 用户在客户端里加的也会列出来，可以切换，但不在这里改。

extension AgentClient {
    var tint: Color {
        switch self {
        case .pi: ProxyTint.pi
        case .openClaw: ProxyTint.openClaw
        case .hermes: ProxyTint.hermes
        }
    }

    var sessionTool: SessionTool {
        switch self {
        case .pi: .pi
        case .openClaw: .openclaw
        case .hermes: .hermes
        }
    }

    var family: StatsDataAdapter.SourceFamily { kind.callSourceKind.family }

    var website: URL {
        switch self {
        case .pi: URL(string: "https://pi.dev")!
        case .openClaw: URL(string: "https://docs.openclaw.ai")!
        case .hermes: URL(string: "https://hermes-agent.nousresearch.com/docs")!
        }
    }

    /// 这个客户端支持的协议。
    var apis: [AgentNode.API] { AgentNode.API.allCases.filter { apiName($0) != nil } }
}

struct AgentManagementView: View {
    let client: AgentClient
    @State private var profile: AgentProfile?
    @State private var balances: [String: APIKeyBalanceTarget] = [:]
    @State private var editing: AgentNode?
    @State private var deleting: AgentNode?
    @State private var expandedID: String?
    @State private var search = ""
    @State private var connectivity: [String: ProxyConnectivityTestState] = [:]
    @State private var problem: String?
    @State private var flash: AppFlash?
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var providers = APIProviderStore.shared
    @ObservedObject private var links = AgentLinkStore.shared
    @ObservedObject private var presence = AgentPresence.shared

    private var isInstalled: Bool { presence.installed.contains(client) }

    private var status: ProxyRouteStatus {
        guard isInstalled else { return .init(phase: .idle, text: L("Not set up on this Mac", "这台 Mac 上还没有")) }
        guard let profile else { return .init(phase: .failed, text: L("Configuration unavailable", "配置不可用")) }
        guard let route = AgentRoute(profile).line else { return .init(phase: .idle, text: L("\(client.displayName) picks the model", "由 \(client.displayName) 自己选择模型")) }
        return .init(phase: .live, text: L("New sessions  ›  \(route)", "新会话  ›  \(route)"))
    }

    private var visibleNodes: [AgentNode] {
        let nodes = profile?.nodes ?? []
        guard let query = search.nilIfBlank else { return nodes }
        return nodes.filter { node in ([node.name, node.baseURL] + node.models.map(\.id)).contains { $0.localizedCaseInsensitiveContains(query) } }
    }

    var body: some View {
        ProxyPageScroll {
            ProxyPageHeader(icon: client.icon, title: client.displayName, status: status) {
                if isInstalled {
                    Button { openInTerminal() } label: { Label(L("Open", "打开"), systemImage: "terminal") }
                        .buttonStyle(ProxyToolbarButtonStyle())
                        .help(L("Start \(client.displayName) in \(SessionCenterStore.shared.terminal.displayName)", "在 \(SessionCenterStore.shared.terminal.displayName) 中启动 \(client.displayName)"))
                }
                ProxyMoreMenu {
                    Button(L("Reload configuration", "重新读取配置"), systemImage: "arrow.clockwise") { reload() }
                    if let config = profile?.config, FileManager.default.fileExists(atPath: config.path) {
                        Button(L("Show in Finder", "在访达中显示"), systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([config]) }
                    }
                    Divider()
                    Button(L("\(client.displayName) documentation", "\(client.displayName) 文档"), systemImage: "book") { NSWorkspace.shared.open(client.website) }
                }
                if isInstalled { ProxyNewNodeButton(isDisabled: profile == nil) { editing = AgentNode() } }
            }
            if let problem {
                ProxyNotice(icon: "exclamationmark.triangle.fill", tint: .orange,
                            title: L("\(client.displayName) configuration needs attention", "\(client.displayName) 的配置需要处理"), message: problem) {
                    Button(L("Reload", "重新读取")) { reload() }
                }
            }
            if !isInstalled {
                ProxyEmptyState(icon: client.icon, title: L("\(client.displayName) isn't on this Mac yet", "这台 Mac 上还没有 \(client.displayName)"),
                                message: L("Install it and run it once. Its nodes, sessions, tools and usage then appear in AIUsage on their own.",
                                           "安装并运行一次后，它的节点、会话、工具和用量会自动出现在 AIUsage 里。")) {
                    Button(L("How to Install", "安装方法")) { NSWorkspace.shared.open(client.website) }.buttonStyle(ProxyToolbarButtonStyle(isPrimary: true))
                }
            } else {
                AgentActivity(client: client)
                if let profile { nodes(profile) }
            }
        }
        .appFlashOverlay(flash)
        .onAppear(perform: reload)
        .onChange(of: client) { expandedID = nil; search = ""; connectivity = [:]; reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // 用户可能刚在客户端里改过设置；编辑中不刷新，交给保存时的冲突检查。
            if editing == nil { reload() }
        }
        .sheet(item: $editing) { node in if let profile { editor(node, in: profile) } }
        .alert(L("Remove node?", "移除节点？"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { node in
            Button(L("Remove", "移除"), role: .destructive) { remove(node) }
            Button(L("Cancel", "取消"), role: .cancel) {}
        } message: { node in
            Text(profile?.defaultProvider == node.id
                 ? L("New sessions use \(node.name) now. After removing it, \(client.displayName) goes back to its previous model.", "新会话正在用 \(node.name)。移除后，\(client.displayName) 会恢复成之前的模型。")
                 : L("\(node.name) and its key are removed from \(client.displayName).", "\(node.name) 和它的密钥会从 \(client.displayName) 里移除。"))
        }
    }

    // MARK: Nodes

    @ViewBuilder
    private func nodes(_ profile: AgentProfile) -> some View {
        if profile.nodes.isEmpty {
            ProxyEmptyState(icon: client.icon, title: L("Use your own API in \(client.displayName)", "在 \(client.displayName) 里用自己的 API"),
                            message: L("Add a saved provider in one click, or enter an endpoint here. Models and accounts you set up inside \(client.displayName) keep working.",
                                       "已保存的提供商点一下就能加进来，也可以在这里单独填写。你在 \(client.displayName) 里设置的模型和账号不受影响。")) {
                Button(L("Add Node", "添加节点")) { editing = AgentNode() }.buttonStyle(ProxyToolbarButtonStyle(isPrimary: true))
                Button(L("Open API Providers", "打开 API 提供商")) { appState.selectedSection = .apiProviders }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ProxySectionHeader(title: L("Nodes", "节点"), count: profile.nodes.count, search: $search)
                if visibleNodes.isEmpty { ProxyNoMatches { search = "" } }
                ForEach(visibleNodes) { row($0, in: profile) }
                Label(L("Saved in \(display(profile.config)). Open sessions keep their model.", "保存在 \(display(profile.config))，已经打开的会话不受影响。"), systemImage: "lock")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4).padding(.top, 4)
            }
        }
    }

    private func row(_ node: AgentNode, in profile: AgentProfile) -> some View {
        let isDefault = profile.defaultProvider == node.id, models = node.models.map(\.id)
        let source = links.providerID(node: node.id, in: client).flatMap { id in providers.providers.first { $0.id == id } }
        let isGateway = links.nodeID(for: CLIProxyGatewayManager.managedProviderID, in: client) == node.id
        var badges: [ProxyNodeBadge] = []
        if source != nil || isGateway { badges = [.init(text: L("Linked", "已链接"), tint: .secondary, help: L("Follows the API provider", "内容跟随 API 提供商"))] }
        if !node.isManaged {
            badges = [.init(text: L("Added in \(client.displayName)", "在 \(client.displayName) 里添加"), tint: .secondary, help: L("Edit it in \(client.displayName)'s configuration", "请在 \(client.displayName) 的配置里修改"))]
        }
        return ProxyNodeRow(
            content: .init(
                name: node.name, upstream: node.baseURL, endpoint: proxyHostLabel(node.baseURL),
                protocolName: node.api?.shortName ?? L("Other", "其他"), protocolTint: node.api?.tint ?? .secondary, badges: badges,
                models: models, currentModel: isDefault ? profile.defaultModel : models.count == 1 ? models.first : nil,
                tint: client.tint, isOn: isDefault,
                toggleHelp: isDefault ? L("Go back to the previous model", "恢复成之前的模型") : L("Use for new sessions", "用于新会话"),
                connectivity: connectivity[node.id], balance: balances[node.id], isExpanded: expandedID == node.id),
            onToggle: {
                if isDefault { apply(L("Restored the previous model", "已恢复成之前的模型")) { try profile.clearSelection() } } else if let model = models.first { select(model, node, profile) }
            },
            onSelectModel: { select($0, node, profile) },
            onTest: probe(node, in: profile) == nil ? nil : { test(node, in: profile) },
            onEdit: node.isManaged ? { edit(node, linked: source != nil || isGateway, isGateway: isGateway) } : nil,
            onExpand: { withAnimation(.easeInOut(duration: 0.2)) { expandedID = expandedID == node.id ? nil : node.id } },
            menu: {
                NodeBalanceMenu(target: balances[node.id])
                if probe(node, in: profile) != nil {
                    Button(L("Test connectivity", "测试连通性"), systemImage: "bolt.horizontal.circle") { test(node, in: profile) }
                }
                if node.isManaged {
                    Button(isGateway ? L("Open CPA Gateway", "打开 CPA 网关") : source == nil ? L("Edit…", "编辑…") : L("Edit in API Providers", "在 API 提供商中编辑"),
                           systemImage: "square.and.pencil") { edit(node, linked: source != nil || isGateway, isGateway: isGateway) }
                    Divider()
                    Button(L("Remove…", "移除…"), systemImage: "trash", role: .destructive) { deleting = node }
                } else {
                    Button(L("Show Configuration in Finder", "在访达中显示配置"), systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([profile.config]) }
                }
            },
            detail: {
                ProxyDetailGrid(rows: [
                    ("Base URL", node.baseURL), (L("Protocol", "协议"), node.api?.title ?? L("Other", "其他")), (L("Models", "模型"), models.joined(separator: ", ")),
                    (L("Name in \(client.displayName)", "在 \(client.displayName) 里的名字"), node.id), (L("Config file", "配置文件"), display(profile.config))
                ])
            })
    }

    private func display(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }

    private func edit(_ node: AgentNode, linked: Bool, isGateway: Bool) {
        // 链接节点的内容由提供商决定，在这里改会被下次同步覆盖。
        if linked { appState.selectedSection = isGateway ? .subscriptionGateway : .apiProviders } else { editing = node }
    }

    private func select(_ model: String, _ node: AgentNode, _ profile: AgentProfile) {
        apply(L("New sessions use \(model)", "新会话将使用 \(model)")) { try profile.select(node, model: model) }
    }

    private func remove(_ node: AgentNode) {
        guard let profile else { return }
        let source = links.providerID(node: node.id, in: client)
        apply(L("Node removed", "节点已移除")) {
            try profile.remove(node)
            if let source { links.detach(source, from: client) }
        }
    }

    private func editor(_ node: AgentNode, in profile: AgentProfile) -> some View {
        let original = profile.nodes.first { $0.id == node.id }
        return NodeEditorSheet(
            icon: client.icon, badge: client.displayName, apis: client.apis,
            original: original.map { .init(name: $0.name, api: $0.api ?? .chat, baseURL: $0.baseURL, models: $0.models.map(\.id)) },
            currentModel: profile.defaultProvider == node.id ? profile.defaultModel ?? "" : nil,
            keyNote: L("Key stored in \(client.displayName)'s configuration", "密钥存入 \(client.displayName) 的配置文件"), describe: { agentMessage($0, client) }
        ) { draft, key, model in
            // 已有模型的窗口、价格等设置原样保留。
            let models = draft.models.map { id in original?.models.first { $0.id == id } ?? .init(id: id) }
            try profile.save(AgentNode(id: node.id, name: draft.name, api: draft.api, baseURL: draft.baseURL, models: models), key: key, select: model)
            didSave(L("Node saved", "节点已保存"))
        }
    }

    // MARK: Actions

    private func probe(_ node: AgentNode, in profile: AgentProfile) -> OpenCodeNode? {
        guard let kind = node.api?.probeProtocol else { return nil }
        let models = node.models.map(\.id)
        return OpenCodeNode(id: node.id, name: node.name, baseURL: node.baseURL, apiKey: "", protocolType: kind, modelEntries: models.map { .init(id: $0) },
                            defaultModel: profile.defaultProvider == node.id ? profile.defaultModel ?? "" : models.first ?? "")
    }

    private func test(_ node: AgentNode, in profile: AgentProfile) {
        guard var probe = probe(node, in: profile), connectivity[node.id]?.isTesting != true else { return }
        probe.apiKey = profile.key(for: node) ?? ""
        connectivity[node.id, default: .init()].isTesting = true
        Task { connectivity[node.id] = await OpenCodeConnectivityTester.test(node: probe) }
    }

    private func openInTerminal() {
        let terminal = SessionCenterStore.shared.terminal
        Task {
            do {
                try await TerminalLauncher.launch(.start(client.sessionTool), in: terminal)
                AppFlashPresenter.present(.success(L("Opened in \(terminal.displayName)", "已在 \(terminal.displayName) 中打开")), into: $flash)
            } catch {
                AppFlashPresenter.present(.error(L("Couldn't open \(terminal.displayName)", "无法打开 \(terminal.displayName)")), into: $flash)
            }
        }
    }

    private func apply(_ message: String, _ action: () throws -> Void) {
        do { try action(); didSave(message) } catch { problem = agentMessage(error, client) }
    }

    private func didSave(_ message: String) {
        reload()
        links.refresh()
        if problem == nil { AppFlashPresenter.present(.success(message), into: $flash) }
    }

    private func reload() {
        presence.refresh()
        guard isInstalled else { profile = nil; problem = nil; return }
        do {
            let loaded = try AgentProfile(client)
            profile = loaded
            balances = loaded.nodes.reduce(into: [:]) { targets, node in
                targets[node.id] = loaded.key(for: node).flatMap { APIKeyBalanceTarget(baseURL: node.baseURL, apiKey: $0) }
            }
            problem = nil
        } catch {
            profile = nil
            balances = [:]
            problem = agentMessage(error, client)
        }
    }
}

/// 新会话现在用谁。没有指定时为空，由客户端自己选。
struct AgentRoute: Equatable {
    var name: String?
    var model: String?

    init() {}

    init(_ profile: AgentProfile) {
        name = profile.nodes.first { $0.id == profile.defaultProvider }?.name ?? profile.defaultProvider
        model = profile.defaultModel
    }

    static func current(_ client: AgentClient) -> Self { (try? AgentProfile(client)).map(Self.init) ?? .init() }

    var line: String? { [name, model].compactMap { $0 }.joined(separator: "  ›  ").nilIfBlank }
}

// MARK: - 最近用了多少

/// 今天的用量、会话数和调用，点一下到对应的页面，并只看这个客户端。
private struct AgentActivity: View {
    let client: AgentClient
    private var stats = StatsPageModel.shared
    @ObservedObject private var sessions = SessionCenterStore.shared

    init(client: AgentClient) { self.client = client }

    var body: some View {
        let overall = stats.snapshot?.scope(family: client.family, track: .combined).overall
        let today = overall?[.today], month = overall?[.month]
        HStack(spacing: 0) {
            cell(L("Today", "今天"), value: today.map { formatCurrencyCompact($0.cost) } ?? "—",
                 note: today.map { L("\(formatCompactNumber(Double($0.tokens))) tokens", "\(formatCompactNumber(Double($0.tokens))) tokens") } ?? L("No usage yet", "还没有用量"),
                 help: L("Open usage stats", "打开用量统计")) { openUsage() }
            Divider().padding(.vertical, 12)
            cell(L("This month", "本月"), value: month.map { formatCurrencyCompact($0.cost) } ?? "—",
                 note: month.map { L("\(formatCompactNumber(Double($0.tokens))) tokens", "\(formatCompactNumber(Double($0.tokens))) tokens") } ?? L("No usage yet", "还没有用量"),
                 help: L("Open usage stats", "打开用量统计")) { openUsage() }
            Divider().padding(.vertical, 12)
            let own = sessions.sessions.filter { $0.tool == client.sessionTool }
            cell(L("Sessions", "会话", key: "nav.sessions"), value: "\(own.count)",
                 note: own.first.map { L("Last: \($0.title)", "最近：\($0.title)") } ?? L("None yet", "还没有"),
                 help: L("Open sessions", "打开会话")) { sessions.toolFilter = client.sessionTool; AppState.shared.selectedSection = .sessions }
        }
        .appPanel()
        .onAppear { sessions.beginObserving() }
        .onDisappear { sessions.endObserving() }
    }

    private func openUsage() {
        UserDefaults.standard.set(client.family.rawValue, forKey: DefaultsKey.proxyStatsFamily)
        AppState.shared.selectedSection = .costTracking
    }

    private func cell(_ title: String, value: String, note: String, help: String, action: @escaping () -> Void) -> some View {
        AgentActivityCell(title: title, value: value, note: note, help: help, action: action)
    }
}

private struct AgentActivityCell: View {
    let title: String, value: String, note: String, help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(title).font(AppFont.note).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary).opacity(hovered ? 1 : 0)
                }
                Text(value).font(AppFont.number(20)).lineLimit(1).minimumScaleFactor(0.7)
                Text(note).font(AppFont.note).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }.help(help)
        .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityValue(value + ", " + note).accessibilityAddTraits(.isButton)
    }
}
