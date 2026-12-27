import SwiftUI
import Combine
import Observation

// MARK: - Stats Page Pipeline
// 用量统计页的数据管线。订阅 provider 列表与侧边栏隐藏设置 → 主线程只做轻量过滤 →
// 后台先算内容指纹：指纹不变（例如 30 秒定时刷新但账本没有新增）直接丢弃，页面完全不动；
// 指纹变化时一次性算好所有「数据源 × 轨道」组合（摘要、各时间段统计、模型行、趋势线、逐日明细），
// 主线程只接收结果。
// 页面只观察本模型，不再订阅 ProviderRefreshCoordinator / AppState（二者任一 @Published 变化都会整页重算），
// 切换数据源或轨道只是一次字典查找。模型是单例，切页后不销毁，再次进入页面直接用现成结果。

// MARK: - Snapshot Types

/// 按时间段取值的四元组。自选日期由页面从逐日明细现算，这里按「全部」给出。
nonisolated struct StatsPerPeriod<Value: Sendable>: Sendable {
    var today: Value
    var week: Value
    var month: Value
    var overall: Value

    init(_ make: (DistributionPeriod) -> Value) {
        today = make(.today)
        week = make(.week)
        month = make(.month)
        overall = make(.overall)
    }

    subscript(period: DistributionPeriod) -> Value {
        switch period {
        case .today:   return today
        case .week:    return week
        case .month:   return month
        case .overall, .custom: return overall
        }
    }
}

/// 某个「数据源 × 轨道」组合下页面需要的全部派生数据。
nonisolated struct StatsScopeData: Sendable {
    var overall = StatsPerPeriod { _ in StatsDataAdapter.OverallStats() }
    var models = StatsPerPeriod<[StatsDataAdapter.ModelAggregate]> { _ in [] }
    /// 模型行 id → 最近 30 天每天的用量，没有用量的日子补零。
    var trends: [String: [UsageDay.Amount]] = [:]
    var dataRange = StatsDataAdapter.DataRange.empty
    /// 有账目的客户端，决定图例与堆叠顺序。
    var families: [StatsDataAdapter.SourceFamily] = []
    /// 从有记录的第一天到今天，按客户端拆分。
    var daily: [UsageDay] = []
    /// 某一天各个模型的用量。
    var modelDays: [Date: [StatsDataAdapter.ModelAggregate]] = [:]

    static let empty = StatsScopeData()

    /// 一段日期里各个模型的用量。
    func models(in range: Range<Date>) -> [StatsDataAdapter.ModelAggregate] {
        StatsDataAdapter.merged(modelDays.keys.filter(range.contains).sorted().flatMap { modelDays[$0] ?? [] })
    }
}

nonisolated struct StatsScopeKey: Hashable, Sendable {
    let family: StatsDataAdapter.SourceFamily
    let track: UsageTrack
}

/// 一次管线计算的完整结果。
nonisolated struct StatsPageSnapshot: Sendable {
    let generation: Int
    let hasLocalProviders: Bool
    let presentFamilies: Set<StatsDataAdapter.SourceFamily>
    /// 计算时使用的侧边栏隐藏设置（页面据此决定数据源分段）。
    let hiddenSections: Set<String>
    /// Claude 历史中来源待确认、未计入合计的 Token（展示用文本）。
    let claudeUnverifiedTokens: String?
    let scopes: [StatsScopeKey: StatsScopeData]

    func scope(family: StatsDataAdapter.SourceFamily, track: UsageTrack) -> StatsScopeData {
        scopes[StatsScopeKey(family: family, track: track)] ?? .empty
    }
}

/// 管线输入：主线程过滤好的本地 provider + 只能在主线程读取的设置值。
nonisolated struct StatsPageInput: Sendable {
    let providers: [ProviderData]
    let hiddenSections: Set<String>
    let labels: StatsDataAdapter.PeriodLabels
    let language: String
    let now: Date
}

// MARK: - Builder

