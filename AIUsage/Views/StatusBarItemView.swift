import SwiftUI
import Combine
import QuotaBackend

private struct StatusBarMetrics {
    let appState = AppState.shared
    let settings = AppSettings.shared

    private var metricType: MenuBarMetricType { settings.menuBarMetricType }
    private var pinnedQuotaIds: Set<String> { settings.menuBarPinnedQuotaAccountIds }
    private var pinnedCostIds: Set<String> { settings.menuBarPinnedCostSourceIds }

    var items: [StatusBarMetricItem] {
        var result: [StatusBarMetricItem] = []

        if metricType.showsQuota {
            result.append(contentsOf: quotaItems)
        }
        if metricType.showsCost {
            result.append(contentsOf: costItems)
        }

        if settings.showMenuBarOutputRate && settings.menuBarDisplayMode != .iconOnly {
            result.append(StatusBarMetricItem(id: "proxy-speed", providerId: "proxy",
                kind: .speed(latestRate.text + " tok/s"), icon: "waveform.path.ecg"))
        }
        return result
    }

    private var latestRate: OutputRate {
        var samples = ProxyViewModel.shared.recentLogs.values.compactMap { $0.last }.map { ($0.timestamp, $0.outputRate) }
        if let log = OpenCodeProxyRuntime.shared.requestLogs.first { samples.append((log.timestamp, log.outputRate)) }
        let cpa = GatewayTrafficMonitor.shared
        if cpa.enabled, let item = cpa.records.first { samples.append((item.date, item.rate)) }
        guard let latest = samples.max(by: { $0.0 < $1.0 }), abs(latest.0.timeIntervalSinceNow) <= 300 else { return OutputRate() }
        return latest.1
    }

    private var quotaItems: [StatusBarMetricItem] {
        let hidden = settings.hiddenSidebarSections
        let groups = appState.providerAccountGroups
        let layout = settings.menuBarQuotaLayout
        guard layout == .active || !pinnedQuotaIds.isEmpty else { return [] }
        var all: [StatusBarMetricItem] = []

        for group in groups {
            guard !AgentVisibility.isProviderHidden(group.providerId, hidden: hidden) else { continue }
            for entry in group.accounts where entry.isConnected {
                guard AgentVisibility.isQuotaAccount(
                    providerId: group.providerId,
                    category: entry.liveProvider?.category
                ) else { continue }
                if layout == .active {
                    guard appState.isActiveAccount(entry) else { continue }
                    if group.providerId == "codex",
                       GlobalProxyManager.codex.isEnabled || ProxyViewModel.shared.activatedId(isCodex: true) != nil { continue }
                } else if !pinnedQuotaIds.contains(entry.id) { continue }
                guard let provider = entry.liveProvider,
                      let quota = appState.refreshCoordinator.displayedQuota(for: provider) else { continue }

                all.append(StatusBarMetricItem(
                    id: entry.id,
                    providerId: group.providerId,
                    kind: .quota(quota, stale: appState.refreshCoordinator.isQuotaStale(provider),
                                 level: max(AccountsModel.level(of: provider, observedAt: appState.refreshCoordinator.accountRefreshDate(for: provider)),
                                            QuotaPace.level(remaining: quota))),
                    icon: nil
                ))
            }
        }

        let order = settings.menuBarQuotaOrder
        all.sort { (order.firstIndex(of: $0.id) ?? Int.max) < (order.firstIndex(of: $1.id) ?? Int.max) }
        guard layout == .compact || layout == .lowest else { return all }
        var seen = Set<String>()
        var result: [StatusBarMetricItem] = []
        for first in all where seen.insert(first.providerId).inserted {
            let group = all.filter { $0.providerId == first.providerId }
            if layout == .lowest {
                if let lowest = group.min(by: { $0.kind.sortQuota < $1.kind.sortQuota }) { result.append(lowest) }
            } else if settings.menuBarDisplayMode == .iconOnly {
                result.append(first)
            } else {
                result += group.enumerated().map { offset, item in
                    var row = item
                    row.continuesGroup = offset > 0
                    return row
                }
            }
        }
        return result
    }

