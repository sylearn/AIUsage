import QuotaBackend
import SwiftUI

// MARK: - 网关设置
// 一页讲完。能立即生效的改完就生效；要重启 CPA 的先攒着，由底部的提示条一次应用。

struct GatewaySettingsPage: View {
    @ObservedObject var manager: CLIProxyGatewayManager
    @ObservedObject var runtime: CLIProxyRuntimeController
    @Binding var flash: AppFlash?
    @ObservedObject private var navigation = CLIProxyGatewayNavigation.shared
    @ObservedObject private var router = CodexQuotaRouter.shared
    @State private var showsRetries = false
    @State private var width: CGFloat = 900
    @State private var isApplying = false
    @State private var confirmsLAN = false
    @State private var proxy = ""
    @State private var protectsPools = false
    @State private var protectionError: String?

    private var live: CLIProxyGatewaySettings { runtime.settings.normalized }
    private var value: CLIProxyGatewaySettings { navigation.draft?.merged(with: live) ?? live }

    var body: some View {
        ScrollView {
            // 够宽时分两栏，常改的在左边，一屏能看完。
            let layout = width >= 860 ? AnyLayout(HStackLayout(alignment: .top, spacing: 20)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 22))
            layout {
                VStack(alignment: .leading, spacing: 22) {
                    general
                    accounts
                    network
                }
                .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 22) {
                    GatewayKeys(runtime: runtime, flash: $flash)
                    GatewayVersions(manager: manager)
                    GatewayLogs(log: runtime.logs)
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: GatewayView.maxWidth)
            .padding(.horizontal, 20).padding(.bottom, navigation.draft == nil ? 24 : 84)
            .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .overlay(alignment: .bottom) { if let draft = navigation.draft { applyBar(draft) } }
        .animation(.easeOut(duration: 0.18), value: navigation.draft == nil)
        .alert(L("Let other devices connect?", "允许其他设备连接？"), isPresented: $confirmsLAN) {
            Button(L("Allow", "允许"), role: .destructive) { binding(\.allowLANAccess).wrappedValue = true }
            Button(L("Cancel", "取消"), role: .cancel) {}
        } message: {
            Text(L("Anyone on the same network who has the key can use your accounts, and traffic isn't encrypted.", "同一网络里拿到密钥的人都能使用你的账号，而且连接没有加密。"))
        }
        .onAppear { proxy = value.proxyURL; protectsPools = AntigravityPoolProtectionSettings.isEnabled() }
    }

    /// 改一项。不用重启就能生效的立即应用；其余先放进草稿。改回原样时草稿自动消失。
    private func binding<Value: Equatable>(_ key: WritableKeyPath<CLIProxyGatewaySettings, Value>) -> Binding<Value> {
        Binding(get: { value[keyPath: key] }, set: { new in
            var draft = value, alone = live
            draft[keyPath: key] = new
            alone[keyPath: key] = new
            if !runtime.state.isRunning || !draft.requiresCPAProcessRestart(comparedTo: live) {
                navigation.draft = nil
                Task { await runtime.applySettings(draft) }
            } else if !alone.requiresCPAProcessRestart(comparedTo: live) {
                Task { await runtime.applySettings(alone) }
            } else {
                navigation.draft = .init(base: live, value: draft)
            }
        })
    }

    // MARK: Groups

    private var general: some View {
        SettingsGroup(L("Running", "运行")) {
            SettingsToggle(L("Start with AIUsage", "随 AIUsage 启动"), isOn: binding(\.autoStart))
            SettingsRow(L("Port", "端口"), note: L("Clients connect to 127.0.0.1 on this port.", "客户端通过 127.0.0.1 的这个端口连接。")) {
                AppNumberField(value: binding(\.port), range: 1_024...65_535, label: L("Port", "端口"))
            }
            SettingsToggle(L("Let other devices connect", "允许局域网设备连接"),
                           note: value.allowLANAccess
                               ? L("Traffic isn't encrypted. Use it only on networks you trust.", "连接没有加密，只在信任的网络里使用。") + lanAddresses
                               : L("Off: only this Mac can use the gateway.", "关闭时只有这台 Mac 能用。"),
                           noteTint: value.allowLANAccess ? AppSignal.fast : nil,
                           isOn: Binding(get: { value.allowLANAccess }, set: { if $0 { confirmsLAN = true } else { binding(\.allowLANAccess).wrappedValue = false } }))
        }
    }

