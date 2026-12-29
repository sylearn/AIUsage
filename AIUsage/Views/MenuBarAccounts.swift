import QuotaBackend
import SwiftUI

// MARK: - Accounts

/// 账号区：先说现在能不能继续用，再列账号。固定到菜单栏的放在最上面，可以拖动排序。
struct MenuBarAccountsSection: View {
    /// 打开某个客户端时总览还在后面留着，这时不接键盘。
    var isCurrent = true
    @Binding var toast: MenuBarToast?
    let openMain: (AppSection) -> Void
    let openAccount: (String) -> Void
    /// 左右方向键换到别的客户端。
    var step: (MoveCommandDirection) -> Void = { _ in }
    @ObservedObject private var model = AccountsModel.shared
    @ObservedObject private var settings = AppSettings.shared
    /// 收起了哪些分组。直接写 AppStorage 不带动画，账号会瞬间消失、下面的内容跳上来，所以界面用自己的一份，改完再存。
    @State private var collapsed = Self.savedCollapsed
    @State private var expandedID: String?
    @State private var highlightID: String?
    @FocusState private var focused: Bool

    private static let collapsedKey = "menuBar.collapsed"
    private static var savedCollapsed: Set<String> {
        Set((UserDefaults.standard.string(forKey: collapsedKey) ?? "").split(separator: ",").map(String.init))
    }

    private var groups: [AccountGroupSnapshot] {
        model.groups.filter { !$0.accounts.isEmpty && !AgentVisibility.isProviderHidden($0.providerId, hidden: settings.hiddenSidebarSections) }
    }

    var body: some View {
        let groups = groups
        let pinned = AccountsModel.ordered(groups.flatMap(\.accounts).filter(\.isPinned), by: settings.menuBarQuotaOrder, id: \.id)
        let rest = groups.compactMap { group -> AccountGroupSnapshot? in
            var group = group
            group.accounts.removeAll(where: \.isPinned)
            return group.accounts.isEmpty ? nil : group
        }
        let visible = pinned + rest.filter { !collapsed.contains($0.id) }.flatMap(\.accounts)
        VStack(spacing: 0) {
            notice(groups)
            if groups.isEmpty {
                VStack(spacing: 8) {
                    Text(L("No accounts yet", "还没有账号")).foregroundStyle(.secondary)
                    Button(L("Add Account", "添加账号")) { openMain(.providerAccounts) }.buttonStyle(AppButtonStyle(isCompact: true))
                }
                .font(AppFont.body).frame(maxWidth: .infinity, minHeight: 110)
            } else {
                ScrollViewReader { proxy in
                    FittingScrollView(maxHeight: 400) {
                        VStack(spacing: 0) {
                            if !pinned.isEmpty { pinnedSection(pinned) }
                            ForEach(rest) { group in
                                VStack(spacing: 0) {
                                    groupHeader(group)
                                    if !collapsed.contains(group.id) { ForEach(group.accounts) { row($0, handle: nil) } }
                                }
                                .modifier(PanelReveal())
                            }
                        }
                        .padding(.horizontal, 6).padding(.bottom, 6)
                    }
                    .focusable(isCurrent).focusEffectDisabled().focused($focused)
                    .onMoveCommand { move($0, in: visible, proxy: proxy) }
                    .onKeyPress(.return) { press(in: visible) }
                    .onKeyPress(.space) { toggleExpanded(highlightID) }
                }
            }
        }
        .onAppear { model.beginObserving(); focused = true }
        .onDisappear { model.endObserving() }
        .onChange(of: isCurrent) { focused = isCurrent }
        .onReceive(NotificationCenter.default.publisher(for: .menuBarUndoSwitch)) { note in
            if let id = note.object as? String { activate(id, undoing: true) }
        }
    }

    // MARK: Notice

