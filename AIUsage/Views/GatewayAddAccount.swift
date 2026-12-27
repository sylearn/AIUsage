import AppKit
import SwiftUI

// MARK: - 添加账号
// 先选服务，不用关心它在 CPA 里走哪条技术路径：能从订阅账号加入的直接加入，其余点一下就登录。

struct GatewayAddAccountSheet: View {
    @ObservedObject private var manager = CLIProxyGatewayManager.shared
    @ObservedObject private var runtime = CLIProxyRuntimeController.shared
    @ObservedObject private var pool = GatewayPoolModel.shared
    @State private var isAddingKey = false
    @State private var isImporting = false
    @State private var joining: String?
    /// 装完插件接着登录的服务。
    @State private var installing: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    private var isLocked: Bool { !runtime.state.isRunning || manager.isManagingAccounts || manager.isManagingPlugins }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L("Add account", "添加账号")).font(AppFont.title)
                Spacer()
                Button(L("Done", "完成")) { close() }.buttonStyle(AppButtonStyle()).keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 14)
            if manager.oauthFlowState.isActive {
                GatewaySignInProgress(manager: manager)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        GatewaySignInResult(state: manager.oauthFlowState)
                        if let error = manager.pluginError ?? manager.lastError, !failed {
                            GatewayNotice(tint: AppSignal.fast, icon: "exclamationmark.triangle.fill", text: error) {}
                        }
                        if !runtime.state.isRunning { stopped }
                        subscriptions
                        services
                        others
                    }
                    .padding(.horizontal, 22).padding(.bottom, 22)
                }
            }
        }
        .frame(width: 600, height: 640)
        .background(AppSurface.page(scheme))
        .interactiveDismissDisabled(manager.oauthFlowState.isActive)
        .onAppear { pool.beginObserving() }
        .onDisappear { pool.endObserving() }
        .task { if runtime.state.isRunning { await manager.refreshSyncCandidates(); await manager.refreshProviderPlugins(includeStore: true) } }
        .sheet(isPresented: $isAddingKey) { GatewayAPIKeySheet(manager: manager) }
        .sheet(isPresented: $isImporting) { GatewayImportSheet(manager: manager, runtime: runtime) }
    }

    private var failed: Bool {
        switch manager.oauthFlowState {
        case .failed, .pluginFailed: true
        default: false
        }
    }

    private func close() {
        Task { await manager.cancelOAuth() }
        dismiss()
    }

    private var stopped: some View {
        GatewayNotice(tint: AppSignal.fast, icon: "power", text: L("Turn the gateway on to add accounts.", "启动网关后才能添加账号。")) {
            Button(L("Turn On", "启动")) { Task { await runtime.start(); await manager.refreshAccounts(); await manager.refreshProviderPlugins(includeStore: true) } }
                .buttonStyle(AppButtonStyle(kind: .primary, isCompact: true)).disabled(runtime.state.isTransitioning)
        }
    }

    // MARK: Subscriptions

    @ViewBuilder
    private var subscriptions: some View {
        let candidates = pool.joinable
        if !candidates.isEmpty {
            SettingsGroup(title: L("From Subscriptions", "从订阅账号加入"), note: L("CPA gets its own copy of the sign-in. The account under Subscriptions stays as it is.", "CPA 会保存一份登录副本，「订阅账号」里的账号保持不变。")) {
                ForEach(candidates) { candidate in
                    SettingsRow(candidate.label, note: gatewayProviderDisplayName(candidate.providerId) + (candidate.accountIdentity?.resolvedPlanDisplayName.map { " · \($0)" } ?? ""),
                                icon: AnyView(ProviderIconView(gatewayIcon(candidate.providerId), size: 18))) {
                        if joining == candidate.id {
                            ProgressView().controlSize(.small)
                        } else {
                            Button(L("Add", "加入")) { join([candidate]) }.buttonStyle(AppButtonStyle(kind: .tinted, isCompact: true)).disabled(isLocked || joining != nil)
                        }
                    }
                }
            } accessory: {
                if candidates.count > 1 {
                    Button(L("Add All", "全部加入")) { join(candidates) }.buttonStyle(AppButtonStyle(isCompact: true)).disabled(isLocked || joining != nil)
                }
            }
        }
    }

    private func join(_ candidates: [CLIProxyAccountSyncCandidate]) {
        Task {
            for candidate in candidates {
                joining = candidate.id
                await manager.syncAccount(candidate)
                if manager.lastError != nil { break }
            }
            joining = nil
        }
    }

    // MARK: Services

    private struct Service: Identifiable {
        let id: String
        let title: String
        let icon: String
        let note: String
        let isReady: Bool
        let start: () async -> Void
    }

    private var services: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Sign in", "登录账号")).font(AppFont.bodyStrong).padding(.horizontal, 4)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                ForEach(serviceList) { service in
                    ServiceTile(title: service.title, icon: service.icon, note: installing == service.id ? L("Installing the plugin…", "正在安装插件…") : service.note, isBusy: installing == service.id) {
                        Task { await service.start() }
                    }
                    .disabled(isLocked || installing != nil)
                }
            }
        }
    }

    private var serviceList: [Service] {
        let builtin = CLIProxyOAuthProvider.allCases.map { provider in
            Service(id: provider.rawValue, title: provider.title, icon: provider.icon, note: provider.note, isReady: true) { await manager.beginOAuth(provider) }
        }
        let store = manager.providerPluginStore.map { entry in
            let plugin = manager.providerPlugins.first { $0.id == entry.id }, ready = plugin?.effectiveEnabled == true && plugin?.supportsOAuth == true
            let id = plugin?.providerID ?? entry.id
            return Service(id: "plugin-" + entry.id, title: title(id, fallback: entry.name), icon: gatewayIcon(id),
                           note: ready ? L("Official plugin", "官方插件") : L("Installs an official plugin first", "先安装官方插件"), isReady: ready) { await start(entry) }
        }
        let known = Set(manager.providerPluginStore.map(\.id))
        let local = manager.providerPlugins.filter { !known.contains($0.id) }.map { plugin in
            Service(id: "plugin-" + plugin.id, title: title(plugin.providerID, fallback: plugin.displayName), icon: gatewayIcon(plugin.providerID),
                    note: L("Installed plugin", "已安装的插件"), isReady: plugin.effectiveEnabled) {
                if !plugin.effectiveEnabled { installing = "plugin-" + plugin.id; await manager.setProviderPlugin(plugin, enabled: true); installing = nil }
                await signIn(pluginID: plugin.id)
            }
        }
        return builtin + store + local
    }

    private func title(_ id: String, fallback: String) -> String { id.lowercased().hasPrefix("gemini") ? "Gemini CLI" : fallback }

    /// 没装就先装，装好直接进入登录。
    private func start(_ entry: CLIProxyPluginStoreEntry) async {
        let plugin = manager.providerPlugins.first { $0.id == entry.id }
        if plugin?.effectiveEnabled != true {
            installing = "plugin-" + entry.id
            if let plugin, entry.installed { await manager.setProviderPlugin(plugin, enabled: true) } else { await manager.installProviderPlugin(entry) }
            installing = nil
        }
        await signIn(pluginID: entry.id)
    }

    private func signIn(pluginID: String) async {
        guard manager.pluginError == nil, let plugin = manager.providerPlugins.first(where: { $0.id == pluginID && $0.effectiveEnabled }) else { return }
        await manager.beginPluginOAuth(plugin)
    }

    private struct ServiceTile: View {
        let title: String
        let icon: String
        let note: String
        let isBusy: Bool
        let action: () -> Void
        @State private var hovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            Button(action: action) {
                HStack(spacing: 12) {
                    ProviderIconView(icon, size: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(AppFont.bodyStrong)
                        Text(note).font(AppFont.note).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    if isBusy { ProgressView().controlSize(.small) } else { Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary) }
                }
                .padding(.horizontal, 14).frame(height: 56)
                .background(Color.primary.opacity(hovered ? 0.04 : 0))
                .appPanel()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { hovered = $0 }.opacity(isEnabled || isBusy ? 1 : 0.5)
        }
    }

    // MARK: Others

    private var others: some View {
        SettingsGroup(L("Other ways", "其他方式")) {
            SettingsRow("API Key", note: L("Any OpenAI-compatible service", "任何兼容 OpenAI 的服务"), icon: AnyView(Image(systemName: "key").foregroundStyle(.secondary))) {
                Button(L("Add…", "添加…")) { isAddingKey = true }.buttonStyle(AppButtonStyle(isCompact: true)).disabled(isLocked)
            }
            SettingsRow(L("Sign-in files", "登录文件"), note: L("From another CPA, or Codex's auth.json", "从另一套 CPA 导出的，或 Codex 的 auth.json"), icon: AnyView(Image(systemName: "doc").foregroundStyle(.secondary))) {
                Button(L("Import…", "导入…")) { isImporting = true }.buttonStyle(AppButtonStyle(isCompact: true)).disabled(isLocked)
            }
        }
    }
}

