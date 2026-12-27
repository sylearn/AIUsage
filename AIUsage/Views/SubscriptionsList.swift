import QuotaBackend
import SwiftUI

// MARK: - Groups

struct AccountGroupList: View {
    let groups: [AccountGroupSnapshot]
    let layout: AccountLayout
    let collapsed: Set<String>
    let selection: Set<String>
    let canReorder: Bool
    let actions: AccountActions
    let select: (String) -> Void
    let toggleCollapsed: (String) -> Void
    let connect: (String) -> Void
    @State private var width: CGFloat = 800

    /// 列宽不够放两条余量条时只留最紧的一条。
    private var windowLimit: Int { width < 600 ? 1 : 2 }

    var body: some View {
        NodeReorderList(items: groups, spacing: layout == .list ? 0 : 18, isEnabled: canReorder,
                        onReorder: { ids, _ in AccountsModel.shared.reorderGroups(ids) }) { group, handle in
            VStack(alignment: .leading, spacing: 0) {
                AccountGroupHeader(group: group, isCollapsed: collapsed.contains(group.id), handle: handle,
                                   toggle: { toggleCollapsed(group.id) }, connect: { connect(group.id) })
                if !collapsed.contains(group.id) { accounts(group) }
            }
            .padding(.bottom, layout == .list ? 6 : 0)
            .overlay(alignment: .bottom) {
                if layout == .list, group.id != groups.last?.id { Divider().padding(.horizontal, 8) }
            }
            .padding(.top, layout == .list ? 4 : 0)
        }
        .padding(layout == .list ? 8 : 0)
        .modifier(OptionalPanel(isOn: layout == .list))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    /// 同一个应用里的卡片一样高；都只有一条余量条时用矮一点的。
    private func cardHeight(_ group: AccountGroupSnapshot) -> CGFloat {
        group.accounts.contains { $0.windows.filter { $0.pace != nil }.count > 1 || $0.health.needsAction } ? 138 : 104
    }

    @ViewBuilder
    private func accounts(_ group: AccountGroupSnapshot) -> some View {
        if group.accounts.isEmpty {
            HStack(spacing: AppSpace.m) {
                Text(L("No account connected", "还没有连接账号")).foregroundStyle(.secondary)
                Button(L("Connect", "连接")) { connect(group.id) }.buttonStyle(AppButtonStyle(isCompact: true))
            }
            .font(AppFont.body).padding(.leading, 34).frame(height: 44)
        } else if layout == .cards {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: AppSpace.m, alignment: .top)], spacing: AppSpace.m) {
                ForEach(group.accounts) { account in
                    AccountCard(account: account, isSelected: selection.contains(account.id), height: cardHeight(group), actions: actions)
                        .equatable()
                        .contentShape(Rectangle())
                        .onTapGesture { select(account.id) }
                        .contextMenu { AccountMenu(account: account, actions: actions) }
                        .id(account.id)
                }
            }
            .padding(.top, 4)
        } else {
            NodeReorderList(items: group.accounts, spacing: 0, isEnabled: canReorder,
                            onReorder: { ids, _ in AccountsModel.shared.reorderAccounts(ids) }) { account, handle in
                AccountRow(account: account, isSelected: selection.contains(account.id), windowLimit: windowLimit,
                           handle: handle, actions: actions)
                    .equatable()
                    .contentShape(Rectangle())
                    .onTapGesture { select(account.id) }
                    .contextMenu { AccountMenu(account: account, actions: actions) }
                    .id(account.id)
            }
        }
    }
}

private struct OptionalPanel: ViewModifier {
    let isOn: Bool
    func body(content: Content) -> some View { if isOn { content.appPanel() } else { content } }
}

private struct AccountGroupHeader: View {
    let group: AccountGroupSnapshot
    let isCollapsed: Bool
    let handle: NodeDragHandle
    let toggle: () -> Void
    let connect: () -> Void
    private let appState = AppState.shared
    @State private var hovered = false

