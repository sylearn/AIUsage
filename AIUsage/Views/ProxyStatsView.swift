import SwiftUI
import Charts
import QuotaBackend

// MARK: - ProxyStatsView
// 用量统计页主视图。数据源为各产品的本地永久账本（通过 StatsDataAdapter 聚合），
// 与仪表盘热力图/概览共享同一口径。Claude 同时包含代理费用与 Code 非代理 Token。
// 页面只观察 StatsPageModel（后台预先算好全部「数据源 × 轨道」组合），
// 不再订阅 ProviderRefreshCoordinator / AppState，刷新状态变化与无关设置变化都不会让本页重算。

struct ProxyStatsView: View {
    @Environment(\.colorScheme) var colorScheme

    // 统一控制台口径：metric（费用/Tokens）与 period（今日/本周/本月/全部）全页共用，均持久化。
    @AppStorage(DefaultsKey.proxyStatsMetric) var metric: StatMetric = .cost
    @AppStorage(DefaultsKey.proxyStatsPeriod) var period: DistributionPeriod = .overall
    @AppStorage(DefaultsKey.proxyStatsFamily) var familyRaw: String = SourceFamily.all.rawValue
    @AppStorage(DefaultsKey.proxyStatsTrack) var trackRaw: String = UsageTrack.combined.rawValue
    /// 首帧沿用上次测得的宽度（页面每次进入都会重建），避免先竖排、测到宽度后再整体翻转为并排。
    @State var contentWidth: CGFloat = StatsPageModel.shared.lastContentWidth

    // MARK: - Types

    enum StatMetric: String, CaseIterable { case cost, tokens }

    enum SourceFamily: String, CaseIterable {
        case all, claude, codex, opencode, antigravity

        var adapterFamily: StatsDataAdapter.SourceFamily {
            switch self {
            case .all:         return .all
            case .claude:      return .claude
            case .codex:       return .codex
            case .opencode:    return .opencode
            case .antigravity: return .antigravity
            }
        }

        /// 对应的 agent（用于侧边栏隐藏联动）；`.all` 无对应 agent。
        var agentKind: AgentKind? {
            switch self {
            case .all:         return nil
            case .claude:      return .claude
            case .codex:       return .codex
            case .opencode:    return .opencode
            case .antigravity: return nil
            }
        }
    }

    // MARK: - Data

    private var model: StatsPageModel { StatsPageModel.shared }

    /// 管线最新结果；nil = 尚未完成首次计算。隐藏 agent 的 provider 已在管线输入端剔除。
    var page: StatsPageSnapshot? { model.snapshot }

    /// 用户在侧边栏隐藏的 section（隐藏 agent 据此从本页彻底剔除）。
    private var hiddenSections: Set<String> { page?.hiddenSections ?? [] }

    func hasProviders(_ family: SourceFamily) -> Bool {
        page?.presentFamilies.contains(family.adapterFamily) ?? false
    }

    /// 数据源分段仅列出未隐藏的 agent（「综合」常驻）。
    var visibleSourceFamilies: [SourceFamily] {
        SourceFamily.allCases.filter { family in
            guard let agent = family.agentKind else { return true }
            return AgentVisibility.isVisible(agent, hidden: hiddenSections)
        }
    }

    /// 持久化选中的家族若其 agent 已被隐藏，则回退到「综合」（不改写偏好，取消隐藏后自动恢复）。
    var sourceFamily: SourceFamily {
        let stored = SourceFamily(rawValue: familyRaw) ?? .all
        if let agent = stored.agentKind, AgentVisibility.isHidden(agent, hidden: hiddenSections) {
            return .all
        }
        return stored
    }

    var familyBinding: Binding<SourceFamily> {
        Binding(get: { sourceFamily }, set: { familyRaw = $0.rawValue })
    }

    var selectedTrack: UsageTrack {
        UsageTrack(storedRawValue: trackRaw)
    }

    var trackBinding: Binding<UsageTrack> {
        Binding(get: { selectedTrack }, set: { trackRaw = $0.rawValue })
    }

    /// Claude / Codex 共用代理与非代理两轨。
    var effectiveTrack: UsageTrack {
        sourceFamily == .codex || sourceFamily == .claude ? selectedTrack : .combined
    }

