import SwiftUI

// MARK: - Local Token Usage Heatmap
// 渲染策略：整张网格由一个 Canvas 一次绘制（不再是 364 个带 onHover/shadow/动画的独立视图），
// 悬停用单个 onContinuousHover 按坐标换算格子，高亮只叠一个小视图；
// tooltip 位置经 anchorPreference 交给页面根层解析（见 heatmapTooltipOverlay），
// 页面 body 不持有悬停状态，热力图也不读 frame(in:)，滚动与悬停都不会重建网格。
// 数据：视图只接收预先算好的 HeatmapGridSnapshot。统计页由 StatsPageModel 在后台批量生成，
// 仪表盘用 HeatmapGridSnapshot.cached(...) 按需生成。

// MARK: - Grid Snapshot

/// tooltip 中单个模型的当日明细。
nonisolated struct HeatmapModelDetail: Sendable {
    let model: String
    var tokens: Int = 0
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var cacheReadTokens: Int = 0
    var cacheCreateTokens: Int = 0
}

/// 热力图网格所需的一切（格子日期、token、色阶、月份、逐日模型明细），值类型、可跨线程。
/// 只在数据或日期变化时算一次，视图 body 与悬停只做下标 / 字典访问。
nonisolated struct HeatmapGridSnapshot: Sendable {
    /// 内容标识：数据刷新后变化，悬停状态据此失效。
    let key: String
    let weeks: Int
    let hasData: Bool
    let totalTokens: Int
    let activeDayCount: Int
    let maxDayTokens: (date: Date, tokens: Int)?
    /// 以下数组按列主序展开：下标 = 周序号 * 7 + 行（行 0 = 周一）。
    let dates: [Date]
    let counts: [Int]
    /// -1 = 未来日期；0 = 无用量；1...4 = 强度色阶。
    let levels: [Int8]
    let todayIndex: Int?
    /// 每列首日（周一）所在月份，供月份标尺使用。
    let columnMonths: [Int]
    /// 日 → 模型明细（tooltip 用），悬停时直接取值，不再遍历全部 modelTimelines。
    let modelsByDay: [Date: [HeatmapModelDetail]]

    /// 用量轨道：合计用 timeline.daily 合计口径；代理/非代理按模型名后缀从 modelTimelines 过滤汇总。
    static func compute(
        providers: [ProviderData],
        track: UsageTrack,
        weeks: Int,
        key: String,
        now: Date = Date()
    ) -> HeatmapGridSnapshot {
        let calendar = Calendar.current
        let tokens = dailyTotals(providers: providers, track: track, calendar: calendar)
        let values = tokens.values.filter { $0 > 0 }.sorted()
        let thresholds: [Int]
        if values.count < 2 {
            thresholds = values.isEmpty ? [] : [values[0], values[0], values[0]]
        } else {
            func percentile(_ p: Double) -> Int {
                let idx = Int((Double(values.count) - 1) * p)
                return values[max(0, min(values.count - 1, idx))]
            }
            thresholds = [percentile(0.25), percentile(0.50), percentile(0.75)]
        }

        let today = calendar.startOfDay(for: now)
        let start = gridStartDate(today: today, weeks: weeks, calendar: calendar)
        let cellCount = weeks * 7
        var dates: [Date] = []
        var counts: [Int] = []
        var levels: [Int8] = []
        var columnMonths: [Int] = []
        dates.reserveCapacity(cellCount)
        counts.reserveCapacity(cellCount)
        levels.reserveCapacity(cellCount)
        columnMonths.reserveCapacity(weeks)
        var todayIndex: Int?

        for index in 0..<cellCount {
            let date = calendar.date(byAdding: .day, value: index, to: start) ?? .distantPast
            let isActive = date <= today
            let count = isActive ? (tokens[date] ?? 0) : 0
            dates.append(date)
            counts.append(count)
            levels.append(isActive ? Int8(bin(for: count, thresholds: thresholds)) : -1)
            if isActive && date == today { todayIndex = index }
            if index % 7 == 0 { columnMonths.append(calendar.component(.month, from: date)) }
        }

        return HeatmapGridSnapshot(
            key: key,
            weeks: weeks,
            hasData: !tokens.isEmpty,
            totalTokens: tokens.values.reduce(0, +),
            activeDayCount: values.count,
            maxDayTokens: tokens.max(by: { $0.value < $1.value }).map { ($0.key, $0.value) },
            dates: dates,
            counts: counts,
            levels: levels,
            todayIndex: todayIndex,
            columnMonths: columnMonths,
            modelsByDay: modelDetailsByDay(providers: providers, track: track, calendar: calendar)
        )
    }

    /// 仪表盘用：主线程按「本地日 + 周数 + 轨道 + provider 指纹(id@fetchedAt)」记忆，父视图重渲染时直接命中。
    /// 日键取本地零点（跨本地午夜即失效），保证「今天」高亮与网格起止日期不会陈旧。
    @MainActor
    static func cached(providers: [ProviderData], track: UsageTrack = .combined, weeks: Int) -> HeatmapGridSnapshot {
        let now = Date()
        let today = Calendar.current.startOfDay(for: now).timeIntervalSinceReferenceDate
        let fingerprint = providers
            .map { "\($0.id)@\($0.fetchedAt ?? "-")" }
            .sorted()
            .joined(separator: ",")
        let key = "\(Int(today))|\(weeks)|\(track.rawValue)|\(fingerprint)"
        if let cached = cache[key] { return cached }
        let snapshot = compute(providers: providers, track: track, weeks: weeks, key: key, now: now)
        if cache.count > 16 { cache.removeAll() }
        cache[key] = snapshot
        return snapshot
    }

    @MainActor private static var cache: [String: HeatmapGridSnapshot] = [:]

    /// 每日 Token 量聚合。直接使用 provider costSummary：Claude 为代理归档，
    /// Codex 合计为代理归档 + 非代理 token-only 日志，单轨从 modelTimelines 后缀过滤。
    private static func dailyTotals(providers: [ProviderData], track: UsageTrack, calendar: Calendar) -> [Date: Int] {
        var result: [Date: Int] = [:]

        // 单轨：合计口径无分轨数据，改从带后缀的 modelTimelines 过滤汇总。
        if track != .combined {
            for provider in providers {
                guard let timelines = provider.costSummary?.modelTimelines else { continue }
                for series in timelines where track.matches(series.model) {
                    for point in series.daily {
                        guard point.tokens > 0, let pointDate = point.resolvedDate else { continue }
                        result[calendar.startOfDay(for: pointDate), default: 0] += point.tokens
                    }
                }
            }
            return result
        }

        for provider in providers {
            guard let daily = provider.costSummary?.timeline?.daily else { continue }
            for point in daily {
                guard point.tokens > 0, let pointDate = point.resolvedDate else { continue }
                result[calendar.startOfDay(for: pointDate), default: 0] += point.tokens
            }
        }
        return result
    }

    /// 逐日模型明细，一次遍历建好；按轨过滤并清洗模型名（先剥轨道后缀，再剥 OpenCode 受管前缀 `aiusage-`）。
    private static func modelDetailsByDay(
        providers: [ProviderData],
        track: UsageTrack,
        calendar: Calendar
    ) -> [Date: [HeatmapModelDetail]] {
        var byDay: [Date: [String: HeatmapModelDetail]] = [:]

        for provider in providers {
            guard let timelines = provider.costSummary?.modelTimelines else { continue }
            for series in timelines where track.matches(series.model) {
                let base = track == .combined ? series.model : UsageTrack.stripSuffix(series.model)
                let modelName = StatsDataAdapter.displayModelLabel(base)
                for point in series.daily {
                    guard point.tokens > 0, let pointDate = point.resolvedDate else { continue }
                    let day = calendar.startOfDay(for: pointDate)
                    var detail = byDay[day]?[modelName] ?? HeatmapModelDetail(model: modelName)
                    detail.tokens += point.tokens
                    detail.inputTokens += point.inputTokens ?? 0
                    detail.outputTokens += point.outputTokens ?? 0
                    detail.cacheReadTokens += point.cacheReadTokens ?? 0
                    detail.cacheCreateTokens += point.cacheCreateTokens ?? 0
                    byDay[day, default: [:]][modelName] = detail
                }
            }
        }

        return byDay.mapValues { models in
            models.values.sorted {
                $0.tokens != $1.tokens ? $0.tokens > $1.tokens : $0.model < $1.model
            }
        }
    }

    /// 周一作为每列（每周）的第一行：weekday 1=周日…7=周六 → 距本周一的天数。
    private static func gridStartDate(today: Date, weeks: Int, calendar: Calendar) -> Date {
        let weekday = calendar.component(.weekday, from: today)
        let daysFromMonday = (weekday + 5) % 7
        let currentWeekStart = calendar.date(byAdding: .day, value: -daysFromMonday, to: today) ?? today
        return calendar.date(byAdding: .day, value: -(weeks - 1) * 7, to: currentWeekStart) ?? today
    }

    private static func bin(for tokens: Int, thresholds: [Int]) -> Int {
        guard tokens > 0 else { return 0 }
        guard thresholds.count == 3 else { return 1 }
        if tokens <= thresholds[0] { return 1 }
        if tokens <= thresholds[1] { return 2 }
        if tokens <= thresholds[2] { return 3 }
        return 4
    }
}

