import SwiftUI

// MARK: - 多台 Mac
// 一台登录、几台查看：可以读取另一台 Mac 的额度，也可以把这台的共享出去。

struct DeviceSettings: View {
    @ObservedObject private var settings = AppSettings.shared

    private var isRemote: Bool { settings.backendMode == "remote" }

    var body: some View {
        SettingsGroup(L("Quotas on this Mac", "这台 Mac 的额度"), note: isRemote
            ? L("This Mac only reads what the other one has already fetched. It never signs in or triggers a refresh there.", "这台 Mac 只读取另一台已经查到的额度，不会登录账号，也不会让那边刷新。") : nil) {
            SettingsRow(L("Quotas come from", "额度来自"), note: isRemote ? nil : L("Accounts signed in here.", "在这里登录的账号。")) {
                AppSegmented(segments: [.init(value: "local", title: L("This Mac", "这台 Mac")), .init(value: "remote", title: L("Another Mac", "另一台 Mac"))], selection: Binding(get: { settings.backendMode }, set: { mode in
                    settings.backendMode = mode
                    settings.saveSettings()
                    ProviderRefreshCoordinator.shared.refreshAllProviders()
                }))
            }
            if isRemote { RemoteMac() }
        }
        if !isRemote { ShareThisMac() }
    }
}

// MARK: - Remote

private struct RemoteMac: View {
    private enum Outcome: Equatable { case idle, testing, connected(String), failed(String) }

    @ObservedObject private var settings = AppSettings.shared
    @State private var host = ""
    @State private var port = ""
    @State private var token = ""
    @State private var savedToken = ""
    @State private var outcome = Outcome.idle

    private var portNumber: Int? { Int(port.trimmingCharacters(in: .whitespaces)).flatMap { (1...65_535).contains($0) ? $0 : nil } }
    private var canConnect: Bool { host.nilIfBlank != nil && portNumber != nil && outcome != .testing }

    var body: some View {
        Group {
            SettingsRow(L("Address", "地址"), note: L("The other Mac's Tailscale or local address.", "另一台 Mac 的 Tailscale 或局域网地址。")) {
                HStack(spacing: 6) {
                    AppField(prompt: "100.x.x.x", text: $host, width: 180, isMonospaced: true, onCommit: splitAddress)
                    Text(":").foregroundStyle(.secondary)
                    AppField(prompt: "4318", text: $port, width: 68, isMonospaced: true, isInvalid: port.nilIfBlank != nil && portNumber == nil)
                }
            }
            SettingsRow(L("Token", "令牌"), note: L("Shown on the other Mac, on this same page.", "在另一台 Mac 的同一个页面里可以看到。")) {
                AppField(prompt: "aiu-…", text: $token, width: 254, isMonospaced: true, isSecure: true)
            }
            SettingsBlock {
                HStack(spacing: AppSpace.s) {
                    status
                    Spacer()
                    Button { Task { await connect() } } label: { if outcome == .testing { ProgressView().controlSize(.small) } else { Text(L("Connect", "连接")) } }
                        .buttonStyle(AppButtonStyle(kind: .primary, isCompact: true)).disabled(!canConnect)
                }
            }
        }
        .onAppear(perform: load)
    }