    /// 正在用的账号要用完时，给出能马上换过去的账号。
    @ViewBuilder
    private func notice(_ groups: [AccountGroupSnapshot]) -> some View {
        if let group = groups.first(where: { $0.suggestion != nil }), let next = group.suggestion,
           let active = group.accounts.first(where: \.isActive), let pace = active.tightest?.pace {
            HStack(spacing: AppSpace.s) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(active.name) \((PaceText.verdict(pace) ?? "").midSentence)").font(.system(size: 12, weight: .bold)).foregroundStyle(AppSignal.short)
                    if let left = next.tightest?.pace { Text(L("\(next.name) has \(PaceText.percent(left)) left", "\(next.name) 还有 \(PaceText.percent(left))")).font(AppFont.note) }
                }
                .lineLimit(1)
                Spacer(minLength: 4)
                Button { activate(next.id) } label: { Label(L("Switch", "换过去"), systemImage: "bolt.fill") }
                    .buttonStyle(AppButtonStyle(kind: .primary, isCompact: true))
            }
            .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 8)
            .background(AppSignal.short.opacity(0.11), in: RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous))
            .padding(.horizontal, 10).padding(.top, 2).padding(.bottom, 6)
        }
    }

    // MARK: Sections

    private func pinnedSection(_ pinned: [AccountSnapshot]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "pin.fill").font(.system(size: 10)).frame(width: 14)
                Text(L("In the menu bar", "显示在菜单栏")).font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary).padding(.horizontal, 10).frame(height: 26)
            NodeReorderList(items: pinned, spacing: 0, onReorder: { ids, _ in
                settings.menuBarQuotaOrder = ids + settings.menuBarQuotaOrder.filter { !ids.contains($0) }
            }) { account, handle in row(account, handle: handle, showsApp: true) }
        }
    }

    private func groupHeader(_ group: AccountGroupSnapshot) -> some View {
        let isCollapsed = collapsed.contains(group.id)
        let worst = group.accounts.filter { $0.health.isQuotaConcern || $0.health.needsAction }.count
        return Button {
            var next = collapsed
            if next.remove(group.id) == nil { next.insert(group.id) }
            withAnimation(PanelMotion.resize) { collapsed = next }
            UserDefaults.standard.set(next.sorted().joined(separator: ","), forKey: Self.collapsedKey)
        } label: {
            HStack(spacing: 7) {
                ProviderIconView(group.providerId, size: 14)
                Text(group.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
                if isCollapsed {
                    Text("\(group.accounts.count)").font(AppFont.number(12, weight: .medium)).foregroundStyle(.tertiary)
                    if worst > 0 { Circle().fill(AppSignal.fast).frame(width: 6, height: 6) }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isCollapsed ? -90 : 0))
            }
            .padding(.horizontal, 10).frame(height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isCollapsed ? L("Collapsed", "已收起") : L("Expanded", "已展开"))
    }

    private func row(_ account: AccountSnapshot, handle: NodeDragHandle?, showsApp: Bool = false) -> some View {
        MenuBarAccountRow(
            account: account, isExpanded: expandedID == account.id, isHighlighted: highlightID == account.id, showsApp: showsApp, handle: handle,
            toggle: { _ = toggleExpanded(account.id) },
            activate: { activate(account.id) },
            fix: { account.health == .signIn ? openAccount(account.id) : model.refresh(account.id) },
            openDetails: { openAccount(account.id) }
        )
        .equatable()
        .id(account.id)
    }

    // MARK: Actions

    private func activate(_ id: String, undoing: Bool = false) {
        let previous = model.entries[id].flatMap { entry in
            model.groups.first { $0.providerId == entry.providerId }?.accounts.first(where: \.isActive)?.id
        }
        guard let result = model.activate(id) else { return }
        model.rebuild()
        let isError = result.kind == .error
        let name = model.groups.flatMap(\.accounts).first { $0.id == id }?.name ?? ""
        let next = MenuBarToast(message: isError ? result.message : undoing ? L("Back to \(name)", "已换回 \(name)") : L("Switched to \(name)", "已切换到 \(name)"),
                                isError: isError, undoID: isError || undoing ? nil : previous)
        toast = next
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(next.undoID == nil && !isError ? 2.5 : 6))
            if toast == next { toast = nil }
        }
    }

    private func toggleExpanded(_ id: String?) -> KeyPress.Result {
        guard let id else { return .ignored }
        withAnimation(PanelMotion.resize) { expandedID = expandedID == id ? nil : id }
        return .handled
    }

    private func press(in visible: [AccountSnapshot]) -> KeyPress.Result {
        guard let account = visible.first(where: { $0.id == highlightID }) else { return .ignored }
        if account.canSwitch { activate(account.id); return .handled }
        return toggleExpanded(account.id)
    }

    private func move(_ direction: MoveCommandDirection, in visible: [AccountSnapshot], proxy: ScrollViewProxy) {
        guard direction == .up || direction == .down else { return step(direction) }
        guard !visible.isEmpty else { return }
        let current = highlightID.flatMap { id in visible.firstIndex { $0.id == id } }
        let index = current.map { min(visible.count - 1, max(0, $0 + (direction == .down ? 1 : -1))) } ?? 0
        highlightID = visible[index].id
        proxy.scrollTo(visible[index].id)
    }
}

