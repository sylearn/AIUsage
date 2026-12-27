import QuotaBackend
import SwiftUI

/// 选中账号的详情，取代原来的弹窗：换账号时不用反复开关，也能对着列表看。
struct AccountInspector: View {
    let account: AccountSnapshot
    /// 正在用的账号快用完时，建议换过去的账号。
    let suggestion: AccountSnapshot?
    let actions: AccountActions
    let close: () -> Void
    @ObservedObject private var model = AccountsModel.shared
    @ObservedObject private var gateway = CLIProxyGatewayManager.shared
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var scheme

    private var entry: ProviderAccountEntry? { model.entries[account.id] }
    private var live: ProviderData? { entry?.liveProvider }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    notice
                    ForEach(account.windows) { AccountWindowDetail(window: $0) }
                    if account.windows.isEmpty, let value = account.value {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(value).font(AppFont.number(22))
                            if let note = live?.headline.secondary.nilIfBlank { Text(note).font(AppFont.note).foregroundStyle(.secondary) }
                        }
                    }
                    facts
                    if let models = live?.models, !models.isEmpty { modelList(models) }
                    if !account.health.needsAction, let about = live?.spotlight?.nilIfBlank {
                        Text(about).font(AppFont.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.bottom, 18)
            }
            Divider()
            footer.padding(.horizontal, 18).frame(height: 52)
        }
        .background(AppSurface.card(scheme))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Account details", "账号详情"))
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            ProviderIconView(account.providerId, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text(account.name).font(AppFont.heading).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(account.name)
                    if let plan = account.plan { AppTag(text: plan) }
                }
                Text(subtitle).font(AppFont.note).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(subtitle)
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                if account.isRefreshing {
                    ProgressView().controlSize(.small).frame(width: 26, height: 26)
                } else {
                    Button { actions.refresh(account.id) } label: { Image(systemName: "arrow.clockwise") }
                        .help(L("Refresh this account", "刷新这个账号")).accessibilityLabel(L("Refresh this account", "刷新这个账号"))
                }
                Button(action: close) { Image(systemName: "xmark") }
                    .help(L("Close details", "收起详情") + "  Esc").accessibilityLabel(L("Close details", "收起详情"))
            }
            .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true))
        }
    }

    private var subtitle: String {
        let updated = account.updatedAt.map { formatRelativeRefreshTime($0, language: settings.language) + L("", "更新") }
        return [account.providerTitle, account.detail, updated].compactMap { $0?.nilIfBlank }.joined(separator: " · ")
    }

    // MARK: Notice

    /// 有问题时先说结论和能做什么。
    @ViewBuilder
    private var notice: some View {
        switch account.health {
        case .signIn, .failed:
            NoticeBox(tint: account.health == .signIn ? AppSignal.short : AppSignal.fast,
                      title: account.health == .signIn ? L("Sign in again to update", "重新登录后才能更新") : L("Couldn't refresh", "没有刷新成功"),
                      message: AccountProblemText.line(account)) {
                if account.health == .signIn {
                    Button(L("Sign In…", "登录…")) { actions.signIn(account.providerId) }.buttonStyle(AppButtonStyle(kind: .primary, isCompact: true))
                } else {
                    Button(L("Retry", "重试")) { actions.refresh(account.id) }.buttonStyle(AppButtonStyle(kind: .primary, isCompact: true))
                    Button(L("Sign In Again…", "重新登录…")) { actions.signIn(account.providerId) }.buttonStyle(AppButtonStyle(isCompact: true))
                }
            }
        case .fast, .short:
            if let pace = account.tightest?.pace, let verdict = PaceText.verdict(pace) {
                NoticeBox(tint: pace.level.meterColor, title: verdict, message: suggestionText, showsActions: suggestion != nil) {
                    if let suggestion {
                        Button { actions.activate(suggestion.id) } label: { Label(L("Switch to \(suggestion.name)", "换到 \(suggestion.name)"), systemImage: "bolt.fill") }
                            .buttonStyle(AppButtonStyle(kind: .primary, isCompact: true))
                        Button(L("View", "查看")) { actions.show(suggestion.id) }.buttonStyle(AppButtonStyle(isCompact: true))
                    }
                }
            }
        case .loading, .ok:
            EmptyView()
        }
    }

    private var suggestionText: String? {
        guard let suggestion, let pace = suggestion.tightest?.pace else { return nil }
        return L("\(suggestion.name) still has \(PaceText.percent(pace)).", "\(suggestion.name) 还有 \(PaceText.percent(pace))，可以先换过去。")
    }

    // MARK: Facts

    @ViewBuilder
    private var facts: some View {
        VStack(alignment: .leading, spacing: 0) {
            if account.providerId == "codex", let live {
                CodexResetCreditsControl(target: resetTarget(live), knownCount: live.codexResetCreditsAvailableCount,
                                         summaryFetchedAt: live.fetchedAt, refreshUsage: { await refreshAfterReset(live) })
                Divider()
                CodexCreditsBalanceView(value: live.codexCreditsDisplayValue)
                Divider()
            }
            ForEach(metrics) { metric in
                HStack(alignment: .firstTextBaseline, spacing: AppSpace.m) {
                    Text(metric.label).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(metric.value).multilineTextAlignment(.trailing).textSelection(.enabled)
                }
                .font(AppFont.body).padding(.vertical, 9).help(metric.note ?? "")
                Divider()
            }
            if let directory = claudeDirectory {
                HStack(spacing: AppSpace.s) {
                    Text((directory as NSString).abbreviatingWithTildeInPath).font(AppFont.note).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(L("Claude Code configuration", "Claude Code 配置位置"))
                    Spacer(minLength: 0)
                    ClaudeSubscriptionAccountActions(directory: directory, needsReconnect: live?.status == .error).fixedSize()
                }
                .padding(.vertical, 9)
                Divider()
            }
            Toggle(isOn: Binding(get: { account.isPinned }, set: { _ in actions.togglePin(account.id) })) {
                Text(L("Show in menu bar", "固定到菜单栏")).font(AppFont.body).frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).controlSize(.small).padding(.vertical, 9)
        }
    }

    /// 页头已经写了账号、套餐和来源；余额、重置卡也有自己的位置，这里不重复。
    private var metrics: [Metric] {
        let repeated: Set<String> = ["Account", "账号", "Email", "邮箱", "Plan", "计划", "Source", "来源", "Credits", "积分"]
        return (live?.metrics ?? []).filter { !repeated.contains($0.label) && $0.value.nilIfBlank != nil }
    }

    private var claudeDirectory: String? { account.providerId == "claude-subscription" ? live?.sourceFilePath : nil }

    private func modelList(_ models: [ModelInfo]) -> some View {
        VStack(alignment: .leading, spacing: AppSpace.s) {
            Text(L("By model", "按模型")).font(AppFont.bodyStrong)
            ForEach(models) { model in
                HStack(alignment: .firstTextBaseline) {
                    Text(model.label).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(model.value).font(AppFont.number(13, weight: .medium)).lineLimit(1)
                }
                .font(AppFont.body).help(model.note ?? "")
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: AppSpace.s) {
            if account.canSwitch {
                Button { actions.activate(account.id) } label: { Label(L("Switch", "切换"), systemImage: "bolt.fill") }
                    .buttonStyle(AppButtonStyle(kind: suggestion == nil ? .primary : .plain))
            }
            Button { actions.editNote(account.id) } label: { Label(L("Note", "备注"), systemImage: "square.and.pencil") }
                .buttonStyle(AppButtonStyle())
            Spacer(minLength: 0)
            AppMoreMenu { AccountMenu(account: account, actions: actions) }
        }
    }

    // MARK: Codex reset cards

    private func resetTarget(_ provider: ProviderData) -> CodexResetCreditsCoordinator.Target {
        .init(identity: CodexAccountIdentity(accountId: provider.accountId, userId: provider.workspaceUserId),
              credentialID: settings.backendMode == "local" ? ProviderRefreshCoordinator.shared.credentialID(for: provider) : nil,
              label: [provider.accountLabel, provider.workspaceLabel, provider.accountId].compactMap { $0?.nilIfBlank }.joined(separator: " · "),
              isLocal: settings.backendMode == "local")
    }

    private func refreshAfterReset(_ provider: ProviderData) async -> Bool {
        let target = resetTarget(provider)
        guard target.isLocal, let credential = target.credentialID else { return false }
        return await ProviderRefreshCoordinator.shared.refreshCodexAccountAfterReset(credentialId: credential, identity: target.identity)
    }
}