    private var costItems: [StatusBarMetricItem] {
        let hidden = settings.hiddenSidebarSections
        let groups = appState.providerAccountGroups
        var all: [StatusBarMetricItem] = []

        for group in groups {
            guard !AgentVisibility.isProviderHidden(group.providerId, hidden: hidden) else { continue }
            for entry in group.accounts where entry.isConnected {
                guard AgentVisibility.isCostAccount(
                    providerId: group.providerId,
                    category: entry.liveProvider?.category
                ) else { continue }
                guard pinnedCostIds.contains(entry.id) else { continue }
                guard let summary = entry.liveProvider?.costSummary else { continue }

                let config = settings.costSourceConfig(for: entry.id)
                guard let kind = costKindFromSummary(summary: summary, config: config) else { continue }

                all.append(StatusBarMetricItem(
                    id: entry.id,
                    providerId: group.providerId,
                    kind: kind,
                    icon: nil
                ))
            }
        }

        if pinnedCostIds.contains("proxy-stats") {
            let config = settings.costSourceConfig(for: "proxy-stats")
            let stats = ProxyViewModel.shared.overallStats(
                nodeFilter: nil,
                modelFilter: nil,
                since: config.period.sinceDate()
            )
            let hasValue = config.metric == .cost ? stats.cost > 0 : stats.tokens > 0
            if hasValue {
                let kind: StatusBarMetricItem.Kind = config.metric == .cost
                    ? .cost(formatCurrencyCompact(stats.cost))
                    : .tokens(formatCompactNumber(Double(stats.tokens)))
                all.append(StatusBarMetricItem(
                    id: "proxy-stats",
                    providerId: "proxy",
                    kind: kind,
                    icon: "point.3.connected.trianglepath.dotted"
                ))
            }
        }

        return all
    }

    private func costKindFromSummary(summary: CostSummary, config: MenuBarCostSourceConfig) -> StatusBarMetricItem.Kind? {
        let period: CostPeriod?
        switch config.period {
        case .today:   period = summary.today
        case .week:    period = summary.week
        case .month:   period = summary.month
        case .overall: period = summary.overall
        }
        guard let period else { return nil }
        switch config.metric {
        case .cost:   return .cost(formatCurrencyCompact(period.usd))
        case .tokens:
            guard let tokens = period.tokens else { return nil }
            return .tokens(formatCompactNumber(Double(tokens)))
        }
    }
}

struct StatusBarItemView: View, Equatable {
    static let recommendedMaxAccounts = 4

    private let items: [StatusBarMetricItem]
    private let displayMode: MenuBarDisplayMode
    private let colorScheme: ColorScheme

    /// 每块屏幕由原生按钮按同一份内容自动排版，不把某块屏幕的按钮宽度带入内容测量。
    static func bind(to button: NSStatusBarButton) -> AnyCancellable {
        button.imagePosition = .imageOnly
        let proxyChanges = ProxyViewModel.shared.objectWillChange.filter {
            AppSettings.shared.menuBarPinnedCostSourceIds.contains("proxy-stats") || AppSettings.shared.showMenuBarOutputRate
        }
        let speedChanges = OpenCodeProxyRuntime.shared.$requestLogs.map { _ in () }
            .merge(with: GatewayTrafficMonitor.shared.$records.map { _ in () }, GatewayTrafficMonitor.shared.$enabled.map { _ in () })
            .filter { AppSettings.shared.showMenuBarOutputRate }
            .eraseToAnyPublisher()
        let observedChanges = proxyChanges.merge(with: speedChanges).eraseToAnyPublisher()
        let loginChanges = ProxyViewModel.shared.$activatedCodexConfigId.removeDuplicates().dropFirst()
            .filter { _ in AppSettings.shared.menuBarQuotaLayout == .active }.map { _ in () }
        // AppState 已转发账号、额度刷新和设置变化。合并同一轮更新，只绘制有变化的内容。
        return AppState.shared.objectWillChange
            .merge(with: GlobalProxyManager.codex.objectWillChange, loginChanges)
            .merge(with: Timer.publish(every: 60, tolerance: 6, on: .main, in: .common).autoconnect().map { _ in () })
            .merge(with: observedChanges, button.publisher(for: \.effectiveAppearance, options: [.new]).map { _ in () })
            .throttle(for: .milliseconds(100), scheduler: RunLoop.main, latest: true)
            .prepend(())
            .map { _ in
                let metrics = StatusBarMetrics()
                return Self(
                    items: metrics.items,
                    displayMode: metrics.settings.menuBarDisplayMode,
                    colorScheme: button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
                )
            }
            .removeDuplicates()
            .sink { [weak button] content in
                let renderer = ImageRenderer(content: content.environment(\.colorScheme, content.colorScheme))
                // 以点为单位保留原尺寸，切屏时不依赖活动显示器的缩放倍率。
                renderer.scale = 2
                guard let image = renderer.nsImage else { return }
                image.isTemplate = content.items.isEmpty
                button?.image = image
                button?.setAccessibilityLabel(content.accessibilityText)
            }
    }

