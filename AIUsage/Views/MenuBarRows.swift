import SwiftUI
import QuotaBackend

// MARK: - Provider Section
// 菜单栏中一个服务商分组（标题行 + 该组所有账号行）。

struct MenuBarProviderSection: View {
    let group: ProviderAccountGroup
    /// Codex 代理是否有节点正在生效：由 MenuBarView 统一观察后下传至账号行。
    let codexProxyActive: Bool
    /// Codex 全局统一代理是否启用：由 MenuBarView 统一观察 GlobalProxyManager 后下传。
    let codexGlobalProxyManaged: Bool
    @Binding var activationMessage: String?
    @Binding var activationSuccess: Bool
    @EnvironmentObject var appState: AppState
    @EnvironmentObject private var activation: ProviderActivationManager
    @EnvironmentObject private var refresh: ProviderRefreshCoordinator
    @ObservedObject private var credits = CodexResetCreditsCoordinator.shared
    @State private var lastSwitch: (from: String, to: String)?

    @Environment(\.colorScheme) private var colorScheme

    private var accentColor: Color {
        MenuBarColors.accent(for: group.providerId)
    }

    private var managed: Bool { group.providerId == "codex" && (codexProxyActive || codexGlobalProxyManaged) }

    // CLI 只提供建议。复用已读取的卡片，不在展开菜单时批量请求明细。
    private func suggestedAccount(now: Date) -> String? {
        guard group.providerId == "codex", !managed, group.accounts.count > 1,
              refresh.settings.backendMode == "local" else { return nil }
        let choices = group.accounts.compactMap { entry -> CodexRoutingCandidate? in
            guard let row = entry.liveProvider, refresh.hasFreshLocalQuota(row, now: now),
                  let credential = refresh.credentialID(for: row) else { return nil }
            let target = CodexResetCreditsCoordinator.Target(
                identity: .init(accountId: row.accountId, userId: row.workspaceUserId),
                credentialID: credential, label: "", isLocal: true)
            let state = credits.state(for: target)
            let expiry = !state.listFailed && !state.refreshFailed && state.countInvalidatedAt == nil && !state.isConsuming
                && !state.isRefreshing && state.errorCode != "reset_ambiguous"
                && (credits.availableCount(for: target, summaryCount: row.codexResetCreditsAvailableCount, summaryFetchedAt: row.fetchedAt) ?? 0) > 0
                && now.timeIntervalSince(state.listFetchedAt ?? .distantPast) <= 900
                ? state.list?.sortedCredits.first(where: { credits.canConsume($0, for: target) })?.expirationDate : nil
            return CodexRoutingCandidate(id: entry.id, remaining: row.remainingPercent,
                windows: row.windows.map { ($0.remainingPercent, $0.resetAt.flatMap(SharedFormatters.parseISO8601)) },
                nextReset: row.nextResetAt.flatMap(SharedFormatters.parseISO8601), creditExpiry: expiry, now: now)
        }
        return choices.min(by: CodexRoutingCandidate.preferred)?.id
    }

    var body: some View {
        let current = managed ? nil : group.accounts.first(where: activation.isActiveAccount)
        let suggested = suggestedAccount(now: Date())
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 4)

            ForEach(group.accounts) { entry in
                MenuBarAccountRow(
                    entry: entry,
                    providerId: group.providerId,
                    accentColor: accentColor,
                    codexProxyActive: codexProxyActive,
                    codexGlobalProxyManaged: codexGlobalProxyManaged,
                    activationMessage: $activationMessage,
                    activationSuccess: $activationSuccess,
                    recommended: suggested == entry.id,
                    onActivated: { lastSwitch = current.map { ($0.id, entry.id) } }
                )
                .environmentObject(appState)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.04 : 0.025))
        )
        .padding(.vertical, 2)
    }

    private var sectionHeader: some View {
        HStack(spacing: 8) {
            ProviderIconView(group.providerId, size: 16)

            Text(group.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)

            if group.accounts.count > 1 {
                Text("\(group.accounts.count)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(Capsule())
            }

            Spacer()

            if !managed, let change = lastSwitch,
               group.accounts.contains(where: { $0.id == change.to && activation.isActiveAccount($0) }),
               let previous = group.accounts.first(where: { $0.id == change.from }), activation.canSwitch(to: previous) {
                Button(L("Undo switch", "撤销切换")) {
                    do {
                        try activation.activateAccount(entry: previous)
                        lastSwitch = nil
                        activationSuccess = true
                        activationMessage = L("Switch undone", "已撤销切换")
                    } catch {
                        activationSuccess = false
                        activationMessage = SensitiveDataRedactor.redactedMessage(for: error)
                    }
                }
                .font(.caption).buttonStyle(.borderless)
            }
            if let channel = group.channel {
                Text(channel.uppercased())
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

// MARK: - Multi-Window Quota Bar

struct MenuBarQuotaBar: View {
    let window: QuotaWindow
    @EnvironmentObject private var appState: AppState
    @Environment(\.colorScheme) private var colorScheme

    private var isUnlimited: Bool {
        window.remainingPercent == nil
    }

    private var percent: Double {
        min(max(window.displayRemainingPercent, 0), 100)
    }

    private var barColor: Color {
        isUnlimited ? Color.secondary.opacity(0.55) : MenuBarHelpers.quotaColor(percent)
    }

    private var trackColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(window.label)
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 2)

                if isUnlimited {
                    Image(systemName: "infinity")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(barColor)
                } else {
                    Text("\(Int(percent))%")
                        .font(.system(size: 8, weight: .bold, design: .rounded))
                        .foregroundStyle(barColor)
                }
            }

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(trackColor)
                RoundedRectangle(cornerRadius: 2)
                    .fill(barColor)
                    .scaleEffect(x: isUnlimited ? 1 : max(percent / 100, 0.001), y: 1, anchor: .leading)
            }
            .frame(height: 4)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 2))

            resetLine
        }
    }

    // 额度刷新倒计时：每分钟自适应刷新，按紧急度（<1h 红 / <6h 橙）染色。
    @ViewBuilder
    private var resetLine: some View {
        if window.resetAt != nil {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                if let resetText = QuotaResetFormatter.compactText(
                    resetAt: window.resetAt,
                    language: appState.language,
                    now: context.date
                ) {
                    HStack(spacing: 2) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 7, weight: .semibold))
                        Text(resetText)
                            .font(.system(size: 8, weight: .medium, design: .rounded))
                            .lineLimit(1)
                    }
                    .foregroundStyle(QuotaResetFormatter.highlightColor(
                        resetAt: window.resetAt,
                        now: context.date
                    ))
                }
            }
        }
    }
}
