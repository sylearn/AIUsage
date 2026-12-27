import AgentTools
import QuotaBackend
import SwiftUI

// MARK: - Menu Bar Panel
// 菜单栏弹出面板。根视图只管开合，不订阅刷新和请求日志；各区块自己订阅需要的数据，
// 这样来一条请求日志不会让整个面板重算。宿主是 transient NSPopover，不要在里面再弹系统 popover。

nonisolated enum MenuBarClient: String, CaseIterable, Identifiable, Sendable {
    case codex, claude, opencode, harness, pi, openclaw, hermes
    var id: String { rawValue }
    var title: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude"
        case .opencode: "OpenCode"
        case .harness: "Harness"
        case .pi, .openclaw, .hermes: agent?.displayName ?? rawValue
        }
    }
    var icon: String { self == .harness ? "dsh" : rawValue }
    var section: AppSection {
        switch self {
        case .codex: .codexProxyManagement
        case .claude: .proxyManagement
        case .opencode: .opencodeManagement
        case .harness: .harnessManagement
        case .pi: .piManagement
        case .openclaw: .openClawManagement
        case .hermes: .hermesManagement
        }
    }
    /// Pi、OpenClaw、Hermes 共用一套面板和配置读写。
    var agent: AgentClient? { AgentClient(rawValue: rawValue) }

    /// 本机有没有它的数据。前三个一直列出。
    var isPresent: Bool {
        if let agent { return agent.isInstalled() }
        return self != .harness || FileManager.default.fileExists(atPath: HarnessHome.path)
    }
}

struct MenuBarView: View {
    static let width: CGFloat = 372
    @ObservedObject private var settings = AppSettings.shared
    @State var client: MenuBarClient?
    @State private var toast: MenuBarToast?

    private var clients: [MenuBarClient] {
        MenuBarClient.allCases.filter { client in
            !settings.hiddenSidebarSections.contains(client.section.rawValue)
                && client.isPresent
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if settings.privacyMode {
                PrivateQuotaList().padding(.top, 8)
            } else {
                if !clients.isEmpty { MenuBarClientBar(clients: clients, selection: $client) }
                if let client, clients.contains(client) {
                    MenuBarClientPanel(client: client) { withAnimation(.easeOut(duration: 0.15)) { self.client = nil } } report: { show($0) }
                } else {
                    MenuBarAccountsSection(toast: $toast, openMain: openMain, openAccount: { id in
                        AccountsModel.shared.revealID = id
                        openMain(.providerAccounts)
                    })
                    MenuBarCostSection { openMain(.costTracking) }
                    MenuBarRecentSessionsSection { openMain(.sessions) }
                }
            }
            MenuBarFooter(openMain: { openMain(.dashboard) }, openSettings: { openMain(.settings) }) { client = nil }
        }
        .frame(width: Self.width)
        .overlay(alignment: .bottom) { if let toast { MenuBarToastView(toast: toast).padding(.bottom, 52) } }
        .animation(.spring(response: 0.3, dampingFraction: 0.86), value: toast)
        .environment(\.quotaShowsUsed, settings.quotaIndicatorMetric == .used)
        .background(VisualEffectBlur())
        .onExitCommand { if client == nil { (NSApp.delegate as? AppDelegate)?.closePopover() } else { client = nil } }
    }

    private func show(_ failure: String) {
        let next = MenuBarToast(message: failure, isError: true, undoID: nil)
        toast = next
        Task {
            try? await Task.sleep(for: .seconds(6))
            if toast == next { toast = nil }
        }
    }

    private func openMain(_ section: AppSection) {
        if let delegate = NSApp.delegate as? AppDelegate {
            delegate.revealMainWindow(section: section)
        } else {
            AppState.shared.presentMainWindow(section: section)
        }
    }
}

/// 高度跟着内容走，超过上限才滚动。
struct FittingScrollView<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollView {
            content().onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(max(height, 1), maxHeight))
    }
}

// MARK: - Client bar