    var body: some View {
        HStack(spacing: AppSpace.s) {
            Button(action: toggle) {
                HStack(spacing: AppSpace.s) {
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isCollapsed ? -90 : 0)).frame(width: 14)
                    ProviderIconView(group.providerId, size: 18)
                    Text(group.title).font(AppFont.bodyStrong).lineLimit(1)
                    Text("\(group.accounts.count)").font(AppFont.number(12, weight: .medium)).foregroundStyle(.tertiary)
                    if isCollapsed { collapsedSummary }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(group.title).accessibilityValue(isCollapsed ? L("Collapsed", "已收起") : L("Expanded", "已展开"))
            if let restriction = group.restriction { AppTag(text: restriction, tint: AppSignal.fast) }
            if !group.isScanning { AppTag(text: L("Paused", "已暂停"), tint: AppSignal.fast) }
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                handle
                Button(action: connect) { Image(systemName: "plus") }
                    .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true))
                    .help(L("Connect another account", "再连接一个账号")).accessibilityLabel(L("Connect account", "连接账号"))
                AppMoreMenu(isCompact: true) {
                    Button(L("Refresh \(group.title)", "刷新 \(group.title)"), systemImage: "arrow.clockwise") {
                        appState.refreshProvider(group.providerId)
                    }
                    Button(group.isScanning ? L("Pause Scanning", "暂停扫描") : L("Resume Scanning", "恢复扫描"),
                           systemImage: group.isScanning ? "pause.circle" : "play.circle") {
                        appState.setProviderScanningEnabled(group.providerId, isEnabled: !group.isScanning)
                    }
                }
            }
            .opacity(hovered ? 1 : 0)
        }
        .padding(.horizontal, 8).frame(height: 36)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }

    @ViewBuilder
    private var collapsedSummary: some View {
        let totals = AccountTotals([group])
        if totals.action > 0 { Text(L("\(totals.action) to fix", "\(totals.action) 个要处理")).font(AppFont.note).foregroundStyle(AppSignal.short) }
        if totals.concern > 0 { Text(L("\(totals.concern) fast", "\(totals.concern) 个偏快")).font(AppFont.note).foregroundStyle(AppSignal.fast) }
    }
}

// MARK: - Row

struct AccountRow: View, Equatable {
    let account: AccountSnapshot
    let isSelected: Bool
    let windowLimit: Int
    let handle: NodeDragHandle
    let actions: AccountActions
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.account == b.account && a.isSelected == b.isSelected && a.windowLimit == b.windowLimit && a.handle.isEnabled == b.handle.isEnabled
    }

    var body: some View {
        HStack(spacing: AppSpace.l) {
            HStack(spacing: AppSpace.s) {
                handle.opacity(hovered || isSelected ? 1 : 0)
                AccountName(account: account)
            }
            .frame(minWidth: 130, maxWidth: windowLimit == 1 ? 200 : 236, alignment: .leading)
            AccountRowDetail(account: account, windowLimit: windowLimit)
            // 没有按钮的行也占住这一列，上下行的余量条才能对齐。
            ZStack(alignment: .trailing) { Color.clear; AccountTrailing(account: account, actions: actions) }.frame(width: 84)
        }
        .padding(.leading, 8).padding(.trailing, 12).frame(height: 54)
        .background(background, in: RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous))
        .onHover { hovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var background: Color {
        if isSelected { return AppSurface.selection(scheme) }
        return Color.primary.opacity(hovered ? 0.035 : 0)
    }
}

struct AccountName: View {
    let account: AccountSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(account.name).font(AppFont.bodyStrong).lineLimit(1).truncationMode(.middle).help(account.name)
                if account.isPinned {
                    Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(.tertiary)
                        .help(L("Shown in the menu bar", "已固定到菜单栏"))
                }
            }
            if let line = subtitle { Text(line).font(AppFont.note).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
        }
    }

    private var subtitle: String? { [account.plan, account.detail].compactMap { $0 }.joined(separator: " · ").nilIfBlank }
}