    @ViewBuilder
    private var status: some View {
        switch outcome {
        case .idle: Text(L("Not checked yet", "还没有检查")).font(AppFont.body).foregroundStyle(.secondary)
        case .testing: Text(L("Connecting…", "正在连接…")).font(AppFont.body).foregroundStyle(.secondary)
        case .connected(let text): Label(text, systemImage: "checkmark.circle.fill").font(AppFont.body).foregroundStyle(AppSignal.good)
        case .failed(let text): Label(text, systemImage: "exclamationmark.triangle.fill").font(AppFont.body).foregroundStyle(AppSignal.short).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func load() {
        host = settings.remoteHost
        port = String(settings.remotePort)
        do {
            savedToken = try APIService.shared.remoteAccessToken() ?? ""
            token = savedToken
        } catch {
            outcome = .failed(error.localizedDescription)
        }
    }

    /// 可以直接粘贴 http://地址:端口。
    private func splitAddress() {
        let parsed = AppSettings.parseRemoteAddress(host)
        host = parsed.host
        if let pasted = parsed.port { port = String(pasted) }
    }

    private func connect() async {
        splitAddress()
        guard let number = portNumber else { return }
        settings.remoteHost = host
        settings.remotePort = number
        let entered = token.trimmingCharacters(in: .whitespacesAndNewlines)
        outcome = .testing
        do {
            if entered != savedToken {
                try APIService.shared.saveRemoteAccessToken(entered)
                savedToken = entered
            }
            settings.saveSettings()
            APIService.shared.updateBaseURL(settings.remoteBaseURL)
            _ = try await APIService.shared.checkHealth()
            let dashboard = try await APIService.shared.fetchDashboard()
            outcome = .connected(L("Connected, \(dashboard.providers.count) accounts", "已连接，\(dashboard.providers.count) 个账号"))
            // 首次连上时加入那台 Mac 共享的服务，否则只会显示这里原先勾选的；之后以这里的勾选为准。
            let coordinator = ProviderRefreshCoordinator.shared, known = Set(coordinator.providerCatalogIds())
            for id in Set(dashboard.providers.map(\.providerId)) where known.contains(id) { coordinator.ensureProviderSelected(id) }
            coordinator.refreshAllProviders()
        } catch {
            outcome = .failed(error.localizedDescription)
        }
    }
}

// MARK: - Share

private struct ShareThisMac: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var share = QuotaShareService.shared
    @State private var addresses: [QuotaShareService.ShareAddress] = []
    @State private var showsToken = false
    @State private var confirmsToken = false

    var body: some View {
        SettingsGroup(title: L("Sharing", "共享"), note: settings.shareQuotaEnabled ? L("Only Tailscale, the local network and this Mac can connect, and only with the token.", "只接受来自 Tailscale、局域网和本机的连接，并且要带令牌。") : nil) {
            SettingsToggle(L("Share this Mac's quotas", "共享这台 Mac 的额度"), note: state.text, noteTint: state.tint, isOn: $settings.shareQuotaEnabled)
            if settings.shareQuotaEnabled {
                if case .failed = share.status {
                    SettingsBlock { Button(L("Try Again", "重试")) { share.restartServer() }.buttonStyle(AppButtonStyle(isCompact: true)) }
                }
                if addresses.isEmpty {
                    SettingsRow(L("Address", "地址"), note: L("No network address found. Connect to Tailscale or a local network.", "没有找到可用地址，请先连上 Tailscale 或局域网。")) { EmptyView() }
                }
                ForEach(addresses) { address in
                    SettingsRow(address.kind == .tailscale ? "Tailscale" : L("Local network", "局域网")) {
                        HStack(spacing: 2) {
                            Text("\(address.ip):\(String(settings.shareQuotaPort))").font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                            AppCopyButton(value: "\(address.ip):\(String(settings.shareQuotaPort))", help: L("Copy address", "复制地址"))
                        }
                    }
                }
                SettingsRow(L("Token", "令牌")) {
                    HStack(spacing: 2) {
                        Text(showsToken ? share.hostToken : "••••••••••••").font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1).truncationMode(.middle).frame(maxWidth: 230, alignment: .trailing)
                        Button { showsToken.toggle() } label: { Image(systemName: showsToken ? "eye.slash" : "eye") }.buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true))
                            .help(showsToken ? L("Hide token", "隐藏令牌") : L("Show token", "显示令牌")).accessibilityLabel(showsToken ? L("Hide token", "隐藏令牌") : L("Show token", "显示令牌"))
                        AppCopyButton(value: share.hostToken, help: L("Copy token", "复制令牌"), isSecret: true)
                        Button { confirmsToken = true } label: { Image(systemName: "arrow.triangle.2.circlepath") }.buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true))
                            .help(L("New token…", "更换令牌…")).accessibilityLabel(L("New token", "更换令牌"))
                    }
                }
                SettingsRow(L("Port", "端口")) {
                    AppNumberField(value: Binding(get: { settings.shareQuotaPort }, set: { settings.shareQuotaPort = $0 }), range: 1_024...65_535, label: L("Port", "端口"))
                }
            }
        } accessory: { EmptyView() }
        .onAppear { addresses = QuotaShareService.shareAddresses() }
        .onChange(of: settings.shareQuotaEnabled) { addresses = QuotaShareService.shareAddresses() }
        .alert(L("Replace the token?", "更换令牌？"), isPresented: $confirmsToken) {
            Button(L("Replace", "更换"), role: .destructive) { share.regenerateToken(); showsToken = true }
            Button(L("Cancel", "取消"), role: .cancel) {}
        } message: {
            Text(L("Other Macs lose access until you enter the new one there.", "其他 Mac 要填入新令牌后才能继续查看。"))
        }
    }

    private var state: (text: String, tint: Color?) {
        guard settings.shareQuotaEnabled else { return (L("Read-only. Other Macs can't refresh or sign in here.", "只读。其他 Mac 不能在这里刷新或登录。"), nil) }
        switch share.status {
        case .off, .starting: return (L("Starting…", "正在启动…"), nil)
        case .running: return (L("Sharing", "正在共享"), AppSignal.good)
        case .failed(let message, let portInUse):
            return (portInUse ? L("Port \(String(settings.shareQuotaPort)) is in use. Choose another one.", "端口 \(String(settings.shareQuotaPort)) 已被占用，请换一个。") : L("Couldn't start: \(message)", "没有启动成功：\(message)"), AppSignal.short)
        }
    }
}