    private var lanAddresses: String {
        let hosts = runtime.detectedLANBaseURLs(port: value.port).compactMap(\.host)
        return hosts.isEmpty ? "" : "\n" + hosts.map { "\($0):\(String(value.port))" }.joined(separator: "  ")
    }

    private var accounts: some View {
        SettingsGroup(L("Choosing accounts", "怎么选账号")) {
            SettingsRow(L("Order", "使用顺序"), note: value.routingStrategy.note) {
                AppSegmented(segments: CLIProxyRoutingStrategy.allCases.map { .init(value: $0, title: $0.title) }, selection: binding(\.routingStrategy))
            }
            SettingsToggle(L("Codex: use what expires first", "Codex 先用快到期的"),
                           note: routerNote, isOn: $router.enabled)
            SettingsToggle(L("Antigravity: pause used-up pools", "Antigravity 用完的额度池先停用"),
                           note: protectionError ?? L("When one pool runs out, only its models are paused. Needs CPA 8.0.43 or later.", "某个额度池用完时，只停用它的模型，其他照常。需要 CPA 8.0.43 或更高版本。"),
                           noteTint: protectionError == nil ? nil : AppSignal.short, isOn: Binding(get: { protectsPools }, set: setProtection))
            DisclosureRow(title: L("Retries", "重试"), note: L("What to do when an account can't answer", "账号不能应答时怎么办"), isExpanded: $showsRetries)
            if showsRetries {
                SettingsRow(L("Accounts to try per request", "每次请求最多换几个账号"), note: L("0 tries every available account.", "填 0 表示全部可用账号都试一遍。")) {
                    AppNumberField(value: binding(\.maxRetryCredentials), range: 0...64)
                }
                SettingsRow(L("Rounds to wait when all are busy", "全都不可用时等几轮")) { AppNumberField(value: binding(\.requestRetry), range: 0...10) }
                SettingsRow(L("Longest wait per round, in seconds", "每轮最多等几秒")) { AppNumberField(value: binding(\.maxRetryInterval), range: 1...1_800) }
            }
        }
    }

    private var routerNote: String {
        let base = L("Picks the account whose quota or reset card expires soonest. Never uses a card for you.", "优先用额度或重置卡最先到期的账号，不会自动用卡。")
        guard router.enabled else { return base }
        if router.busy { return base + L(" Checking…", "正在核对…") }
        return router.summary.isEmpty ? base : base + "\n" + router.summary
    }

    private func setProtection(_ on: Bool) {
        do {
            try AntigravityPoolProtectionSettings.setEnabled(on)
            protectsPools = on
            protectionError = nil
        } catch {
            protectionError = L("Couldn't change this. Check the CPA version and file permissions.", "没有改成功，请检查 CPA 版本和文件权限。")
        }
    }

    private var network: some View {
        SettingsGroup(L("Network and updates", "网络与刷新")) {
            SettingsRow(L("Proxy server", "代理服务器"), note: L("Used to reach the services. Leave empty to connect directly.", "访问各服务时使用，留空则直接连接。")) {
                AppField(prompt: "http://127.0.0.1:7890", text: $proxy, width: 230, isMonospaced: true, isInvalid: !isProxyValid, onCommit: saveProxy)
                    .task(id: proxy) {
                        try? await Task.sleep(for: .milliseconds(900))
                        if !Task.isCancelled { saveProxy() }
                    }
            }
            SettingsToggle(L("Official plugins", "官方插件"), note: L("Needed for services such as Gemini CLI.", "Gemini CLI 等服务需要用到。"), isOn: binding(\.enablePlugins))
            SettingsRow(L("Refresh accounts and models", "自动刷新账号和模型"), note: L("Reads CPA on this Mac only.", "只读取本机的 CPA，不访问上游。")) {
                SettingsMenu(title: L("Refresh", "刷新"), selection: Binding(
                    get: { value.accountModelProbeEnabled ? value.accountModelProbeIntervalSeconds : 0 },
                    set: { seconds in
                        var next = live
                        next.accountModelProbeEnabled = seconds > 0
                        if seconds > 0 { next.accountModelProbeIntervalSeconds = seconds }
                        Task { await runtime.applySettings(next) }
                    }
                ), options: refreshOptions)
            }
        }
    }

