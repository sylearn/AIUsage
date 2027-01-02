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
        if let agent { return AgentPresence.has(agent) }
        return self != .harness || FileManager.default.fileExists(atPath: HarnessHome.path)
    }
}

enum MenuBarPage: Hashable {
    case overview, tool(MenuBarClient), privacy
}

struct MenuBarView: View {
    static let width: CGFloat = 372
    private let sizer: MenuBarPanelSizer
    @ObservedObject private var settings = AppSettings.shared
    @State private var client: MenuBarClient?
    /// 新页从哪边进来：往右边的客户端切换时从右侧，往左或回到总览时从左侧。
    @State private var movesForward = true
    @State private var toast: MenuBarToast?

    init(client: MenuBarClient? = nil, sizer: MenuBarPanelSizer? = nil) {
        _client = State(initialValue: client)
        self.sizer = sizer ?? MenuBarPanelSizer()
    }

    private struct Shown: Equatable {
        let page: MenuBarPage
        let chrome: CGFloat
    }

    private var clients: [MenuBarClient] {
        MenuBarClient.allCases.filter { client in
            !settings.hiddenSidebarSections.contains(client.section.rawValue)
                && client.isPresent
        }
    }

    var body: some View {
        let clients = clients
        let page: MenuBarPage = settings.privacyMode ? .privacy : client.flatMap { clients.contains($0) ? .tool($0) : nil } ?? .overview
        let showsBar = page != .privacy && !clients.isEmpty
        let chrome = MenuBarFooter.height + (showsBar ? MenuBarClientBar.height(clients.count) : 0)
        VStack(spacing: 0) {
            if showsBar {
                MenuBarClientBar(clients: clients, selection: client) { select($0, among: clients) }.transition(.opacity)
            }
            pages(page)
                .frame(height: max(160, sizer.limit - chrome), alignment: .top)
                .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                .clipped()
            MenuBarFooter(openMain: { openMain(.dashboard) }, openSettings: { openMain(.settings) }) {
                withAnimation(PanelMotion.resize) { client = nil; settings.privacyMode.toggle() }
            }
        }
        .frame(width: Self.width)
        .modifier(MenuBarPanelFill(sizer: sizer))
        .overlay(alignment: .bottom) { if let toast { MenuBarToastView(toast: toast).padding(.bottom, 52) } }
        .animation(.spring(response: 0.3, dampingFraction: 0.86), value: toast)
        .environment(\.quotaShowsUsed, settings.quotaIndicatorMetric == .used)
        .background(VisualEffectBlur())
        .onExitCommand { if client == nil { (NSApp.delegate as? AppDelegate)?.closePopover() } else { select(nil, among: clients) } }
        .onChange(of: Shown(page: page, chrome: chrome), initial: true) { sizer.show(page, chrome: chrome) }
    }

    @ViewBuilder
    private func pages(_ page: MenuBarPage) -> some View {
        ZStack(alignment: .top) {
            MenuBarKeyCatcher(isActive: page != .overview, step: step)
            if page == .privacy {
                FittingScrollView { PrivateQuotaList() }.padding(.top, 8)
                    .modifier(MenuBarMeasuredPage(page: page, sizer: sizer)).transition(.menuBarPage(forward: true))
            } else {
                VStack(spacing: 0) {
                    MenuBarRestartNotices()
                    MenuBarAccountsSection(isCurrent: page == .overview, toast: $toast, openMain: openMain, openAccount: { id in
                        AccountsModel.shared.revealID = id
                        openMain(.providerAccounts)
                    }, step: step)
                    MenuBarCostSection { openMain(.costTracking) }
                    MenuBarRecentSessionsSection { openMain(.sessions) }
                }
                .modifier(MenuBarMeasuredPage(page: MenuBarPage.overview, sizer: sizer))
                .modifier(MenuBarKeptPage(isCurrent: page == .overview))
                if case .tool(let client) = page {
                    VStack(spacing: 0) {
                        MenuBarRestartNotices(client: client)
                        MenuBarClientPanel(client: client) { select(nil, among: clients) } report: { show($0) }
                    }
                        .modifier(MenuBarMeasuredPage(page: page, sizer: sizer))
                        .id(client)
                        .transition(.menuBarPage(forward: movesForward))
                }
            }
        }
    }

    /// 左右方向键：总览排在第一个客户端左边。
    private func step(_ direction: MoveCommandDirection) {
        guard direction == .left || direction == .right else { return }
        let clients = clients, now = client.flatMap(clients.firstIndex) ?? -1
        let next = now + (direction == .right ? 1 : -1)
        guard (-1..<clients.count).contains(next) else { return }
        select(next < 0 ? nil : clients[next], among: clients)
    }