nonisolated enum StatsPageBuilder {
    /// 表格「近 30 天」列的窗口，含今天。
    static let trendDays = 30
    static let unverifiedMetricLabels: Set<String> = ["Unverified Tokens", "待确认 Token"]

    /// 内容指纹：覆盖页面用到的全部输入。fetchedAt 每次刷新都会变，因此刻意不纳入，
    /// 只要账本内容不变，定时刷新就不会触发重算或重渲染。
    static func fingerprint(_ input: StatsPageInput) -> Int {
        var hasher = Hasher()
        hasher.combine(input.language)
        hasher.combine(input.labels)
        hasher.combine(Int(Calendar.current.startOfDay(for: input.now).timeIntervalSinceReferenceDate))
        for section in input.hiddenSections.sorted() {
            hasher.combine(section)
        }
        for provider in input.providers.sorted(by: { $0.id < $1.id }) {
            hasher.combine(provider.id)
            hasher.combine(provider.baseProviderId)
            hasher.combine(provider.label)
            for metric in provider.metrics where unverifiedMetricLabels.contains(metric.label) {
                hasher.combine(metric.value)
            }
            combine(provider.costSummary, into: &hasher)
        }
        return hasher.finalize()
    }

    static func build(_ input: StatsPageInput, generation: Int) -> StatsPageSnapshot {
        let providers = input.providers
        var providersByFamily: [StatsDataAdapter.SourceFamily: [ProviderData]] = [:]
        for family in StatsDataAdapter.SourceFamily.ledgerFamilies {
            // 装过但没有用量的客户端没有账目，不占位置。
            let members = providers.filter { family.matches($0) && $0.costSummary != nil }
            if !members.isEmpty { providersByFamily[family] = members }
        }
        let presentFamilies = StatsDataAdapter.SourceFamily.ledgerFamilies.filter { providersByFamily[$0] != nil }

        var scopeKeys: [StatsScopeKey] = []
        for family in presentFamilies {
            let tracks: [UsageTrack] = family.supportsTracks ? UsageTrack.allCases : [.combined]
            scopeKeys.append(contentsOf: tracks.map { StatsScopeKey(family: family, track: $0) })
        }

        var scopes: [StatsScopeKey: StatsScopeData] = [:]
        for key in scopeKeys {
            let summary = StatsDataAdapter.aggregatedSummary(providers: providersByFamily[key.family] ?? [], family: key.family, labels: input.labels)?
                .filtered(by: key.track)
            scopes[key] = makeScope(summary: summary, family: key.family, now: input.now)
        }
        // 「全部」由各客户端的合计口径拼成，不重复遍历原始数据。
        let parts = presentFamilies.compactMap { scopes[StatsScopeKey(family: $0, track: .combined)] }
        let total = StatsDataAdapter.aggregatedSummary(providers: presentFamilies.flatMap { providersByFamily[$0] ?? [] }, labels: input.labels)
        scopes[StatsScopeKey(family: .all, track: .combined)] = StatsScopeData(
            overall: StatsPerPeriod { StatsDataAdapter.overallStats(from: total, period: $0) },
            models: StatsPerPeriod { period in parts.flatMap { $0.models[period] } },
            trends: parts.reduce(into: [:]) { $0.merge($1.trends) { first, _ in first } },
            dataRange: StatsDataAdapter.dataDateRange(from: total),
            families: presentFamilies,
            daily: UsageDays.merge(parts.map(\.daily)),
            modelDays: parts.reduce(into: [:]) { $0.merge($1.modelDays, uniquingKeysWith: +) }
        )

        let claudeUnverified = (providersByFamily[.claude] ?? [])
            .flatMap(\.metrics)
            .first { unverifiedMetricLabels.contains($0.label) }?
            .value

        return StatsPageSnapshot(
            generation: generation,
            hasLocalProviders: !providers.isEmpty,
            presentFamilies: Set(presentFamilies),
            hiddenSections: input.hiddenSections,
            claudeUnverifiedTokens: claudeUnverified,
            scopes: scopes
        )
    }

    // MARK: Scope

    private static func makeScope(summary: CostSummary?, family: StatsDataAdapter.SourceFamily, now: Date) -> StatsScopeData {
        let calendar = Calendar.current, today = calendar.startOfDay(for: now)
        let modelDays = StatsDataAdapter.modelDays(from: summary, family: family, calendar: calendar)
        var trends: [String: [UsageDay.Amount]] = [:]
        for offset in 0..<trendDays {
            guard let day = calendar.date(byAdding: .day, value: offset - trendDays + 1, to: today) else { continue }
            for row in modelDays[day] ?? [] {
                trends[row.id, default: Array(repeating: .init(), count: trendDays)][offset].usd += row.cost
                trends[row.id]?[offset].tokens += row.tokens
            }
        }
        return StatsScopeData(
            overall: StatsPerPeriod { StatsDataAdapter.overallStats(from: summary, period: $0) },
            models: StatsPerPeriod { StatsDataAdapter.modelAggregates(from: summary, family: family, period: $0) },
            trends: trends,
            dataRange: StatsDataAdapter.dataDateRange(from: summary),
            families: [family],
            daily: UsageDays.build(summary?.timeline?.daily ?? [], family: family, now: now),
            modelDays: modelDays
        )
    }

    // MARK: Fingerprint Helpers

    private static func combine(_ summary: CostSummary?, into hasher: inout Hasher) {
        guard let summary else {
            hasher.combine(0)
            return
        }
        hasher.combine(1)
        for period in [summary.today, summary.week, summary.month, summary.overall] {
            hasher.combine(period?.usd)
            hasher.combine(period?.tokens)
        }
        combine(summary.timeline?.hourly, into: &hasher)
        combine(summary.timeline?.daily, into: &hasher)
        for breakdowns in [summary.modelBreakdown, summary.modelBreakdownToday,
                           summary.modelBreakdownWeek, summary.modelBreakdownOverall] {
            hasher.combine(breakdowns?.count ?? -1)
            for item in breakdowns ?? [] {
                hasher.combine(item.model)
                hasher.combine(item.totalTokens)
                hasher.combine(item.inputTokens)
                hasher.combine(item.outputTokens)
                hasher.combine(item.cacheReadTokens)
                hasher.combine(item.cacheCreateTokens)
                hasher.combine(item.estimatedCostUsd)
            }
        }
        hasher.combine(summary.modelTimelines?.count ?? -1)
        for series in summary.modelTimelines ?? [] {
            hasher.combine(series.model)
            combine(series.hourly, into: &hasher)
            combine(series.daily, into: &hasher)
        }
    }

    private static func combine(_ points: [CostTimelinePoint]?, into hasher: inout Hasher) {
        hasher.combine(points?.count ?? -1)
        for point in points ?? [] {
            hasher.combine(point.bucket)
            hasher.combine(point.usd)
            hasher.combine(point.tokens)
            hasher.combine(point.inputTokens)
            hasher.combine(point.outputTokens)
            hasher.combine(point.cacheReadTokens)
            hasher.combine(point.cacheCreateTokens)
        }
    }
}

