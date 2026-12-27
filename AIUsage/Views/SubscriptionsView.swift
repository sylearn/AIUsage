import QuotaBackend
import SwiftUI

// MARK: - Subscriptions
// 订阅账号页：左边是按应用分组的账号列表（或卡片），右边是选中账号的详情。
// 数据来自 AccountsModel 的快照；这里只管筛选、排序、选择和布局。

nonisolated enum AccountScope: String, CaseIterable, Sendable { case all, concern, action }
nonisolated enum AccountSort: String, CaseIterable, Sendable {
    case manual, urgency, reset
    @MainActor var title: String {
        switch self {
        case .manual: L("My order", "自定义顺序")
        case .urgency: L("Most urgent", "按紧急程度")
        case .reset: L("Resets soonest", "最快恢复")
        }
    }
}
nonisolated enum AccountLayout: String, Sendable { case list, cards }

/// 筛选和排序都是纯函数，方便单测，也保证列表与计数用同一套规则。
nonisolated enum AccountListQuery {
    static func apply(_ groups: [AccountGroupSnapshot], query: String, scope: AccountScope, sort: AccountSort) -> [AccountGroupSnapshot] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var result = groups.compactMap { group -> AccountGroupSnapshot? in
            var group = group
            let isEmptyApp = group.accounts.isEmpty
            group.accounts = group.accounts.filter { account in
                matches(account.health, scope) && words.allSatisfy { word in
                    [group.title, account.name, account.detail ?? "", account.plan ?? ""].contains { $0.localizedCaseInsensitiveContains(word) }
                }
            }
            if isEmptyApp { return scope == .all && words.allSatisfy(group.title.localizedCaseInsensitiveContains) ? group : nil }
            return group.accounts.isEmpty ? nil : group
        }
        guard sort != .manual else { return result }
        for index in result.indices { result[index].accounts = sorted(result[index].accounts, sort) }
        return result.enumerated().sorted { a, b in
            switch (a.element.accounts.first, b.element.accounts.first) {
            case let (x?, y?) where precedes(x, y, sort) != precedes(y, x, sort): return precedes(x, y, sort)
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    private static func matches(_ health: AccountSnapshot.Health, _ scope: AccountScope) -> Bool {
        switch scope {
        case .all: true
        case .concern: health.isQuotaConcern
        case .action: health.needsAction
        }
    }

    private static func sorted(_ accounts: [AccountSnapshot], _ sort: AccountSort) -> [AccountSnapshot] {
        accounts.enumerated().sorted { a, b in
            let (x, y) = (precedes(a.element, b.element, sort), precedes(b.element, a.element, sort))
            return x == y ? a.offset < b.offset : x
        }.map(\.element)
    }

    private static func precedes(_ a: AccountSnapshot, _ b: AccountSnapshot, _ sort: AccountSort) -> Bool {
        switch sort {
        case .manual: return false
        case .reset: return (a.nextReset ?? .distantFuture) < (b.nextReset ?? .distantFuture)
        case .urgency:
            if a.health.urgency != b.health.urgency { return a.health.urgency > b.health.urgency }
            return (a.tightest?.pace?.remaining ?? 101) < (b.tightest?.pace?.remaining ?? 101)
        }
    }
}

struct SubscriptionsView: View {
    /// 只用来调用动作，不订阅：AppState 会转发每一次刷新，订阅它整页都要跟着重算。
    private let appState = AppState.shared
    @ObservedObject private var model = AccountsModel.shared
    @AppStorage("subscriptions.layout") private var layoutRaw = AccountLayout.list.rawValue
    @AppStorage("subscriptions.sort") private var sortRaw = AccountSort.manual.rawValue
    @AppStorage("subscriptions.collapsed") private var collapsedRaw = ""
    @State private var query = ""
    @State private var scope = AccountScope.all
    @State private var selection: Set<String> = []
    @State private var focusID: String?
    @State private var editorTarget: ProviderEditorTarget?
    @State private var noteTarget: AccountSnapshot?
    @State private var pendingDeletion: Set<String> = []
    @State private var flash: AppFlash?
    @State private var width: CGFloat = 1_000
    @FocusState private var listFocused: Bool
    @Environment(\.colorScheme) private var scheme

    private var layout: AccountLayout { AccountLayout(rawValue: layoutRaw) ?? .list }
    private var sort: AccountSort { AccountSort(rawValue: sortRaw) ?? .manual }
    private var collapsed: Set<String> { Set(collapsedRaw.split(separator: ",").map(String.init)) }
    private var canReorder: Bool { sort == .manual && scope == .all && query.nilIfBlank == nil }
    private let inspectorWidth: CGFloat = 316
    /// 放不下并排时，详情浮在列表上面，不把列表挤到看不清。
    private var inspectorFloats: Bool { width < 880 }

    var body: some View {
        let groups = AccountListQuery.apply(model.groups, query: query, scope: scope, sort: sort)
        let visible = groups.filter { !collapsed.contains($0.id) }.flatMap(\.accounts)
        let selected = selection.count == 1 ? model.groups.lazy.flatMap(\.accounts).first { selection.contains($0.id) } : nil
        let listWidth = width - (selected == nil || inspectorFloats ? 0 : inspectorWidth)
        HStack(spacing: 0) {
            VStack(spacing: 14) {
                header
                toolbar(listWidth: listWidth)
                content(groups, visible: visible)
            }
            .padding(.top, 18).padding(.horizontal, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let selected, !inspectorFloats {
                Divider()
                inspector(selected)
            }
        }
        .overlay(alignment: .trailing) {
            if let selected, inspectorFloats {
                HStack(spacing: 0) { Divider(); inspector(selected) }
                    .fixedSize(horizontal: true, vertical: false)
                    // 阴影只加在底板上，否则会透过半透明的内容。
                    .background { AppSurface.floatingPanel(scheme).shadow(color: AppShadow.floatingPanel(scheme), radius: 18, x: -4) }
            }
        }
        .clipped()
        .animation(.easeOut(duration: 0.18), value: selected == nil)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .appPageBackground(scheme)
        .appFlashOverlay(flash)
        .onAppear { model.beginObserving(); reveal() }
        .onChange(of: model.revealID) { reveal() }
        .onDisappear { model.endObserving() }
        .onChange(of: model.groups) { selection = selection.filter { model.entries[$0] != nil } }
        .sheet(item: $editorTarget) { target in
            ProviderAccountEditorView(providerId: target.providerId).environmentObject(appState)
        }
        .sheet(item: $noteTarget) { account in
            AccountNoteEditorView(providerTitle: account.providerTitle, accountLabel: account.detail ?? account.name,
                                  note: model.entries[account.id]?.accountNote) { note in
                if let entry = model.entries[account.id] { appState.updateAccountNote(for: entry, note: note) }
            }
            .environmentObject(appState)
        }
        .alert(L("Delete accounts?", "删除账号？"), isPresented: Binding(
            get: { !pendingDeletion.isEmpty }, set: { if !$0 { pendingDeletion = [] } }
        )) {
            Button(L("Delete", "删除"), role: .destructive) { model.delete(pendingDeletion); selection.subtract(pendingDeletion) }
            Button(L("Cancel", "取消"), role: .cancel) {}
        } message: {
            Text(SubscriptionAccountActionCopy.batchDeleteMessage(count: pendingDeletion.count))
        }
    }

    private func inspector(_ account: AccountSnapshot) -> some View {
        AccountInspector(account: account, suggestion: suggestion(for: account), actions: actions, close: { selection = [] })
            .id(account.id)
            .frame(width: inspectorWidth)
            .transition(.move(edge: .trailing).combined(with: .opacity))
    }

    // MARK: Header

    private var header: some View {
        let totals = model.totals
        return AppPageHeader(title: L("Subscriptions", "订阅账号"), status: statusText(totals),
                             tone: totals.action > 0 ? AppSignal.short : totals.concern > 0 ? AppSignal.fast : nil) {
            AppMoreMenu {
                Button(L("Refresh All", "全部刷新"), systemImage: "arrow.clockwise") { appState.refreshAllProviders() }
                Button(L("Manage Sources…", "管理来源…"), systemImage: "slider.horizontal.3") { appState.presentManageProviderPicker() }
                if !model.hidden.isEmpty {
                    Menu(L("Restore Hidden Account", "恢复已隐藏的账号")) {
                        ForEach(model.hidden) { account in Button(account.title) { appState.restoreAccount(account.id) } }
                    }
                }
            }
            Button { appState.presentAddProviderPicker() } label: { Label(L("Add Account", "添加账号"), systemImage: "plus") }
                .buttonStyle(AppButtonStyle(kind: .primary))
                .keyboardShortcut("n", modifiers: .command)
                .help(L("Add Account", "添加账号") + "  ⌘N")
        }
    }

    private func statusText(_ totals: AccountTotals) -> String {
        var parts = [L("\(totals.all) accounts", "\(totals.all) 个账号")]
        if totals.concern > 0 { parts.append(L("\(totals.concern) running fast", "\(totals.concern) 个用得偏快")) }
        if totals.action > 0 { parts.append(L("\(totals.action) need attention", "\(totals.action) 个要处理")) }
        return parts.joined(separator: " · ")
    }

    private func toolbar(listWidth: CGFloat) -> some View {
        let totals = model.totals
        return HStack(spacing: 10) {
            AppSearchField(prompt: L("Account, app or note", "搜索账号、应用或备注"), text: $query)
                .frame(minWidth: 120, idealWidth: 270, maxWidth: 270)
            AppSegmented(segments: [
                .init(value: .all, title: L("All", "全部"), count: totals.all),
                .init(value: .concern, title: L("Fast", "偏快"), count: totals.concern, countTint: totals.concern > 0 ? AppSignal.fast : nil),
                .init(value: .action, title: L("To fix", "要处理"), count: totals.action, countTint: totals.action > 0 ? AppSignal.short : nil)
            ], selection: $scope)
            Spacer(minLength: 0)
            Menu {
                Picker(L("Sort", "排序"), selection: $sortRaw) {
                    ForEach(AccountSort.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.inline)
            } label: {
                Label(sort.title, systemImage: "arrow.up.arrow.down")
                    .labelStyle(AdaptiveLabelStyle(showsTitle: listWidth > 700))
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(AppButtonStyle(kind: .quiet)).fixedSize()
            .help(L("Sort: ", "排序：") + sort.title)
            AppSegmented(segments: [
                .init(value: AccountLayout.list.rawValue, title: L("List", "列表"), systemImage: "list.bullet", iconOnly: true),
                .init(value: AccountLayout.cards.rawValue, title: L("Cards", "卡片"), systemImage: "square.grid.2x2", iconOnly: true)
            ], selection: $layoutRaw)
        }
    }

    // MARK: Content

    @ViewBuilder
    private func content(_ groups: [AccountGroupSnapshot], visible: [AccountSnapshot]) -> some View {
        if groups.isEmpty {
            emptyState
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    AccountGroupList(
                        groups: groups, layout: layout, collapsed: collapsed, selection: selection, canReorder: canReorder,
                        actions: actions,
                        select: { select($0, in: visible) },
                        toggleCollapsed: toggleCollapsed,
                        connect: { editorTarget = .init(providerId: $0) }
                    )
                    .padding(.bottom, selection.count > 1 ? 64 : 20)
                }
                .focusable().focusEffectDisabled().focused($listFocused)
                .onMoveCommand { move($0, in: visible, proxy: proxy) }
                .onDeleteCommand { pendingDeletion = selection }
                .onExitCommand { selection = [] }
                .onKeyPress(.return) { activateSelection() ? .handled : .ignored }
            }
            .overlay(alignment: .bottom) { if selection.count > 1 { batchBar } }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Text(model.groups.isEmpty ? L("No accounts yet", "还没有账号") : L("Nothing matches", "没有符合条件的账号")).font(AppFont.heading)
            if model.groups.isEmpty {
                Text(L("Add an app to see how much quota is left and when it resets.", "添加一个应用，查看剩余额度和恢复时间。"))
                    .foregroundStyle(.secondary)
                Button(L("Add Account", "添加账号")) { appState.presentAddProviderPicker() }.buttonStyle(AppButtonStyle(kind: .primary))
            } else {
                Button(L("Show all accounts", "显示全部账号")) { query = ""; scope = .all }.buttonStyle(AppButtonStyle())
            }
        }
        .font(AppFont.body)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var batchBar: some View {
        HStack(spacing: AppSpace.s) {
            Text(L("\(selection.count) selected", "已选 \(selection.count) 个")).font(AppFont.bodyStrong).monospacedDigit().padding(.trailing, 6)
            Button(L("Refresh", "刷新")) { selection.forEach(model.refresh) }
            Button(L("Hide", "隐藏")) { model.hide(selection); selection = [] }
            Button(L("Delete…", "删除…")) { pendingDeletion = selection }
            Button { selection = [] } label: { Image(systemName: "xmark") }
                .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).accessibilityLabel(L("Clear selection", "取消选择"))
        }
        .buttonStyle(AppButtonStyle(isCompact: true))
        .padding(.leading, 14).padding(.trailing, 8).frame(height: 44)
        .background(AppSurface.floatingPanel(scheme), in: RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous).strokeBorder(AppStroke.card(scheme)))
        .shadow(color: AppShadow.floatingPanel(scheme), radius: 14, y: 5)
        .padding(.bottom, 14)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: Selection

    /// 点一下看详情，再点收起；⌘ 点选多个，⇧ 点选一段。
    private func select(_ id: String, in visible: [AccountSnapshot]) {
        listFocused = true
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if selection.remove(id) == nil { selection.insert(id) }
        } else if flags.contains(.shift), let focusID, let a = visible.firstIndex(where: { $0.id == focusID }),
                  let b = visible.firstIndex(where: { $0.id == id }) {
            selection = Set(visible[min(a, b)...max(a, b)].map(\.id))
            return
        } else {
            selection = selection == [id] ? [] : [id]
        }
        focusID = id
    }

    private func move(_ direction: MoveCommandDirection, in visible: [AccountSnapshot], proxy: ScrollViewProxy) {
        guard !visible.isEmpty, direction == .up || direction == .down else { return }
        let current = focusID.flatMap { id in visible.firstIndex { $0.id == id } }
        let next = current.map { min(visible.count - 1, max(0, $0 + (direction == .down ? 1 : -1))) } ?? 0
        focusID = visible[next].id
        selection = [visible[next].id]
        proxy.scrollTo(visible[next].id)
    }

    private func activateSelection() -> Bool {
        guard selection.count == 1, let account = model.groups.flatMap(\.accounts).first(where: { selection.contains($0.id) }),
              account.canSwitch else { return false }
        actions.activate(account.id)
        return true
    }

    private func reveal() {
        guard let id = model.revealID, let entry = model.entries[id] else { return }
        model.revealID = nil
        query = ""
        scope = .all
        if collapsed.contains(entry.providerId) { toggleCollapsed(entry.providerId) }
        selection = [id]
        focusID = id
    }

    private func toggleCollapsed(_ id: String) {
        var next = collapsed
        if next.remove(id) == nil { next.insert(id) }
        collapsedRaw = next.sorted().joined(separator: ",")
    }

    private func suggestion(for account: AccountSnapshot) -> AccountSnapshot? {
        guard account.isActive else { return nil }
        return model.groups.first { $0.providerId == account.providerId }?.suggestion
    }

    private var actions: AccountActions {
        AccountActions(
            activate: { if let result = model.activate($0) { AppFlashPresenter.present(result, into: $flash) } },
            refresh: model.refresh,
            togglePin: model.togglePin,
            editNote: { id in noteTarget = model.groups.lazy.flatMap(\.accounts).first { $0.id == id } },
            signIn: { editorTarget = .init(providerId: $0) },
            hide: { model.hide([$0]) },
            delete: { pendingDeletion = [$0] },
            show: { selection = [$0]; focusID = $0 }
        )
    }
}

/// 列表、卡片和详情共用的动作。
struct AccountActions {
    let activate: (String) -> Void
    let refresh: (String) -> Void
    let togglePin: (String) -> Void
    let editNote: (String) -> Void
    /// 参数是服务商 ID。
    let signIn: (String) -> Void
    let hide: (String) -> Void
    let delete: (String) -> Void
    let show: (String) -> Void
}

/// 空间不够时只留图标。
struct AdaptiveLabelStyle: LabelStyle {
    let showsTitle: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) { configuration.icon; if showsTitle { configuration.title } }
    }
}