// MARK: - Progress

private struct GatewaySignInProgress: View {
    @ObservedObject var manager: CLIProxyGatewayManager

    var body: some View {
        VStack(spacing: 18) {
            ProviderIconView(manager.oauthProvider?.icon ?? gatewayIcon(manager.oauthPlugin?.providerID ?? "cliproxyapi"), size: 48)
            VStack(spacing: 6) {
                Text(L("Finish signing in in your browser", "请在浏览器中完成登录")).font(AppFont.heading)
                Text(manager.oauthSession?.userCode == nil ? L("This window updates by itself when you're done.", "完成后这里会自动更新。") : L("Enter this code when the page asks for it.", "网页要求输入代码时，填这一个。"))
                    .font(AppFont.body).foregroundStyle(.secondary)
            }
            if let code = manager.oauthSession?.userCode?.nilIfBlank {
                HStack(spacing: 10) {
                    Text(code).font(.system(size: 24, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                    AppCopyButton(value: code, title: L("Copy", "复制"), kind: .plain)
                }
            }
            ProgressView().controlSize(.small)
            HStack(spacing: AppSpace.s) {
                Button(L("Cancel", "取消")) { Task { await manager.cancelOAuth() } }.buttonStyle(AppButtonStyle())
                if let url = manager.oauthSession?.url { Button(L("Open Browser Again", "重新打开浏览器")) { NSWorkspace.shared.open(url) }.buttonStyle(AppButtonStyle()) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct GatewaySignInResult: View {
    let state: CLIProxyOAuthFlowState

    var body: some View {
        switch state {
        case .succeeded(let provider): done(provider.title)
        case .pluginSucceeded(let name): done(name)
        case .failed(_, let message), .pluginFailed(_, let message):
            GatewayNotice(tint: AppSignal.short, icon: "exclamationmark.triangle.fill", text: L("Sign-in failed: \(message)", "登录失败：\(message)")) {}
        default: EmptyView()
        }
    }

    private func done(_ name: String) -> some View {
        GatewayNotice(tint: AppSignal.good, icon: "checkmark.circle.fill", text: L("\(name) account added. You can add another.", "已添加 \(name) 账号，可以继续添加。")) {}
    }
}

// MARK: - API key

struct GatewayAPIKeySheet: View {
    @ObservedObject var manager: CLIProxyGatewayManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var name = ""
    @State private var address = ""
    @State private var key = ""
    @State private var models = ""
    @State private var prefix = ""
    @State private var priority = 0
    @State private var showsMore = false
    @State private var isSaving = false
    @State private var problem: String?

    private var modelIDs: [String] {
        models.components(separatedBy: CharacterSet(charactersIn: ",，\n")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private var canSave: Bool { name.nilIfBlank != nil && address.nilIfBlank != nil && key.nilIfBlank != nil && !modelIDs.isEmpty && !isSaving }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L("Add an API key", "添加 API Key")).font(AppFont.heading)
                Text(L("Already saved it under API Providers? Click the CPA icon there instead.", "如果已经存在「API 提供商」里，点那里的 CPA 图标更快。")).font(AppFont.note).foregroundStyle(.secondary)
            }
            if let problem { GatewayNotice(tint: AppSignal.short, icon: "exclamationmark.triangle.fill", text: problem) {} }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 10) {
                field(L("Name", "名称")) { AppField(prompt: L("Team gateway", "团队网关"), text: $name) }
                field(L("Address", "地址")) { AppField(prompt: "https://api.example.com/v1", text: $address, isMonospaced: true) }
                field("API Key") { AppField(prompt: "sk-…", text: $key, isSecure: true) }
                field(L("Models", "模型")) { AppField(prompt: L("Separate with commas", "用逗号隔开"), text: $models, isMonospaced: true) }
                if showsMore {
                    field(L("Model prefix", "模型前缀")) { AppField(prompt: L("Optional, when names clash", "可选，模型重名时用"), text: $prefix, isMonospaced: true) }
                    field(L("Priority", "优先级")) { Stepper(value: $priority, in: -100...100) { Text("\(priority)").font(AppFont.number()).frame(width: 36, alignment: .leading) } }
                }
            }
            HStack(spacing: AppSpace.s) {
                if !showsMore { Button(L("More Options", "更多选项")) { showsMore = true }.buttonStyle(AppButtonStyle(kind: .quiet)).padding(.leading, -12) }
                Spacer()
                if isSaving { ProgressView().controlSize(.small) }
                Button(L("Cancel", "取消")) { dismiss() }.buttonStyle(AppButtonStyle()).keyboardShortcut(.cancelAction)
                Button(L("Add", "添加"), action: save).buttonStyle(AppButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction).disabled(!canSave)
            }
        }
        .padding(22).frame(width: 480)
        .background(AppSurface.page(scheme))
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        GridRow {
            Text(title).font(AppFont.body).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            content()
        }
    }

    private func save() {
        isSaving = true
        problem = nil
        Task {
            await manager.addOpenAICompatibleProvider(name: name, baseURL: address, apiKey: key, modelIDs: modelIDs, prefix: prefix, priority: priority)
            isSaving = false
            if let error = manager.lastError {
                // 错误在这里说明，不用在主页面再提示一次。
                problem = error
                manager.lastError = nil
            } else {
                key = ""
                dismiss()
            }
        }
    }
}
