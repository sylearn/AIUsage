import QuotaBackend
import SwiftUI

// MARK: - 账号
// 和「订阅账号」同一套列表：左边是账号和余量，点一下在右边看详情。

struct GatewayAccounts: View {
    @ObservedObject var manager: CLIProxyGatewayManager
    @ObservedObject var runtime: CLIProxyRuntimeController
    @Binding var flash: AppFlash?
    @ObservedObject private var pool = GatewayPoolModel.shared
    @ObservedObject private var navigation = CLIProxyGatewayNavigation.shared

    @State private var query = ""
    @State private var scope: GatewayAccountScope = .all
    @State private var selection: String?
    @State private var testing: CLIProxyAuthFile?
    @State private var deleting: GatewayAccountItem?
    @State private var updating: CLIProxyAccountSyncCandidate?
    @State private var isCheckingAll = false
    @State private var width: CGFloat = 1_000
    @FocusState private var listFocused: Bool
    @Environment(\.colorScheme) private var scheme

    private let inspectorWidth: CGFloat = 316
    private var inspectorFloats: Bool { width < 860 }
    private var listWidth: CGFloat { min(width - 40, GatewayView.maxWidth) - (selection == nil || inspectorFloats ? 0 : inspectorWidth + 14) }

    var body: some View {
        let groups = Self.filter(pool.groups, query: query, scope: scope)
        let visible = groups.flatMap(\.items), selected = selection.flatMap { id in pool.items.first { $0.id == id } }
        VStack(spacing: 14) {
            toolbar.frame(maxWidth: GatewayView.maxWidth)
            HStack(alignment: .top, spacing: 14) {
                list(groups, visible: visible)
                if let selected, !inspectorFloats { inspector(selected).appPanel().padding(.bottom, 20) }
            }
            .frame(maxWidth: GatewayView.maxWidth, maxHeight: .infinity)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .trailing) {
            if let selected, inspectorFloats {
                HStack(spacing: 0) { Divider(); inspector(selected) }
                    .fixedSize(horizontal: true, vertical: false)
                    .background { AppSurface.floatingPanel(scheme).shadow(color: AppShadow.floatingPanel(scheme), radius: 18, x: -4) }
            }
        }
        .clipped()
        .animation(.easeOut(duration: 0.18), value: selected == nil)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onAppear(perform: consumeQuery)
        .onChange(of: navigation.accountQuery) { consumeQuery() }
        .sheet(item: $testing) { GatewayStreamTestSheet(manager: manager, target: .account($0)) }
        .alert(L("Remove from CPA?", "从 CPA 移除？"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { item in
            Button(L("Remove", "移除"), role: .destructive) { remove(item) }
            Button(L("Cancel", "取消"), role: .cancel) {}
        } message: { item in
            Text(L("CPA forgets “\(item.name)”. Your account under Subscriptions isn't touched.", "CPA 会删掉「\(item.name)」的登录。「订阅账号」里的账号不受影响。"))
        }
        .alert(L("Update this sign-in?", "更新登录信息？"), isPresented: Binding(get: { updating != nil }, set: { if !$0 { updating = nil } }), presenting: updating) { candidate in
            Button(L("Update", "更新")) { update(candidate) }
            Button(L("Cancel", "取消"), role: .cancel) {}
        } message: { candidate in
            Text(L("CPA's copy of \(candidate.label) is replaced with the sign-in saved under Subscriptions.", "用「订阅账号」里保存的登录，替换 CPA 里的 \(candidate.label)。"))
        }
    }

    static func filter(_ groups: [GatewayAccountGroup], query: String, scope: GatewayAccountScope) -> [GatewayAccountGroup] {
        let words = query.lowercased().split(separator: " ")
        return groups.compactMap { group in
            let items = group.items.filter { item in
                guard scope.includes(item) else { return false }
                let text = ([group.title, item.name, item.detail ?? "", item.plan ?? ""] + item.projects.compactMap(\.gatewayProjectDisplayLabel)).joined(separator: " ").lowercased()
                return words.allSatisfy { text.contains($0) }
            }
            return items.isEmpty ? nil : .init(id: group.id, title: group.title, items: items)
        }
    }

    private func consumeQuery() {
        guard let text = navigation.accountQuery else { return }
        query = text
        scope = .all
        navigation.accountQuery = nil
    }

    // MARK: Toolbar

    private var toolbar: some View {
        let items = pool.items
        func segment(_ value: GatewayAccountScope, _ title: String, tint: Color? = nil) -> AppSegment<GatewayAccountScope>? {
            let count = items.count(where: value.includes)
            // 没有的状态不占位置，正在看的除外。
            return count > 0 || value == .all || value == scope ? .init(value: value, title: title, count: count, countTint: tint) : nil
        }
        return HStack(spacing: 10) {
            AppSearchField(prompt: L("Account, service or note", "搜索账号、服务或备注"), text: $query).frame(minWidth: 120, idealWidth: 270, maxWidth: 270)
            AppSegmented(segments: [
                segment(.all, L("All", "全部")), segment(.usable, L("Available", "可用")),
                segment(.limited, L("Limited", "受限"), tint: AppSignal.fast), segment(.action, L("To fix", "要处理"), tint: AppSignal.short),
                segment(.paused, L("Off", "停用"))
            ].compactMap { $0 }, selection: $scope)
            Spacer(minLength: 0)
            Button { checkAll() } label: {
                if isCheckingAll { ProgressView().controlSize(.small) } else { Label(L("Check All", "检测全部"), systemImage: "stethoscope").labelStyle(AdaptiveLabelStyle(showsTitle: width > 760)) }
            }
            .buttonStyle(AppButtonStyle(kind: .quiet)).disabled(isCheckingAll || !runtime.state.isRunning || items.isEmpty)
            .help(L("Asks each service whether the sign-in still works. No model is called and no quota is used.", "向各服务核对登录是否有效，不调用模型，也不消耗额度。"))
        }
    }

    // MARK: List

    @ViewBuilder
    private func list(_ groups: [GatewayAccountGroup], visible: [GatewayAccountItem]) -> some View {
        if pool.items.isEmpty {
            empty
        } else if groups.isEmpty {
            VStack(spacing: 14) {
                PanelPlaceholder(icon: "magnifyingglass", title: L("Nothing matches", "没有符合条件的账号"), message: L("Change the search or the filter.", "换个关键词或筛选条件。"))
                Button(L("Show all accounts", "显示全部账号")) { query = ""; scope = .all }.buttonStyle(AppButtonStyle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: AppSpace.m) {
                        GatewayJoinRow(count: pool.joinable.count, isBusy: manager.isManagingAccounts) { navigation.isAddingAccount = true }
                        VStack(spacing: 0) {
                            ForEach(groups) { group in
                                section(group)
                                if group.id != groups.last?.id { Divider().padding(.horizontal, 8).padding(.vertical, 4) }
                            }
                        }
                        .padding(8).appPanel()
                    }
                    .padding(.bottom, 20)
                }
                .focusable().focusEffectDisabled().focused($listFocused)
                .onMoveCommand { move($0, in: visible, proxy: proxy) }
                .onExitCommand { selection = nil }
            }
        }
    }

    private func section(_ group: GatewayAccountGroup) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: AppSpace.s) {
                ProviderIconView(gatewayIcon(group.id), size: 18)
                Text(group.title).font(AppFont.bodyStrong)
                Text("\(group.items.count)").font(AppFont.number(12, weight: .medium)).foregroundStyle(.tertiary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(height: 34)
            // 同组里至多两条余量条，没有的行留空，上下才能对齐。
            let columns = min(listWidth < 760 ? 1 : 2, group.items.map(\.windows.count).max() ?? 0)
            ForEach(group.items) { item in
                GatewayAccountRow(item: item, isSelected: selection == item.id, meterColumns: columns, nameWidth: listWidth < 760 ? 200 : 250, isLocked: manager.isManagingAccounts, actions: actions)
                    .equatable()
                    .contentShape(Rectangle())
                    .onTapGesture { listFocused = true; selection = selection == item.id ? nil : item.id }
                    .contextMenu { GatewayAccountMenu(item: item, isLocked: manager.isManagingAccounts, actions: actions) }
                    .id(item.id)
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 14) {
            PanelPlaceholder(icon: runtime.state.isRunning ? "person.2" : "power",
                             title: runtime.state.isRunning ? L("No accounts yet", "还没有账号") : L("The gateway is off", "网关没有运行"),
                             message: runtime.state.isRunning
                                ? L("Add one from Subscriptions, sign in, or use an API key.", "可以从订阅账号加入、直接登录，或使用 API Key。")
                                : L("Turn it on to see and manage its accounts.", "启动后就能查看和管理账号。"))
            if runtime.state.isRunning {
                Button(L("Add Account", "添加账号")) { navigation.isAddingAccount = true }.buttonStyle(AppButtonStyle(kind: .primary))
            } else {
                Button(L("Turn On", "启动")) { Task { await runtime.start(); await manager.refreshAccounts() } }
                    .buttonStyle(AppButtonStyle(kind: .primary)).disabled(runtime.state.isTransitioning)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func inspector(_ item: GatewayAccountItem) -> some View {
        GatewayAccountInspector(item: item, manager: manager, actions: actions, close: { selection = nil })
            .id(item.id).frame(width: inspectorWidth)
            .transition(.move(edge: .trailing).combined(with: .opacity))
    }

    private func move(_ direction: MoveCommandDirection, in visible: [GatewayAccountItem], proxy: ScrollViewProxy) {
        guard !visible.isEmpty, direction == .up || direction == .down else { return }
        let current = visible.firstIndex { $0.id == selection }
        let next = current.map { min(visible.count - 1, max(0, $0 + (direction == .down ? 1 : -1))) } ?? 0
        selection = visible[next].id
        proxy.scrollTo(visible[next].id)
    }

    // MARK: Actions

    private var actions: GatewayAccountActions {
        .init(
            setEnabled: { files, on in Task { await manager.setAuthFiles(files, disabled: !on) } },
            check: { item in Task { await check(item) } },
            test: { testing = $0 },
            update: { updating = $0 },
            addToSubscriptions: { item in Task { await addToSubscriptions(item) } },
            signIn: { navigation.isAddingAccount = true },
            remove: { deleting = $0 }
        )
    }

    private func say(_ flash: AppFlash) { AppFlashPresenter.present(flash, into: $flash) }

    private func check(_ item: GatewayAccountItem) async {
        let targets = item.files.contains { !$0.runtimeOnly } ? item.files.filter { !$0.runtimeOnly } : item.files
        var results: [CLIProxyAccountConnectivityResult] = []
        for file in targets { results.append(await manager.testAccountConnectivity(for: file)) }
        if let bad = results.first(where: { $0.state.needsAttention }) {
            say(.error("\(item.name) · \(bad.detail)"))
        } else if results.contains(where: { $0.state.isConnected }) {
            say(.success(L("\(item.name) works", "\(item.name) 可以正常使用")))
        } else if let first = results.first {
            say(.info("\(item.name) · \(first.detail)"))
        }
    }

    private func checkAll() {
        isCheckingAll = true
        Task {
            let results = await manager.testAllAccountConnectivity()
            isCheckingAll = false
            let good = results.count { $0.state.isConnected }, bad = results.count { $0.state.needsAttention }
            say(results.isEmpty ? .info(L("None of these services can be checked without using quota.", "这些服务都没有不消耗额度的检测方式。"))
                : bad == 0 ? .success(L("All \(good) accounts work", "\(good) 个账号都正常"))
                : .error(L("\(good) work, \(bad) need attention", "\(good) 个正常，\(bad) 个要处理")))
        }
    }

    private func update(_ candidate: CLIProxyAccountSyncCandidate) {
        Task {
            await manager.syncAccount(candidate, forceOverwriteCPA: true)
            if manager.lastError == nil { say(.success(L("Updated \(candidate.label)", "已更新 \(candidate.label)"))) }
        }
    }

    private func remove(_ item: GatewayAccountItem) {
        if selection == item.id { selection = nil }
        Task {
            await manager.deleteAuthFile(item.primary)
            if manager.lastError == nil { say(.success(L("Removed \(item.name)", "已移除 \(item.name)"))) }
        }
    }

    private func addToSubscriptions(_ item: GatewayAccountItem) async {
        switch await manager.addAuthFileToSubscriptionAccounts(item.primary) {
        case .added(let name): say(.success(L("Added \(name) to Subscriptions", "已把 \(name) 加入订阅账号")))
        case .alreadyPresent(let name): say(.info(L("\(name) is already in Subscriptions", "订阅账号里已经有 \(name)")))
        case .unsupported: say(.info(L("This service can't be added to Subscriptions.", "这个服务不能加入订阅账号。")))
        case .failed(let message): say(.error(message))
        }
    }
}

struct GatewayAccountActions {
    let setEnabled: ([CLIProxyAuthFile], Bool) -> Void
    let check: (GatewayAccountItem) -> Void
    let test: (CLIProxyAuthFile) -> Void
    let update: (CLIProxyAccountSyncCandidate) -> Void
    let addToSubscriptions: (GatewayAccountItem) -> Void
    let signIn: () -> Void
    let remove: (GatewayAccountItem) -> Void
}

/// 订阅账号里还有没加入的，提示一行。
private struct GatewayJoinRow: View {
    let count: Int
    let isBusy: Bool
    let open: () -> Void

    var body: some View {
        if count > 0 {
            GatewayNotice(tint: .accentColor, icon: "person.crop.circle.badge.plus",
                          text: L("\(count) more accounts from Subscriptions can join.", "「订阅账号」里还有 \(count) 个可以加入。")) {
                Button(L("Add…", "加入…"), action: open).disabled(isBusy)
            }
        }
    }
}

// MARK: - Row

struct GatewayAccountRow: View, Equatable {
    let item: GatewayAccountItem
    let isSelected: Bool
    let meterColumns: Int
    let nameWidth: CGFloat
    let isLocked: Bool
    let actions: GatewayAccountActions
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.item == b.item && a.isSelected == b.isSelected && a.meterColumns == b.meterColumns && a.nameWidth == b.nameWidth && a.isLocked == b.isLocked
    }

    var body: some View {
        HStack(spacing: AppSpace.l) {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).font(AppFont.bodyStrong).lineLimit(1).truncationMode(.middle).help(item.name)
                Text(subtitle).font(AppFont.note).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .frame(width: meterColumns > 0 ? nameWidth : nil, alignment: .leading).frame(maxWidth: meterColumns > 0 ? nil : .infinity, alignment: .leading)
            .opacity(item.status == .paused ? 0.55 : 1)
            middle
            HStack(spacing: 6) {
                Toggle(item.name, isOn: Binding(get: { item.isEnabled }, set: { actions.setEnabled(item.files, $0) }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(isLocked)
                    .help(item.isEnabled ? L("Stop using this account", "停用这个账号") : L("Use this account", "启用这个账号"))
                AppMoreMenu(isCompact: true) { GatewayAccountMenu(item: item, isLocked: isLocked, actions: actions) }.opacity(hovered || isSelected ? 1 : 0)
            }
        }
        .padding(.leading, 36).padding(.trailing, 6).frame(height: 52)
        .background(isSelected ? AppSurface.selection(scheme) : Color.primary.opacity(hovered ? 0.035 : 0), in: RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous))
        .onHover { hovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var subtitle: String {
        var parts = [item.plan, item.detail].compactMap { $0 }
        if !item.projects.isEmpty { parts.append(L("\(item.projects.count) projects", "\(item.projects.count) 个项目")) }
        if !item.primary.isPlainSignIn { parts.append(item.source) }
        if parts.isEmpty, item.succeeded + item.failed > 0 { parts.append(L("\(formatNumber(item.succeeded + item.failed)) requests", "\(formatNumber(item.succeeded + item.failed)) 次请求")) }
        return parts.joined(separator: " · ")
    }

    /// 出了问题先说问题，否则显示余量；没有余量数据的显示可用模型数。
    @ViewBuilder
    private var middle: some View {
        switch item.status {
        case .problem(let reason): line("exclamationmark.triangle", reason, AppSignal.short)
        case .limited(let until): line("hourglass", GatewayAccountText.limited(until), AppSignal.fast)
        case .checking:
            HStack(spacing: 7) { ProgressView().controlSize(.small); Text(L("Checking…", "正在检测…")).font(AppFont.note).foregroundStyle(.secondary) }
                .frame(maxWidth: .infinity, alignment: meterColumns > 0 ? .leading : .trailing)
        case .ready, .paused:
            if meterColumns > 0 {
                let shown = Array(item.windows.prefix(meterColumns))
                ForEach(shown) { AccountWindowLine(window: $0).frame(maxWidth: 300).opacity(item.status == .paused ? 0.45 : 1) }
                ForEach(shown.count..<max(shown.count, meterColumns), id: \.self) { index in
                    Group { if index == 0 { facts } else { Color.clear.frame(height: 1) } }.frame(maxWidth: 300, alignment: .leading)
                }
                Spacer(minLength: 0)
            } else {
                facts
            }
        }
    }

    private var facts: some View {
        Text(item.modelCount.map { L("\($0) models", "\($0) 个模型") } ?? "").font(AppFont.note).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
    }

    private func line(_ icon: String, _ text: String, _ tint: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 12, weight: .medium))
            Text(text).font(AppFont.body).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(tint).help(text)
        .frame(maxWidth: meterColumns > 0 ? .infinity : 360, alignment: meterColumns > 0 ? .leading : .trailing)
    }
}

@MainActor enum GatewayAccountText {
    static func limited(_ until: Date?) -> String {
        guard let until else { return L("Out of quota for now", "额度暂时用完") }
        let left = PaceText.span(until.timeIntervalSinceNow)
        return L("Out of quota, back in \(left)", "额度用完，\(left)后恢复")
    }
}

// MARK: - Menu

struct GatewayAccountMenu: View {
    let item: GatewayAccountItem
    let isLocked: Bool
    let actions: GatewayAccountActions

    var body: some View {
        Button(L("Check Sign-in", "检测登录是否有效"), systemImage: "stethoscope") { actions.check(item) }
        if item.primary.supportsStreamTest {
            Button(L("Send a Test Message…", "发一条测试消息…"), systemImage: "paperplane") { actions.test(item.primary) }.disabled(!item.primary.canStreamTest)
        }
        Divider()
        if let candidate = item.candidate {
            Button(L("Update from Subscriptions…", "用订阅账号的登录更新…"), systemImage: "arrow.triangle.2.circlepath") { actions.update(candidate) }.disabled(isLocked)
        } else if item.canAddToSubscriptions {
            Button(L("Add to Subscriptions", "加入订阅账号"), systemImage: "person.badge.plus") { actions.addToSubscriptions(item) }
        }
        Button(L("Copy Account", "复制账号"), systemImage: "doc.on.doc") { AppPasteboard.copy(item.detail ?? item.name) }
        Divider()
        Button(L("Remove from CPA…", "从 CPA 移除…"), systemImage: "trash", role: .destructive) { actions.remove(item) }.disabled(isLocked)
    }
}

// MARK: - Inspector

struct GatewayAccountInspector: View {
    let item: GatewayAccountItem
    @ObservedObject var manager: CLIProxyGatewayManager
    let actions: GatewayAccountActions
    let close: () -> Void
    @State private var note = ""
    @State private var showsAllModels = false
    @Environment(\.colorScheme) private var scheme

    private var file: CLIProxyAuthFile { item.primary }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    notice
                    ForEach(item.windows) { AccountWindowDetail(window: $0) }
                    if !item.projects.isEmpty { projects }
                    facts
                    models
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.bottom, 18)
            }
            Divider()
            footer.padding(.horizontal, 18).frame(height: 52)
        }
        .background(AppSurface.card(scheme))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous))
        .onAppear { note = file.gatewayVisibleNote ?? "" }
        .onChange(of: file.gatewayVisibleNote) { note = file.gatewayVisibleNote ?? "" }
        .task(id: item.id) { for file in item.files { await manager.loadModels(for: file) } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Account details", "账号详情"))
    }

    private var header: some View {
        HStack(spacing: 10) {
            ProviderIconView(gatewayIcon(item.providerID), size: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text(item.name).font(AppFont.heading).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(item.name)
                    if let plan = item.plan { AppTag(text: plan) }
                }
                let line = [item.title, item.detail].compactMap { $0 }.joined(separator: " · ")
                Text(line).font(AppFont.note).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(line)
            }
            Spacer(minLength: 0)
            Button(action: close) { Image(systemName: "xmark") }.buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true))
                .help(L("Close details", "收起详情") + "  Esc").accessibilityLabel(L("Close details", "收起详情"))
        }
    }

    @ViewBuilder
    private var notice: some View {
        switch item.status {
        case .problem(let reason):
            NoticeBox(tint: AppSignal.short, title: reason, message: L("The gateway skips this account until it's fixed.", "修好之前，网关会跳过这个账号。")) {
                if let candidate = item.candidate {
                    Button(L("Use Subscriptions' Sign-in", "用订阅账号的登录")) { actions.update(candidate) }.buttonStyle(AppButtonStyle(kind: .primary, isCompact: true))
                } else {
                    Button(L("Sign In Again…", "重新登录…"), action: actions.signIn).buttonStyle(AppButtonStyle(kind: .primary, isCompact: true))
                }
                Button(L("Check", "再检测")) { actions.check(item) }.buttonStyle(AppButtonStyle(isCompact: true))
            }
        case .limited(let until):
            NoticeBox(tint: AppSignal.fast, title: GatewayAccountText.limited(until), message: L("Requests go to other accounts until then.", "在那之前，请求会交给其他账号。"), showsActions: false) {}
        case .ready, .checking, .paused: EmptyView()
        }
    }

    // MARK: Projects

    private var projects: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(L("Projects", "项目")).font(AppFont.bodyStrong).padding(.bottom, 4)
            ForEach(item.projects) { project in
                let name = project.gatewayProjectDisplayLabel ?? project.displayLabel
                HStack {
                    Text(name).font(AppFont.body).lineLimit(1).truncationMode(.middle).help(name)
                    Spacer(minLength: 8)
                    Toggle(name, isOn: Binding(get: { !project.disabled }, set: { actions.setEnabled([project], $0) }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini).disabled(manager.isManagingAccounts)
                }
                .frame(height: 28)
            }
        }
    }

    // MARK: Facts

    private var facts: some View {
        VStack(alignment: .leading, spacing: 0) {
            if item.succeeded + item.failed > 0 {
                fact(L("Requests", "请求"), formatNumber(item.succeeded + item.failed))
                if item.failed > 0 { fact(L("Failed", "失败"), formatNumber(item.failed)) }
            }
            fact(L("Added by", "来源"), item.source)
            if let date = item.checkedAt { fact(L("Last check", "上次检测"), L("Works, ", "正常，") + formatRelativeRefreshTime(date, language: AppSettings.shared.language).midSentence) }
            if !file.runtimeOnly {
                HStack {
                    Text(L("Priority", "优先级")).foregroundStyle(.secondary)
                    Spacer()
                    Stepper(value: Binding(get: { file.priority ?? 0 }, set: { value in save(note: nil, priority: value) }), in: -100...100) {
                        Text("\(file.priority ?? 0)").font(AppFont.number()).frame(minWidth: 28, alignment: .trailing)
                    }
                    .disabled(manager.isManagingAccounts)
                }
                .font(AppFont.body).frame(height: 38).help(L("Accounts with a higher number are used first", "数字大的账号优先使用"))
                Divider()
                HStack(spacing: AppSpace.m) {
                    Text(L("Note", "备注")).foregroundStyle(.secondary)
                    AppField(prompt: L("Shown as the name", "填写后作为名称"), text: $note, alignment: .trailing) {
                        if note.trimmingCharacters(in: .whitespaces) != (file.gatewayVisibleNote ?? "") { save(note: note.trimmingCharacters(in: .whitespaces), priority: nil) }
                    }
                }
                .font(AppFont.body).padding(.vertical, 6)
                Divider()
            }
        }
    }

    private func fact(_ title: String, _ value: String) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: AppSpace.m) {
                Text(title).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
            }
            .font(AppFont.body).padding(.vertical, 9)
            Divider()
        }
    }

    private func save(note: String?, priority: Int?) {
        Task { await manager.updateAuthFile(file, note: note, priority: priority) }
    }

    // MARK: Models

    @ViewBuilder
    private var models: some View {
        let ids = Array(Set(item.files.flatMap { manager.models(for: $0) }.map(\.id))).sorted { $0.localizedStandardCompare($1) == .orderedDescending }
        if let error = manager.authFileModelErrors[file.name], ids.isEmpty {
            Text(L("Couldn't read its models: \(error)", "没能读取模型：\(error)")).font(AppFont.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if !ids.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L("Models", "模型")).font(AppFont.bodyStrong)
                    Text("\(ids.count)").font(AppFont.number(12, weight: .medium)).foregroundStyle(.tertiary)
                }
                ForEach(showsAllModels ? ids : Array(ids.prefix(6)), id: \.self) { id in
                    Text(id).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                }
                if ids.count > 6 {
                    Button(showsAllModels ? L("Show fewer", "收起") : L("Show all", "显示全部")) { showsAllModels.toggle() }
                        .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).padding(.leading, -10)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: AppSpace.s) {
            Button { actions.check(item) } label: {
                if item.status == .checking { ProgressView().controlSize(.small) } else { Label(L("Check", "检测"), systemImage: "stethoscope") }
            }
            .buttonStyle(AppButtonStyle()).disabled(item.status == .checking)
            if file.supportsStreamTest {
                Button { actions.test(file) } label: { Label(L("Try It", "试一条"), systemImage: "paperplane") }
                    .buttonStyle(AppButtonStyle()).disabled(!file.canStreamTest)
            }
            Spacer(minLength: 0)
            AppMoreMenu { GatewayAccountMenu(item: item, isLocked: manager.isManagingAccounts, actions: actions) }
        }
    }
}
