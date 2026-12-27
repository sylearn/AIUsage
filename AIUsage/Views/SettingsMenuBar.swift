import SwiftUI

// MARK: - 菜单栏设置
// 顶上是和真实菜单栏同一份内容的预览，改什么马上看得到。

struct MenuBarSettings: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var accounts = AccountsModel.shared
    @ObservedObject private var appState = AppState.shared

    private var showsQuota: Bool { settings.menuBarMetricType.showsQuota }
    private var showsCost: Bool { settings.menuBarMetricType.showsCost }

    var body: some View {
        MenuBarPreview()
        SettingsGroup(L("Content", "内容")) {
            SettingsRow(L("Show", "显示什么")) {
                AppSegmented(segments: [.init(value: MenuBarMetricType.both, title: L("Quota and spending", "额度和费用")), .init(value: .quota, title: L("Quota", "额度")), .init(value: .cost, title: L("Spending", "费用"))],
                             selection: $settings.menuBarMetricType)
            }
            SettingsRow(L("Style", "样式")) {
                AppSegmented(segments: [.init(value: MenuBarDisplayMode.iconAndMetric, title: L("Icon and value", "图标和数值")), .init(value: .metricOnly, title: L("Value", "数值")), .init(value: .iconOnly, title: L("Icon", "图标"))],
                             selection: $settings.menuBarDisplayMode)
            }
            SettingsToggle(L("Output speed", "输出速度"), note: L("Of the last proxied request, for five minutes. For CPA, turn on recording under Requests.", "最近一次经过代理的请求，五分钟内有效。CPA 要先在「请求」里开启记录。"), isOn: $settings.showMenuBarOutputRate)
                .disabled(settings.menuBarDisplayMode == .iconOnly)
        }
        .onAppear { accounts.beginObserving() }
        .onDisappear { accounts.endObserving() }
        if showsQuota { quota }
        if showsCost { spending }
    }

    // MARK: Quota

    private var isPinned: Bool { settings.menuBarQuotaLayout != .active }

    private var quota: some View {
        SettingsGroup(title: L("Quota", "额度"), note: crowded) {
            SettingsRow(L("Which accounts", "哪些账号"), note: isPinned ? nil : L("Follows whichever account each client is signed in to.", "跟随各客户端当前登录的账号。")) {
                AppSegmented(segments: [.init(value: true, title: L("Ones I choose", "我选的")), .init(value: false, title: L("In use now", "正在使用的"))],
                             selection: Binding(get: { isPinned }, set: { settings.menuBarQuotaLayout = $0 ? .individual : .active }))
            }
            if isPinned {
                if Set(pinned.map(\.providerId)).count < pinned.count {
                    SettingsRow(L("Several accounts of one service", "同一服务有多个账号时")) {
                        SettingsMenu(title: L("Several accounts of one service", "同一服务有多个账号时"), selection: $settings.menuBarQuotaLayout, options: [
                            (.individual, L("Show each", "逐个显示")), (.compact, L("Share one icon", "合用一个图标")), (.lowest, L("Only the lowest", "只显示最低的"))
                        ])
                    }
                }
                if pinned.isEmpty {
                    SettingsBlock { Text(L("No accounts chosen. The menu bar shows the AIUsage icon.", "还没有选账号，菜单栏只显示 AIUsage 图标。")).font(AppFont.body).foregroundStyle(.secondary) }
                } else {
                    NodeReorderList(items: pinned, spacing: 0, onReorder: { ids, _ in settings.menuBarQuotaOrder = ids }) { account, handle in
                        PinnedRow(icon: account.providerId, title: account.name, detail: account.providerTitle, handle: handle, remove: { settings.menuBarPinnedQuotaAccountIds.remove(account.id) }) {
                            if let pace = account.tightest?.pace { PacePercent(pace: pace) }
                        }
                    }
                }
            }
        } accessory: {
            if isPinned, !unpinned.isEmpty {
                Menu {
                    ForEach(unpinned) { group in
                        Section(group.title) { ForEach(group.accounts) { account in Button(account.name) { settings.menuBarPinnedQuotaAccountIds.insert(account.id) } } }
                    }
                } label: { Label(L("Add", "添加"), systemImage: "plus") }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(AppButtonStyle(isCompact: true)).fixedSize()
            }
        }
    }

    private var visibleGroups: [AccountGroupSnapshot] {
        accounts.groups.filter { !AgentVisibility.isProviderHidden($0.providerId, hidden: settings.hiddenSidebarSections) }
    }

    private var pinned: [AccountSnapshot] {
        AccountsModel.ordered(visibleGroups.flatMap(\.accounts).filter { settings.menuBarPinnedQuotaAccountIds.contains($0.id) }, by: settings.menuBarQuotaOrder, id: \.id)
    }

    private struct Choice: Identifiable { let id: String; let title: String; let accounts: [AccountSnapshot] }

    private var unpinned: [Choice] {
        visibleGroups.compactMap { group in
            let rest = group.accounts.filter { !settings.menuBarPinnedQuotaAccountIds.contains($0.id) }
            return rest.isEmpty ? nil : Choice(id: group.id, title: group.title, accounts: rest)
        }
    }

    private var crowded: String? {
        let count = (showsQuota && settings.menuBarQuotaLayout == .individual ? pinned.count : 0) + (showsCost ? chosenCosts.count : 0)
        return count > StatusBarItemView.recommendedMaxAccounts ? L("With \(count) items, some may be hidden on smaller screens.", "一共 \(count) 项，屏幕较窄时可能显示不全。") : nil
    }

    // MARK: Spending

    private struct Cost: Identifiable { let id: String; let icon: String; let title: String }

    /// 本机各客户端的费用，加上经过代理的合计。
    private var costs: [Cost] {
        appState.providerAccountGroups.filter { !AgentVisibility.isProviderHidden($0.providerId, hidden: settings.hiddenSidebarSections) }.flatMap { group in
            group.accounts.filter { AgentVisibility.isCostAccount(providerId: group.providerId, category: $0.liveProvider?.category) }.map { Cost(id: $0.id, icon: group.providerId, title: group.title) }
        } + [Cost(id: "proxy-stats", icon: "cliproxyapi", title: L("Everything through proxies", "经过代理的合计"))]
    }

    private var chosenCosts: [Cost] { costs.filter { settings.menuBarPinnedCostSourceIds.contains($0.id) } }

    private var spending: some View {
        SettingsGroup(title: L("Spending", "费用"), note: nil) {
            if chosenCosts.isEmpty {
                SettingsRow(L("Which spending", "哪些费用"), note: L("Nothing chosen yet.", "还没有选。")) { EmptyView() }
            }
            ForEach(chosenCosts) { cost in
                let config = settings.costSourceConfig(for: cost.id)
                PinnedRow(icon: cost.icon, title: cost.title, detail: nil, handle: nil, remove: { settings.menuBarPinnedCostSourceIds.remove(cost.id) }) {
                    SettingsMenu(title: L("Period", "时间"), selection: Binding(get: { config.period }, set: { settings.setCostSourceConfig(.init(period: $0, metric: config.metric), for: cost.id) }), options: [
                        (.today, L("Today", "今天")), (.week, L("This week", "本周")), (.month, L("This month", "本月")), (.overall, L("All time", "全部"))
                    ])
                    SettingsMenu(title: L("Measure", "单位"), selection: Binding(get: { config.metric }, set: { settings.setCostSourceConfig(.init(period: config.period, metric: $0), for: cost.id) }), options: [
                        (.cost, L("Cost", "费用")), (.tokens, "Tokens")
                    ])
                }
                .modifier(SettingsAnchor(title: cost.id == chosenCosts.first?.id ? L("Which spending", "哪些费用") : cost.id))
            }
        } accessory: {
            let rest = costs.filter { !settings.menuBarPinnedCostSourceIds.contains($0.id) }
            if !rest.isEmpty {
                Menu { ForEach(rest) { cost in Button(cost.title) { settings.menuBarPinnedCostSourceIds.insert(cost.id) } } } label: { Label(L("Add", "添加"), systemImage: "plus") }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(AppButtonStyle(isCompact: true)).fixedSize()
            }
        }
    }
}

