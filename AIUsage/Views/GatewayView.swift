import SwiftUI

// MARK: - CPA 网关
// 概览（接在哪、怎么用）、账号、请求、设置四页共用一个页头和一处提示。

struct GatewayView: View {
    @ObservedObject private var manager = CLIProxyGatewayManager.shared
    @ObservedObject private var runtime = CLIProxyRuntimeController.shared
    @ObservedObject private var navigation = CLIProxyGatewayNavigation.shared
    @ObservedObject private var pool = GatewayPoolModel.shared
    @State private var flash: AppFlash?
    @Environment(\.colorScheme) private var scheme

    static let maxWidth: CGFloat = 1_240

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                header
                if manager.isInstalled { tabs }
                GatewayNotices(manager: manager, runtime: runtime)
            }
            .frame(maxWidth: Self.maxWidth)
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 14)
            .frame(maxWidth: .infinity)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .appPageBackground(scheme)
        .appFlashOverlay(flash)
        .onAppear { pool.beginObserving() }
        .onDisappear { pool.endObserving() }
        .task { await manager.refresh(quietly: true) }
        .sheet(isPresented: $navigation.isAddingAccount) { GatewayAddAccountSheet() }
    }

    // MARK: Header

    private var header: some View {
        AppPageHeader(title: L("CPA Gateway", "CPA 网关"), status: status.text, tone: status.tint) {
            if manager.isInstalled {
                GatewayPowerSwitch(runtime: runtime, manager: manager)
                AppMoreMenu { menu }
                Button { navigation.isAddingAccount = true } label: { Label(L("Add Account", "添加账号"), systemImage: "plus") }
                    .buttonStyle(AppButtonStyle(kind: .primary)).keyboardShortcut("n", modifiers: .command)
                    .help(L("Add Account", "添加账号") + "  ⌘N")
            }
        }
    }

    private var status: (text: String, tint: Color?) {
        guard manager.isInstalled else { return (L("Share your subscriptions with every client through one local address", "用一个本地地址，让所有客户端共用你的订阅账号"), nil) }
        switch runtime.state {
        case .starting: return (L("Starting…", "正在启动…"), AppSignal.fast)
        case .stopping: return (L("Stopping…", "正在停止…"), AppSignal.fast)
        case .stopped: return (L("Off", "已停止"), nil)
        case .failed: return (L("Couldn't start", "没有启动成功"), AppSignal.short)
        case .running:
            let items = pool.items, usable = items.count(where: \.isUsable), broken = items.count(where: \.needsAction)
            var parts = [L("Running", "运行中")]
            if !items.isEmpty { parts.append(L("\(usable) of \(items.count) accounts available", "\(items.count) 个账号，\(usable) 个可用")) }
            if !manager.modelCatalog.isEmpty { parts.append(L("\(manager.modelCatalog.count) models", "\(manager.modelCatalog.count) 个模型")) }
            return (parts.joined(separator: " · "), usable == 0 && !items.isEmpty ? AppSignal.short : broken > 0 ? AppSignal.fast : AppSignal.good)
        }
    }

    @ViewBuilder
    private var menu: some View {
        Button(L("Restart", "重启"), systemImage: "arrow.triangle.2.circlepath") { Task { await runtime.restart(); await manager.refreshAccounts() } }
            .disabled(!runtime.state.isRunning)
        Button(L("Refresh", "刷新"), systemImage: "arrow.clockwise") { Task { await manager.refresh(checkRemote: false) } }
        Divider()
        Button(L("Check for Updates", "检查更新"), systemImage: "arrow.down.circle") { checkForUpdates() }.disabled(manager.operation.isBusy)
        Button(L("Show Files in Finder", "在访达中显示文件"), systemImage: "folder") { manager.revealStorage() }
        Divider()
        Link(destination: URL(string: "https://github.com/router-for-me/CLIProxyAPI")!) { Label(L("CLIProxyAPI on GitHub", "CLIProxyAPI 项目主页"), systemImage: "arrow.up.right") }
        Button(L("License Notices", "许可声明"), systemImage: "doc.text") { manager.openThirdPartyNotices() }
    }

    private func checkForUpdates() {
        Task {
            await manager.checkForUpdates(force: true)
            guard manager.lastError == nil, !manager.hasUpdate else { return }
            AppFlashPresenter.present(.success(L("CPA is up to date", "CPA 已经是最新版")), into: $flash)
        }
    }

    // MARK: Tabs

    private var tabs: some View {
        let broken = pool.items.count(where: \.needsAction)
        return AppSegmented(segments: [
            .init(value: .overview, title: CLIProxyGatewaySection.overview.title),
            .init(value: .accounts, title: CLIProxyGatewaySection.accounts.title, count: broken > 0 ? broken : nil, countTint: AppSignal.short),
            .init(value: .requests, title: CLIProxyGatewaySection.requests.title),
            .init(value: .settings, title: CLIProxyGatewaySection.settings.title,
                  systemImage: navigation.draft == nil ? nil : "exclamationmark.circle.fill")
        ], selection: $navigation.selectedSection)
    }

    @ViewBuilder
    private var content: some View {
        if !manager.isInstalled {
            GatewayWelcome(manager: manager, runtime: runtime)
        } else {
            switch navigation.selectedSection {
            case .overview: GatewayOverview(manager: manager, runtime: runtime, flash: $flash)
            case .accounts: GatewayAccounts(manager: manager, runtime: runtime, flash: $flash)
            case .requests: GatewayRequests(runtime: runtime)
            case .settings: GatewaySettingsPage(manager: manager, runtime: runtime, flash: $flash)
            }
        }
    }
}

