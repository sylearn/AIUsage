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
    @State private var editing: AgentNodeDraft?
    @State private var deleting: AgentRouteNode?
    @State private var problem: String?
    @State private var flash: AppFlash?
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var links = AgentLinkStore.shared
    @ObservedObject private var presence = AgentPresence.shared
    @ObservedObject private var catalog = AgentNodeCatalog.shared
    @ObservedObject private var manager: GlobalProxyManager

    init(client: AgentClient) {
        self.client = client
        _manager = ObservedObject(wrappedValue: .agent(client.track))
    }

    private var isInstalled: Bool { presence.installed.contains(client) }
    private var track: GlobalProxyTrack { client.track }
    private var logins: [AgentAccount] { catalog.state(track).logins }

    private var status: ProxyRouteStatus {
        guard isInstalled else { return .init(phase: .idle, text: L("Not set up on this Mac", "这台 Mac 上还没有")) }
        guard let profile else { return .init(phase: .failed, text: L("Configuration unavailable", "配置不可用")) }
        if manager.isEnabled { return .global(track) }
        guard let route = AgentRoute(profile).line else { return .init(phase: .idle, text: L("\(client.displayName) picks the model", "由 \(client.displayName) 自己选择模型")) }
        return .init(phase: .live, text: L("New sessions  ›  \(route)", "新会话  ›  \(route)"))
    }

    var body: some View {
        ProxyPageScroll {
            ProxyPageHeader(icon: client.icon, title: client.displayName, status: status) {
                if isInstalled {
                    Button { open(.start(client.sessionTool)) } label: { Label(L("Open", "打开"), systemImage: "terminal") }
                        .buttonStyle(ProxyToolbarButtonStyle())
                        .help(L("Start \(client.displayName) in \(SessionCenterStore.shared.terminal.displayName)", "在 \(SessionCenterStore.shared.terminal.displayName) 中启动 \(client.displayName)"))
                }
                ProxyMoreMenu {
                    Button(L("Reload configuration", "重新读取配置"), systemImage: "arrow.clockwise") { reload() }
                    AgentConfigMenu(files: profile.map { $0.config == $0.settings ? [$0.config] : [$0.config, $0.settings] } ?? [])
                    Divider()
                    Button(L("\(client.displayName) documentation", "\(client.displayName) 文档"), systemImage: "book") { NSWorkspace.shared.open(client.website) }
                }
                if isInstalled { addMenu.disabled(profile == nil) }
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
                if let profile {
                    AgentDriftNotice(track: track, isUsingGlobal: profile.usesGlobal, reload: reload).id(client)
                    if !profile.agentsWithOwnModel.isEmpty { ownModels(profile.agentsWithOwnModel) }
                }
                AgentGlobalProxySection(track: track, tint: client.tint).id(client)
                if let profile {
                    AgentOverviewStrip(track: track, nodes: catalog.nodes(track), accounts: logins.map(\.provider), provider: profile.defaultProvider).id(client)
                }
                AgentActivity(track: track)
                if let profile {
                    if !logins.isEmpty {
                        AgentAccountsSection(track: track, tint: client.tint, accounts: logins, provider: profile.defaultProvider, model: profile.defaultModel, signIn: signIn, canClear: profile.canRestore,
                                             select: { try profile.select(provider: $0, model: $1) }, clear: { try profile.clearSelection() }, didChange: didChange, didFail: { problem = $0 }).id(client)
                    }
                    nodes(profile)
                }
            }
        }
        .appFlashOverlay(flash)
        .onAppear(perform: reload)
        .task(id: "\(client.rawValue) \((logins.map(\.provider) + catalog.nodes(track).filter(\.isKeyOnly).map(\.id)).sorted())") { await catalog.loadModels(track) }
        .onChange(of: client) { reload() }
        .onChange(of: catalog.state(track)) { reloadProfile() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // 用户可能刚在客户端里改过设置；编辑中不刷新，交给保存时的冲突检查。
            if editing == nil { reload() }
        }
        .sheet(item: $editing) { draft in if let profile { editor(draft, in: profile) } }
        .alert(L("Remove node?", "移除节点？"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { node in
            Button(L("Remove", "移除"), role: .destructive) { remove(node) }
            Button(L("Cancel", "取消"), role: .cancel) {}
        } message: { node in
            Text(profile?.defaultProvider == node.id
                 ? L("New sessions use \(node.name) now. After removing it, \(client.displayName) goes back to its previous model.", "新会话正在用 \(node.name)。移除后，\(client.displayName) 会恢复成之前的模型。")
                 : L("\(node.name) and its key are removed from \(client.displayName).", "\(node.name) 和它的密钥会从 \(client.displayName) 里移除。"))
        }
    }

    /// 单独指定了模型的 OpenClaw 智能体不跟随默认模型，切换对它们不起作用。
    private func ownModels(_ names: [String]) -> some View {
        ProxyNotice(icon: "info.circle", tint: .secondary, title: L("Some agents keep their own model", "有智能体单独指定了模型"),
                    message: L("\(names.joined(separator: ", ")) won't follow what you choose here. Remove the model from the agent's own settings to change that.",
                               "\(names.joined(separator: "、")) 不会跟随这里的选择。想让它们跟随，请在 \(client.displayName) 里去掉它们各自的模型设置。")) { EmptyView() }
    }

    private var addMenu: some View {
        AgentAddNodeMenu(target: client.target, isLinked: { links.isLinked($0, in: client) }, custom: { editing = .init(node: AgentNode()) }, signIn: signIn,
                         didChange: didChange, didFail: { problem = $0 })
    }

    // MARK: Nodes

    @ViewBuilder
    private func nodes(_ profile: AgentProfile) -> some View {
        if catalog.nodes(track).isEmpty {
            ProxyEmptyState(icon: client.icon, title: L("Use your own API in \(client.displayName)", "在 \(client.displayName) 里用自己的 API"),
                            message: L("Add a saved provider in one click, or enter an endpoint here. Models and accounts you set up inside \(client.displayName) keep working.",
                                       "已保存的提供商点一下就能加进来，也可以在这里单独填写。你在 \(client.displayName) 里设置的模型和账号不受影响。")) { addMenu }
        } else {
            AgentNodeList(
                track: track, tint: client.tint, nodes: catalog.nodes(track), provider: catalog.state(track).usesLogin ? nil : profile.defaultProvider, model: profile.defaultModel, config: profile.config,
                footnote: manager.isEnabled ? L("Switching here applies to open sessions right away.", "在这里切换，已经打开的会话立即生效。")
                    : client == .openClaw ? L("Saved in \(display(profile.config)). Open conversations follow.", "保存在 \(display(profile.config))，开着的对话也会跟着换。")
                    : L("Saved in \(display(profile.config)). Open sessions keep their model.", "保存在 \(display(profile.config))，已经打开的会话不受影响。"),
                linkedProvider: { linkedProvider($0.id) }, edit: edit, duplicate: { duplicate($0) }, remove: { deleting = $0 },
                manage: signIn, canClear: profile.canRestore, clear: { try profile.clearSelection() },
                didChange: didChange, didFail: { problem = $0 }).id(client)
        }
    }

    private func linkedProvider(_ id: String) -> String? {
        links.providerID(node: id, in: client).flatMap { source in
            source == CLIProxyGatewayManager.managedProviderID || APIProviderStore.shared.provider(id: source) != nil ? source : nil
        }
    }

    private func display(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }

    private func edit(_ node: AgentRouteNode) {
        // 链接节点的内容由提供商决定，在这里改会被下次同步覆盖。
        if let linked = linkedProvider(node.id) {
            appState.selectedSection = linked == CLIProxyGatewayManager.managedProviderID ? .subscriptionGateway : .apiProviders
        } else if let own = profile?.nodes.first(where: { $0.id == node.id }) { editing = .init(node: own) }
    }

    private func duplicate(_ node: AgentRouteNode) {
        // 官方目录里有几十个模型，复制时只带上现在选的那个。
        let models = node.isKeyOnly ? node.models.filter { $0.id == AgentRouter.preferredModel(of: node, in: track) } : node.models
        editing = .init(node: AgentNode(name: L("\(node.name) copy", "\(node.name) 副本"), api: node.api, baseURL: node.baseURL, models: models), key: node.key)
    }

    private func remove(_ node: AgentRouteNode) {
        guard let profile, let own = profile.nodes.first(where: { $0.id == node.id }) else { return }
        do {
            try profile.remove(own)
            if let source = links.providerID(node: node.id, in: client) { links.detach(source, from: client) }
            didChange(L("Node removed", "节点已移除"))
        } catch { problem = agentMessage(error, client) }
    }

    private func editor(_ draft: AgentNodeDraft, in profile: AgentProfile) -> some View {
        let original = profile.nodes.first { $0.id == draft.node.id }, source = original ?? draft.node
        return NodeEditorSheet(
            icon: client.icon, badge: client.displayName, apis: client.apis,
            original: original.map { .init(name: $0.name, api: $0.api ?? .chat, baseURL: $0.baseURL, models: $0.models.map(\.id)) },
            template: original == nil && !source.baseURL.isEmpty ? .init(name: source.name, api: source.api ?? .chat, baseURL: source.baseURL, models: source.models.map(\.id)) : nil,
            templateKey: draft.key, savedKey: original.flatMap { profile.key(for: $0) },
            currentModel: profile.defaultProvider == draft.node.id ? profile.defaultModel ?? "" : nil, choosesDefault: !manager.isEnabled,
            thinking: client == .hermes ? nil : source.models.contains { $0.thinking == true },
            keyNote: L("Key stored in \(client.displayName)'s configuration", "密钥存入 \(client.displayName) 的配置文件"), describe: { agentMessage($0, client) }
        ) { result, key, model, thinking in
            // 已有模型的窗口、价格等设置原样保留，没填过的按公开资料补上。
            let models = result.models.map { id -> AgentNode.Model in
                var item = ModelFacts.shared.filled(source.models.first { $0.id == id } ?? .init(id: id), api: result.api, baseURL: result.baseURL, client: client)
                if let thinking { item.thinking = thinking }
                item.price = item.price ?? result.prices[id]
                return item
            }
            let id = try profile.save(AgentNode(id: draft.node.id, name: result.name, api: result.api, baseURL: result.baseURL, models: models), key: key, select: model)
            didChange(L("Node saved", "节点已保存"))
            Task { await AgentRouter.nodeDidChange(id, in: track) }
        }
    }

    // MARK: Actions

    private func signIn() {
        open(.signIn(client.sessionTool), message: client == .pi ? L("Type /login in Pi to add an account", "请在 Pi 里输入 /login 添加账号") : nil)
    }

    private func open(_ plan: SessionResumePlan, message: String? = nil) {
        let terminal = SessionCenterStore.shared.terminal
        Task {
            do {
                try await TerminalLauncher.launch(plan, in: terminal)
                AppFlashPresenter.present(.success(message ?? L("Opened in \(terminal.displayName)", "已在 \(terminal.displayName) 中打开")), into: $flash)
            } catch {
                AppFlashPresenter.present(.error(L("Couldn't open \(terminal.displayName)", "无法打开 \(terminal.displayName)")), into: $flash)
            }
        }
    }

    private func didChange(_ message: String) {
        reload()
        links.refresh()
        if problem == nil, !message.isEmpty { AppFlashPresenter.present(.success(message), into: $flash) }
    }

    private func reload() {
        presence.refresh()
        catalog.refresh(track)
        reloadProfile()
    }

    private func reloadProfile() {
        guard isInstalled else { profile = nil; problem = nil; return }
        do {
            profile = try AgentProfile(client)
            problem = nil
        } catch {
            profile = nil
            problem = agentMessage(error, client)
        }
    }
}

/// 编辑器打开时的内容。复制节点时带着原来的密钥。
struct AgentNodeDraft: Identifiable {
    let id = UUID()
    let node: AgentNode
    var key: String?
}

extension ProxyRouteStatus {
    /// 全局代理开着时页头显示的线路。
    @MainActor static func global(_ track: GlobalProxyTrack) -> Self {
        let current = AgentRouter.current(track)
        let route = [current.name, current.model].compactMap { $0 }.joined(separator: "  ›  ")
        return .init(phase: GlobalProxyManager.agent(track).isProxyRunning ? .live : .pending, text: L("Global proxy  ›  \(route)", "全局代理  ›  \(route)"))
    }
}

// MARK: - 页头菜单

/// 打开配置文件。用系统里关联的编辑器，改完回到 AIUsage 会重新读取。
struct AgentConfigMenu: View {
    let files: [URL]

    var body: some View {
        let existing = files.filter { FileManager.default.fileExists(atPath: $0.path) }
        ForEach(existing, id: \.self) { file in
            Button(L("Edit \(file.lastPathComponent)", "编辑 \(file.lastPathComponent)"), systemImage: "doc.text") {
                // 没有关联程序的类型（如 .yml）交给文本编辑。
                if !NSWorkspace.shared.open(file) {
                    NSWorkspace.shared.open([file], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: NSWorkspace.OpenConfiguration())
                }
            }
        }
        if let first = existing.first {
            Button(L("Show in Finder", "在访达中显示"), systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([first]) }
        }
    }
}

/// 新建节点：单独填写，或把已保存的提供商一键加进来。
struct AgentAddNodeMenu: View {
    let target: ProxyTarget
    let isLinked: (String) -> Bool
    let custom: () -> Void
    /// 在客户端里登录订阅账号；nil 表示这一页另有入口。
    let signIn: (() -> Void)?
    let didChange: (String) -> Void
    let didFail: (String) -> Void
    @ObservedObject private var store = APIProviderStore.shared
    @State private var isWorking = false

    init(target: ProxyTarget, isLinked: @escaping (String) -> Bool, custom: @escaping () -> Void, signIn: (() -> Void)? = nil, didChange: @escaping (String) -> Void, didFail: @escaping (String) -> Void) {
        self.target = target; self.isLinked = isLinked; self.custom = custom; self.signIn = signIn; self.didChange = didChange; self.didFail = didFail
    }

    var body: some View {
        let gateway = CLIProxyGatewayManager.managedProviderID
        let ready = store.providers.filter { !isLinked($0.id) && $0.isComplete && APIProviderDistributor.shared.blockReason(for: $0, target: target) == nil }
        Menu {
            Button(L("Enter an endpoint…", "单独填写…"), systemImage: "square.and.pencil", action: custom)
            Section(L("API providers", "API 提供商")) {
                ForEach(ready.filter { $0.id != gateway }) { provider in Button(provider.displayName) { link(provider) } }
                Button(L("Manage providers…", "管理提供商…")) { AppState.shared.selectedSection = .apiProviders }
            }
            Section(L("Subscriptions through CPA", "通过 CPA 使用订阅账号")) {
                if let managed = ready.first(where: { $0.id == gateway }) { Button(L("CPA gateway", "CPA 网关")) { link(managed) } }
                Button(L("Open CPA Gateway…", "打开 CPA 网关…")) { AppState.shared.selectedSection = .subscriptionGateway }
            }
            if let signIn, let client = target.agentClient {
                Section(L("Subscriptions in \(client.displayName)", "\(client.displayName) 自己的订阅账号")) {
                    Button(L("Sign in to ChatGPT, Claude…", "登录 ChatGPT、Claude 等…"), action: signIn)
                }
            }
        } label: {
            Label(L("New Node", "新建节点"), systemImage: "plus")
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(ProxyToolbarButtonStyle(isPrimary: true)).fixedSize()
        // 菜单没打开时，里面的快捷键不起作用。
        .background { Button("", action: custom).keyboardShortcut("n", modifiers: .command).opacity(0).accessibilityHidden(true) }
        .disabled(isWorking)
    }

    private func link(_ provider: APIProvider) {
        isWorking = true
        Task {
            defer { isWorking = false }
            if let failure = await APIProviderDistributor.shared.setTarget(target, enabled: true, for: provider) { didFail(failure) } else {
                didChange(L("\(provider.displayName) added", "已加入 \(provider.displayName)"))
            }
        }
    }
}

/// 新会话现在用谁。没有指定时为空，由客户端自己选。
struct AgentRoute: Equatable {
    var name: String?
    var model: String?

    init() {}

    @MainActor init(_ profile: AgentProfile) {
        name = profile.nodes.first { $0.id == profile.defaultProvider }?.name ?? profile.defaultProvider.map(AgentProviderName.title)
        model = profile.defaultModel
    }


    var line: String? { [name, model].compactMap { $0 }.joined(separator: "  ›  ").nilIfBlank }
}

// MARK: - 最近用了多少

/// 今天的用量、会话数和调用，点一下到对应的页面，并只看这个客户端。
struct AgentActivity: View {
    let track: GlobalProxyTrack
    private var stats = StatsPageModel.shared
    @ObservedObject private var sessions = SessionCenterStore.shared

    init(track: GlobalProxyTrack) { self.track = track }

    private var family: StatsDataAdapter.SourceFamily { AgentKind(rawValue: track.rawValue)?.callSourceKind.family ?? .all }

    var body: some View {
        let overall = stats.snapshot?.scope(family: family, track: .combined).overall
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
            let own = sessions.sessions.filter { $0.tool == track.sessionTool }
            cell(L("Sessions", "会话", key: "nav.sessions"), value: "\(own.count)",
                 note: own.first.map { L("Last: \($0.title)", "最近：\($0.title)") } ?? L("None yet", "还没有"),
                 help: L("Open sessions", "打开会话")) { sessions.toolFilter = track.sessionTool; AppState.shared.selectedSection = .sessions }
        }
        .appPanel()
        .onAppear { sessions.beginObserving() }
        .onDisappear { sessions.endObserving() }
    }

    private func openUsage() {
        UserDefaults.standard.set(family.rawValue, forKey: DefaultsKey.proxyStatsFamily)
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
