import AgentTools
import QuotaBackend
import SwiftUI

/// 四个客户端现在用谁、还剩多少。要用完时直接给出换过去的按钮。
struct DashboardLanes: View {
    let isWide: Bool
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var accounts = AccountsModel.shared
    @ObservedObject private var proxyVM = ProxyViewModel.shared
    @ObservedObject private var openCode = OpenCodeNodeStore.shared
    @ObservedObject private var globalCodex = GlobalProxyManager.codex
    @ObservedObject private var globalClaude = GlobalProxyManager.claude
    @ObservedObject private var globalOpenCode = GlobalProxyManager.opencode
    @ObservedObject private var balances = NodeBalanceStore.shared
    @State private var harness: HarnessLane?
    @State private var flash: AppFlash?
    @Environment(\.quotaShowsUsed) private var showsUsed
    private var stats = StatsPageModel.shared

    init(isWide: Bool) { self.isWide = isWide }

    private struct HarnessLane { let route: HarnessRoute; let balance: APIKeyBalanceTarget? }

    fileprivate struct Lane: Identifiable {
        let client: MenuBarClient
        /// 正在用的账号或节点；nil 表示没有由 AIUsage 接管。
        var owner: String?
        var account: AccountSnapshot?
        var suggestion: AccountSnapshot?
        var balance: APIKeyBalanceTarget?
        var id: String { client.id }
    }