// MARK: - Power

/// 网关总开关。
struct GatewayPowerSwitch: View {
    @ObservedObject var runtime: CLIProxyRuntimeController
    let manager: CLIProxyGatewayManager

    var body: some View {
        HStack(spacing: AppSpace.s) {
            if runtime.state.isTransitioning { ProgressView().controlSize(.small) }
            Toggle(L("CPA gateway", "CPA 网关"), isOn: Binding(
                get: { runtime.state.isRunning || runtime.state == .starting },
                set: { on in Task { if on { await runtime.start(); await manager.refreshAccounts() } else { await runtime.stop() } } }
            ))
            .labelsHidden().toggleStyle(.switch).controlSize(.small)
            .disabled(runtime.state.isTransitioning || manager.operation.isBusy)
            .help(runtime.state.isRunning ? L("Turn the gateway off", "停止网关") : L("Turn the gateway on", "启动网关"))
        }
        .padding(.trailing, 4)
    }
}

// MARK: - Notices

/// 需要用户知道的事，四页共用，只在这里出现一次。
private struct GatewayNotices: View {
    @ObservedObject var manager: CLIProxyGatewayManager
    @ObservedObject var runtime: CLIProxyRuntimeController

    var body: some View {
        if let line = progress {
            GatewayNotice(tint: .accentColor, icon: "arrow.down.circle", text: line) { ProgressView().controlSize(.small).padding(.trailing, 6) }
        }
        if case .failed(let message) = runtime.state {
            GatewayNotice(tint: AppSignal.short, icon: "exclamationmark.triangle.fill", text: message) {
                Button(L("Try Again", "重试")) { Task { await runtime.start() } }
            }
        }
        if let error = manager.lastError ?? manager.syncManifestError {
            GatewayNotice(tint: AppSignal.fast, icon: "exclamationmark.triangle.fill", text: error) {
                Button(L("Dismiss", "知道了")) { manager.lastError = nil }.disabled(manager.lastError == nil)
            }
        }
        if runtime.clientKeyNeedsRecopy, let key = runtime.clientAPIKey {
            GatewayNotice(tint: AppSignal.fast, icon: "key.fill",
                          text: L("The gateway key has changed. Clients you set up by hand need the new one.", "网关密钥已更换，手动配置过的客户端要改用新密钥。")) {
                AppCopyButton(value: key, title: L("Copy Key", "复制密钥"), isSecret: true, kind: .plain) { runtime.acknowledgeClientKeyCopied() }
                Button(L("Dismiss", "知道了")) { runtime.acknowledgeClientKeyCopied() }
            }
        }
        if manager.authDeduplicationConflictCount > 0 {
            GatewayNotice(tint: AppSignal.fast, icon: "person.2.fill",
                          text: L("\(manager.authDeduplicationConflictCount) accounts are in CPA twice with different sign-ins. Both copies were kept.",
                                  "有 \(manager.authDeduplicationConflictCount) 个账号在 CPA 里有两份不同的登录，两份都保留了。")) {
                Button(L("View", "查看")) { CLIProxyGatewayNavigation.shared.showAccounts() }
            }
        }
        if manager.isInstalled, manager.hasUpdate, !manager.operation.isBusy, let latest = manager.latestRelease {
            GatewayNotice(tint: .accentColor, icon: "arrow.down.circle.fill",
                          text: L("CPA \(latest.version) is available. You have \(manager.currentVersion ?? "").", "CPA 有新版本 \(latest.version)，当前是 \(manager.currentVersion ?? "")。")) {
                Button(L("Update", "更新")) { Task { await manager.installOrUpdateLatest() } }.buttonStyle(AppButtonStyle(kind: .primary, isCompact: true))
            }
        }
    }