// MARK: - Row

struct MenuBarAccountRow: View, Equatable {
    let account: AccountSnapshot
    let isExpanded: Bool
    let isHighlighted: Bool
    let showsApp: Bool
    let handle: NodeDragHandle?
    let toggle: () -> Void
    let activate: () -> Void
    let fix: () -> Void
    let openDetails: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.account == b.account && a.isExpanded == b.isExpanded && a.isHighlighted == b.isHighlighted && a.showsApp == b.showsApp
            && a.handle?.isEnabled == b.handle?.isEnabled
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                leading
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(account.name).font(.system(size: 13, weight: account.isActive ? .semibold : .medium)).lineLimit(1).truncationMode(.middle)
                        if account.isActive { Circle().fill(AppAccent.control(scheme)).frame(width: 6, height: 6).help(L("In use", "使用中")) }
                    }
                    subtitle
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                meters
                trailing
            }
            .padding(.horizontal, 10).frame(height: 42).contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            if isExpanded { MenuBarAccountDetail(account: account, openDetails: openDetails) }
        }
        .background(background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .modifier(PanelReveal())
        .onHover { hovered = $0 }
        .contextMenu {
            if account.canSwitch { Button(L("Switch to This Account", "切换到这个账号"), systemImage: "bolt", action: activate) }
            Button(L("Refresh", "刷新"), systemImage: "arrow.clockwise") { AccountsModel.shared.refresh(account.id) }
            Button(account.isPinned ? L("Unpin from Menu Bar", "从菜单栏取消固定") : L("Pin to Menu Bar", "固定到菜单栏"),
                   systemImage: account.isPinned ? "pin.slash" : "pin") { AccountsModel.shared.togglePin(account.id) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: isExpanded ? L("Collapse", "收起") : L("Expand", "展开"), toggle)
    }

    @ViewBuilder
    private var leading: some View {
        if let handle, hovered {
            handle.frame(width: 14)
        } else if showsApp {
            ProviderIconView(account.providerId, size: 14)
        } else {
            Color.clear.frame(width: 14, height: 14)
        }
    }

    @ViewBuilder
    private var subtitle: some View {
        if account.health.needsAction {
            Text(AccountProblemText.line(account)).font(AppFont.tick).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(account.health == .signIn ? AppSignal.short : AppSignal.fast).help(AccountProblemText.line(account))
        } else if let line = [account.plan, account.isViewOnly ? L("View only", "仅查看") : nil].compactMap({ $0 }).joined(separator: " · ").nilIfBlank {
            Text(line).font(AppFont.tick).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    @ViewBuilder
    private var meters: some View {
        let windows = account.visibleWindows(limit: 2)
        if !windows.isEmpty {
            VStack(spacing: 5) { ForEach(windows) { window in if let pace = window.pace { PaceMeter(pace: pace, height: 4) } } }
                .frame(width: 92)
                .help(windows.compactMap { window in window.pace.map { "\(window.label)  \(PaceText.percent($0))" } }.joined(separator: "\n"))
        }
    }

    @ViewBuilder
    private var trailing: some View {
        Group {
            if account.isRefreshing {
                ProgressView().controlSize(.small)
            } else if account.health.needsAction {
                Button(account.health == .signIn ? L("Sign In", "登录") : L("Retry", "重试"), action: fix).buttonStyle(AppButtonStyle(isCompact: true))
            } else if account.canSwitch, hovered || isHighlighted {
                Button(L("Switch", "切换"), action: activate).buttonStyle(AppButtonStyle(kind: .tinted, isCompact: true))
            } else if let pace = account.tightest?.pace {
                VStack(alignment: .trailing, spacing: 1) {
                    PacePercent(pace: pace)
                    if let left = PaceText.untilReset(pace) { Text(left).font(AppFont.tick).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85) }
                }
            } else if let value = account.value {
                Text(value).font(AppFont.number()).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .frame(width: 72, alignment: .trailing)
    }

    private var background: Color {
        if isExpanded { return Color.primary.opacity(0.06) }
        return Color.primary.opacity(isHighlighted ? 0.09 : hovered ? 0.05 : 0)
    }
}

/// 就地展开的详情：每条窗口、重置卡和常用操作。
private struct MenuBarAccountDetail: View {
    let account: AccountSnapshot
    let openDetails: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(account.windows) { window in
                if let pace = window.pace {
                    VStack(spacing: 5) {
                        HStack(spacing: 6) {
                            Text([window.label, PaceText.resetClock(pace)].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            PacePercent(pace: pace, font: AppFont.number(12))
                        }
                        .font(AppFont.note).lineLimit(1)
                        PaceMeter(pace: pace)
                    }
                    .help(PaceText.comparison(pace) ?? "")
                } else {
                    HStack { Text(window.label).foregroundStyle(.secondary); Spacer(); Text(window.value).font(AppFont.number(12)) }.font(AppFont.note)
                }
            }
            if account.providerId == "codex", let provider = AccountsModel.shared.entries[account.id]?.liveProvider {
                MenuBarCodexCredits(provider: provider, label: account.name)
            }
            HStack(spacing: 6) {
                Button { AccountsModel.shared.refresh(account.id) } label: { Label(L("Refresh", "刷新"), systemImage: "arrow.clockwise") }
                Button { AccountsModel.shared.togglePin(account.id) } label: {
                    Label(account.isPinned ? L("Unpin", "取消固定") : L("Pin", "固定"), systemImage: account.isPinned ? "pin.slash" : "pin")
                }
                Button(L("Details", "详情"), action: openDetails)
                Spacer(minLength: 0)
                if let updated = account.updatedAt {
                    Text(formatRelativeRefreshTime(updated, language: AppSettings.shared.language)).font(AppFont.tick).foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(AppButtonStyle(isCompact: true))
        }
        .padding(.leading, 33).padding(.trailing, 12).padding(.top, 2).padding(.bottom, 11)
    }
}

/// 菜单栏里只提供「用最早到期的一张」，明细留在订阅账号页。
private struct MenuBarCodexCredits: View {
    let provider: ProviderData
    let label: String
    @ObservedObject private var coordinator = CodexResetCreditsCoordinator.shared
    @StateObject private var quickReset = CodexQuickResetPresenter()

    private var target: CodexResetCreditsCoordinator.Target {
        let isLocal = AppSettings.shared.backendMode == "local"
        return .init(identity: CodexAccountIdentity(accountId: provider.accountId, userId: provider.workspaceUserId),
                     credentialID: isLocal ? ProviderRefreshCoordinator.shared.credentialID(for: provider) : nil,
                     label: [label, provider.workspaceLabel, provider.accountId].compactMap { $0?.nilIfBlank }.joined(separator: " · "), isLocal: isLocal)
    }

    var body: some View {
        let target = target, state = coordinator.state(for: target)
        let count = coordinator.availableCount(for: target, summaryCount: provider.codexResetCreditsAvailableCount, summaryFetchedAt: provider.fetchedAt)
        let isBusy = state.isLoading || state.isConsuming || state.isRefreshing
        HStack(spacing: 6) {
            Text(L("Reset cards", "重置卡")).foregroundStyle(.secondary)
            Text(count.map(String.init) ?? "—").font(AppFont.number(12))
            Text(L("Credits", "积分")).foregroundStyle(.secondary).padding(.leading, 8)
            Text(CodexCreditsText.compact(provider.codexCreditsDisplayValue)).font(AppFont.number(12)).lineLimit(1)
            Spacer(minLength: 4)
            if isBusy {
                ProgressView().controlSize(.small)
            } else if (count ?? 0) > 0, coordinator.canOperate(target) {
                Button(L("Use one…", "用一张…")) { Task { await quickReset.prepareReset(for: target, coordinator: coordinator) } }
                    .buttonStyle(AppButtonStyle(isCompact: true)).help(L("Uses the card that expires first", "使用最早到期的一张"))
            }
        }
        .font(AppFont.note).frame(minHeight: 26)
        .alert(quickReset.alertTitle, isPresented: $quickReset.showingAlert) {
            if quickReset.selectedCard != nil {
                Button(L("Cancel", "取消"), role: .cancel) { quickReset.cancelSelection() }
                Button(L("Confirm use", "确认使用")) {
                    let active = quickReset.confirmedTarget ?? target
                    Task { await quickReset.confirmSelected(fallbackTarget: active, coordinator: coordinator, refresh: { await refresh(active) }) }
                }
            } else {
                Button(L("OK", "确定"), role: .cancel) {}
            }
        } message: { Text(quickReset.message) }
    }

    private func refresh(_ target: CodexResetCreditsCoordinator.Target) async -> Bool {
        guard let id = target.credentialID ?? ProviderRefreshCoordinator.shared.credentialID(for: provider) else { return false }
        return await ProviderRefreshCoordinator.shared.refreshCodexAccountAfterReset(credentialId: id, identity: target.identity)
    }
}