    private func select(_ next: MenuBarClient?, among clients: [MenuBarClient]) {
        guard next != client else { return }
        let from = client.flatMap(clients.firstIndex) ?? -1, to = next.flatMap(clients.firstIndex) ?? -1
        movesForward = to > from
        withAnimation(PanelMotion.resize) { client = next }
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

/// 客户端的面板里没有能接键盘的东西，点开之后 Esc 和方向键会没人理，由它接着。
private struct MenuBarKeyCatcher: View {
    let isActive: Bool
    let step: (MoveCommandDirection) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Color.clear.frame(height: 1)
            .focusable(isActive).focusEffectDisabled().focused($focused)
            .onMoveCommand(perform: step)
            .onChange(of: isActive) { focused = isActive }
            .accessibilityHidden(true)
    }
}

// MARK: - Client bar

/// 顶部一排客户端：各自正在用谁。点开当场换，再点一次回到总览。
private struct MenuBarClientBar: View {
    let clients: [MenuBarClient]
    let selection: MenuBarClient?
    let select: (MenuBarClient?) -> Void
    @ObservedObject private var proxyVM = ProxyViewModel.shared
    @ObservedObject private var openCode = OpenCodeNodeStore.shared
    @ObservedObject private var globalCodex = GlobalProxyManager.codex
    @ObservedObject private var globalClaude = GlobalProxyManager.claude
    @ObservedObject private var globalOpenCode = GlobalProxyManager.opencode
    @ObservedObject private var accounts = AccountsModel.shared
    @ObservedObject private var catalog = AgentNodeCatalog.shared
    @ObservedObject private var globalHarness = GlobalProxyManager.harness
    @ObservedObject private var globalPi = GlobalProxyManager.pi
    @ObservedObject private var globalOpenClaw = GlobalProxyManager.openclaw
    @ObservedObject private var globalHermes = GlobalProxyManager.hermes
    @Environment(\.colorScheme) private var scheme

    /// 高度写死，面板才能一次算准。客户端多时名字用小一号的字。
    static func height(_ count: Int) -> CGFloat { tabHeight(count) + 22 }
    private static func tabHeight(_ count: Int) -> CGFloat { isDense(count) ? 48 : 51 }
    private static func isDense(_ count: Int) -> Bool { count > 5 }

    var body: some View {
        let spacing: CGFloat = Self.isDense(clients.count) ? 0 : 2
        HStack(spacing: spacing) {
            ForEach(Array(clients.enumerated()), id: \.element) { index, client in
                let route = route(client), isSelected = selection == client
                MenuBarClientTab(client: client, routeName: route.name, isShort: route.isShort, isSelected: isSelected,
                                 isDense: Self.isDense(clients.count), index: index) { select(isSelected ? nil : client) }
            }
        }
        .frame(height: Self.tabHeight(clients.count))
        .background { selectionMark(spacing: spacing) }
        .padding(3)
        .background(Color.primary.opacity(scheme == .dark ? 0.06 : 0.055), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 6)
        .onAppear { catalog.refresh() }
    }

    /// 选中块只有一个，换客户端时滑过去；从总览点进来时就地出现。
    private func selectionMark(spacing: CGFloat) -> some View {
        GeometryReader { bar in
            if let index = selection.flatMap(clients.firstIndex) {
                let step = (bar.size.width + spacing) / CGFloat(clients.count)
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(scheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.9))
                    .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.1), radius: 1.5, y: 1)
                    .frame(width: step - spacing)
                    .offset(x: step * CGFloat(index))
                    .animation(PanelMotion.slide, value: index)
                    .transition(.opacity.animation(.easeOut(duration: 0.14)))
            }
        }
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
        case .harness, .pi, .openclaw, .hermes:
            guard let track = client.track else { return (nil, false) }
            let current = AgentRouter.current(track)
            return (current.name ?? current.model, false)
        }
    }
}

private struct MenuBarClientTab: View {
    let client: MenuBarClient
    let routeName: String?
    let isShort: Bool
    let isSelected: Bool
    let isDense: Bool
    let index: Int
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                ProviderIconView(client.icon, size: 18).opacity(routeName == nil ? 0.55 : 1)
                // 客户端多时每格放不下账号名，改写客户端的名字；用的是谁在悬停提示里，点开也能看到。
                Text(isDense ? client.title : routeName ?? client.title)
                    .font(.system(size: isDense ? 9.5 : 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    .minimumScaleFactor(isDense ? 0.85 : 1)
                    .foregroundStyle(isShort ? AppSignal.short : routeName == nil ? .secondary : .primary)
            }
            .padding(.horizontal, isDense ? 0 : 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuBarTabStyle(isHovered: hovered && !isSelected))
        .onHover { hovered = $0 }
        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
        .help("\(client.title) · \(routeName ?? L("not managed by AIUsage", "没有由 AIUsage 接管"))  ⌘\(index + 1)")
        .accessibilityLabel(client.title).accessibilityValue(routeName ?? L("Off", "未启用"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct MenuBarTabStyle: ButtonStyle {
    let isHovered: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !PanelMotion.isReduced ? 0.94 : 1)
            .background(Color.primary.opacity(configuration.isPressed ? 0.08 : isHovered ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

// MARK: - Footer

private struct MenuBarFooter: View {
    static let height: CGFloat = 42
    let openMain: () -> Void
    let openSettings: () -> Void
    let togglePrivacy: () -> Void
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var refresh = ProviderRefreshCoordinator.shared

    var body: some View {
        HStack(spacing: 2) {
            Group {
                Button { refresh.refreshAllProviders() } label: {
                    // 宽度固定，图标换成转圈时旁边的按钮不挪位。
                    Group { if refresh.isAnyRefreshInProgress { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") } }
                        .frame(width: 14)
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(refresh.isAnyRefreshInProgress)
                .help(refreshHelp).accessibilityLabel(L("Refresh all", "全部刷新"))
                Button(action: togglePrivacy) { Image(systemName: settings.privacyMode ? "eye.slash.fill" : "eye") }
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
        .padding(.horizontal, 8).frame(height: Self.height)
        .contentShape(Rectangle())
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