// MARK: - Heatmap View

/// Equatable：调用方配合 `.equatable()`，快照（key）、品牌与语言都没变时 SwiftUI 直接跳过 body，
/// 父页面因其它状态（展开表格行、宽度微调）重渲染时热力图不跟着重算。悬停是本视图 @State，不受影响。
struct LocalTokenUsageHeatmap: View, Equatable {
    let snapshot: HeatmapGridSnapshot
    /// 品牌口径：按账本家族（Claude / Codex / OpenCode）拆分展示时传入品牌名 + 图标 asset + 强调色。
    /// 强调色用于色阶与图例，让两块热力图各自带上自家品牌特色；为 nil 时回退到通用绿色。
    var brandLabel: String? = nil
    var brandAsset: String? = nil
    var accent: Color = .green
    /// 不订阅 AppState：每次由父视图构造时取当前语言，并参与相等比较，语言切换后月份 / 星期标签随之刷新。
    var language: String = AppSettings.shared.language

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 当前悬停格（快照内绝对下标 + 所属快照 key）。只驱动本卡片的高亮层与 tooltip 偏好值。
    @State private var hover: HeatmapHoverState?

    static func == (lhs: LocalTokenUsageHeatmap, rhs: LocalTokenUsageHeatmap) -> Bool {
        lhs.snapshot.key == rhs.snapshot.key
            && lhs.brandLabel == rhs.brandLabel
            && lhs.brandAsset == rhs.brandAsset
            && lhs.accent == rhs.accent
            && lhs.language == rhs.language
    }