    private func saveProxy() {
        let text = proxy.trimmingCharacters(in: .whitespaces)
        if isProxyValid, text != value.proxyURL { binding(\.proxyURL).wrappedValue = text }
    }

    private var isProxyValid: Bool {
        let text = proxy.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return true }
        guard let url = URLComponents(string: text), let scheme = url.scheme?.lowercased() else { return false }
        return ["http", "https", "socks5", "socks5h"].contains(scheme) && url.host?.isEmpty == false
    }

    /// 以前可以填任意秒数，不在常用档位里的也要显示出来。
    private var refreshOptions: [(value: Int, title: String)] {
        var seconds = [30, 60, 300, 900]
        if value.accountModelProbeEnabled, !seconds.contains(value.accountModelProbeIntervalSeconds) { seconds = (seconds + [value.accountModelProbeIntervalSeconds]).sorted() }
        return seconds.map { ($0, $0 % 60 == 0 ? L("Every \($0 / 60) min", "每 \($0 / 60) 分钟") : L("Every \($0) s", "每 \($0) 秒")) } + [(0, L("Off", "关闭"))]
    }

    // MARK: Apply

    private func applyBar(_ draft: GatewaySettingsDraft) -> some View {
        SettingsApplyBar(text: L("Restart CPA to apply. Requests in progress will be cut off.", "重启 CPA 后生效，正在进行的请求会中断。"),
                         action: L("Restart and Apply", "重启并应用"), isBusy: isApplying || runtime.state.isTransitioning,
                         discard: { navigation.draft = nil; proxy = live.proxyURL }) {
            isApplying = true
            Task {
                await runtime.applySettings(draft.merged(with: live))
                navigation.draft = nil
                isApplying = false
                guard runtime.state.isRunning else { return }
                AppFlashPresenter.present(.success(L("Applied", "已应用")), into: $flash)
                await manager.refreshAccounts()
            }
        }
    }
}

/// 点一下展开更多行。
struct DisclosureRow: View {
    let title: String
    var note: String?
    @Binding var isExpanded: Bool

