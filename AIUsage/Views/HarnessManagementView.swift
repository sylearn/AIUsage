import AgentTools
import QuotaBackend
import SwiftUI

private extension HarnessNode.API {
    var title: String {
        switch self {
        case .chat: "OpenAI Chat"
        case .responses: "OpenAI Responses"
        case .messages: "Anthropic Messages"
        case .gemini: "Gemini API"
        }
    }

    var shortName: String {
        switch self {
        case .chat: ProxyProtocolName.chat
        case .responses: ProxyProtocolName.responses
        case .messages: ProxyProtocolName.anthropic
        case .gemini: "Gemini"
        }
    }

    var tint: Color {
        switch self {
        case .chat: ProxyTint.openAI
        case .responses: ProxyTint.codex
        case .messages: ProxyTint.anthropic
        case .gemini: ProxyTint.gemini
        }
    }

    /// 连通性测试复用 OpenCode 的探测器；Gemini 原生接口暂不支持。
    var probeProtocol: OpenCodeProtocol? {
        switch self {
        case .chat: .openAICompatible
        case .responses: .openAIResponses
        case .messages: .anthropic
        case .gemini: nil
        }
    }
}

private func harnessProfileTitle(_ id: String) -> String {
    switch id {
    case "web": "Web"
    case "desktop": "Desktop"
    default: id
    }
}

struct HarnessManagementView: View {
    @State private var name = "web"
    @State private var profiles = ["web", "desktop"]
    @State private var profile: HarnessProfile?
    @State private var isSignedIn = false
    @State private var accountBalance: APIKeyBalanceTarget?
    @State private var nodeBalances: [String: APIKeyBalanceTarget] = [:]
    /// 刚打开过充值页，回到 AIUsage 时不用缓存的余额。
    @State private var toppingUp = false
    @State private var confirmingSignIn = false
    @State private var editing: HarnessNode?
    @State private var deleting: HarnessNode?
    @State private var expandedID: String?
    @State private var search = ""
    @State private var connectivity: [String: ProxyConnectivityTestState] = [:]
    @State private var problem: String?
    @State private var flash: AppFlash?
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var providers = APIProviderStore.shared
    @ObservedObject private var balances = NodeBalanceStore.shared

    /// 令牌还在，但 DeepSeek 已经不认；Harness 下次打开时会自己清掉它。
    private var signInExpired: Bool {
        accountBalance.flatMap { balances.results[$0.cacheKey]?.status } == .unauthorized
    }

    private var routeStatus: ProxyRouteStatus {
        guard let profile else { return .init(phase: .failed, text: L("Configuration unavailable", "配置不可用")) }
        guard let model = profile.defaultModel else {
            return .init(phase: .idle, text: L("New sessions use the Harness preset", "新会话使用 Harness 预设"))
        }
        let source = profile.usesAccount ? Self.accountTitle : profile.nodes.first { $0.id == profile.defaultProvider }?.name
        let route = [source, model].compactMap { $0 }.joined(separator: "  ›  ")
        if profile.usesAccount, !isSignedIn || signInExpired {
            return .init(phase: .pending, text: L("Sign in to use \(route)", "登录后可用  ›  \(route)"))
        }
        return .init(phase: .live, text: L("New sessions  ›  \(route)", "新会话  ›  \(route)"))
    }

