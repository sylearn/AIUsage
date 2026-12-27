import QuotaBackend
import SwiftUI

// MARK: - Attention

/// 需要动手的账号，每条都带一个能直接处理的按钮。
struct DashboardAttention: View {
    @ObservedObject private var model = AccountsModel.shared
    @State private var flash: AppFlash?
    private static let limit = 4

    var body: some View {
        let accounts = AccountListQuery.apply(model.groups, query: "", scope: .all, sort: .manual).flatMap(\.accounts)
            .filter { $0.health.needsAction || $0.health.isQuotaConcern }
            .enumerated().sorted { $0.element.health.urgency == $1.element.health.urgency ? $0.offset < $1.offset : $0.element.health.urgency > $1.element.health.urgency }
            .map(\.element)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: AppSpace.s) {
                Text(L("Needs attention", "需要处理")).font(AppFont.bodyStrong).accessibilityAddTraits(.isHeader)
                if !accounts.isEmpty { Text("\(accounts.count)").font(AppFont.number(12, weight: .medium)).foregroundStyle(.secondary) }
                Spacer(minLength: 0)
                if accounts.count > Self.limit {
                    Button(L("All", "全部")) { AppState.shared.selectedSection = .providerAccounts }.buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true))
                }
            }
            .frame(height: 22)
            if model.groups.isEmpty {
                empty(L("Add an account to see how much quota is left.", "添加账号后，就能在这里看到额度和恢复时间。"), action: L("Add Account", "添加账号")) {
                    AppState.shared.providerPickerMode = AppState.shared.needsInitialProviderSetup ? .initialSetup : .manage
                }
            } else if accounts.isEmpty {
                empty(L("Every account has enough quota.", "所有账号都够用。"), action: nil) {}
            } else {
                VStack(spacing: 0) {
                    ForEach(accounts.prefix(Self.limit)) { account in
                        row(account)
                        if account.id != accounts.prefix(Self.limit).last?.id { Divider() }
                    }
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .appPanel()
        .appFlashOverlay(flash)
    }

    private func row(_ account: AccountSnapshot) -> some View {
        HStack(spacing: 10) {
            Button { model.reveal(account.id) } label: {
                HStack(spacing: 10) {
                    ProviderIconView(account.providerId, size: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(account.providerTitle) · \(account.name)").font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        Text(reason(account)).font(AppFont.note).foregroundStyle(tint(account)).lineLimit(1).truncationMode(.tail)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(reason(account))
            action(account)
        }
        .frame(height: 46)
    }

    @ViewBuilder
    private func action(_ account: AccountSnapshot) -> some View {
        Group {
            if account.isRefreshing {
                ProgressView().controlSize(.small)
            } else if account.health == .signIn {
                Button(L("Sign In", "登录")) { model.reveal(account.id) }
            } else if account.health == .failed {
                Button(L("Retry", "重试")) { model.refresh(account.id) }
            } else if account.isActive, let next = model.groups.first(where: { $0.providerId == account.providerId })?.suggestion {
                Button(L("Switch", "换一个")) { if let result = model.activate(next.id) { AppFlashPresenter.present(result, into: $flash) } }
                    .help(L("Switch to \(next.name)", "换到 \(next.name)"))
            } else {
                Button(L("View", "查看")) { model.reveal(account.id) }
            }
        }
        .buttonStyle(AppButtonStyle(isCompact: true))
    }

    private func reason(_ account: AccountSnapshot) -> String {
        if account.health.needsAction { return AccountProblemText.line(account) }
        guard let window = account.tightest, let pace = window.pace else { return L("Running low", "额度偏低") }
        if let verdict = PaceText.verdict(pace), pace.level == .short { return verdict }
        return [L("\(PaceText.percent(pace)) left · \(window.label)", "剩 \(PaceText.percent(pace)) · \(window.label)"), PaceText.resetClock(pace)?.midSentence].compactMap { $0 }.joined(separator: L(", ", "，"))
    }

    private func tint(_ account: AccountSnapshot) -> Color {
        account.health == .signIn || account.health == .short ? AppSignal.short : AppSignal.fast
    }

    private func empty(_ text: String, action title: String?, perform: @escaping () -> Void) -> some View {
        VStack(spacing: 10) {
            Text(text).font(AppFont.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let title { Button(title, action: perform).buttonStyle(AppButtonStyle(kind: .primary, isCompact: true)) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).frame(minHeight: 90)
    }
}

// MARK: - Usage

/// 今天和本月用了多少，以及这个月每天的走势。
struct DashboardUsage: View {
    private var stats = StatsPageModel.shared
    @AppStorage("dashboard.usageByCost") private var byCost = true
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let scope = stats.snapshot?.scope(family: .all, track: .combined)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("This month", "本月用量")).font(AppFont.bodyStrong).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                AppSegmented(segments: [.init(value: true, title: L("Cost", "费用")), .init(value: false, title: "Tokens")], selection: $byCost)
                Button { AppState.shared.selectedSection = .costTracking } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).help(L("Open Usage Stats", "打开用量统计")).accessibilityLabel(L("Open Usage Stats", "打开用量统计"))
            }
            if let scope, !scope.daily.isEmpty { content(scope) } else { placeholder }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .appPanel()
    }

    private func content(_ scope: StatsScopeData) -> some View {
        let now = Date(), families = scope.families
        let columns = UsageDays.columns(scope.daily, period: .month, span: UsageDays.span(.month, custom: now..<now, now: now), now: now)
        let month = scope.overall[.month], today = scope.overall[.today]
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 26) {
                VStack(alignment: .leading, spacing: 14) {
                    figure(L("Today", "今天"), byCost ? formatCurrency(today.cost) : formatCompactNumber(Double(today.tokens)))
                    VStack(alignment: .leading, spacing: 2) {
                        figure(L("This month", "本月"), byCost ? formatCurrency(month.cost) : formatCompactNumber(Double(month.tokens)))
                        if let change = UsageDays.change(scope.daily, period: .month, byCost: byCost, now: now) {
                            Text(Self.changeText(change)).font(AppFont.note).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 146, alignment: .leading)
                StackedBarChart(series: UsageChart.series(families), columns: UsageChart.columns(columns, families: families, byCost: byCost),
                                ticks: UsageChart.ticks(columns), format: { byCost ? formatCurrency($0) : formatCompactNumber($0) })
            }
            HStack(spacing: 18) {
                ForEach(families, id: \.self) { family in
                    let total = columns.reduce(0.0) { $0 + (byCost ? $1.amounts[family]?.usd ?? 0 : Double($1.amounts[family]?.tokens ?? 0)) }
                    HStack(spacing: 6) {
                        Circle().fill(family.tint).frame(width: 7, height: 7)
                        Text(family.displayName).foregroundStyle(.secondary)
                        Text(byCost ? formatCurrencyCompact(total) : formatCompactNumber(total)).font(AppFont.number(12))
                    }
                    .fixedSize()
                }
            }
            .font(AppFont.note)
        }
    }

    private func figure(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(AppFont.note).foregroundStyle(.secondary)
            Text(value).font(AppFont.number(24)).lineLimit(1).minimumScaleFactor(0.6)
        }
    }

    static func changeText(_ change: Double) -> String {
        let percent = Int((abs(change) * 100).rounded())
        if percent == 0 { return L("Same as last month so far", "和上月同期持平") }
        return change < 0 ? L("\(percent)% less than last month so far", "比上月同期少 \(percent)%") : L("\(percent)% more than last month so far", "比上月同期多 \(percent)%")
    }

    private var placeholder: some View {
        Text(stats.snapshot == nil ? L("Reading local usage…", "正在读取本机用量…") : L("Usage appears after you use Claude Code, Codex, OpenCode or DeepSeek Harness on this Mac.", "在这台 Mac 上用过 Claude Code、Codex、OpenCode 或 DeepSeek Harness 后，这里会显示用量。"))
            .font(AppFont.body).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 150)
    }
}