/// 详情里的一条额度窗口：数字、余量条，以及颜色从哪来。
private struct AccountWindowDetail: View {
    let window: AccountSnapshot.Window

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if let pace = window.pace {
                    Text(PaceText.percent(pace)).font(AppFont.number(22)).foregroundStyle(pace.level.textColor)
                } else {
                    Text(window.value).font(AppFont.number(16)).lineLimit(1)
                }
                Text(window.label).font(AppFont.note).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                if let pace = window.pace, let reset = PaceText.resetClock(pace) {
                    Text(reset).font(AppFont.note).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
                }
            }
            if let pace = window.pace { PaceMeter(pace: pace, height: 8) }
            if let line = explanation {
                Text(line).font(AppFont.note).foregroundStyle(window.level == .enough ? .secondary : window.level.textColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 有时间信息就讲进度；没有就用服务商自己的说明，例如「共 1,500 次」。
    private var explanation: String? { window.pace.flatMap { PaceText.comparison($0) } ?? window.note.nilIfBlank }
}

/// 需要处理的事：一句结论、一句说明和操作。
struct NoticeBox<Actions: View>: View {
    let tint: Color
    let title: String
    var message: String?
    var showsActions = true
    @ViewBuilder let actions: () -> Actions
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .bold)).foregroundStyle(tint)
                if let message { Text(message).font(AppFont.body).fixedSize(horizontal: false, vertical: true) }
            }
            if showsActions { HStack(spacing: AppSpace.s) { actions() } }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(tint.opacity(scheme == .dark ? 0.14 : 0.09), in: RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous))
    }
}