/// 行中间：余量条，或者出了什么问题。
private struct AccountRowDetail: View {
    let account: AccountSnapshot
    let windowLimit: Int
    /// 窗口很宽时不再拉长，数字和条才不会离得太远。
    private static let maxColumn: CGFloat = 340

    var body: some View {
        switch account.health {
        case .loading:
            Text(L("Fetching usage…", "正在获取用量…")).font(AppFont.note).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        case .signIn, .failed:
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 13))
                Text(AccountProblemText.line(account)).font(AppFont.body).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(account.health == .signIn ? AppSignal.short : AppSignal.fast)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(AccountProblemText.line(account))
        case .ok, .fast, .short:
            let windows = account.visibleWindows(limit: windowLimit)
            if windows.isEmpty {
                Text(account.value ?? L("Connected", "已连接")).font(AppFont.number(14)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(windows) { AccountWindowLine(window: $0).frame(maxWidth: Self.maxColumn) }
                if windows.count < windowLimit { Color.clear.frame(maxWidth: Self.maxColumn, maxHeight: 1) }
                Spacer(minLength: 0)
            }
        }
    }
}

struct AccountWindowLine: View {
    let window: AccountSnapshot.Window

    var body: some View {
        if let pace = window.pace {
            VStack(spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(PaceText.percent(pace)).font(AppFont.number()).foregroundStyle(pace.level.textColor).fixedSize()
                    Text(window.label).font(AppFont.note).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if let left = PaceText.untilReset(pace) {
                        Text(left).font(AppFont.note).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
                    }
                }
                PaceMeter(pace: pace)
            }
            .frame(maxWidth: .infinity)
            .help([PaceText.verdict(pace), PaceText.resetClock(pace), PaceText.comparison(pace)].compactMap { $0 }.joined(separator: "\n"))
        }
    }
}

/// 行尾：在用、切换、重新登录或重试，只出现一个。
struct AccountTrailing: View {
    let account: AccountSnapshot
    let actions: AccountActions
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if account.isRefreshing {
            ProgressView().controlSize(.small).accessibilityLabel(L("Refreshing", "正在刷新"))
        } else if account.health == .signIn {
            Button(L("Sign In", "登录")) { actions.signIn(account.providerId) }.buttonStyle(AppButtonStyle(isCompact: true))
        } else if account.health == .failed {
            Button(L("Retry", "重试")) { actions.refresh(account.id) }.buttonStyle(AppButtonStyle(isCompact: true))
        } else if account.isActive {
            HStack(spacing: 6) {
                Circle().fill(AppAccent.control(scheme)).frame(width: 7, height: 7)
                Text(L("In use", "使用中")).font(.system(size: 12, weight: .semibold)).foregroundStyle(AppAccent.control(scheme))
            }
            .fixedSize()
        } else if account.canSwitch {
            Button(L("Switch", "切换")) { actions.activate(account.id) }.buttonStyle(AppButtonStyle(isCompact: true))
        } else if account.isViewOnly {
            Text(L("View only", "仅查看")).font(AppFont.note).foregroundStyle(.tertiary).help(ProviderActivationManager.remoteViewOnlyLabel)
        }
    }
}

enum AccountProblemText {
    static func line(_ account: AccountSnapshot) -> String {
        let reason = account.problem ?? L("Refresh failed", "刷新失败")
        guard let percent = account.lastKnownPercent else { return reason }
        let when = account.updatedAt.map { formatRelativeRefreshTime($0, language: AppSettings.shared.language) }
        return reason + (when.map { L(" · last seen at \(percent)%, \($0)", "，\($0)还剩 \(percent)%") } ?? L(" · last seen at \(percent)%", "，上次还剩 \(percent)%"))
    }
}

// MARK: - Card

