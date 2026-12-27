import QuotaBackend
import SwiftUI

// MARK: - Dashboard
// 仪表盘回答四件事：现在还能不能用、什么时候恢复、有什么要处理、今天花了多少。
// 每个区块自己订阅数据；根视图只管布局。

struct DashboardView: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var width: CGFloat = 1_000
    @Environment(\.colorScheme) private var scheme

    private var showsAccounts: Bool { !settings.hiddenSidebarSections.contains(AppSection.providerAccounts.rawValue) }
    private var isWide: Bool { width >= 860 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppSpace.l) {
                DashboardHeader()
                if settings.privacyMode {
                    PrivateQuotaList().appPanel()
                } else {
                    DashboardErrorBanner()
                    ModelRouteWarnings()
                    DashboardLanes(isWide: isWide)
                    if showsAccounts {
                        pair { DashboardResets() } side: { DashboardAttention() }
                    }
                    pair { DashboardUsage() } side: { DashboardSessions() }
                }
            }
            .padding(.horizontal, isWide ? AppSpace.page : 20).padding(.top, 18).padding(.bottom, AppSpace.xl)
            .frame(maxWidth: 1_320).frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .appPageBackground(scheme)
        .onAppear { AccountsModel.shared.beginObserving() }
        .onDisappear { AccountsModel.shared.endObserving() }
    }

    /// 宽窗口左右并排，窄窗口上下排。
    @ViewBuilder
    private func pair<Main: View, Side: View>(@ViewBuilder main: () -> Main, @ViewBuilder side: () -> Side) -> some View {
        if isWide {
            HStack(alignment: .top, spacing: AppSpace.l) {
                main().frame(maxWidth: .infinity, maxHeight: .infinity)
                side().frame(width: 340).frame(maxHeight: .infinity)
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            main()
            side()
        }
    }
}

private struct DashboardHeader: View {
    @ObservedObject private var model = AccountsModel.shared
    @ObservedObject private var refresh = ProviderRefreshCoordinator.shared
    @ObservedObject private var sessions = SessionCenterStore.shared
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let totals = model.totals
        AppPageHeader(title: L("Today", "今天"), status: status(totals),
                      tone: settings.privacyMode ? nil : totals.action > 0 ? AppSignal.short : totals.concern > 0 ? AppSignal.fast : AppSignal.good) {
            if let last = refresh.lastRefreshTime {
                Text(L("Updated \(formatRelativeRefreshTime(last, language: settings.language))", "\(formatRelativeRefreshTime(last, language: settings.language))更新"))
                    .font(AppFont.note).foregroundStyle(.secondary)
            }
            if settings.privacyMode {
                Button(L("Exit Privacy Mode", "退出隐私模式")) { settings.privacyMode = false }.buttonStyle(AppButtonStyle())
            }
            Button { refresh.refreshAllProviders() } label: {
                if refresh.isAnyRefreshInProgress { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
            }
            .buttonStyle(AppButtonStyle()).keyboardShortcut("r", modifiers: .command).disabled(refresh.isAnyRefreshInProgress)
            .help(L("Refresh all", "全部刷新") + "  ⌘R").accessibilityLabel(L("Refresh all", "全部刷新"))
        }
    }

    private func status(_ totals: AccountTotals) -> String {
        let locale = Locale(identifier: settings.language == "zh" ? "zh_CN" : "en_US")
        var parts = [Date().formatted(.dateTime.month().day().weekday(.wide).locale(locale))]
        if settings.privacyMode { return (parts + [L("Privacy mode", "隐私模式")]).joined(separator: " · ") }
        if totals.all > 0 {
            parts.append(L("\(totals.all) accounts", "\(totals.all) 个账号"))
            if totals.concern > 0 { parts.append(L("\(totals.concern) running fast", "\(totals.concern) 个用得偏快")) }
            if totals.action > 0 { parts.append(L("\(totals.action) need attention", "\(totals.action) 个要处理")) }
        }
        let working = sessions.sessions.filter { $0.activity != nil }.count
        if working > 0 { parts.append(L(SessionPlural.en(working, "session") + " active", "\(working) 个会话进行中")) }
        return parts.joined(separator: " · ")
    }
}

private struct DashboardErrorBanner: View {
    @ObservedObject private var refresh = ProviderRefreshCoordinator.shared

    var body: some View {
        if let message = refresh.errorMessage {
            ProxyNotice(icon: "exclamationmark.triangle.fill", tint: AppSignal.fast, title: L("Some quotas couldn't be refreshed", "部分额度没有刷新成功"), message: message) {
                Button(L("Retry", "重试")) { refresh.refreshAllProviders() }.disabled(refresh.isAnyRefreshInProgress)
            }
        }
    }
}

#Preview {
    DashboardView()
        .environmentObject(AppState.shared)
        .environmentObject(ProviderRefreshCoordinator.shared)
        .frame(width: 1_080, height: 800)
}

/// 只从允许展示的字段生成视图，避免原始身份留在工具提示、上下文菜单或辅助功能中。
struct PrivateQuotaList: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var refresh: ProviderRefreshCoordinator

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { clock in
            VStack(spacing: 10) {
                ForEach(appState.providerAccountGroups, id: \.providerId) { group in
                    if !AgentVisibility.isProviderHidden(group.providerId, hidden: appState.settings.hiddenSidebarSections) {
                        ForEach(Array(group.accounts.enumerated()), id: \.element.id) { index, entry in
                            if AgentVisibility.isQuotaAccount(providerId: group.providerId, category: entry.liveProvider?.category) {
                                HStack(spacing: 8) {
                                    ProviderIconView(group.providerId, size: 16)
                                    Text("\(group.title) · \(index + 1)").font(.callout)
                                    Spacer()
                                    if let provider = entry.liveProvider, let value = refresh.displayedQuota(for: provider) {
                                        if refresh.isQuotaStale(provider, now: clock.date) {
                                            Text(L("Stale", "旧数据")).font(.caption).foregroundStyle(AppSignal.fast)
                                        }
                                        let pace = QuotaPace(remaining: value, resetAt: nil, duration: nil)
                                        PaceMeter(pace: pace).frame(width: 120)
                                        Text(PaceText.percent(pace)).font(AppFont.number()).foregroundStyle(pace.level.textColor).frame(width: 48, alignment: .trailing)
                                    } else {
                                        Text("—")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding()
        }
    }
}

private struct ModelRouteWarnings: View {
    @ObservedObject private var sync = ModelAutoSyncCoordinator.shared

    var body: some View {
        let warnings = sync.routeWarnings
        if !warnings.isEmpty {
            ProxyNotice(icon: "exclamationmark.triangle.fill", tint: AppSignal.fast,
                        title: L("Some models in use are gone from the provider's list", "有些正在用的模型，上游已经不再列出"),
                        message: warnings.map { "\($0.name)：\($0.missing.joined(separator: "、"))" }.joined(separator: "\n")) {
                if let first = warnings.first { Button(L("Open", "去查看")) { AppState.shared.selectedSection = first.section } }
                Button(L("Check Again", "重新核对")) { Task { await sync.syncAll(interactive: true) } }.disabled(sync.isSyncingAll)
            }
        }
    }
}