/// 顶部一排客户端：各自正在用谁。点开当场换。
private struct MenuBarClientBar: View {
    let clients: [MenuBarClient]
    @Binding var selection: MenuBarClient?
    @ObservedObject private var proxyVM = ProxyViewModel.shared
    @ObservedObject private var openCode = OpenCodeNodeStore.shared
    @ObservedObject private var globalCodex = GlobalProxyManager.codex
    @ObservedObject private var globalClaude = GlobalProxyManager.claude
    @ObservedObject private var globalOpenCode = GlobalProxyManager.opencode
    @ObservedObject private var accounts = AccountsModel.shared
    @State private var harness = HarnessRoute()
    @State private var agents: [MenuBarClient: AgentRoute] = [:]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: clients.count > 5 ? 0 : 2) {
            ForEach(Array(clients.enumerated()), id: \.element) { index, client in button(client, index: index) }
        }
        .padding(3)
        .background(Color.primary.opacity(scheme == .dark ? 0.06 : 0.055), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 6)
        .onAppear(perform: loadRoutes)
        .onChange(of: selection) { loadRoutes() }
    }

    private func loadRoutes() {
        harness = HarnessRoute.current()
        agents = clients.reduce(into: [:]) { routes, client in if let agent = client.agent { routes[client] = AgentRoute.current(agent) } }
    }

    private func button(_ client: MenuBarClient, index: Int) -> some View {
        let route = route(client), selected = selection == client
        return Button { withAnimation(.easeOut(duration: 0.15)) { selection = selected ? nil : client } } label: {
            VStack(spacing: 3) {
                ProviderIconView(client.icon, size: 18).opacity(route.name == nil ? 0.55 : 1)
                // 客户端多时每格放不下账号名，改写客户端的名字；用的是谁在悬停提示里，点开也能看到。
                Text(clients.count > 5 ? client.title : route.name ?? client.title)
                    .font(.system(size: clients.count > 5 ? 9.5 : 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    .minimumScaleFactor(clients.count > 5 ? 0.85 : 1)
                    .foregroundStyle(route.isShort ? AppSignal.short : route.name == nil ? .secondary : .primary)
            }
            .frame(maxWidth: .infinity).padding(.horizontal, clients.count > 5 ? 0 : 4).padding(.top, 8).padding(.bottom, 7)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(scheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.9))
                        .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.1), radius: 1.5, y: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
        .help("\(client.title) · \(route.name ?? L("not managed by AIUsage", "没有由 AIUsage 接管"))  ⌘\(index + 1)")
        .accessibilityLabel(client.title).accessibilityValue(route.name ?? L("Off", "未启用"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func route(_ client: MenuBarClient) -> (name: String?, isShort: Bool) {
        switch client {
        case .codex:
            if globalCodex.isEnabled { return (globalCodex.node(for: globalCodex.activeNodeId)?.name ?? L("Global", "全局代理"), false) }
            if let id = proxyVM.activatedId(isCodex: true) { return (proxyVM.configurations.first { $0.id == id }?.name, false) }
            let active = accounts.groups.first { $0.providerId == "codex" }?.accounts.first(where: \.isActive)
            return (active?.name, active?.health == .short)
        case .claude:
            if globalClaude.isEnabled { return (globalClaude.node(for: globalClaude.activeNodeId)?.name ?? L("Gateway", "网关"), false) }
            return (nil, false)
        case .opencode:
            if globalOpenCode.isEnabled { return (globalOpenCode.node(for: globalOpenCode.activeNodeId)?.name ?? L("Global", "全局代理"), false) }
            return (openCode.activeNode?.displayName, false)
        case .harness:
            return (harness.name, false)
        case .pi, .openclaw, .hermes:
            return (agents[client]?.name ?? agents[client]?.model, false)
        }
    }
}

// MARK: - Footer

private struct MenuBarFooter: View {
    let openMain: () -> Void
    let openSettings: () -> Void
    let resetPanel: () -> Void
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var refresh = ProviderRefreshCoordinator.shared

    var body: some View {
        HStack(spacing: 2) {
            Group {
                Button { refresh.refreshAllProviders() } label: {
                    if refresh.isAnyRefreshInProgress { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(refresh.isAnyRefreshInProgress)
                .help(refreshHelp).accessibilityLabel(L("Refresh all", "全部刷新"))
                Button { resetPanel(); settings.privacyMode.toggle() } label: { Image(systemName: settings.privacyMode ? "eye.slash.fill" : "eye") }
                    .help(settings.privacyMode ? L("Exit privacy mode", "退出隐私模式") : L("Privacy mode", "隐私模式"))
                    .accessibilityLabel(L("Privacy mode", "隐私模式"))
                Button(action: openSettings) { Image(systemName: "gearshape") }
                    .keyboardShortcut(",", modifiers: .command)
                    .help(L("Settings", "设置", key: "nav.settings") + "  ⌘,").accessibilityLabel(L("Settings", "设置", key: "nav.settings"))
                Button { NSApplication.shared.terminate(nil) } label: { Image(systemName: "power") }
                    .keyboardShortcut("q", modifiers: .command)
                    .help(L("Quit AIUsage", "退出 AIUsage") + "  ⌘Q").accessibilityLabel(L("Quit AIUsage", "退出 AIUsage"))
            }
            .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true))
            Spacer(minLength: 8)
            Button(L("Open AIUsage", "打开 AIUsage"), action: openMain)
                .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true))
                .keyboardShortcut("o", modifiers: .command)
                .help(L("Open the main window", "打开主窗口") + "  ⌘O")
        }
        .padding(.horizontal, 8).frame(height: 42)
        .overlay(alignment: .top) { Divider() }
    }

    private var refreshHelp: String {
        let last = refresh.lastRefreshTime.map { formatRelativeRefreshTime($0, language: settings.language) }
        return [L("Refresh all", "全部刷新") + "  ⌘R", last.map { L("Last refresh: \($0)", "上次刷新：\($0)") }].compactMap { $0 }.joined(separator: "\n")
    }
}

// MARK: - Toast

struct MenuBarToast: Equatable {
    let id = UUID()
    let message: String
    let isError: Bool
    /// 切换后可以撤销到的账号。
    var undoID: String?
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

private struct MenuBarToastView: View {
    let toast: MenuBarToast
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(toast.isError ? AppSignal.short : AppSignal.good)
            Text(toast.message).font(AppFont.note).lineLimit(toast.isError ? 4 : 2).fixedSize(horizontal: false, vertical: true)
            if let undo = toast.undoID {
                Button(L("Undo", "撤销")) { NotificationCenter.default.post(name: .menuBarUndoSwitch, object: undo) }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(AppAccent.control(scheme))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(AppSurface.floatingPanel(scheme), in: RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous).strokeBorder(AppStroke.card(scheme)))
        .shadow(color: .black.opacity(0.2), radius: 10, y: 3)
        .padding(.horizontal, 14)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

extension Notification.Name {
    static let menuBarUndoSwitch = Notification.Name("menuBarUndoSwitch")
}