/// 已选中的一项：可拖动、可移除。
private struct PinnedRow<Trailing: View>: View {
    let icon: String
    let title: String
    let detail: String?
    let handle: NodeDragHandle?
    let remove: () -> Void
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if let handle { handle }
                ProviderIconView(icon, size: 16)
                Text(title).font(AppFont.body).lineLimit(1).truncationMode(.middle)
                if let detail { Text(detail).font(AppFont.note).foregroundStyle(.secondary).lineLimit(1) }
                Spacer(minLength: AppSpace.s)
                trailing()
                Button(action: remove) { Image(systemName: "xmark") }.buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true))
                    .help(L("Remove from the menu bar", "从菜单栏移除")).accessibilityLabel(L("Remove \(title)", "移除 \(title)"))
            }
            .padding(.leading, handle == nil ? 16 : 10).padding(.trailing, 8).frame(height: 40)
            Divider().padding(.leading, 16)
        }
    }
}

/// 模拟一小段菜单栏。
private struct MenuBarPreview: View {
    @ObservedObject private var appState = AppState.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous)
        HStack(spacing: 14) {
            Spacer(minLength: 0)
            StatusBarItemView.preview(scheme)
            Group {
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
                Text(Date(), format: .dateTime.hour().minute())
            }
            .font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).frame(height: 36).clipped()
        .background(LinearGradient(colors: [AppAccent.control(scheme).opacity(scheme == .dark ? 0.28 : 0.16), AppAccent.control(scheme).opacity(scheme == .dark ? 0.12 : 0.06)], startPoint: .leading, endPoint: .trailing), in: shape)
        .overlay(shape.strokeBorder(AppStroke.subtle(scheme)))
        .accessibilityElement(children: .ignore).accessibilityLabel(L("Menu bar preview", "菜单栏预览"))
    }
}