    /// 设置页的预览，和菜单栏用同一份内容。
    static func preview(_ scheme: ColorScheme) -> Self {
        let metrics = StatusBarMetrics()
        return Self(items: metrics.items, displayMode: metrics.settings.menuBarDisplayMode, colorScheme: scheme)
    }

    private var accessibilityText: String {
        (["AIUsage"] + items.map { "\($0.providerId) \($0.kind.text)" }).joined(separator: ", ")
    }

    var body: some View {
        if items.isEmpty {
            fallbackIcon
        } else {
            HStack(spacing: 4) {
                ForEach(items.indices, id: \.self) { index in
                    if index > 0 && !items[index].continuesGroup { statusBarDivider }
                    statusBarEntry(items[index])
                }
            }
            .fixedSize()
        }
    }

    // MARK: - Subviews

    private var fallbackIcon: some View {
        Image("MenuBarIcon")
            .renderingMode(.template)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: 18, height: 18)
    }

    private var statusBarDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.2))
            .frame(width: 1, height: 14)
            .padding(.horizontal, 2)
    }

    @ViewBuilder
    private func statusBarEntry(_ item: StatusBarMetricItem) -> some View {
        HStack(spacing: 4) {
            if displayMode != .metricOnly && !item.continuesGroup {
                if let icon = item.icon {
                    Image(systemName: icon)
                        .font(.system(size: 13))
                } else {
                    StatusBarProviderIcon(providerId: item.providerId, size: 16)
                }
            }

            if displayMode != .iconOnly {
                Text(item.kind.text)
                    .font(.system(size: 12.5, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(item.color)
            }
        }
    }

}

// MARK: - Data

private struct StatusBarMetricItem: Equatable {
    let id: String
    let providerId: String
    let kind: Kind
    let icon: String?

    var continuesGroup = false

    enum Kind: Equatable {
        case quota(Double, stale: Bool, level: QuotaPace.Level)
        case cost(String)
        case tokens(String)
        case speed(String)

        var sortQuota: Double {
            guard case let .quota(value, stale, _) = self else { return .infinity }
            return stale ? 101 + value : value
        }

        var text: String {
            switch self {
            case .quota(let percent, let stale, _): return (stale ? "≈" : "") + "\(Int(percent))%"
            case .cost(let text), .tokens(let text), .speed(let text): return text
            }
        }

    }

    /// 百分比和余量条同色，金额用所属客户端的颜色。
    var color: Color {
        switch kind {
        case .quota(_, let stale, let level): stale ? .secondary : level == .enough ? AppSignal.good : level.textColor
        case .cost, .tokens: StatsDataAdapter.SourceFamily(costSource: providerId)?.textTint ?? .primary
        case .speed: .primary
        }
    }
}

// MARK: - Status Bar Provider Icon

struct StatusBarProviderIcon: View {
    let providerId: String
    let size: CGFloat

    private var assetName: String { ProviderIconView.assetName(for: providerId) }

    var body: some View {
        Group {
            if let img = NSImage(named: assetName) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "app.fill")
                    .font(.system(size: size * 0.8))
            }
        }
        .frame(width: size, height: size)
    }
}