// MARK: - Model

@MainActor
@Observable
final class StatsPageModel {
    static let shared = StatsPageModel()

    /// nil = 尚未完成首次计算（页面显示加载占位）。
    private(set) var snapshot: StatsPageSnapshot?

    @ObservationIgnored private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var computeTask: Task<Void, Never>?
    @ObservationIgnored private var lastFingerprint: Int?
    @ObservationIgnored private var generation = 0

    private init() {}

    /// 幂等：App 主窗口出现与统计页出现时都会调用，只有第一次生效。
    func start() {
        guard cancellables.isEmpty else { return }
        let coordinator = ProviderRefreshCoordinator.shared
        let settings = AppSettings.shared

        // 先用当前值立刻算一次，首次进入页面不必等待防抖。
        ingest(providers: coordinator.providers, hidden: settings.hiddenStatisticsSections)

        // 一次刷新会连续发布多次（4 个本地 provider 各自写回），防抖合并成一次计算。
        let hidden = settings.$hiddenSidebarSections.combineLatest(settings.$statsFollowSidebar)
            .map { sections, follows in follows ? sections : [] }
            .removeDuplicates()
        coordinator.$providers
            .combineLatest(hidden, settings.$language)
            .dropFirst()
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] providers, hidden, _ in
                self?.ingest(providers: providers, hidden: hidden)
            }
            .store(in: &cancellables)
    }

    private func ingest(providers: [ProviderData], hidden: Set<String>) {
        let hiddenIds = AgentVisibility.hiddenCostProviderIds(hidden: hidden)
        let local = AppState.shared.localCostProviders(from: providers)
            .filter { !hiddenIds.contains($0.baseProviderId) }
        let input = StatsPageInput(
            providers: local,
            hiddenSections: hidden,
            labels: .current(),
            language: AppSettings.shared.language,
            now: Date()
        )

        generation &+= 1
        let generation = generation
        let previousFingerprint = lastFingerprint
        computeTask?.cancel()
        computeTask = Task.detached(priority: .userInitiated) { [weak self] in
            let fingerprint = StatsPageBuilder.fingerprint(input)
            guard fingerprint != previousFingerprint, !Task.isCancelled else { return }
            let snapshot = StatsPageBuilder.build(input, generation: generation)
            guard !Task.isCancelled else { return }
            await self?.apply(snapshot, fingerprint: fingerprint)
        }
    }

    private func apply(_ snapshot: StatsPageSnapshot, fingerprint: Int) {
        // 只接受最新一次计算的结果，避免慢任务覆盖新数据。
        guard snapshot.generation == generation else { return }
        lastFingerprint = fingerprint
        self.snapshot = snapshot
    }
}