    private var visibleNodes: [HarnessNode] {
        let nodes = profile?.nodes ?? []
        guard let query = search.nilIfBlank else { return nodes }
        return nodes.filter { node in
            ([node.name, node.baseURL] + node.models).contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        ProxyPageScroll {
            ProxyPageHeader(icon: "dsh-desktop", title: "DeepSeek Harness", status: routeStatus) {
                Menu {
                    Picker(L("Profile", "配置档"), selection: $name) {
                        ForEach(profiles, id: \.self) { Text(harnessProfileTitle($0)).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    HStack(spacing: 6) {
                        Text(harnessProfileTitle(name))
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                    }
                }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(ProxyToolbarButtonStyle()).fixedSize()
                .help(L("Profile: ", "配置档：") + (profile?.patch.path ?? ""))
                .accessibilityLabel(L("Profile", "配置档")).accessibilityValue(harnessProfileTitle(name))
                ProxyMoreMenu {
                    Button(L("Reload configuration", "重新读取配置"), systemImage: "arrow.clockwise") { reload() }
                    if let patch = profile?.patch, FileManager.default.fileExists(atPath: patch.path) {
                        Button(L("Show in Finder", "在访达中显示"), systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([patch])
                        }
                    }
                }
                ProxyNewNodeButton(isDisabled: profile == nil) { editing = HarnessNode() }
            }
            if let problem {
                ProxyNotice(icon: "exclamationmark.triangle.fill", tint: .orange,
                            title: L("Harness configuration needs attention", "Harness 配置需要处理"), message: problem) {
                    Button(L("Reload", "重新读取")) { reload() }
                }
            }
            if let profile {
                accountSection(profile)
                if profile.nodes.isEmpty {
                    ProxyEmptyState(
                        icon: "dsh",
                        title: L("Connect your first model", "接入第一个模型"),
                        message: L("Distribute a saved provider in one click, or add an endpoint for Harness only.",
                                   "已有 API 提供商可以一键分发过来，也可以单独为 Harness 添加接口。")
                    ) {
                        Button(L("Add Node", "添加节点")) { editing = HarnessNode() }.buttonStyle(ProxyToolbarButtonStyle(isPrimary: true))
                        Button(L("Open API Providers", "打开 API 提供商")) { appState.selectedSection = .apiProviders }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ProxySectionHeader(title: L("Nodes", "节点"), count: profile.nodes.count, search: $search)
                        if visibleNodes.isEmpty { ProxyNoMatches { search = "" } }
                        ForEach(visibleNodes) { row($0, in: profile) }
                        Label(L("Keys stay in Harness's own credential file. Nodes you added inside Harness are not listed.",
                                "密钥保存在 Harness 自己的凭据文件中；在 Harness 内添加的节点不在此显示。"), systemImage: "lock")
                            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4).padding(.top, 4)
                    }
                }
            }
        }
        .appFlashOverlay(flash)
        .onAppear { reload(); refreshAccountBalance() }
        .onChange(of: name) { expandedID = nil; reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // 用户可能刚在 Harness 里改过设置；编辑中不刷新，交给保存时的冲突检查。
            if editing == nil { reload() }
            refreshAccountBalance(force: toppingUp)
            toppingUp = false
        }
        .sheet(item: $editing) { node in
            if let profile { HarnessNodeEditor(profile: profile, node: node) { didSave(L("Node saved", "节点已保存")) } }
        }
        .alert(L("Sign in with Harness", "在 Harness 中登录"), isPresented: $confirmingSignIn) {
            Button(L("Open Harness", "打开 Harness")) { openHarness() }
            Button(L("Cancel", "取消"), role: .cancel) {}
        } message: {
            Text(L("AIUsage opens Harness. Choose “Sign in” there, approve it in the browser, then come back. If the desktop app isn't installed, the web version starts in your terminal and may ask to download first.\n\nHarness keeps the sign-in. AIUsage uses it only to show your balance.",
                   "AIUsage 会打开 Harness。请在那里点「登录」，在浏览器中授权后回到这里。没有安装桌面版时，会在终端启动网页版，首次可能询问是否下载。\n\n登录信息由 Harness 保存，AIUsage 只用它查询余额。"))
        }
        .alert(L("Remove node?", "移除节点？"), isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { node in
            Button(L("Remove", "移除"), role: .destructive) {
                if let profile { apply(L("Node removed", "节点已移除")) { try profile.remove(node) } }
            }
            Button(L("Cancel", "取消"), role: .cancel) {}
        } message: { node in
            Text(L("Remove \(node.name) from the \(harnessProfileTitle(name)) profile? Its key is deleted when no other profile uses it. If selected, the default returns to the profile preset.",
                   "从 \(harnessProfileTitle(name)) 配置档移除 \(node.name)；没有其他配置档使用时，密钥也会一并删除。如果它是默认节点，将恢复配置档预设。"))
        }
    }

    // MARK: DeepSeek account

    private static var accountTitle: String { L("DeepSeek account", "DeepSeek 账号") }

    @ViewBuilder
    private func accountSection(_ profile: HarnessProfile) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ProxySectionHeader(title: L("Account", "账号"))
            if isSignedIn, !signInExpired {
                accountRow(profile)
            } else {
                HarnessSignInRow(isDefault: profile.usesAccount, isExpired: signInExpired, signIn: { confirmingSignIn = true }) {
                    apply(L("Default restored to the preset", "已恢复预设")) { try profile.clearSelection() }
                }
            }
        }
    }

    private func accountRow(_ profile: HarnessProfile) -> some View {
        // 账号实际可用的模型由 Harness 在线获取；在那里选过别的模型时一并列出。
        let current = profile.usesAccount ? profile.defaultModel : nil
        let models = HarnessAccount.models + [current].compactMap { $0 }.filter { !HarnessAccount.models.contains($0) }
        return ProxyNodeRow(
            content: .init(
                name: Self.accountTitle,
                upstream: "https://api.deepseek.com",
                endpoint: L("Billed to your DeepSeek balance", "从 DeepSeek 账户余额扣费"),
                protocolName: L("Signed in", "已登录"),
                protocolTint: .green,
                models: models,
                currentModel: current,
                tint: ProxyTint.harness,
                isOn: profile.usesAccount,
                toggleHelp: profile.usesAccount ? L("Return new sessions to the Harness preset", "新会话恢复 Harness 预设")
                    : L("Use for new sessions", "用于新会话"),
                balance: accountBalance
            ),
            onToggle: {
                if profile.usesAccount {
                    apply(L("Default restored to the preset", "已恢复预设")) { try profile.clearSelection() }
                } else {
                    selectAccount(models[0], in: profile)
                }
            },
            onSelectModel: { selectAccount($0, in: profile) },
            menu: {
                NodeBalanceMenu(target: accountBalance)
                Button(L("Usage", "查看用量"), systemImage: "chart.bar") { openPlatform("usage") }
                Button(L("Top up", "充值"), systemImage: "creditcard") {
                    toppingUp = true
                    openPlatform("top_up")
                }
                Divider()
                Button(L("Manage in Harness", "在 Harness 中管理"), systemImage: "arrow.up.forward.app", action: openHarness)
            },
            detail: { EmptyView() }
        )
    }

    private func selectAccount(_ model: String, in profile: HarnessProfile) {
        apply(L("New sessions use \(model)", "新会话将使用 \(model)")) { try profile.selectAccount(model: model) }
    }

    private func refreshAccountBalance(force: Bool = false) {
        guard let accountBalance else { return }
        Task { await balances.refresh(accountBalance, force: force) }
    }

    private func openPlatform(_ page: String) {
        if let url = URL(string: "https://platform.deepseek.com/" + page) { NSWorkspace.shared.open(url) }
    }

    private func openHarness() {
        Task {
            do {
                AppFlashPresenter.present(.success(try await HarnessLauncher.open().message), into: $flash)
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func row(_ node: HarnessNode, in profile: HarnessProfile) -> some View {
        let isDefault = profile.defaultProvider == node.id
        let source = providers.providers.first { HarnessLinkStore.nodeID(for: $0.id) == node.id }
        return ProxyNodeRow(
            content: .init(
                name: node.name,
                upstream: node.baseURL,
                endpoint: proxyHostLabel(node.baseURL),
                protocolName: node.api.shortName,
                protocolTint: node.api.tint,
                badges: source == nil ? [] : [.init(text: L("Linked", "已链接"), tint: .secondary,
                                                   help: L("Follows the API provider", "内容跟随 API 提供商"))],
                models: node.models,
                currentModel: isDefault ? profile.defaultModel : node.models.count == 1 ? node.models.first : nil,
                tint: ProxyTint.harness,
                isOn: isDefault,
                toggleHelp: isDefault ? L("Return new sessions to the Harness preset", "新会话恢复 Harness 预设")
                    : L("Use for new sessions", "用于新会话"),
                connectivity: connectivity[node.id],
                balance: nodeBalances[node.id],
                isExpanded: expandedID == node.id
            ),
            onToggle: {
                if isDefault {
                    apply(L("Default restored to the preset", "已恢复预设")) { try profile.clearSelection() }
                } else if let model = node.models.first {
                    select(model, node: node, in: profile)
                }
            },
            onSelectModel: { select($0, node: node, in: profile) },
            onTest: node.api.probeProtocol == nil ? nil : { test(node, in: profile) },
            onEdit: { edit(node, linkedTo: source) },
            onExpand: { withAnimation(.easeInOut(duration: 0.2)) { expandedID = expandedID == node.id ? nil : node.id } },
            menu: {
                NodeBalanceMenu(target: nodeBalances[node.id])
                if node.api.probeProtocol != nil {
                    Button(L("Test connectivity", "测试连通性"), systemImage: "bolt.horizontal.circle") { test(node, in: profile) }
                }
                Button(source == nil ? L("Edit…", "编辑…") : L("Edit in API Providers", "在 API 提供商中编辑"),
                       systemImage: "square.and.pencil") { edit(node, linkedTo: source) }
                Divider()
                Button(L("Remove…", "移除…"), systemImage: "trash", role: .destructive) { deleting = node }
            },
            detail: {
                ProxyDetailGrid(rows: [
                    ("Base URL", node.baseURL), (L("Protocol", "协议"), node.api.title),
                    (L("Models", "模型"), node.models.joined(separator: ", ")),
                    (L("Config file", "配置文件"), (profile.patch.path as NSString).abbreviatingWithTildeInPath)
                ])
            }
        )
    }

    private func edit(_ node: HarnessNode, linkedTo source: APIProvider?) {
        // 链接节点的内容由提供商决定，在这里改会被下次同步覆盖。
        if source == nil { editing = node } else { appState.selectedSection = .apiProviders }
    }

    private func select(_ model: String, node: HarnessNode, in profile: HarnessProfile) {
        apply(L("New sessions use \(model)", "新会话将使用 \(model)")) { try profile.save(node, key: nil, select: model) }
    }

    private func test(_ node: HarnessNode, in profile: HarnessProfile) {
        guard let protocolType = node.api.probeProtocol, connectivity[node.id]?.isTesting != true else { return }
        connectivity[node.id, default: .init()].isTesting = true
        let model = profile.defaultProvider == node.id ? profile.defaultModel ?? "" : node.models.first ?? ""
        let probe = OpenCodeNode(id: node.id, name: node.name, baseURL: node.baseURL, apiKey: profile.key(for: node) ?? "",
                                 protocolType: protocolType, modelEntries: node.models.map { .init(id: $0) }, defaultModel: model)
        Task { connectivity[node.id] = await OpenCodeConnectivityTester.test(node: probe) }
    }

    private func apply(_ message: String, _ action: () throws -> Void) {
        do { try action(); didSave(message) } catch { problem = harnessMessage(error) }
    }

    private func didSave(_ message: String) {
        reload()
        HarnessLinkStore.shared.refresh()
        if problem == nil { AppFlashPresenter.present(.success(message), into: $flash) }
    }

    private func reload() {
        profiles = ["web", "desktop"] + HarnessProfile.installedNames().filter { !["web", "desktop"].contains($0) }
        do {
            let loaded = try HarnessProfile(name: name)
            profile = loaded
            isSignedIn = loaded.isSignedIn()
            accountBalance = loaded.accountBalance()
            nodeBalances = loaded.nodes.reduce(into: [:]) { targets, node in
                targets[node.id] = loaded.key(for: node).flatMap { APIKeyBalanceTarget(baseURL: node.baseURL, apiKey: $0) }
            }
            problem = nil
        } catch {
            profile = nil
            accountBalance = nil
            nodeBalances = [:]
            problem = harnessMessage(error)
        }
    }
}

/// 还没登录 DeepSeek 账号、或登录已失效时的入口。默认来源已经是账号却没登录时，新会话会报错，直接在这里说明。
private struct HarnessSignInRow: View {
    let isDefault: Bool
    let isExpired: Bool
    let signIn: () -> Void
    let restore: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var message: String {
        if isExpired { return L("Your sign-in has expired. Sign in again in Harness.", "登录已失效，请在 Harness 中重新登录。") }
        if isDefault {
            return L("New sessions use this account, but Harness isn't signed in.", "新会话默认使用这个账号，但 Harness 还没有登录。")
        }
        return L("Sign in instead of pasting an API key. Usage is billed to your DeepSeek balance.",
                 "登录后不用填 API Key，费用从 DeepSeek 账户余额扣。")
    }

    var body: some View {
        HStack(spacing: 10) {
            UpstreamIcon(name: "DeepSeek", baseURL: "https://api.deepseek.com")
            VStack(alignment: .leading, spacing: 4) {
                Text(L("DeepSeek account", "DeepSeek 账号")).font(.system(size: 14, weight: .semibold))
                Text(message)
                    .font(.caption).foregroundStyle(isDefault || isExpired ? Color.orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if isDefault { Button(L("Use Preset", "恢复预设"), action: restore) }
            Button(L("Sign In…", "登录…"), action: signIn)
        }
        .controlSize(.regular)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(AppSurface.card(scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(isDefault || isExpired ? Color.orange.opacity(0.4) : AppStroke.card(scheme)))
        .accessibilityElement(children: .contain)
    }
}

private struct EditorPanel<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content().padding(14).frame(maxWidth: .infinity, alignment: .leading).appPanel() }
}

private struct HarnessNodeEditor: View {
    let profile: HarnessProfile
    let saved: () -> Void
    private let original: HarnessNode?
    @State private var node: HarnessNode
    @State private var key = ""
    @State private var filledAddress: String?
    @State private var catalog: String
    @State private var selection: String
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var providers = APIProviderStore.shared
    @ObservedObject private var gateway = CLIProxyGatewayManager.shared

    init(profile: HarnessProfile, node: HarnessNode, saved: @escaping () -> Void) {
        self.profile = profile
        self.saved = saved
        original = profile.nodes.first { $0.id == node.id }
        _node = State(initialValue: node)
        _catalog = State(initialValue: node.models.joined(separator: "\n"))
        _selection = State(initialValue: profile.defaultProvider == node.id ? profile.defaultModel ?? "" : "")
    }

    private var models: [String] {
        var seen = Set<String>()
        return catalog.split(whereSeparator: { $0.isNewline || $0 == "," || $0 == "，" })
            .compactMap { String($0).nilIfBlank }.filter { seen.insert($0).inserted }
    }

    private var needsKey: Bool { original?.endpoint != node.endpoint }

    private var addressExample: String {
        switch node.api {
        case .chat, .responses: "https://gateway.example/v1"
        case .messages: "https://gateway.example"
        case .gemini: "https://gateway.example/v1beta"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                ProviderIconView("dsh-desktop", size: 34).accessibilityHidden(true)
                Text(original == nil ? L("Add node", "添加节点") : L("Edit node", "编辑节点"))
                    .font(.title3.weight(.semibold))
                GatewayQuietBadge(text: harnessProfileTitle(profile.name))
                Spacer()
                Menu(L("Fill from", "从现有配置填入")) {
                    Button(gateway.runtime.state.isRunning ? L("Local CPA", "本机 CPA")
                           : L("Local CPA · stopped", "本机 CPA · 未启动")) { Task { await fillCPA() } }
                        .disabled(!gateway.runtime.state.isRunning)
                    Divider()
                    ForEach(providers.providers.filter { $0.id != CLIProxyGatewayManager.managedProviderID }) { source in
                        Button(source.displayName) { fill(source) }
                    }
                }.fixedSize()
            }
            EditorPanel {
                VStack(spacing: 12) {
                    Picker(L("API", "协议"), selection: $node.api) {
                        ForEach(HarnessNode.API.allCases, id: \.self) { api in
                            Text(api.shortName).tag(api).help(api.title)
                        }
                    }
                    .labelsHidden().pickerStyle(.segmented)
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                        GridRow {
                            Text(L("Name", "节点名称"))
                            TextField(L("Node name", "节点名称"), text: $node.name)
                        }
                        GridRow {
                            Text("Base URL")
                            TextField("Base URL", text: $node.baseURL, prompt: Text(addressExample))
                        }
                        GridRow {
                            Text("API Key")
                            SecureField("API Key", text: $key, prompt: Text(needsKey
                                ? L("Required", "必填") : L("Leave blank to keep current key", "留空保留当前密钥")))
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                }
            }
            .onChange(of: node.baseURL) {
                if let filledAddress, node.baseURL != filledAddress {
                    key = ""
                    self.filledAddress = nil
                }
            }
            EditorPanel {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(L("Models", "模型 ID"), systemImage: "cube").fontWeight(.medium)
                        GatewayQuietBadge(text: String(models.count), tint: node.api.tint)
                        Spacer()
                        Text(L("One per line or comma-separated", "每行一个，也可用逗号分隔"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    TextEditor(text: $catalog)
                        .font(.body.monospaced())
                        .scrollContentBackground(.hidden)
                        .frame(height: 76)
                        .padding(7)
                        .background(.background, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary).allowsHitTesting(false))
                        .accessibilityLabel(L("Model IDs", "模型 ID"))
                    HStack {
                        Text(L("New sessions", "新会话默认模型"))
                        Spacer()
                        Picker(L("New sessions", "新会话默认模型"), selection: $selection) {
                            if profile.defaultProvider != node.id || models.isEmpty {
                                Text(L("Keep current default", "保持原设置")).tag("")
                            }
                            ForEach(models, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 280, alignment: .trailing)
                        .disabled(models.isEmpty)
                    }
                }
            }
            .onChange(of: catalog) {
                if !models.contains(selection) {
                    selection = profile.defaultProvider == node.id ? models.first ?? "" : ""
                }
            }
            if let problem { GatewayNotice(tint: AppSignal.fast, icon: "exclamationmark.triangle.fill", text: problem) {} }
            HStack {
                Label(L("Key stored in Harness credentials", "密钥存入 Harness 凭据文件"), systemImage: "lock")
                    .foregroundStyle(.secondary).font(.caption)
                Spacer()
                Button(L("Cancel", "取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Save", "保存")) {
                    node.models = models
                    node.name = node.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    node.baseURL = node.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    do {
                        try profile.save(node, key: key.nilIfBlank, select: selection.nilIfBlank)
                        saved()
                        dismiss()
                    } catch { problem = harnessMessage(error) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(node.name.nilIfBlank == nil || node.baseURL.nilIfBlank == nil || models.isEmpty
                          || (needsKey && key.nilIfBlank == nil))
            }
        }
        .padding(22)
        .frame(width: 520)
    }

    private func fill(_ source: APIProvider) {
        node.name = source.displayName
        node.baseURL = source.baseURL
        node.api = source.format.harnessAPI
        node.baseURL = node.endpoint
        filledAddress = node.baseURL
        key = source.apiKey
        catalog = source.models.map(\.name).joined(separator: "\n")
        selection = profile.defaultProvider == node.id ? source.effectiveDefaultModel : ""
        problem = nil
    }

    private func fillCPA() async {
        await gateway.refreshAvailableModels()
        guard let secret = gateway.runtime.managedProviderClientAPIKey, gateway.runtime.state.isRunning else {
            problem = L("Start CPA before importing.", "请先启动 CPA。")
            return
        }
        node.name = "CPA"
        node.baseURL = gateway.runtime.baseURL.appendingPathComponent("v1").absoluteString
        node.api = .chat
        filledAddress = node.baseURL
        key = secret
        catalog = gateway.availableModels.map(\.id).joined(separator: "\n")
        selection = profile.defaultProvider == node.id ? models.first ?? "" : ""
        problem = nil
    }
}