struct AccountCard: View, Equatable {
    let account: AccountSnapshot
    let isSelected: Bool
    let height: CGFloat
    let actions: AccountActions
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.account == b.account && a.isSelected == b.isSelected && a.height == b.height
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: AppSpace.s) {
                AccountName(account: account)
                Spacer(minLength: 0)
                AccountTrailing(account: account, actions: actions).frame(height: 26)
            }
            Spacer(minLength: 10)
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
        .appPanel()
        .overlay {
            RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous)
                .strokeBorder(isSelected ? AppAccent.control(scheme) : Color.primary.opacity(hovered ? 0.12 : 0), lineWidth: isSelected ? 1.5 : 1)
        }
        .onHover { hovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var content: some View {
        switch account.health {
        case .loading:
            Text(L("Fetching usage…", "正在获取用量…")).font(AppFont.note).foregroundStyle(.secondary)
        case .signIn, .failed:
            Text(AccountProblemText.line(account)).font(AppFont.note).lineLimit(3)
                .foregroundStyle(account.health == .signIn ? AppSignal.short : AppSignal.fast)
        case .ok, .fast, .short:
            let windows = account.visibleWindows(limit: 2)
            if windows.isEmpty {
                Text(account.value ?? L("Connected", "已连接")).font(AppFont.number(22)).lineLimit(1).minimumScaleFactor(0.7)
            } else {
                VStack(spacing: 10) { ForEach(windows) { AccountWindowLine(window: $0) } }
            }
        }
    }
}

// MARK: - Menu

struct AccountMenu: View {
    let account: AccountSnapshot
    let actions: AccountActions
    @ObservedObject private var gateway = CLIProxyGatewayManager.shared

    var body: some View {
        if account.canSwitch {
            Button(L("Switch to This Account", "切换到这个账号"), systemImage: "bolt") { actions.activate(account.id) }
            Divider()
        }
        Button(L("Refresh", "刷新"), systemImage: "arrow.clockwise") { actions.refresh(account.id) }
        Button(account.isPinned ? L("Unpin from Menu Bar", "从菜单栏取消固定") : L("Pin to Menu Bar", "固定到菜单栏"),
               systemImage: account.isPinned ? "pin.slash" : "pin") { actions.togglePin(account.id) }
        Button(L("Edit Note…", "编辑备注…"), systemImage: "square.and.pencil") { actions.editNote(account.id) }
        Button(L("Copy Account", "复制账号"), systemImage: "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(account.detail ?? account.name, forType: .string)
        }
        AccountGatewayButton(accountID: account.id, gateway: gateway)
        Divider()
        Button(SubscriptionAccountActionCopy.hideTitle, systemImage: "eye.slash") { actions.hide(account.id) }
        Button(SubscriptionAccountActionCopy.deleteTitle, systemImage: "trash", role: .destructive) { actions.delete(account.id) }
    }
}

/// 同步到 CPA：只有保存了凭据、CPA 也支持的账号才显示。
struct AccountGatewayButton: View {
    let accountID: String
    @ObservedObject var gateway: CLIProxyGatewayManager

    var body: some View {
        if let candidate {
            if gateway.runtime.state.isRunning, case .compatible = candidate.compatibility {
                Button(gateway.isSynced(candidate) ? L("Sync to CPA Again", "重新同步到 CPA") : L("Sync to CPA", "同步到 CPA"),
                       systemImage: "arrow.triangle.2.circlepath") { Task { await gateway.syncAccount(candidate) } }
            } else {
                Button(L("Open CPA Accounts", "打开 CPA 账号"), systemImage: "person.2") {
                    CLIProxyGatewayNavigation.shared.showAccounts()
                    AppState.shared.presentMainWindow(section: .subscriptionGateway)
                }
            }
        }
    }

    private var candidate: CLIProxyAccountSyncCandidate? {
        guard let entry = AccountsModel.shared.entries[accountID], let credential = entry.storedAccount?.credentialId else { return nil }
        return gateway.syncCandidate(providerId: entry.providerId, label: entry.accountPrimaryLabel, credentialId: credential)
    }
}
