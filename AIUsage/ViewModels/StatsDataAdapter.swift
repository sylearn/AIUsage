import SwiftUI
import QuotaBackend

// MARK: - StatsDataAdapter
// 将多个 ProviderData.costSummary 聚合为统计页所需格式，统一全应用本地 costSummary 口径。
// 全部是无状态纯函数（nonisolated）：由 StatsPageModel 在后台批量调用，缓存与调度也在那里，
// 这里不持有任何可变状态。

nonisolated enum StatsDataAdapter {

    // MARK: - Family Filter

    nonisolated enum SourceFamily: String, CaseIterable, Sendable {
        case all, claude, codex, opencode, antigravity

        func matches(_ provider: ProviderData) -> Bool {
            switch self {
            case .all:         return true
            case .claude:      return provider.baseProviderId == "claude"
            case .codex:       return provider.baseProviderId == "codex-cost"
            case .opencode:    return provider.baseProviderId == "opencode"
            case .antigravity: return provider.baseProviderId == "antigravity-cost"
            }
        }

        /// 本地账本家族（不含「综合」），按页面展示顺序排列。
        static let ledgerFamilies: [SourceFamily] = [.claude, .codex, .opencode, .antigravity]

        /// Claude / Codex 区分代理与非代理两轨，其余家族只有合计口径。
        var supportsTracks: Bool { self == .claude || self == .codex }
    }

    // MARK: - Result Types

    nonisolated struct OverallStats: Sendable {
        var cost: Double = 0
        var tokens: Int = 0
        var inputTokens: Int = 0
        var outputTokens: Int = 0
        var cacheReadTokens: Int = 0
        var cacheCreationTokens: Int = 0
        var modelCount: Int = 0

        var cacheTokens: Int { cacheReadTokens + cacheCreationTokens }

        var cacheHitRate: Double {
            let denom = inputTokens + cacheReadTokens + cacheCreationTokens
            guard denom > 0 else { return 0 }
            return Double(cacheReadTokens) / Double(denom) * 100
        }
    }

    nonisolated struct ModelTimePoint: Identifiable, Sendable {
        let id: String
        let date: Date
        let model: String
        var cost: Double
        var tokens: Int
    }

    nonisolated struct ModelAggregate: Identifiable, Sendable {
        let id: String
        let model: String
        var cost: Double
        var tokens: Int
        var inputTokens: Int
        var outputTokens: Int
        var cacheReadTokens: Int
        var cacheCreationTokens: Int

        var cacheTokens: Int { cacheReadTokens + cacheCreationTokens }

        var cacheHitRate: Double {
            let denom = inputTokens + cacheReadTokens + cacheCreationTokens
            guard denom > 0 else { return 0 }
            return Double(cacheReadTokens) / Double(denom) * 100
        }
    }

    nonisolated struct DataRange: Sendable {
        let earliest: Date?
        let latest: Date?
        let days: Int

        static let empty = DataRange(earliest: nil, latest: nil, days: 0)
    }

    /// 聚合后各周期的 rangeLabel。本地化依赖主线程的语言设置，由调用方在主线程取值后传入。
    nonisolated struct PeriodLabels: Hashable, Sendable {
        let today: String
        let week: String
        let month: String
        let overall: String

        @MainActor static func current() -> PeriodLabels {
            PeriodLabels(
                today: L("Today", "今天"),
                week: L("This Week", "本周"),
                month: L("This Month", "本月"),
                overall: L("All Sources", "综合")
            )
        }
    }

    // MARK: - Aggregation

    static func aggregatedSummary(
        providers: [ProviderData],
        family: SourceFamily = .all,
        labels: PeriodLabels
    ) -> CostSummary? {
        let items = providers
            .filter { family.matches($0) }
            .compactMap { provider -> (provider: ProviderData, summary: CostSummary)? in
                guard let summary = provider.costSummary else { return nil }
                return (provider, summary)
            }
        guard !items.isEmpty else { return nil }

        let summaries = items.map(\.summary)

        // 仅「综合」需要家族前缀（如「Codex / gpt-5」）来区分多家族同名模型；
        // 单选 Claude / Codex 时只有一个家族，模型名不加前缀，更干净。
        let qualify = family == .all

        let timeline = aggregateTimeline(summaries.compactMap(\.timeline))
        let monthBreakdown = aggregateModelBreakdowns(
            items.flatMap { qualifiedBreakdowns($0.summary.modelBreakdown, provider: $0.provider, qualify: qualify) }
        )
        let todayBreakdown = aggregateModelBreakdowns(
            items.flatMap { qualifiedBreakdowns($0.summary.modelBreakdownToday, provider: $0.provider, qualify: qualify) }
        )
        let weekBreakdown = aggregateModelBreakdowns(
            items.flatMap { qualifiedBreakdowns($0.summary.modelBreakdownWeek, provider: $0.provider, qualify: qualify) }
        )
        let overallBreakdown = aggregateModelBreakdowns(
            items.flatMap { qualifiedBreakdowns($0.summary.modelBreakdownOverall, provider: $0.provider, qualify: qualify) }
        )
        let modelTimelines = aggregateModelTimelines(
            items.flatMap { qualifiedTimelines($0.summary.modelTimelines, provider: $0.provider, qualify: qualify) }
        )

        return CostSummary(
            today: aggregatePeriod(summaries.map(\.today), label: labels.today),
            week: aggregatePeriod(summaries.map(\.week), label: labels.week),
            month: aggregatePeriod(summaries.map(\.month), label: labels.month),
            overall: aggregatePeriod(summaries.map(\.overall), label: labels.overall),
            timeline: timeline,
            modelBreakdown: monthBreakdown.isEmpty ? nil : monthBreakdown,
            modelBreakdownToday: todayBreakdown.isEmpty ? nil : todayBreakdown,
            modelBreakdownWeek: weekBreakdown.isEmpty ? nil : weekBreakdown,
            modelBreakdownOverall: overallBreakdown.isEmpty ? nil : overallBreakdown,
            modelTimelines: modelTimelines.isEmpty ? nil : modelTimelines
        )
    }

    // MARK: - Derived Stats

    static func overallStats(from summary: CostSummary?, period: DistributionPeriod = .overall) -> OverallStats {
        let costPeriod: CostPeriod?
        let breakdowns: [ModelCostBreakdown]?

        switch period {
        case .today:
            costPeriod = summary?.today
            breakdowns = summary?.modelBreakdownToday
        case .week:
            costPeriod = summary?.week
            breakdowns = summary?.modelBreakdownWeek
        case .month:
            costPeriod = summary?.month
            breakdowns = summary?.modelBreakdown
        case .overall:
            costPeriod = summary?.overall
            breakdowns = summary?.modelBreakdownOverall
        }

        let models = breakdowns ?? []
        return OverallStats(
            cost: costPeriod?.usd ?? 0,
            tokens: costPeriod?.tokens ?? models.reduce(0) { $0 + $1.totalTokens },
            inputTokens: models.reduce(0) { $0 + $1.inputTokens },
            outputTokens: models.reduce(0) { $0 + $1.outputTokens },
            cacheReadTokens: models.reduce(0) { $0 + $1.cacheReadTokens },
            cacheCreationTokens: models.reduce(0) { $0 + $1.cacheCreateTokens },
            modelCount: models.count
        )
    }

    /// 模型时间序列：为详情表的 sparkline 与配色排名提供数据。
    static func modelTimeSeries(
        from summary: CostSummary?,
        granularity: CostGranularity,
        timeRange: ChartTimeRange,
        now: Date = Date()
    ) -> [ModelTimePoint] {
        guard let modelTimelines = summary?.modelTimelines else { return [] }

        let startDate = timeRange.startDate(from: now)
        var result: [ModelTimePoint] = []

        for series in modelTimelines {
            let raw = granularity == .hourly
                ? (!series.hourly.isEmpty ? series.hourly : series.daily)
                : (!series.daily.isEmpty ? series.daily : series.hourly)

            for point in raw {
                guard let date = BucketDateParser.parseOptional(point.bucket) else { continue }
                if let start = startDate, date < start { continue }

                result.append(ModelTimePoint(
                    id: "\(point.bucket)|\(series.model)",
                    date: date,
                    model: displayModelLabel(series.model),
                    cost: point.usd,
                    tokens: point.tokens
                ))
            }
        }

        return result.sorted { ($0.date, $0.model) < ($1.date, $1.model) }
    }

    static func modelAggregates(
        from summary: CostSummary?,
        period: DistributionPeriod
    ) -> [ModelAggregate] {
        let breakdowns: [ModelCostBreakdown]?
        switch period {
        case .today:   breakdowns = summary?.modelBreakdownToday
        case .week:    breakdowns = summary?.modelBreakdownWeek
        case .month:   breakdowns = summary?.modelBreakdown
        case .overall: breakdowns = summary?.modelBreakdownOverall
        }

        return (breakdowns ?? []).map { item in
            let label = displayModelLabel(item.model)
            return ModelAggregate(
                id: label,
                model: label,
                cost: item.estimatedCostUsd,
                tokens: item.totalTokens,
                inputTokens: item.inputTokens,
                outputTokens: item.outputTokens,
                cacheReadTokens: item.cacheReadTokens,
                cacheCreationTokens: item.cacheCreateTokens
            )
        }
    }

    static func dataDateRange(from summary: CostSummary?) -> DataRange {
        guard let timeline = summary?.timeline else { return .empty }

        let points = !timeline.daily.isEmpty ? timeline.daily : timeline.hourly
        let dates = points.compactMap { BucketDateParser.parseOptional($0.bucket) }
        guard let earliest = dates.min(), let latest = dates.max() else { return .empty }

        let cal = Calendar.current
        let days = max(1, (cal.dateComponents([.day], from: cal.startOfDay(for: earliest),
                                              to: cal.startOfDay(for: latest)).day ?? 0) + 1)
        return DataRange(earliest: earliest, latest: latest, days: days)
    }

    static func allModels(from summary: CostSummary?) -> [String] {
        guard let timelines = summary?.modelTimelines else { return [] }
        return timelines.map { displayModelLabel($0.model) }.sorted()
    }

    // MARK: - Private Aggregation Helpers

    static let sourceQualifierSeparator = " / "

    private static func qualifiedBreakdowns(
        _ breakdowns: [ModelCostBreakdown]?,
        provider: ProviderData,
        qualify: Bool
    ) -> [ModelCostBreakdown] {
        guard let breakdowns else { return [] }
        guard qualify else { return breakdowns }
        return breakdowns.map { item in
            ModelCostBreakdown(
                model: sourceQualifiedModel(displayModelLabel(item.model), provider: provider),
                totalTokens: item.totalTokens,
                inputTokens: item.inputTokens,
                outputTokens: item.outputTokens,
                cacheReadTokens: item.cacheReadTokens,
                cacheCreateTokens: item.cacheCreateTokens,
                estimatedCostUsd: item.estimatedCostUsd,
                percentage: item.percentage
            )
        }
    }

    private static func qualifiedTimelines(
        _ series: [ModelTimelineSeries]?,
        provider: ProviderData,
        qualify: Bool
    ) -> [ModelTimelineSeries] {
        guard let series else { return [] }
        guard qualify else { return series }
        return series.map { item in
            ModelTimelineSeries(
                model: sourceQualifiedModel(displayModelLabel(item.model), provider: provider),
                hourly: item.hourly,
                daily: item.daily
            )
        }
    }

    private static func sourceQualifiedModel(_ model: String, provider: ProviderData) -> String {
        "\(provider.label)\(sourceQualifierSeparator)\(model)"
    }

    /// 展示用模型名清洗：OpenCode 受管节点用量的模型键带内部归因前缀 `aiusage-<slug>/<model>`
    /// （数据键保留以做节点归因 + 跨路径合并），展示时剥掉 `aiusage-` 前缀更干净。
    /// 非 OpenCode 受管模型名不以此开头，等价 no-op。
    static func displayModelLabel(_ model: String) -> String {
        let prefix = "aiusage-"
        guard model.hasPrefix(prefix) else { return model }
        return String(model.dropFirst(prefix.count))
    }

    private static func aggregatePeriod(
        _ periods: [CostPeriod?],
        label: String
    ) -> CostPeriod? {
        let resolved = periods.compactMap { $0 }
        guard !resolved.isEmpty else { return nil }
        let hasTokens = resolved.contains { $0.tokens != nil }
        return CostPeriod(
            usd: resolved.reduce(0) { $0 + $1.usd },
            tokens: hasTokens ? resolved.reduce(0) { $0 + ($1.tokens ?? 0) } : nil,
            rangeLabel: label
        )
    }

    private static func aggregateTimeline(
        _ timelines: [CostTimeline]
    ) -> CostTimeline? {
        guard !timelines.isEmpty else { return nil }
        return CostTimeline(
            hourly: aggregateTimelinePoints(timelines.map(\.hourly)),
            daily: aggregateTimelinePoints(timelines.map(\.daily))
        )
    }

    private static func aggregateTimelinePoints(
        _ pointGroups: [[CostTimelinePoint]]
    ) -> [CostTimelinePoint] {
        var buckets: [String: (label: String, usd: Double, tokens: Int,
                               inp: Int, out: Int, cR: Int, cC: Int)] = [:]
        for point in pointGroups.flatMap({ $0 }) {
            guard BucketDateParser.parseOptional(point.bucket) != nil else { continue }
            var c = buckets[point.bucket] ?? (point.label, 0, 0, 0, 0, 0, 0)
            c.usd += point.usd
            c.tokens += point.tokens
            c.inp += point.inputTokens ?? 0
            c.out += point.outputTokens ?? 0
            c.cR += point.cacheReadTokens ?? 0
            c.cC += point.cacheCreateTokens ?? 0
            buckets[point.bucket] = c
        }

        // bucket 为零填充的 yyyy-MM-dd[-HH]，字典序即时间序；无效 bucket 已在上面滤掉。
        // 直接比较字符串，避免排序比较器里反复解析日期（O(n log n) 次缓存查找）。
        return buckets
            .map { bucket, v in
                CostTimelinePoint(
                    bucket: bucket, label: v.label, usd: v.usd, tokens: v.tokens,
                    inputTokens: v.inp > 0 ? v.inp : nil,
                    outputTokens: v.out > 0 ? v.out : nil,
                    cacheReadTokens: v.cR > 0 ? v.cR : nil,
                    cacheCreateTokens: v.cC > 0 ? v.cC : nil
                )
            }
            .sorted { $0.bucket < $1.bucket }
    }

    private static func aggregateModelBreakdowns(
        _ breakdowns: [ModelCostBreakdown]
    ) -> [ModelCostBreakdown] {
        guard !breakdowns.isEmpty else { return [] }

        var byModel: [String: (totalTokens: Int, inputTokens: Int, outputTokens: Int,
                               cacheRead: Int, cacheCreate: Int, cost: Double)] = [:]
        for item in breakdowns {
            var c = byModel[item.model] ?? (0, 0, 0, 0, 0, 0)
            c.totalTokens += item.totalTokens
            c.inputTokens += item.inputTokens
            c.outputTokens += item.outputTokens
            c.cacheRead += item.cacheReadTokens
            c.cacheCreate += item.cacheCreateTokens
            c.cost += item.estimatedCostUsd
            byModel[item.model] = c
        }

        let totalUsd = byModel.values.reduce(0) { $0 + $1.cost }
        let totalTokens = byModel.values.reduce(0) { $0 + $1.totalTokens }

        return byModel.map { model, t in
            let pct: Double
            if totalUsd > 0 {
                pct = t.cost / totalUsd * 100
            } else if totalTokens > 0 {
                pct = Double(t.totalTokens) / Double(totalTokens) * 100
            } else {
                pct = 0
            }

            return ModelCostBreakdown(
                model: model,
                totalTokens: t.totalTokens,
                inputTokens: t.inputTokens,
                outputTokens: t.outputTokens,
                cacheReadTokens: t.cacheRead,
                cacheCreateTokens: t.cacheCreate,
                estimatedCostUsd: t.cost,
                percentage: pct
            )
        }
        .sorted {
            if $0.estimatedCostUsd != $1.estimatedCostUsd { return $0.estimatedCostUsd > $1.estimatedCostUsd }
            if $0.totalTokens != $1.totalTokens { return $0.totalTokens > $1.totalTokens }
            return $0.model.localizedCaseInsensitiveCompare($1.model) == .orderedAscending
        }
    }

    private static func aggregateModelTimelines(
        _ series: [ModelTimelineSeries]
    ) -> [ModelTimelineSeries] {
        guard !series.isEmpty else { return [] }
        let grouped = Dictionary(grouping: series, by: \.model)
        return grouped.map { model, items in
            ModelTimelineSeries(
                model: model,
                hourly: aggregateTimelinePoints(items.map(\.hourly)),
                daily: aggregateTimelinePoints(items.map(\.daily))
            )
        }
        .sorted { $0.model.localizedCaseInsensitiveCompare($1.model) == .orderedAscending }
    }
}

// MARK: - BucketDateParser (shared)
// nonisolated：统计管线在后台线程解析 bucket。缓存与格式化器的访问都在锁内，跨线程安全。

nonisolated enum BucketDateParser {
    private final class CachedDate {
        let date: Date?
        init(_ date: Date?) { self.date = date }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static let cache: NSCache<NSString, CachedDate> = {
        let cache = NSCache<NSString, CachedDate>()
        cache.countLimit = 2_048
        return cache
    }()

    private static let hourly: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HH"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static let daily: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func parseOptional(_ bucket: String) -> Date? {
        let cacheKey = bucket as NSString
        if let cached = cache.object(forKey: cacheKey) { return cached.date }

        lock.lock()
        defer { lock.unlock() }

        if let cached = cache.object(forKey: cacheKey) { return cached.date }

        let parsed = hourly.date(from: bucket) ?? daily.date(from: bucket)
        cache.setObject(CachedDate(parsed), forKey: cacheKey)
        return parsed
    }

    static func parse(_ bucket: String) -> Date {
        parseOptional(bucket) ?? .distantPast
    }
}