    /// 综合页不按轨过滤；Claude / Codex 的单选页显示轨道。
    var showsTrackPicker: Bool {
        (sourceFamily == .codex && hasProviders(.codex))
            || (sourceFamily == .claude && hasProviders(.claude))
    }

    /// 非代理轨不监控价格 → 选「非代理」轨时全页隐藏费用相关 UI（费用 tile / 费用-Tokens 切换 /
    /// 费用列 / 按费用的占比与饼图），只呈现 token 用量。其它轨道正常显示费用。
    var showsCost: Bool {
        effectiveTrack != .nonProxy
    }

    /// 隐藏费用时（非代理轨），分布/详情/趋势一律按 Tokens 口径（不改持久化的 metric 偏好）。
    var effectiveMetric: StatMetric {
        showsCost ? metric : .tokens
    }

    /// 当前「数据源 × 轨道」的全部派生数据：管线已预先算好，这里只是一次字典查找。
    var scope: StatsScopeData {
        page?.scope(family: sourceFamily.adapterFamily, track: effectiveTrack) ?? .empty
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            if let page {
                if page.hasLocalProviders {
                    statsContent(page: page, scope: scope)
                } else {
                    emptyState
                }
            } else {
                loadingState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // 热力图 tooltip 由悬停格经 anchorPreference 上报，本页 body 不持有悬停状态。
        .heatmapTooltipOverlay()
        .appPageChrome(colorScheme)
        .onAppear { model.start() }
        .onPreferenceChange(StatsContentWidthKey.self) { newWidth in
            if abs(newWidth - contentWidth) > 8 {
                contentWidth = newWidth
            }
        }
        .onChange(of: contentWidth) { _, width in
            model.lastContentWidth = width
        }
    }

    private func statsContent(page: StatsPageSnapshot, scope: StatsScopeData) -> some View {
        let trend = effectiveMetric == .cost ? scope.trendByCost : scope.trendByTokens
        let colorMap = buildModelColorMap(from: trend.rankedModels)

        // 只有 5 个区块，LazyVStack 没有收益，反而在高度变化时多一层估算；用普通 VStack。
        return ScrollView {
            VStack(spacing: 16) {
                controlDeck
                if sourceFamily == .claude, effectiveTrack != .proxy,
                   let unverified = page.claudeUnverifiedTokens {
                    Text(L("History: \(unverified) tokens awaiting source verification · excluded from totals",
                           "历史中 \(unverified) Token 来源待确认 · 未计入合计"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                // 各区块为独立 Equatable 视图：输入不变时 SwiftUI 直接跳过，不随页面其它状态重绘。
                StatsSummaryStrip(
                    overall: scope.overall[period],
                    range: scope.dataRange,
                    showsCost: showsCost,
                    costTitle: "\(sourceFamily == .claude ? L("Proxy cost", "代理费用") : L("Cost", "费用")) · \(period.label)",
                    tokensTitle: "Tokens · \(period.label)"
                )
                .equatable()
                heatmapSection(scope: scope)
                StatsModelInsights(
                    rows: effectiveMetric == .cost ? scope.rowsByCost[period] : scope.rowsByTokens[period],
                    colorMap: colorMap,
                    sparklines: trend.sparklines,
                    metric: effectiveMetric,
                    showsCost: showsCost,
                    contextLabel: distributionContextLabel,
                    stacked: usesStackedInsightsLayout,
                    splitDistributionWidth: splitDistributionWidth,
                    allModels: scope.allModels
                )
                .equatable()
            }
            .padding(20)
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .preference(key: StatsContentWidthKey.self, value: proxy.size.width)
                }
            )
        }
    }

    // MARK: - Loading / Empty State

    /// 仅在管线首次计算完成前短暂出现（模型随主窗口启动，通常进入本页时结果已就绪）。
    private var loadingState: some View {
        ProgressView()
            .controlSize(.small)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(.system(size: 48))
                .foregroundStyle(.tertiary)
            Text(L("No usage data", "暂无用量数据"))
                .font(.title3.weight(.medium))
                .foregroundStyle(.secondary)
            Text(L("Local usage from Claude Code, Codex or OpenCode appears here.",
                   "Claude Code、Codex 或 OpenCode 的本地用量会显示在这里。"))
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Control Deck
    // 统一控制台：左「数据源」（家族 + Codex 轨道），右「视图」（时间段 + 费用/Tokens）。
    // 使用自定义等宽分段控件，避免原生 segmented picker 在 Codex 组合下被压缩变形。

    var controlDeck: some View {
        Group {
            if usesStackedControlLayout {
                VStack(alignment: .leading, spacing: 9) {
                    controlCluster(L("Source", "数据源"), systemImage: "square.stack.3d.up") { scopeControls }
                    controlCluster(L("View", "视图"), systemImage: "slider.horizontal.3") { lensControls }
                }
            } else {
                wideControlDeck
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AppSurface.card(colorScheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(AppStroke.card(colorScheme), lineWidth: 1)
        )
    }

    private var wideControlDeck: some View {
        HStack(alignment: .center, spacing: 18) {
            controlCluster(L("Source", "数据源"), systemImage: "square.stack.3d.up") { scopeControls }
            Spacer(minLength: 12)
            controlCluster(L("View", "视图"), systemImage: "slider.horizontal.3") { lensControls }
        }
    }

    /// 何时把「数据源 / 视图」两簇竖排：宽度不足以左右并排时。Codex 选中时多出轨道选择器，所需宽度更大。
    private var usesStackedControlLayout: Bool {
        let needed: CGFloat = showsTrackPicker ? 1080 : 880
        return contentWidth == 0 || contentWidth < needed
    }

    private func controlCluster<Content: View>(
        _ title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 9) {
            Label(title, systemImage: systemImage)
                .font(.caption2.weight(.semibold))
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.secondary)
                .frame(width: 62, alignment: .leading)

            content()
        }
    }

    // 控制簇内的两个分段控件：窄宽下用 ViewThatFits 自动从「并排」回退为「上下两行」，永不横向溢出。
    private var familyControl: some View {
        StatsSegmentedControl(
            visibleSourceFamilies,
            selection: familyBinding,
            segmentWidth: 84,
            tint: .indigo
        ) { family in
            switch family {
            case .all: return L("Combined", "综合")
            case .claude: return "Claude"
            case .codex: return "Codex"
            case .opencode: return "OpenCode"
            case .antigravity: return "Antigravity"
            }
        }
    }

    @ViewBuilder
    private var trackControl: some View {
        if showsTrackPicker {
            StatsSegmentedControl(
                UsageTrack.allCases,
                selection: trackBinding,
                segmentWidth: 66,
                tint: .teal
            ) { track in
                track.label
            }
            .help(L("Proxy: frozen costs. Non-Proxy: local tokens only.",
                    "代理：冻结费用。非代理：仅统计本地 Token。"))
        }
    }

    private var scopeControls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { familyControl; trackControl }
            VStack(alignment: .leading, spacing: 6) { familyControl; trackControl }
        }
    }

    private var periodControl: some View {
        StatsSegmentedControl(
            DistributionPeriod.allCases,
            selection: $period,
            segmentWidth: 50,
            tint: .blue
        ) { period in
            period.label
        }
    }

    @ViewBuilder
    private var metricControl: some View {
        if showsCost {
            StatsSegmentedControl(
                StatMetric.allCases,
                selection: $metric,
                segmentWidth: 64,
                tint: .orange
            ) { metric in
                switch metric {
                case .cost: return L("Cost", "费用")
                case .tokens: return "Tokens"
                }
            }
        }
    }

    private var lensControls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { periodControl; metricControl }
            VStack(alignment: .leading, spacing: 6) { periodControl; metricControl }
        }
    }

    // MARK: - Heatmap

    func heatmapSection(scope: StatsScopeData) -> some View {
        VStack(spacing: 16) {
            ForEach(scope.heatmaps) { card in
                LocalTokenUsageHeatmap(
                    snapshot: card.snapshot,
                    brandLabel: heatmapLabel(for: card),
                    brandAsset: heatmapAsset(for: card.family),
                    accent: heatmapAccent(for: card.family)
                )
                .equatable()
            }
        }
    }

    /// Claude / Codex 单轨时附带轨道名（如「Codex · 非代理」），合计时仅品牌名。
    private func heatmapLabel(for card: StatsHeatmapCard) -> String {
        let brand: String
        switch card.family {
        case .claude:      brand = "Claude"
        case .codex:       brand = "Codex"
        case .opencode:    return "OpenCode"
        case .antigravity: return "Antigravity"
        case .all:         return L("Local Token Usage", "本地 Token 用量")
        }
        return card.track == .combined ? brand : "\(brand) · \(card.track.label)"
    }

    private func heatmapAsset(for family: StatsDataAdapter.SourceFamily) -> String? {
        switch family {
        case .claude:      return "claude"
        case .codex:       return "codex"
        case .opencode:    return "opencode"
        case .antigravity: return "antigravity"
        case .all:         return nil
        }
    }

    private func heatmapAccent(for family: StatsDataAdapter.SourceFamily) -> Color {
        switch family {
        case .claude:      return HeatmapBrandColor.claude(colorScheme)
        case .codex:       return HeatmapBrandColor.codex(colorScheme)
        case .opencode:    return HeatmapBrandColor.openCode(colorScheme)
        case .antigravity: return HeatmapBrandColor.antigravity(colorScheme)
        case .all:         return .green
        }
    }

    // MARK: - Shared Helpers

    // 宽度未知（contentWidth == 0，首帧）时默认竖排：避免首帧用并排布局，分布+详情两卡的刚性最小宽度
    // 超过窄窗口可用宽度，导致内容溢出窗口右缘（用量统计页缩窄时被截断的根因）。
    var usesStackedInsightsLayout: Bool {
        contentWidth == 0 || contentWidth < 1080
    }

    var splitDistributionWidth: CGFloat {
        let available = max(contentWidth, 980)
        return min(max(available * 0.34, 320), 380)
    }

    /// 模型分布/详情当前视图回显：时间段 · 口径（非代理轨只显示 Tokens 口径）。
    var distributionContextLabel: String {
        let metricLabel = effectiveMetric == .cost ? L("Cost", "费用") : "Tokens"
        return "\(period.label) · \(metricLabel)"
    }
}

