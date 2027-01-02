import AgentTools
import QuotaBackend
import SwiftUI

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
    /// 刚打开过充值页，回到 AIUsage 时不用缓存的余额。
    @State private var toppingUp = false
    @State private var confirmingSignIn = false
    @State private var editing: HarnessNodeDraft?
    @State private var deleting: HarnessNode?
    @State private var problem: String?
    @State private var flash: AppFlash?
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var providers = APIProviderStore.shared
    @ObservedObject private var balances = NodeBalanceStore.shared
    @ObservedObject private var catalog = AgentNodeCatalog.shared
    @ObservedObject private var manager = GlobalProxyManager.harness
    @ObservedObject private var usage = AgentProxyUsageStore.shared
    @State private var isAccountExpanded = false

    /// 令牌还在，但 DeepSeek 已经不认；Harness 下次打开时会自己清掉它。
    private var signInExpired: Bool {
        accountBalance.flatMap { balances.results[$0.cacheKey]?.status } == .unauthorized
    }

    private var routeStatus: ProxyRouteStatus {
        guard let profile else { return .init(phase: .failed, text: L("Configuration unavailable", "配置不可用")) }
        if manager.isEnabled { return .global(.harness) }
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

    private var visibleNodes: [AgentRouteNode] { profile.map(AgentNodeCatalog.harnessNodes) ?? [] }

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
                Button(action: openHarness) { Label(L("Open", "打开"), systemImage: "arrow.up.forward.app") }
                    .buttonStyle(ProxyToolbarButtonStyle()).help(L("Open DeepSeek Harness", "打开 DeepSeek Harness"))
                ProxyMoreMenu {
                    Button(L("Reload configuration", "重新读取配置"), systemImage: "arrow.clockwise") { reload() }
                    AgentConfigMenu(files: [profile?.patch].compactMap { $0 })
                }
                addMenu.disabled(profile == nil)
            }
            if let problem {
                ProxyNotice(icon: "exclamationmark.triangle.fill", tint: .orange,
                            title: L("Harness configuration needs attention", "Harness 配置需要处理"), message: problem) {
                    Button(L("Reload", "重新读取")) { reload() }
                }
            }
            if let profile {
                AgentDriftNotice(track: .harness, isUsingGlobal: profile.usesGlobal, reload: reload)
                AgentGlobalProxySection(track: .harness, tint: ProxyTint.harness)
                AgentOverviewStrip(track: .harness, nodes: visibleNodes, accounts: isSignedIn || profile.usesAccount ? [HarnessAccount.provider] : [], provider: profile.defaultProvider)
                AgentActivity(track: .harness)
                accountSection(profile)
                if profile.nodes.isEmpty {
                    ProxyEmptyState(
                        icon: "dsh",
                        title: L("Connect your first model", "接入第一个模型"),
                        message: L("Distribute a saved provider in one click, or add an endpoint for Harness only.",
                                   "已有 API 提供商可以一键分发过来，也可以单独为 Harness 添加接口。")
                    ) { addMenu }
                } else {
                    AgentNodeList(
                        track: .harness, tint: ProxyTint.harness, nodes: visibleNodes, provider: profile.defaultProvider, model: profile.defaultModel, profile: name, config: profile.patch,
                        footnote: manager.isEnabled ? L("Switching here applies to open sessions right away.", "在这里切换，已经打开的会话立即生效。")
                            : L("Keys stay in Harness's own credential file.", "密钥保存在 Harness 自己的凭据文件中。"),
                        linkedProvider: linkedProvider, edit: edit, duplicate: duplicate, remove: { node in deleting = profile.nodes.first { $0.id == node.id } },
                        manage: openHarness, canClear: true, clear: { try profile.clearSelection() }, didChange: didSave, didFail: { problem = $0 }).id(name)
                }
            }
        }
        .appFlashOverlay(flash)
        .onAppear { reload(); refreshAccountBalance() }
        .task(id: profile?.builtInProviders) { await catalog.loadModels(.harness) }
        .onChange(of: name) { reload() }
        .onChange(of: catalog.state(.harness)) { reloadProfile() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // 用户可能刚在 Harness 里改过设置；编辑中不刷新，交给保存时的冲突检查。
            if editing == nil { reload() }
            refreshAccountBalance(force: toppingUp)
            toppingUp = false
        }
        .sheet(item: $editing) { draft in
            if let profile { editor(draft, in: profile) }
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

    private var addMenu: some View {
        AgentAddNodeMenu(target: .harness, isLinked: { HarnessLinkStore.shared.isLinked($0) }, custom: { editing = .init(node: HarnessNode()) }, didChange: didSave, didFail: { problem = $0 })
    }

    // MARK: DeepSeek account

    private static var accountTitle: String { L("DeepSeek account", "DeepSeek 账号") }

    @ViewBuilder
    private func accountSection(_ profile: HarnessProfile) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ProxySectionHeader(title: L("Account", "账号")) {
                if manager.isEnabled {
                    Text(L("Turn off the global proxy to use an account", "停用全局代理后可切换到账号")).font(.caption).foregroundStyle(.secondary)
                }
            }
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
        let used = usage.usage(ofAccount: HarnessAccount.provider, in: .harness)
        return ProxyNodeRow(
            content: .init(
                name: Self.accountTitle,
                upstream: "https://api.deepseek.com",
                endpoint: L("Billed to your DeepSeek balance", "从 DeepSeek 账户余额扣费"),
                protocolName: L("Signed in", "已登录"),
                protocolTint: .green,
                metrics: used.metrics,
                models: models,
                currentModel: current,
                tint: ProxyTint.harness,
                isOn: profile.usesAccount && !manager.isEnabled,
                isToggleDisabled: manager.isEnabled,
                toggleHelp: profile.usesAccount ? L("Return new sessions to the Harness preset", "新会话恢复 Harness 预设")
                    : L("Use for new sessions", "用于新会话"),
                balance: accountBalance,
                isExpanded: isAccountExpanded
            ),
            onToggle: {
                if profile.usesAccount {
                    apply(L("Default restored to the preset", "已恢复预设")) { try profile.clearSelection() }
                } else {
                    selectAccount(models[0], in: profile)
                }
            },
            onSelectModel: { selectAccount($0, in: profile) },
            onExpand: { withAnimation(.easeInOut(duration: 0.2)) { isAccountExpanded.toggle() } },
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
            detail: { AgentUsageLedgerView(track: .harness, usage: used) }
        )
    }

    private func selectAccount(_ model: String, in profile: HarnessProfile) {
        apply(L("Now using \(model)", "已换到 \(model)")) { try profile.selectAccount(model: model) }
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

    // MARK: Nodes

    private func linkedProvider(_ node: AgentRouteNode) -> String? {
        if HarnessLinkStore.nodeID(for: CLIProxyGatewayManager.managedProviderID) == node.id { return CLIProxyGatewayManager.managedProviderID }
        return providers.providers.first { HarnessLinkStore.nodeID(for: $0.id) == node.id }?.id
    }

    private func edit(_ node: AgentRouteNode) {
        // 链接节点的内容由提供商决定，在这里改会被下次同步覆盖。
        if let linked = linkedProvider(node) {
            appState.selectedSection = linked == CLIProxyGatewayManager.managedProviderID ? .subscriptionGateway : .apiProviders
        } else if let own = profile?.nodes.first(where: { $0.id == node.id }) { editing = .init(node: own) }
    }

    private func duplicate(_ node: AgentRouteNode) {
        if node.isKeyOnly {
            // 官方目录里有几十个模型，复制时只带上现在选的那个。
            let model = AgentRouter.preferredModel(of: node, in: .harness)
            editing = .init(node: HarnessNode(name: L("\(node.name) copy", "\(node.name) 副本"), api: node.api ?? .chat, baseURL: node.baseURL, models: [model].compactMap { $0 }), key: node.key)
            return
        }
        guard let own = profile?.nodes.first(where: { $0.id == node.id }) else { return }
        var copy = HarnessNode(name: L("\(own.name) copy", "\(own.name) 副本"), api: own.api, baseURL: own.baseURL, models: own.models)
        copy.details = own.details
        editing = .init(node: copy, key: node.key)
    }

    private func editor(_ draft: HarnessNodeDraft, in profile: HarnessProfile) -> some View {
        let original = profile.nodes.first { $0.id == draft.node.id }, source = original ?? draft.node
        return NodeEditorSheet(
            icon: "dsh-desktop", badge: harnessProfileTitle(profile.name), apis: HarnessNode.API.allCases,
            original: original.map { .init(name: $0.name, api: $0.api, baseURL: $0.baseURL, models: $0.models) },
            template: original == nil && !source.baseURL.isEmpty ? .init(name: source.name, api: source.api, baseURL: source.baseURL, models: source.models) : nil,
            templateKey: draft.key, savedKey: original.flatMap { profile.key(for: $0) },
            currentModel: profile.defaultProvider == source.id ? profile.defaultModel ?? "" : nil, choosesDefault: !manager.isEnabled,
            keyNote: L("Key stored in Harness credentials", "密钥存入 Harness 凭据文件"), describe: harnessMessage
        ) { result, key, model, _ in
            var node = source
            node.name = result.name; node.api = result.api; node.baseURL = result.baseURL; node.models = result.models
            node.details = Dictionary(result.models.map { ($0, ModelFacts.shared.filled(source.details[$0] ?? .init(id: $0), api: result.api, baseURL: result.baseURL)) }, uniquingKeysWith: { first, _ in first })
            try profile.save(node, key: key, select: model)
            didSave(L("Node saved", "节点已保存"))
            Task { await AgentRouter.nodeDidChange(node.id, in: .harness) }
        }
    }

    private func apply(_ message: String, _ action: () throws -> Void) {
        do { try action(); didSave(message) } catch { problem = harnessMessage(error) }
    }

    private func didSave(_ message: String) {
        reload()
        HarnessLinkStore.shared.refresh()
        if problem == nil, !message.isEmpty { AppFlashPresenter.present(.success(message), into: $flash) }
    }

    private func reload() {
        catalog.refresh(.harness)
        reloadProfile()
    }

    private func reloadProfile() {
        profiles = ["web", "desktop"] + HarnessProfile.installedNames().filter { !["web", "desktop"].contains($0) }
        do {
            let loaded = try HarnessProfile(name: name)
            profile = loaded
            isSignedIn = loaded.isSignedIn()
            accountBalance = loaded.accountBalance()
            problem = nil
        } catch {
            profile = nil
            accountBalance = nil
            problem = harnessMessage(error)
        }
    }
}

/// 编辑器打开时的内容。复制节点时带着原来的密钥。
private struct HarnessNodeDraft: Identifiable {
    let id = UUID()
    let node: HarnessNode
    var key: String?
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