    var body: some View {
        Button { isExpanded.toggle() } label: {
            SettingsRow(title, note: note) {
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary).rotationEffect(.degrees(isExpanded ? 90 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityValue(isExpanded ? L("Expanded", "已展开") : L("Collapsed", "已收起"))
    }
}

/// 底部悬浮条：有改动还没生效时出现。
struct SettingsApplyBar: View {
    let text: String
    let action: String
    let isBusy: Bool
    let discard: () -> Void
    let apply: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: AppSpace.s) {
            Text(text).font(AppFont.body).padding(.trailing, AppSpace.s)
            if isBusy { ProgressView().controlSize(.small) }
            Button(L("Discard", "还原"), action: discard).buttonStyle(AppButtonStyle(isCompact: true)).disabled(isBusy)
            Button(action, action: apply).buttonStyle(AppButtonStyle(kind: .primary, isCompact: true)).disabled(isBusy)
        }
        .padding(.leading, 16).padding(.trailing, 9).frame(height: 46)
        .background(AppSurface.floatingPanel(scheme), in: RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous).strokeBorder(AppStroke.card(scheme)))
        .shadow(color: AppShadow.floatingPanel(scheme), radius: 14, y: 5)
        .padding(.bottom, 16)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

// MARK: - Keys

/// 客户端用的密钥。默认那个给 AIUsage 接入的客户端用，也可以给别的工具单独发一个。
private struct GatewayKeys: View {
    @ObservedObject var runtime: CLIProxyRuntimeController
    @Binding var flash: AppFlash?
    @State private var entries: [CLIProxyClientKeyEntry] = []
    @State private var error: String?
    @State private var isBusy = false
    @State private var isAdding = false
    @State private var name = ""
    @State private var custom = ""
    @State private var testing: CLIProxyClientKeyEntry?
    @State private var deleting: CLIProxyClientKeyEntry?

    var body: some View {
        SettingsGroup(title: L("Keys", "密钥"), note: L("Give each tool its own key to turn it off separately. Adding or changing keys restarts CPA.", "给每个工具单独发一个密钥，就能单独停用。增减密钥会重启 CPA。")) {
            if let error { SettingsBlock { Text(error).font(AppFont.note).foregroundStyle(AppSignal.short) } }
            if entries.isEmpty, error == nil {
                SettingsBlock { Text(L("The first key is created when the gateway starts.", "第一次启动网关时会生成默认密钥。")).font(AppFont.body).foregroundStyle(.secondary) }
            }
            ForEach(entries) { row($0) }
        } accessory: {
            if isBusy { ProgressView().controlSize(.small) }
            Button(L("Add Key…", "新增密钥…")) { name = ""; custom = ""; isAdding = true }
                .buttonStyle(AppButtonStyle(isCompact: true)).disabled(isBusy || entries.isEmpty)
                .popover(isPresented: $isAdding, arrowEdge: .bottom) { form }
        }
        .task(id: runtime.state.isRunning) { load() }
        .sheet(item: $testing) { GatewayStreamTestSheet(manager: .shared, target: .client($0)) }
        .alert(L("Delete this key?", "删除这个密钥？"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { entry in
            Button(L("Delete", "删除"), role: .destructive) { change { try $0.deleteEntry(id: entry.id) } }
            Button(L("Cancel", "取消"), role: .cancel) {}
        } message: { entry in
            Text(L("Tools using “\(entry.displayTitle)” stop working right away.", "使用「\(entry.displayTitle)」的工具会立即失效。"))
        }
    }

    private func row(_ entry: CLIProxyClientKeyEntry) -> some View {
        SettingsRow(entry.displayTitle, note: "••••\(entry.fingerprint)" + (entry.isManagedDefault ? L(" · used by the clients AIUsage connects", " · AIUsage 接入的客户端都用它") : "")) {
            HStack(spacing: 4) {
                AppCopyButton(value: entry.key, help: L("Copy key", "复制密钥"), isSecret: true) { if entry.isManagedDefault { runtime.acknowledgeClientKeyCopied() } }
                AppMoreMenu(isCompact: true) {
                    Button(L("Send a Test Message…", "发一条测试消息…"), systemImage: "paperplane") { testing = entry }.disabled(!runtime.state.isRunning || !entry.enabled)
                    if !entry.isManagedDefault {
                        Divider()
                        Button(L("Delete…", "删除…"), systemImage: "trash", role: .destructive) { deleting = entry }.disabled(isBusy)
                    }
                }
                if !entry.isManagedDefault {
                    Toggle(entry.displayTitle, isOn: Binding(get: { entry.enabled }, set: { on in change { try $0.updateEntry(id: entry.id, enabled: on) } }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(isBusy).padding(.leading, 4)
                }
            }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: AppSpace.m) {
            AppField(prompt: L("Name, such as the tool's", "名称，例如工具名"), text: $name)
            AppField(prompt: L("Key. Leave empty to generate one", "密钥，留空则自动生成"), text: $custom, isSecure: true)
            HStack {
                Spacer()
                Button(L("Cancel", "取消")) { isAdding = false }.buttonStyle(AppButtonStyle(isCompact: true)).keyboardShortcut(.cancelAction)
                Button(L("Add", "添加")) {
                    isAdding = false
                    change { _ = try $0.addKey(label: name, key: custom.nilIfBlank) }
                }
                .buttonStyle(AppButtonStyle(kind: .primary, isCompact: true)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(14).frame(width: 300)
    }

    private func load() {
        do {
            entries = try runtime.loadClientKeyEntries()
            error = nil
        } catch {
            self.error = SensitiveDataRedactor.redactedMessage(for: error)
        }
    }

    private func change(_ edit: @escaping (CLIProxyClientKeyStore) throws -> Void) {
        isBusy = true
        Task {
            var problem: String?
            do {
                try edit(CLIProxyClientKeyStore())
                try await runtime.applyClientKeyChanges()
            } catch {
                problem = SensitiveDataRedactor.redactedMessage(for: error)
            }
            load()
            if let problem { error = problem } else { AppFlashPresenter.present(.success(L("Keys updated", "密钥已更新")), into: $flash) }
            isBusy = false
        }
    }
}

// MARK: - Versions

private struct GatewayVersions: View {
    @ObservedObject var manager: CLIProxyGatewayManager
    @State private var deleting: CLIProxyInstalledVersion?

    var body: some View {
        SettingsGroup(title: L("Version", "版本"), note: manager.installedVersions.count > 1 ? L("Older versions stay here so you can go back.", "旧版本会留在这里，随时可以换回去。") : nil) {
            ForEach(manager.installedVersions) { version in
                SettingsRow(version.version, note: L("Installed ", "安装于 ") + version.installedAt.formatted(.dateTime.year().month().day().locale(UsageChart.locale))) {
                    if version.isCurrent {
                        AppTag(text: L("In use", "使用中"), tint: AppSignal.good)
                    } else {
                        HStack(spacing: 4) {
                            Button(L("Switch", "换用")) { Task { await manager.activate(version) } }.buttonStyle(AppButtonStyle(isCompact: true))
                            Button { deleting = version } label: { Image(systemName: "trash") }.buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true))
                                .help(L("Delete this version", "删除这个版本")).accessibilityLabel(L("Delete this version", "删除这个版本"))
                        }
                        .disabled(manager.operation.isBusy)
                    }
                }
            }
        } accessory: {
            if let date = manager.lastCheckedAt, !manager.hasUpdate {
                Text(L("Up to date, checked ", "已是最新，") + formatRelativeRefreshTime(date, language: AppSettings.shared.language).midSentence + L("", "检查过")).font(AppFont.note).foregroundStyle(.secondary)
            }
            Button(manager.hasUpdate ? L("Update to \(manager.latestRelease?.version ?? "")", "更新到 \(manager.latestRelease?.version ?? "")") : L("Check for Updates", "检查更新")) {
                Task { if manager.hasUpdate { await manager.installOrUpdateLatest() } else { await manager.checkForUpdates(force: true) } }
            }
            .buttonStyle(AppButtonStyle(kind: manager.hasUpdate ? .primary : .plain, isCompact: true)).disabled(manager.operation.isBusy)
        }
        .alert(L("Delete this version?", "删除这个版本？"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { version in
            Button(L("Delete", "删除"), role: .destructive) { Task { await manager.delete(version) } }
            Button(L("Cancel", "取消"), role: .cancel) {}
        } message: { version in
            Text(L("You won't be able to switch back to \(version.version). Accounts and settings aren't affected.", "之后就不能再换回 \(version.version)。账号和设置不受影响。"))
        }
    }
}

// MARK: - Logs

/// 展开后才观察日志，收起时来多少行都不重画。
private struct GatewayLogs: View {
    let log: CLIProxyLogBook
    @State private var isExpanded = false

    var body: some View {
        SettingsGroup(L("Log", "日志")) {
            DisclosureRow(title: L("CPA's own log", "CPA 运行日志"), note: L("Keys and tokens are masked.", "密钥和令牌已隐去。"), isExpanded: $isExpanded)
            if isExpanded { LogText(log: log) }
        }
    }

    private struct LogText: View {
        @ObservedObject var log: CLIProxyLogBook

        var body: some View {
            VStack(alignment: .trailing, spacing: 0) {
                ScrollView {
                    Text(log.lines.isEmpty ? L("Nothing logged yet", "还没有日志") : log.lines.suffix(200).joined(separator: "\n"))
                        .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading).padding(14)
                }
                .defaultScrollAnchor(.bottom).frame(height: 240)
                AppCopyButton(value: log.lines.joined(separator: "\n"), title: L("Copy All", "全部复制")).padding(6)
            }
        }
    }
}