    private typealias HeatmapSnapshot = HeatmapGridSnapshot

    private var weeks: Int { snapshot.weeks }

    private var isChinese: Bool { language == "zh" }

    // MARK: - Body

    var body: some View {
        let snap = snapshot
        VStack(alignment: .leading, spacing: 0) {
            header
            if !snap.hasData {
                emptyState
                    .padding(.top, 8)
            } else {
                gridSection(snap: snap)
                    .padding(.top, 8)
                    .zIndex(1)
                footerView(snap: snap)
                    .padding(.top, 10)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 18).fill(AppSurface.card(colorScheme)))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(AppStroke.card(colorScheme), lineWidth: 1))
        .onDisappear {
            hover = nil
        }
    }

    // MARK: - Header
    // 极简品牌标签：小图标 + 品牌名（品牌色），不再放「活动热力图」大标题与灰色副标题。

    private var header: some View {
        HStack(spacing: 6) {
            if let brandAsset {
                ProviderIconView(brandAsset, size: 15)
            }
            Text(brandLabel ?? L("Local Token Usage", "本地 Token 用量"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(accent)
        }
    }

    // MARK: - Grid

    private typealias GridMetrics = HeatmapGridGeometry.Metrics

    private static let weekdayLabelWidth = HeatmapGridGeometry.weekdayLabelWidth
    private static let monthLabelHeight = HeatmapGridGeometry.monthLabelHeight
    private static let monthToGridSpacing = HeatmapGridGeometry.monthToGridSpacing

    /// 外层 HeatmapGridFrameLayout 按宽度直接给出最终高度（与内部 metrics 同一公式），一次布局到位；
    /// GeometryReader 只读尺寸（不读 frame(in:)），因此滚动不会让网格重建。
    private func gridSection(snap: HeatmapSnapshot) -> some View {
        HeatmapGridFrameLayout(weeks: weeks) {
            GeometryReader { proxy in
                gridContent(metrics: HeatmapGridGeometry.metrics(totalWidth: proxy.size.width, weeks: weeks), snap: snap)
            }
        }
    }

    private func gridContent(metrics: GridMetrics, snap: HeatmapSnapshot) -> some View {
        VStack(alignment: .leading, spacing: Self.monthToGridSpacing) {
            monthLabelsRow(metrics: metrics, snap: snap)
                .frame(height: Self.monthLabelHeight)

            HStack(alignment: .top, spacing: 0) {
                weekdayLabels(cellSide: metrics.cellSide, spacing: metrics.spacing)
                    .frame(width: Self.weekdayLabelWidth, height: metrics.gridHeight, alignment: .topLeading)

                cellGrid(metrics: metrics, snap: snap)
            }
        }
        .frame(maxWidth: .infinity, minHeight: metrics.contentHeight, maxHeight: metrics.contentHeight, alignment: .topLeading)
    }

    private static let monthFormatterZh: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月"
        return f
    }()

    private static let monthFormatterEn: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM"
        return f
    }()

    private func monthLabelsRow(metrics: GridMetrics, snap: HeatmapSnapshot) -> some View {
        let weekdayLabelWidth = Self.weekdayLabelWidth
        let columnPitch = metrics.pitch
        let formatter = isChinese ? Self.monthFormatterZh : Self.monthFormatterEn

        var labels: [(column: Int, text: String)] = []
        var previousMonth = -1
        for column in 0..<metrics.visibleWeeks {
            let week = column + metrics.weekOffset
            guard week < snap.columnMonths.count else { break }
            let month = snap.columnMonths[week]
            if month != previousMonth {
                labels.append((column, formatter.string(from: snap.dates[week * 7])))
                previousMonth = month
            }
        }

        // 可见区若从月底开始，首月标签可能与下个月只差一两列；优先保留区间起始月份，
        // 跳过距离过近的下一个标签，避免碰撞又不让半年范围看起来被截短。
        let minimumLabelDistance: CGFloat = isChinese ? 18 : 24
        var visibleLabels: [(column: Int, text: String)] = []
        for entry in labels {
            guard let previous = visibleLabels.last else {
                visibleLabels.append(entry)
                continue
            }
            let distance = CGFloat(entry.column - previous.column) * columnPitch
            if distance >= minimumLabelDistance {
                visibleLabels.append(entry)
            }
        }

        return ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(visibleLabels, id: \.column) { entry in
                Text(entry.text)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .offset(x: weekdayLabelWidth + CGFloat(entry.column) * columnPitch, y: 0)
            }
        }
    }

    private func weekdayLabels(cellSide: CGFloat, spacing: CGFloat) -> some View {
        // 周一起始：行 0=周一…行 6=周日；显示一、三、五（行 0/2/4）。
        let visibleRows: Set<Int> = [0, 2, 4]
        let names: [String] = [
            L("Mon", "一"),
            L("Tue", "二"),
            L("Wed", "三"),
            L("Thu", "四"),
            L("Fri", "五"),
            L("Sat", "六"),
            L("Sun", "日")
        ]
        return VStack(spacing: spacing) {
            ForEach(0..<7, id: \.self) { row in
                ZStack(alignment: .leading) {
                    Color.clear.frame(height: cellSide)
                    if visibleRows.contains(row) {
                        Text(names[row])
                            .font(.system(size: cellSide < 9 ? 8 : 9, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    /// Canvas 一次画完所有格子；悬停高亮是唯一的额外视图，通过 anchorPreference 上报位置给根层 tooltip。
    private func cellGrid(metrics: GridMetrics, snap: HeatmapSnapshot) -> some View {
        let firstIndex = metrics.weekOffset * 7
        let visibleLevels = Array(snap.levels[min(firstIndex, snap.levels.count)...])
        let visibleToday = snap.todayIndex.flatMap { $0 >= firstIndex ? $0 - firstIndex : nil }
        let activeHover = hover.flatMap { state -> HeatmapHoverState? in
            guard state.snapshotKey == snap.key,
                  state.cellIndex >= firstIndex,
                  state.cellIndex < snap.levels.count else { return nil }
            return state
        }

        return ZStack(alignment: .topLeading) {
            HeatmapCellCanvas(
                levels: visibleLevels,
                columns: metrics.visibleWeeks,
                cellSide: metrics.cellSide,
                spacing: metrics.spacing,
                accent: accent,
                isDark: colorScheme == .dark,
                todayIndex: visibleToday
            )
            .equatable()
            .frame(width: metrics.gridWidth, height: metrics.gridHeight)

            if let activeHover {
                let local = activeHover.cellIndex - firstIndex
                let presentation = tooltipPresentation(forCell: activeHover.cellIndex, snap: snap)
                hoverHighlight(level: snap.levels[activeHover.cellIndex], cellSide: metrics.cellSide)
                    .scaleEffect(reduceMotion ? 1.0 : 1.16)
                    .anchorPreference(key: HeatmapHoverPreferenceKey.self, value: .bounds) { anchor in
                        [HeatmapHoverEntry(presentation: presentation, anchor: anchor)]
                    }
                    .padding(.leading, CGFloat(local / 7) * metrics.pitch)
                    .padding(.top, CGFloat(local % 7) * metrics.pitch)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: metrics.gridWidth, height: metrics.gridHeight, alignment: .topLeading)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                updateHover(at: location, metrics: metrics, snap: snap)
            case .ended:
                if hover != nil { hover = nil }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(brandLabel ?? L("Local Token Usage", "本地 Token 用量"))
    }

    /// 坐标 → 格子：格间缝隙归入左 / 上方格子，鼠标在相邻格之间移动时 tooltip 不闪烁。
    private func updateHover(at location: CGPoint, metrics: GridMetrics, snap: HeatmapSnapshot) {
        guard location.x >= 0, location.y >= 0, metrics.pitch > 0 else {
            if hover != nil { hover = nil }
            return
        }
        let column = min(metrics.visibleWeeks - 1, Int(location.x / metrics.pitch))
        let row = min(6, Int(location.y / metrics.pitch))
        let index = (column + metrics.weekOffset) * 7 + row
        guard index < snap.levels.count else {
            if hover != nil { hover = nil }
            return
        }
        let next = HeatmapHoverState(cellIndex: index, snapshotKey: snap.key)
        if hover != next { hover = next }
    }

    private func tooltipPresentation(forCell index: Int, snap: HeatmapSnapshot) -> HeatmapTooltipPresentation {
        let date = snap.dates[index]
        let isActive = snap.levels[index] >= 0
        let count = snap.counts[index]
        return HeatmapTooltipPresentation(
            sourceID: brandAsset ?? brandLabel ?? "local-token-usage",
            date: date,
            isActive: isActive,
            tokens: count,
            models: (isActive && count > 0) ? (snap.modelsByDay[date] ?? []) : [],
            accent: accent
        )
    }

    private func hoverHighlight(level: Int8, cellSide: CGFloat) -> some View {
        let isDark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: HeatmapCellStyle.cornerRadius(for: cellSide), style: .continuous)
        return shape
            .fill(HeatmapCellStyle.baseColor(active: level >= 0, isDark: isDark))
            .frame(width: cellSide, height: cellSide)
            .overlay {
                if level > 0 {
                    shape.fill(accent.opacity(HeatmapCellStyle.accentOpacity(for: Int(level), isDark: isDark)))
                }
            }
            .overlay(shape.stroke(AppContent.primary(colorScheme).opacity(0.92), lineWidth: 1.5))
            .shadow(color: accent.opacity(0.50), radius: 3)
    }

    // MARK: - Footer

    private func footerView(snap: HeatmapSnapshot) -> some View {
        let totalText = L("Total \(formatCompactNumber(Double(snap.totalTokens))) tokens",
                          "合计 \(formatCompactNumber(Double(snap.totalTokens))) tokens")
        let peakText = snap.maxDayTokens.map { peakSummaryText(for: $0, activeDays: snap.activeDayCount) }

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 6) {
                Text(totalText)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                if let peakText {
                    Text("·")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Text(peakText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(totalText)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                if let peakText {
                    Text(peakText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    // MARK: - Empty State

    private var emptyState: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.grid.3x3")
                .font(.title3)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("No usage recorded yet", "暂无使用记录"))
                    .font(.subheadline.weight(.semibold))
                Text(L("Local daily token data will appear here once logs are imported.",
                       "当本地日志被导入后，这里将显示每日 Token 数据。"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Helpers

    private static let peakDateFormatterZh: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        return f
    }()

    private static let peakDateFormatterEn: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d"
        return f
    }()

    private func peakSummaryText(for peak: (date: Date, tokens: Int), activeDays: Int) -> String {
        let formatter = isChinese ? Self.peakDateFormatterZh : Self.peakDateFormatterEn
        let peakDate = formatter.string(from: peak.date)
        let peakValue = formatCompactNumber(Double(peak.tokens))
        return L(
            "\(activeDays) active days · peak \(peakValue) on \(peakDate)",
            "活跃 \(activeDays) 天 · 最高 \(peakValue) 于 \(peakDate)"
        )
    }
}

// MARK: - Cell Canvas

/// 整张网格的单次绘制。Equatable：悬停只改高亮层，色阶 / 尺寸 / 配色不变时 SwiftUI 直接跳过重绘。
private struct HeatmapCellCanvas: View, Equatable {
    let levels: [Int8]
    let columns: Int
    let cellSide: CGFloat
    let spacing: CGFloat
    let accent: Color
    let isDark: Bool
    let todayIndex: Int?

    var body: some View {
        Canvas { context, _ in
            let pitch = cellSide + spacing
            let radius = HeatmapCellStyle.cornerRadius(for: cellSide)
            let activeBase = GraphicsContext.Shading.color(HeatmapCellStyle.baseColor(active: true, isDark: isDark))
            let inactiveBase = GraphicsContext.Shading.color(HeatmapCellStyle.baseColor(active: false, isDark: isDark))
            let accentShadings: [GraphicsContext.Shading] = (0...4).map {
                .color(accent.opacity(HeatmapCellStyle.accentOpacity(for: $0, isDark: isDark)))
            }

            for index in 0..<min(levels.count, columns * 7) {
                let level = Int(levels[index])
                let rect = CGRect(
                    x: CGFloat(index / 7) * pitch,
                    y: CGFloat(index % 7) * pitch,
                    width: cellSide,
                    height: cellSide
                )
                let path = Path(roundedRect: rect, cornerRadius: radius, style: .continuous)
                context.fill(path, with: level >= 0 ? activeBase : inactiveBase)
                if level > 0 {
                    context.fill(path, with: accentShadings[min(level, 4)])
                }
                if index == todayIndex {
                    context.stroke(path, with: .color(accent), lineWidth: 1.2)
                }
            }
        }
    }
}

/// 格子配色：每个格子先铺不透明底色，再叠品牌色。这样强度仍有层次，但不会把卡片内容透到格子里。
private enum HeatmapCellStyle {
    static func cornerRadius(for cellSide: CGFloat) -> CGFloat {
        max(2, min(4, cellSide * 0.24))
    }

    static func baseColor(active: Bool, isDark: Bool) -> Color {
        if isDark {
            return active
                ? Color(red: 0.196, green: 0.208, blue: 0.235)
                : Color(red: 0.145, green: 0.153, blue: 0.173)
        }
        return active
            ? Color(red: 0.871, green: 0.894, blue: 0.925)
            : Color(red: 0.929, green: 0.945, blue: 0.965)
    }

    static func accentOpacity(for level: Int, isDark: Bool) -> Double {
        switch level {
        case 1: return isDark ? 0.44 : 0.38
        case 2: return isDark ? 0.62 : 0.56
        case 3: return isDark ? 0.80 : 0.74
        case 4: return isDark ? 0.98 : 0.92
        default: return 0
        }
    }
}

// MARK: - Supporting Types

private struct HeatmapHoverState: Equatable {
    /// 快照数组内的绝对下标（周序号 * 7 + 行），窗口宽度变化导致裁剪列数变化时仍指向同一天。
    let cellIndex: Int
    /// 数据刷新后快照 key 改变，旧悬停自动失效，鼠标再动一下即按新数据重建 tooltip。
    let snapshotKey: String
}

/// 热力图品牌色需要同时承担标题、焦点描边和色阶端点，因此按主题分别校准。
/// 浅色版本加深以满足小字号文字对比；深色版本提亮，避免在炭灰表面发闷。
enum HeatmapBrandColor {
    static func claude(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.902, green: 0.510, blue: 0.290)
            : Color(red: 0.659, green: 0.310, blue: 0.149)
    }

    static func codex(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.537, green: 0.584, blue: 1.000)
            : Color(red: 0.310, green: 0.361, blue: 0.784)
    }

    static func openCode(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.208, green: 0.804, blue: 0.745)
            : Color(red: 0.000, green: 0.490, blue: 0.459)
    }

    static func antigravity(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.235, green: 0.725, blue: 0.980)
            : Color(red: 0.055, green: 0.502, blue: 0.745)
    }
}

struct HeatmapTooltipPresentation {
    let sourceID: String
    let date: Date
    let isActive: Bool
    let tokens: Int
    let models: [HeatmapModelDetail]
    let accent: Color

    var identity: String {
        "\(sourceID)|\(date.timeIntervalSinceReferenceDate)"
    }
}

// MARK: - Root Tooltip Overlay

/// 悬停格上报的 tooltip 内容 + 自身位置锚点（由根层解析到根坐标系）。
struct HeatmapHoverEntry {
    let presentation: HeatmapTooltipPresentation
    let anchor: Anchor<CGRect>
}

struct HeatmapHoverPreferenceKey: PreferenceKey {
    static var defaultValue: [HeatmapHoverEntry] = []
    static func reduce(value: inout [HeatmapHoverEntry], nextValue: () -> [HeatmapHoverEntry]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    /// 在页面根层挂载热力图 tooltip。悬停格经 anchorPreference 上报位置与内容，这里解析后绘制浮层：
    /// 页面 body 不持有悬停状态（悬停不触发整页重渲染），热力图也无需读取 frame(in:)（滚动不重建网格）。
    /// 浮层是 ScrollView / LazyVGrid 的上层，不受单个网格行的绘制顺序或卡片边界限制。
    func heatmapTooltipOverlay() -> some View {
        overlayPreferenceValue(HeatmapHoverPreferenceKey.self) { entries in
            HeatmapTooltipOverlayHost(entry: entries.last)
        }
    }
}

private struct HeatmapTooltipOverlayHost: View {
    let entry: HeatmapHoverEntry?

    var body: some View {
        if let entry {
            GeometryReader { proxy in
                HeatmapFloatingTooltipLayer(
                    presentation: entry.presentation,
                    anchor: proxy[entry.anchor],
                    containerSize: proxy.size
                )
                .id(entry.presentation.identity)
            }
            .allowsHitTesting(false)
        }
    }
}

/// 页面根层唯一的热力图检查器，由 heatmapTooltipOverlay 挂载。
struct HeatmapFloatingTooltipLayer: View {
    let presentation: HeatmapTooltipPresentation
    /// 悬停格在根层坐标系中的位置。
    let anchor: CGRect
    let containerSize: CGSize

    @EnvironmentObject private var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var measuredSize: CGSize = .zero

    private static let horizontalMargin: CGFloat = 12
    private static let verticalMargin: CGFloat = 12
    private static let anchorGap: CGFloat = 10
    private static let maxPanelWidth: CGFloat = 304
    private static let maxVisibleModels = 4

    var body: some View {
        let panelWidth = min(Self.maxPanelWidth, max(220, containerSize.width - Self.horizontalMargin * 2))
        let panelHeight = measuredSize.height > 0 ? measuredSize.height : estimatedHeight
        let origin = panelOrigin(width: panelWidth, height: panelHeight)

        tooltipCard
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: panelWidth, alignment: .topLeading)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: HeatmapTooltipSizeKey.self, value: proxy.size)
                }
            }
            .offset(x: origin.x, y: origin.y)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .allowsHitTesting(false)
            .onPreferenceChange(HeatmapTooltipSizeKey.self) { measuredSize = $0 }
            .onChange(of: presentation.identity) { _, _ in measuredSize = .zero }
    }

    private var estimatedHeight: CGFloat {
        let visible = presentation.models.prefix(Self.maxVisibleModels)
        let detailRows = visible.filter { !modelDetailText($0).isEmpty }.count
        return 76 + CGFloat(visible.count * 19 + detailRows * 11) + (presentation.models.count > visible.count ? 14 : 0)
    }

    private func panelOrigin(width: CGFloat, height: CGFloat) -> CGPoint {
        let maxX = max(Self.horizontalMargin, containerSize.width - width - Self.horizontalMargin)
        let x = min(max(anchor.midX - width / 2, Self.horizontalMargin), maxX)

        let above = anchor.minY - Self.anchorGap - height
        let below = anchor.maxY + Self.anchorGap
        let maxY = max(Self.verticalMargin, containerSize.height - height - Self.verticalMargin)
        let y: CGFloat
        if above >= Self.verticalMargin {
            y = above
        } else if below + height <= containerSize.height - Self.verticalMargin {
            y = below
        } else {
            y = min(max(below, Self.verticalMargin), maxY)
        }
        return CGPoint(x: x, y: y)
    }

    private var tooltipCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            if presentation.isActive && !presentation.models.isEmpty {
                Divider()
                    .overlay(AppStroke.subtle(colorScheme))
                    .padding(.vertical, 7)

                modelList
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .foregroundStyle(AppContent.floatingPrimary(colorScheme))
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AppSurface.floatingPanel(colorScheme))
                .shadow(color: AppShadow.floatingPanel(colorScheme), radius: 22, y: 9)
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.06), radius: 2, y: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(AppStroke.floatingPanel(colorScheme), lineWidth: 1)
        )
        .overlay(alignment: .leading) {
            Capsule(style: .continuous)
                .fill(presentation.accent)
                .frame(width: 3)
                .padding(.vertical, 11)
                .padding(.leading, 1)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(formattedDate)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AppContent.floatingPrimary(colorScheme))
                .lineLimit(1)

            Spacer(minLength: 8)

            if presentation.isActive {
                VStack(alignment: .trailing, spacing: 1) {
                    Text("Tokens")
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(AppContent.floatingTertiary(colorScheme))
                    Text(formatNumber(presentation.tokens))
                        .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(AppContent.floatingPrimary(colorScheme))
                }
            } else {
                Text(L("Future", "尚未到达"))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(AppContent.floatingTertiary(colorScheme))
            }
        }
    }

    private var modelList: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(L("Models", "模型"))
                    .font(.system(size: 9, weight: .semibold))
                Text("\(presentation.models.count)")
                    .font(.system(size: 9).monospacedDigit())
            }
            .foregroundStyle(AppContent.floatingTertiary(colorScheme))

            ForEach(Array(presentation.models.prefix(Self.maxVisibleModels)), id: \.model) { entry in
                modelRow(entry)
            }

            if presentation.models.count > Self.maxVisibleModels {
                Text(L(
                    "+\(presentation.models.count - Self.maxVisibleModels) more models",
                    "还有 \(presentation.models.count - Self.maxVisibleModels) 个模型"
                ))
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(AppContent.floatingTertiary(colorScheme))
                .padding(.leading, 11)
            }
        }
    }

    private func modelRow(_ entry: HeatmapModelDetail) -> some View {
        let detail = modelDetailText(entry)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle()
                .fill(presentation.accent)
                .frame(width: 6, height: 6)

            VStack(alignment: .leading, spacing: 1) {
                Text(entry.model)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(AppContent.floatingPrimary(colorScheme))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 8.5).monospacedDigit())
                        .foregroundStyle(AppContent.floatingTertiary(colorScheme))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            Text(formatCompactNumber(Double(entry.tokens)))
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(AppContent.floatingSecondary(colorScheme))
                .fixedSize()
        }
    }

    private func modelDetailText(_ entry: HeatmapModelDetail) -> String {
        var parts: [String] = []
        if entry.inputTokens > 0 {
            parts.append("\(L("In", "输入")) \(formatCompactNumber(Double(entry.inputTokens)))")
        }
        if entry.outputTokens > 0 {
            parts.append("\(L("Out", "输出")) \(formatCompactNumber(Double(entry.outputTokens)))")
        }
        if entry.cacheReadTokens > 0 {
            parts.append("\(L("Cache", "缓存")) \(formatCompactNumber(Double(entry.cacheReadTokens)))")
        }
        if entry.cacheCreateTokens > 0 {
            parts.append("\(L("Write", "写入")) \(formatCompactNumber(Double(entry.cacheCreateTokens)))")
        }
        return parts.joined(separator: " · ")
    }

    private var formattedDate: String {
        let formatter = appState.language == "zh" ? Self.dateFormatterZh : Self.dateFormatterEn
        return formatter.string(from: presentation.date)
    }

    private static let dateFormatterZh: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日 EEE"
        return formatter
    }()

    private static let dateFormatterEn: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, MMM d, yyyy"
        return formatter
    }()
}