    var body: some View {
        let lanes = lanes
        if !lanes.isEmpty {
            let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: isWide ? lanes.count : min(2, lanes.count))
            LazyVGrid(columns: columns, spacing: 0) {
                ForEach(Array(lanes.enumerated()), id: \.element.id) { index, lane in
                    cell(lane)
                        .overlay(alignment: .leading) { if index % columns.count > 0 { Rectangle().fill(.separator).frame(width: 1) } }
                        .overlay(alignment: .top) { if index >= columns.count { Rectangle().fill(.separator).frame(height: 1) } }
                }
            }
            .appPanel()
            .appFlashOverlay(flash)
            .onAppear(perform: loadHarness)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in loadHarness() }
        }
    }

    private func cell(_ lane: Lane) -> some View {
        let pace = lane.account?.tightest?.pace
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: AppSpace.s) {
                ProviderIconView(lane.client.icon, size: 18)
                Text(lane.client.title).font(AppFont.bodyStrong)
                Spacer(minLength: 4)
                if let next = lane.suggestion {
                    Button { switchTo(next) } label: { Label(L("Use \(next.name)", "换到 \(next.name)"), systemImage: "bolt.fill").lineLimit(1) }
                        .buttonStyle(AppButtonStyle(kind: .tinted, isCompact: true))
                } else {
                    Button { AppState.shared.selectedSection = lane.client.section } label: { Image(systemName: "chevron.right") }
                        .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true))
                        .help(L("Open \(lane.client.title)", "打开 \(lane.client.title)")).accessibilityLabel(L("Open \(lane.client.title)", "打开 \(lane.client.title)"))
                }
            }
            .frame(height: 26)
            VStack(alignment: .leading, spacing: 2) {
                headline(lane, pace: pace)
                Text(lane.owner ?? L("Not managed by AIUsage", "没有由 AIUsage 接管")).font(AppFont.note).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(lane.owner ?? "")
            }
            if let pace { PaceMeter(pace: pace, height: 7) } else { Color.clear.frame(height: 7) }
            Text(note(lane, pace: pace)).font(.system(size: 12, weight: pace?.level == .short ? .medium : .regular))
                .foregroundStyle(pace.map { $0.level == .enough ? Color.secondary : $0.level.textColor } ?? .secondary)
                .lineLimit(2, reservesSpace: false)
        }
        .padding(.horizontal, 18).padding(.vertical, 15)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: lane.balance?.cacheKey) { if let target = lane.balance { await balances.refresh(target) } }
        .accessibilityElement(children: .contain).accessibilityLabel(lane.client.title)
    }

    private func headline(_ lane: Lane, pace: QuotaPace?) -> some View {
        let (value, unit): (String, String) = if let pace, let window = lane.account?.tightest {
            (showsUsed ? "\(Int((100 - pace.remaining).rounded()))%" : PaceText.percent(pace),
             showsUsed ? L("used · \(window.label)", "\(window.label)已用") : L("left · \(window.label)", "\(window.label)剩余"))
        } else if let amount = amount(lane) {
            (NodeBalancePresentation.money(amount), amount.scope == .account ? L("balance", "账号余额") : L("key limit left", "Key 限额剩余"))
        } else if let today = today(lane.client) {
            (formatCurrencyCompact(today.cost), L("today", "今天"))
        } else {
            ("—", "")
        }
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(value).font(AppFont.figure).foregroundStyle(pace?.level.textColor ?? .primary).lineLimit(1).minimumScaleFactor(0.6)
            Text(unit).font(AppFont.note).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func note(_ lane: Lane, pace: QuotaPace?) -> String {
        if let account = lane.account, account.health.needsAction { return AccountProblemText.line(account) }
        if let pace {
            let back = PaceText.untilReset(pace).map { L("back in \($0)", "\($0)后恢复") }
            if let verdict = PaceText.verdict(pace) { return [verdict, pace.remaining < 0.5 ? nil : back].compactMap { $0 }.joined(separator: L(", ", "，")) }
            return PaceText.resetClock(pace).map { L("Enough until then · \($0)", "够用到 \($0)") } ?? L("Enough", "够用")
        }
        guard let today = today(lane.client) else { return amount(lane) == nil ? L("No balance reported", "没有余额信息") : L("Billed to this balance", "从这个余额扣费") }
        guard today.tokens > 0 else { return L("Nothing used today", "今天还没用") }
        let tokens = formatCompactNumber(Double(today.tokens))
        return today.cost > 0 && amount(lane) != nil
            ? L("\(formatCurrencyCompact(today.cost)) today, \(tokens) tokens", "今天用了 \(formatCurrencyCompact(today.cost))，\(tokens) tokens")
            : L("\(tokens) tokens today", "今天 \(tokens) tokens")
    }

    private func amount(_ lane: Lane) -> APIKeyBalanceAmount? {
        let amounts = lane.balance.flatMap { balances.results[$0.cacheKey]?.amounts } ?? []
        return (amounts.first { $0.scope == .account && $0.remaining != 0 } ?? amounts.first).flatMap { $0.remaining == nil ? nil : $0 }
    }

    private func today(_ client: MenuBarClient) -> StatsDataAdapter.OverallStats? {
        let family: StatsDataAdapter.SourceFamily? = switch client {
        case .codex: .codex
        case .claude: .claude
        case .opencode: .opencode
        case .harness: nil
        }
        return family.flatMap { stats.snapshot?.scope(family: $0, track: .combined).overall[.today] }
    }

    // MARK: Lanes

    private var lanes: [Lane] {
        MenuBarClient.allCases.compactMap { client in
            guard !settings.hiddenSidebarSections.contains(client.section.rawValue) else { return nil }
            switch client {
            case .codex: return codexLane
            case .claude: return claudeLane
            case .opencode: return openCodeLane
            case .harness:
                guard let harness else { return nil }
                let owner = [harness.route.name, harness.route.model].compactMap { $0 }.joined(separator: " · ").nilIfBlank
                return Lane(client: .harness, owner: owner ?? L("Harness preset", "Harness 预设"), balance: harness.balance)
            }
        }
    }

    private var codexLane: Lane {
        if globalCodex.isEnabled { return nodeLane(.codex, id: globalCodex.activeNodeId) }
        if let id = proxyVM.activatedId(isCodex: true) { return nodeLane(.codex, id: id) }
        let group = accounts.groups.first { $0.providerId == "codex" }
        guard let active = group?.accounts.first(where: \.isActive) else { return Lane(client: .codex) }
        return Lane(client: .codex, owner: line(active), account: active, suggestion: group?.suggestion)
    }

    /// Claude 没有接管时用的是自己的订阅登录：取默认配置目录对应的账号。
    private var claudeLane: Lane {
        if globalClaude.isEnabled { return nodeLane(.claude, id: globalClaude.activeNodeId) }
        let group = accounts.groups.first { $0.providerId == "claude-subscription" }?.accounts ?? []
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude").path
        let account = group.first { accounts.entries[$0.id]?.liveProvider?.sourceFilePath == home } ?? (group.count == 1 ? group.first : nil)
        return Lane(client: .claude, owner: account.map(line), account: account)
    }

    private var openCodeLane: Lane {
        if globalOpenCode.isEnabled, let node = openCode.nodes.first(where: { $0.id == globalOpenCode.activeNodeId }) { return openCodeLane(node) }
        return openCode.activeNode.map(openCodeLane) ?? Lane(client: .opencode)
    }

    private func openCodeLane(_ node: OpenCodeNode) -> Lane {
        Lane(client: .opencode, owner: [node.displayName, node.effectiveDefaultModel].compactMap(\.nilIfBlank).joined(separator: " · "),
             balance: APIKeyBalanceTarget(baseURL: node.baseURL, apiKey: node.apiKey))
    }

    private func nodeLane(_ client: MenuBarClient, id: String?) -> Lane {
        guard let node = proxyVM.configurations.first(where: { $0.id == id }) else { return Lane(client: client, owner: L("Global proxy", "全局代理")) }
        let isDirect = node.nodeType == .anthropicDirect
        return Lane(client: client, owner: [node.name, node.defaultModel].compactMap(\.nilIfBlank).joined(separator: " · "),
                    balance: APIKeyBalanceTarget(baseURL: isDirect ? node.anthropicBaseURL : node.upstreamBaseURL,
                                                 apiKey: isDirect ? node.anthropicAPIKey : node.upstreamAPIKey))
    }

    private func line(_ account: AccountSnapshot) -> String { [account.name, account.plan].compactMap { $0 }.joined(separator: " · ") }

    private func loadHarness() {
        guard FileManager.default.fileExists(atPath: HarnessHome.path), let profile = try? HarnessProfile(name: "web") else { harness = nil; return }
        let node = profile.nodes.first { $0.id == profile.defaultProvider }
        let balance = profile.usesAccount ? profile.accountBalance()
            : node.flatMap { node in profile.key(for: node).flatMap { APIKeyBalanceTarget(baseURL: node.baseURL, apiKey: $0) } }
        harness = .init(route: .current(), balance: balance)
    }

    private func switchTo(_ account: AccountSnapshot) {
        if let result = accounts.activate(account.id) { AppFlashPresenter.present(result, into: $flash) }
    }
}