/// 紧凑等宽分段控件，App 内统一的「分段切换」外观（用量统计 / 调用分析共用）。
/// 比原生 segmented picker 更可控：固定每段宽度，避免在多选项时被压缩变形。
struct StatsSegmentedControl<Option: Hashable>: View {
    @Environment(\.colorScheme) private var colorScheme

    let options: [Option]
    @Binding var selection: Option
    let segmentWidth: CGFloat
    let tint: Color
    let title: (Option) -> String

    init(
        _ options: [Option],
        selection: Binding<Option>,
        segmentWidth: CGFloat,
        tint: Color,
        title: @escaping (Option) -> String
    ) {
        self.options = options
        self._selection = selection
        self.segmentWidth = segmentWidth
        self.tint = tint
        self.title = title
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                segment(option)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06), lineWidth: 0.5)
        )
        // 动画只作用于控件自身的选中态；选择写回后整页内容的切换不进动画事务，
        // 否则饼图、表格、热力图等整页变化都会被插值，切换时明显发顿。
        .animation(.easeOut(duration: 0.14), value: selection)
    }

    private func segment(_ option: Option) -> some View {
        let isSelected = selection == option
        return Button {
            selection = option
        } label: {
            Text(title(option))
                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.78)
                .allowsTightening(true)
                .foregroundStyle(isSelected ? tint : Color.primary.opacity(0.70))
                .frame(width: segmentWidth, height: 24)
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isSelected ? selectedFill : Color.clear)
                        .shadow(
                            color: isSelected ? Color.black.opacity(colorScheme == .dark ? 0.18 : 0.08) : .clear,
                            radius: isSelected ? 2 : 0,
                            y: isSelected ? 1 : 0
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isSelected ? tint.opacity(0.22) : Color.clear, lineWidth: 0.5)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title(option))
    }

    private var selectedFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.12) : Color.white.opacity(0.88)
    }
}

// MARK: - PreferenceKey

struct StatsContentWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

#Preview {
    ProxyStatsView()
        .environmentObject(AppState.shared)
        .environmentObject(ProviderRefreshCoordinator.shared)
        .frame(width: 900, height: 700)
}