    private var progress: String? {
        switch manager.operation {
        case .idle: nil
        case .checking: L("Checking for updates…", "正在检查更新…")
        case .downloading(let version): L("Downloading CPA \(version)…", "正在下载 CPA \(version)…")
        case .verifying(let version): L("Verifying CPA \(version)…", "正在校验 CPA \(version)…")
        case .installing(let version): L("Installing CPA \(version)…", "正在安装 CPA \(version)…")
        case .activating(let version): L("Switching to CPA \(version)…", "正在切换到 CPA \(version)…")
        }
    }
}

// MARK: - Welcome

/// 还没安装时，先说清楚能做什么、分几步。
private struct GatewayWelcome: View {
    @ObservedObject var manager: CLIProxyGatewayManager
    @ObservedObject var runtime: CLIProxyRuntimeController

    var body: some View {
        VStack(spacing: 22) {
            ProviderIconView("cliproxyapi", size: 56)
            VStack(spacing: 6) {
                Text(L("One address for all your accounts", "一个地址，用上所有账号")).font(AppFont.title)
                Text(L("CLIProxyAPI runs on this Mac and shares your subscriptions with Codex, Claude, OpenCode, Harness and any other client. When one account runs out, the next takes over.",
                       "CLIProxyAPI 在这台 Mac 上运行，让 Codex、Claude、OpenCode、Harness 和其他客户端共用你的订阅。一个账号用完，自动换下一个。"))
                    .font(AppFont.body).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
            }
            HStack(spacing: 28) {
                step(1, L("Install CPA", "安装 CPA"))
                step(2, L("Add accounts", "添加账号"))
                step(3, L("Turn on clients", "打开客户端"))
            }
            Button {
                Task {
                    await manager.installOrUpdateLatest()
                    guard manager.isInstalled else { return }
                    await runtime.start()
                    await manager.refreshAccounts()
                }
            } label: {
                Text(manager.operation.isBusy ? L("Installing…", "正在安装…") : L("Install and Start", "安装并启动"))
            }
            .buttonStyle(AppButtonStyle(kind: .primary)).disabled(manager.operation.isBusy)
            Text(L("AIUsage downloads the official release and checks it before running.", "AIUsage 会下载官方版本，校验后再运行。")).font(AppFont.note).foregroundStyle(.tertiary)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func step(_ number: Int, _ title: String) -> some View {
        HStack(spacing: AppSpace.s) {
            Text("\(number)").font(AppFont.number(12)).frame(width: 22, height: 22).background(Color.primary.opacity(0.07), in: Circle())
            Text(title).font(AppFont.body)
        }
    }
}