private struct HeatmapTooltipSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        value = nextValue()
    }
}

// MARK: - Grid Geometry

/// 网格尺寸推导（视图与布局共用同一公式）。
nonisolated enum HeatmapGridGeometry {
    /// 格子边长上下限：7pt 以下难以稳定辨识强度与 hover；放不下时宁可少显示最早几周。
    static let minCellSide: CGFloat = 7
    static let maxCellSide: CGFloat = 16
    static let compactGridSpacing: CGFloat = 2
    static let regularGridSpacing: CGFloat = 3
    static let weekdayLabelWidth: CGFloat = 28
    static let monthLabelHeight: CGFloat = 14
    static let monthToGridSpacing: CGFloat = 4

    struct Metrics {
        let cellSide: CGFloat
        let spacing: CGFloat
        let visibleWeeks: Int
        /// 窄宽时从最早几周裁剪：可见第 0 列对应快照第 weekOffset 周。
        let weekOffset: Int
        let gridWidth: CGFloat
        let gridHeight: CGFloat
        let contentHeight: CGFloat

        var pitch: CGFloat { cellSide + spacing }
    }

    /// 按可用宽度推导格子边长与显示周数：宽窗口铺满（16pt 格子），
    /// 窄窗口先压缩格子、连最小格子都放不下时再从最早周裁剪，永不溢出卡片。
    static func metrics(totalWidth rawWidth: CGFloat, weeks: Int) -> Metrics {
        // 布局探测时可能收到 .infinity 提议；Int(.infinity) 会直接崩溃，按理想宽度推导。
        let totalWidth = rawWidth.isFinite ? rawWidth : idealWidth(weeks: weeks)
        let availableWidth = max(0, totalWidth - weekdayLabelWidth)
        let spacing = totalWidth < 340 ? compactGridSpacing : regularGridSpacing
        let fitWeeks = max(1, Int((availableWidth + spacing) / (minCellSide + spacing)))
        let visibleWeeks = max(1, min(weeks, fitWeeks))
        let cellSide = max(
            minCellSide,
            min(maxCellSide, (availableWidth - CGFloat(visibleWeeks - 1) * spacing) / CGFloat(visibleWeeks))
        )
        let gridHeight = cellSide * 7 + spacing * 6
        return Metrics(
            cellSide: cellSide,
            spacing: spacing,
            visibleWeeks: visibleWeeks,
            weekOffset: weeks - visibleWeeks,
            gridWidth: CGFloat(visibleWeeks) * cellSide + CGFloat(visibleWeeks - 1) * spacing,
            gridHeight: gridHeight,
            contentHeight: monthLabelHeight + monthToGridSpacing + gridHeight
        )
    }

    /// 无宽度约束（询问理想尺寸）时的宽度：所有周都用最大格子铺开。
    static func idealWidth(weeks: Int) -> CGFloat {
        weekdayLabelWidth + CGFloat(weeks) * maxCellSide + CGFloat(max(weeks - 1, 0)) * regularGridSpacing
    }
}

/// 按提议宽度直接给出网格高度，子视图（GeometryReader）拿到的就是最终尺寸。
/// 取代原先「先按估计高度 108 渲染、再经 preference 回传真实高度」的两轮布局。
private nonisolated struct HeatmapGridFrameLayout: Layout {
    let weeks: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? HeatmapGridGeometry.idealWidth(weeks: weeks)
        return CGSize(width: width, height: HeatmapGridGeometry.metrics(totalWidth: width, weeks: weeks).contentHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
        }
    }
}