// MARK: - Sessions

struct DashboardSessions: View {
    @ObservedObject private var store = SessionCenterStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L("Pick up where you left off", "接着做")).font(AppFont.bodyStrong).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button(L("All", "全部")) { AppState.shared.selectedSection = .sessions }.buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true))
            }
            .frame(height: 24)
            if store.recentSessions.isEmpty {
                Text(store.hasScanned ? L("No sessions on this Mac yet.", "这台 Mac 上还没有会话。") : L("Reading local sessions…", "正在读取本机会话…"))
                    .font(AppFont.body).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity).frame(minHeight: 90)
            } else {
                VStack(spacing: 0) {
                    ForEach(store.recentSessions) { session in
                        DashboardSessionRow(session: session, open: { store.reveal(session); AppState.shared.selectedSection = .sessions },
                                            resume: { Task { await store.resume(session) } })
                        if session.id != store.recentSessions.last?.id { Divider() }
                    }
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .appPanel()
        .appFlashOverlay(store.flash)
        .onAppear { store.beginObserving() }
        .onDisappear { store.endObserving() }
        .task { await store.refresh() }
    }
}

private struct DashboardSessionRow: View {
    let session: SessionSummary
    let open: () -> Void
    let resume: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 10) {
            Button(action: open) {
                HStack(spacing: 10) {
                    ProviderIconView(session.tool.rawValue, size: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(session.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        HStack(spacing: 5) {
                            if let activity = session.activity {
                                SessionActivityLabel(activity: activity, tool: session.tool).foregroundStyle(SessionActivityDot.tint(activity, scheme))
                                Text("·")
                            }
                            Text([session.projectName, SessionDateText.short(session.updatedAt)].compactMap { $0 }.joined(separator: " · ")).lineLimit(1)
                        }
                        .font(AppFont.note).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button(action: resume) { Image(systemName: session.tool.resumeSymbol) }
                .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).disabled(session.resumeBlocker != nil)
                .help(session.resumeBlocker == nil ? SessionCenterStore.shared.resumeTitle(for: session) : SessionReaderView.blockerText(session.resumeBlocker))
                .accessibilityLabel(L("Resume", "继续"))
        }
        .frame(height: 47)
    }
}
