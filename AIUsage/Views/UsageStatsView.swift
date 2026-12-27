import SwiftUI

// MARK: - Usage Stats
// 用量统计：选客户端和时间段 → 看总量与走势 → 看钱花在哪些模型上。
// 数据全部来自 StatsPageModel（后台算好每种组合）。点一根柱子或一格，表格就只看那一天。

struct UsageStatsView: View {
    private var stats = StatsPageModel.shared
    @AppStorage(DefaultsKey.proxyStatsMetric) private var metric = Metric.cost
    @AppStorage(DefaultsKey.proxyStatsPeriod) private var period = DistributionPeriod.month
    @AppStorage(DefaultsKey.proxyStatsFamily) private var storedFamily = Family.all.rawValue
    @AppStorage(DefaultsKey.proxyStatsTrack) private var storedTrack = UsageTrack.combined.rawValue
    @CustomDates private var dates
    @State private var focus: Focus?
    @State private var width: CGFloat = 1_000
    @Environment(\.colorScheme) private var scheme

    typealias Family = StatsDataAdapter.SourceFamily
    enum Metric: String { case cost, tokens }

    /// 表格只看其中一段时间。
    struct Focus: Equatable {
        let range: Range<Date>
        let title: String
    }

    /// 选中的客户端被隐藏或不再有账目时回到「全部」，不改写偏好。
    private var family: Family {
        let stored = Family(rawValue: storedFamily) ?? .all
        return stats.snapshot?.presentFamilies.contains(stored) == true ? stored : .all
    }
    private var track: UsageTrack { family.supportsTracks ? UsageTrack(storedRawValue: storedTrack) : .combined }
    /// 非代理用量没有价格，只能看 Tokens。
    private var byCost: Bool { metric == .cost && track != .nonProxy }
    private var isWide: Bool { width >= 940 }

    var body: some View {
        let scope = stats.snapshot?.scope(family: family, track: track) ?? .empty
        ScrollView {
            VStack(alignment: .leading, spacing: AppSpace.l) {
                VStack(alignment: .leading, spacing: 14) {
                    header(scope)
                    if let snapshot = stats.snapshot, !snapshot.presentFamilies.isEmpty { filters(snapshot) }
                }
                content(scope)
            }
            .padding(.horizontal, isWide ? AppSpace.page : 20).padding(.top, 18).padding(.bottom, AppSpace.xl)
            .frame(maxWidth: 1_320).frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .appPageBackground(scheme)
        .onAppear { stats.start() }
        .onChange(of: [storedFamily, storedTrack, period.rawValue, "\(dates)"]) { focus = nil }
    }

    // MARK: Header

    private func header(_ scope: StatsScopeData) -> some View {
        AppPageHeader(title: L("Usage Stats", "用量统计"), status: status(scope)) {
            StatsPeriodPicker(period: $period)
            if track != .nonProxy {
                AppSegmented(segments: [.init(value: .cost, title: L("Cost", "费用")), .init(value: .tokens, title: "Tokens")], selection: $metric)
            }
        }
    }

    private func status(_ scope: StatsScopeData) -> String {
        guard scope.dataRange.days > 0 else { return L("Local sessions and proxy logs", "本机会话与代理日志") }
        return L("\(scope.dataRange.days) days of local sessions and proxy logs", "覆盖 \(scope.dataRange.days) 天的本机会话与代理日志")
    }

    private func filters(_ snapshot: StatsPageSnapshot) -> some View {
        let families = [.all] + Family.ledgerFamilies.filter(snapshot.presentFamilies.contains)
        return HStack(spacing: AppSpace.s) {
            AppSegmented(segments: families.map { .init(value: $0, title: $0.displayName, providerIcon: $0 == .all ? nil : $0.iconName) },
                         selection: Binding(get: { family }, set: { storedFamily = $0.rawValue }), isCompact: width < 760)
            if family.supportsTracks {
                AppSegmented(segments: UsageTrack.allCases.map { .init(value: $0, title: $0.label) },
                             selection: Binding(get: { track }, set: { storedTrack = $0.rawValue }))
                    .help(L("Proxy: through the AIUsage proxy, with costs. Non-Proxy: read from local logs, tokens only.",
                            "代理：经过 AIUsage 代理，有费用。非代理：读取本地日志，只有 Token。"))
            }
        }
    }

    // MARK: Content

    @ViewBuilder
    private func content(_ scope: StatsScopeData) -> some View {
        if stats.snapshot == nil {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 320)
        } else if scope.daily.isEmpty {
            PanelPlaceholder(icon: "chart.bar", title: L("No usage yet", "还没有用量"),
                             message: L("Usage appears after you use Claude Code, Codex, OpenCode or DeepSeek Harness on this Mac.",
                                        "在这台 Mac 上用过 Claude Code、Codex、OpenCode 或 DeepSeek Harness 后，这里会显示用量。"))
                .appPanel()
        } else {
            let now = Date(), span = UsageDays.span(period, custom: dates, now: now)
            let columns = UsageDays.columns(scope.daily, period: period, span: span, now: now)
            let rows = period == .custom ? scope.models(in: dates) : scope.models[period]
            UsageHero(scope: scope, total: period == .custom ? .init(rows) : scope.overall[period], columns: columns, period: period, byCost: byCost, isWide: isWide, now: now, focus: focus, onFocus: toggle)
            if family == .claude, track != .proxy, let tokens = stats.snapshot?.claudeUnverifiedTokens {
                Text(L("Another \(tokens) historical tokens have no confirmed source and are not counted.", "另有 \(tokens) 历史 Token 来源待确认，没有计入。"))
                    .font(AppFont.note).foregroundStyle(.secondary)
            }
            let layout = isWide ? AnyLayout(HStackLayout(alignment: .top, spacing: AppSpace.l)) : AnyLayout(VStackLayout(spacing: AppSpace.l))
            layout {
                UsageLedger(rows: focus.map { scope.models(in: $0.range) } ?? rows, trends: scope.trends,
                            byCost: byCost, showsCost: track != .nonProxy, showsClients: family == .all, focus: focus, onClear: { focus = nil })
                    .frame(maxWidth: .infinity)
                UsageActivity(days: scope.daily, byCost: byCost, focus: focus, onFocus: toggle)
                    .frame(width: isWide ? 324 : nil)
            }
        }
    }

    private func toggle(_ next: Focus) { focus = focus == next ? nil : next }
}

// MARK: - Hero

private struct UsageHero: View {
    let scope: StatsScopeData
    let total: StatsDataAdapter.OverallStats
    let columns: [UsageDays.Column]
    let period: DistributionPeriod
    let byCost: Bool
    let isWide: Bool
    let now: Date
    let focus: UsageStatsView.Focus?
    let onFocus: (UsageStatsView.Focus) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom, spacing: 32) { figures; Spacer(minLength: 16); legend }
                VStack(alignment: .leading, spacing: 12) { HStack(alignment: .bottom, spacing: 26) { figures }; legend }
            }
            StackedBarChart(
                series: UsageChart.series(scope.families), columns: UsageChart.columns(columns, families: scope.families, byCost: byCost),
                ticks: UsageChart.ticks(columns), format: { byCost ? formatCurrency($0) : formatCompactNumber($0) },
                height: isWide ? 178 : 140, showsScale: true,
                scaleFormat: { (byCost ? formatCurrencyCompact($0) : formatCompactNumber($0)).replacingOccurrences(of: ".0", with: "") },
                onSelect: { onFocus(.init(range: columns[$0].range, title: UsageChart.title(columns[$0]))) },
                selected: focus.flatMap { focus in columns.firstIndex { $0.range == focus.range } }
            )
        }
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 14)
        .appPanel()
    }

    @ViewBuilder
    private var figures: some View {
        let tokens = formatCompactNumber(Double(total.tokens))
        StatFigure(title: byCost ? period == .custom ? L("Cost", "费用") : L("\(period.label) cost", "\(period.label)费用") : period == .custom ? "Tokens" : "\(period.label) Tokens", value: byCost ? formatCurrency(total.cost) : tokens, isHero: true)
        if byCost { StatFigure(title: "Tokens", value: tokens) }
        StatFigure(title: L("Cache hits", "缓存命中"), value: total.cacheTokens + total.inputTokens > 0 ? String(format: "%.1f%%", total.cacheHitRate) : "—")
        if period == .today {
            if let yesterday = scope.daily.dropLast().last { StatFigure(title: L("Yesterday", "昨天"), value: format(yesterday.total(byCost: byCost))) }
        } else {
            StatFigure(title: L("Daily average", "日均"), value: format((byCost ? total.cost : Double(total.tokens)) / Double(max(1, days))))
            if let change = UsageDays.change(scope.daily, period: period, byCost: byCost, now: now) {
                StatFigure(title: period == .week ? L("vs last week", "比上周同期") : L("vs last month", "比上月同期"), value: Self.signed(change))
            }
        }
    }

    /// 日均按已经过去的天数算，不把还没到的日子算进去。
    private var days: Int { columns.first?.isMonth == true ? scope.daily.filter { $0.date >= columns[0].start && $0.date < columns[columns.count - 1].range.upperBound }.count : columns.count }

    private var legend: some View {
        // 看今天时图上有两周，图例仍只算今天，和左边的大数字一致。
        let counted = period == .today ? columns.filter(\.isCurrent) : columns
        return ChartLegend(items: scope.families.count < 2 ? [] : scope.families.map { family in
            let sum = counted.reduce(0.0) { $0 + (byCost ? $1.amounts[family]?.usd ?? 0 : Double($1.amounts[family]?.tokens ?? 0)) }
            return .init(id: family.rawValue, name: family.displayName, color: family.tint, value: byCost ? formatCurrencyCompact(sum) : formatCompactNumber(sum))
        })
    }

    private func format(_ value: Double) -> String { byCost ? formatCurrency(value) : formatCompactNumber(value) }

    private static func signed(_ change: Double) -> String {
        let percent = Int((abs(change) * 100).rounded())
        return percent == 0 ? "0%" : (change < 0 ? "−" : "+") + "\(percent)%"
    }
}

// MARK: - Ledger

private struct UsageLedger: View {
    typealias Row = StatsDataAdapter.ModelAggregate
    enum Sort: Hashable { case metric, name, cost, tokens, cache }
    enum Group: String { case model, client }

    let rows: [Row]
    let trends: [String: [UsageDay.Amount]]
    let byCost: Bool
    let showsCost: Bool
    let showsClients: Bool
    let focus: UsageStatsView.Focus?
    let onClear: () -> Void
    @AppStorage("usageStats.group") private var storedGroup = Group.model
    @State private var sort = Sort.metric
    @State private var ascending = false
    @State private var expanded: String?
    @State private var showsAll = false
    @State private var width: CGFloat = 700
    @Environment(\.colorScheme) private var scheme

    private static let limit = 10
    private var group: Group { showsClients ? storedGroup : .model }
    private var showsTrend: Bool { width >= 640 }
    private var showsCache: Bool { width >= 540 }

    private struct Line: Identifiable {
        var row: Row
        let id: String
        let name: String
        let trend: [UsageDay.Amount]
    }

    var body: some View {
        let lines = lines, total = lines.reduce(0) { $0 + value($1.row) }
        VStack(alignment: .leading, spacing: 0) {
            title.padding(.bottom, 8)
            if lines.isEmpty {
                PanelPlaceholder(icon: "tray", title: L("Nothing in this period", "这段时间没有用量"), message: L("Pick another period above.", "换一个时间段看看。"))
            } else {
                columnHeaders.frame(height: 28)
                ForEach(showsAll ? lines : Array(lines.prefix(Self.limit))) { line in
                    Divider()
                    LedgerRow(isExpanded: expanded == line.id, action: { expanded = expanded == line.id ? nil : line.id }) {
                        cells(line, share: total > 0 ? value(line.row) / total : 0)
                    } detail: { detail(line.row) }
                }
                if lines.count > Self.limit {
                    Divider()
                    Button(showsAll ? L("Show less", "收起") : L("Show \(lines.count - Self.limit) more", "再显示 \(lines.count - Self.limit) 个")) { showsAll.toggle() }
                        .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
            }
        }
        .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 6)
        .onGeometryChange(for: CGFloat.self) { $0.size.width - 36 } action: { width = $0 }
        .appPanel()
    }

    private var title: some View {
        HStack(spacing: AppSpace.s) {
            Text(group == .model ? L("Models", "模型") : L("Clients", "客户端")).font(AppFont.bodyStrong).accessibilityAddTraits(.isHeader)
            if let focus {
                Button(action: onClear) {
                    HStack(spacing: 5) { Text(focus.title); Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                }
                .buttonStyle(AppButtonStyle(kind: .tinted, isCompact: true)).help(L("Show the whole period", "看整个时间段"))
            }
            Spacer(minLength: 0)
            if showsClients {
                AppSegmented(segments: [.init(value: .model, title: L("By model", "按模型")), .init(value: .client, title: L("By client", "按客户端"))], selection: $storedGroup)
            }
        }
        .frame(height: 30)
    }

    // MARK: Columns

    /// 表头和每一行共用同一组列宽。
    private func columns<Name: View, Share: View, Cost: View, Tokens: View, Cache: View, Trend: View>(
        name: Name, share: Share, cost: Cost, tokens: Tokens, cache: Cache, trend: Trend
    ) -> some View {
        HStack(spacing: 14) {
            name.frame(maxWidth: .infinity, alignment: .leading)
            share.frame(width: 112)
            if showsCost { cost.frame(width: 80, alignment: .trailing) }
            tokens.frame(width: 64, alignment: .trailing)
            if showsCache { cache.frame(width: 58, alignment: .trailing) }
            if showsTrend { trend.frame(width: 92, alignment: .trailing) }
        }
    }

    private var columnHeaders: some View {
        columns(name: SortHeader(title: group == .model ? L("Model", "模型") : L("Client", "客户端"), key: Sort.name, sort: $sort, ascending: $ascending, alignment: .leading),
                share: Text(L("Share", "占比")).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading),
                cost: SortHeader(title: L("Cost", "费用"), key: Sort.cost, sort: resolvedSort, ascending: $ascending),
                tokens: SortHeader(title: "Tokens", key: Sort.tokens, sort: resolvedSort, ascending: $ascending),
                cache: SortHeader(title: L("Cached", "缓存命中"), key: Sort.cache, sort: $sort, ascending: $ascending),
                trend: Text(L("30 days", "近 30 天")).foregroundStyle(.secondary))
            .font(AppFont.note).lineLimit(1)
    }

    /// 默认跟着页面口径排，箭头落在实际生效的那一列上。
    private var resolvedSort: Binding<Sort> {
        Binding(get: { sort == .metric ? (byCost ? .cost : .tokens) : sort }, set: { sort = $0 })
    }

    private func cells(_ line: Line, share: Double) -> some View {
        let row = line.row
        return columns(
            name: HStack(spacing: 8) {
                ProviderIconView(row.family.iconName, size: 15)
                Text(line.name).font(AppFont.bodyStrong).lineLimit(1).truncationMode(.middle).help(line.name)
                if group == .model, row.track == .nonProxy { AppTag(text: row.track.label) }
            },
            share: HStack(spacing: 8) {
                ShareBar(fraction: share, tint: row.family.tint)
                Text(share > 0 && share < 0.001 ? "<0.1%" : String(format: "%.1f%%", share * 100)).font(AppFont.number(12, weight: .medium)).foregroundStyle(.secondary).frame(width: 42, alignment: .trailing)
            },
            cost: Text(row.hasCost ? formatCurrency(row.cost) : "—").font(AppFont.number())
                .foregroundStyle(row.hasCost ? .primary : .tertiary)
                .help(row.hasCost ? "" : L("Covered by a subscription, or no price is known for this model", "包含在订阅内，或没有这个模型的价格")),
            tokens: Text(formatCompactNumber(Double(row.tokens))).font(AppFont.number(13, weight: .medium)).foregroundStyle(.secondary),
            cache: Text(row.cacheHitRate.map { "\(Int(($0 * 100).rounded()))%" } ?? "—").font(AppFont.number(13, weight: .medium)).foregroundStyle(.secondary),
            trend: TrendBars(values: line.trend.map { byCost && row.hasCost ? $0.usd : Double($0.tokens) }, tint: row.family.tint).frame(height: 20)
        )
    }

    private func detail(_ row: Row) -> some View {
        let parts = [(L("Input", "输入"), row.inputTokens), (L("Output", "输出"), row.outputTokens),
                     (L("Cache read", "读缓存"), row.cacheReadTokens), (L("Cache write", "写缓存"), row.cacheCreationTokens)]
        return HStack(spacing: 28) {
            ForEach(parts, id: \.0) { part in
                VStack(alignment: .leading, spacing: 1) {
                    Text(part.0).font(AppFont.tick).foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(formatCompactNumber(Double(part.1))).font(AppFont.number())
                        if row.tokens > 0 { Text("\(Int((Double(part.1) / Double(row.tokens) * 100).rounded()))%").font(AppFont.tick).monospacedDigit().foregroundStyle(.tertiary) }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 41)
    }

    // MARK: Rows

    private func value(_ row: Row) -> Double { byCost ? row.cost : Double(row.tokens) }

    private var lines: [Line] {
        let lines = group == .model
            ? rows.map { Line(row: $0, id: $0.id, name: $0.model, trend: trends[$0.id] ?? []) }
            : Dictionary(grouping: rows, by: \.family).map { family, members in
                var sum = Row(family: family, rawModel: family.displayName)
                members.forEach { sum += $0 }
                let trend = trends.filter { $0.key.hasPrefix(family.rawValue + "|") }.values.reduce([UsageDay.Amount]()) { partial, next in
                    partial.isEmpty ? next : zip(partial, next).map { .init(usd: $0.usd + $1.usd, tokens: $0.tokens + $1.tokens) }
                }
                return Line(row: sum, id: family.rawValue, name: family.displayName, trend: trend)
            }
        let key = resolvedSort.wrappedValue
        return lines.sorted { a, b in
            if key == .name { return (a.name.localizedStandardCompare(b.name) == .orderedAscending) != ascending }
            func amount(_ line: Line) -> Double {
                switch key {
                case .cost: line.row.cost
                case .cache: line.row.cacheHitRate ?? -1
                default: Double(line.row.tokens)
                }
            }
            let x = amount(a), y = amount(b)
            if x != y { return (x > y) != ascending }
            // 费用相同（例如都不计费）时，用得多的在前。
            return a.row.tokens != b.row.tokens ? a.row.tokens > b.row.tokens : a.id < b.id
        }
    }
}

/// 表格行：整行可点，展开后在下面补充细节。
struct LedgerRow<Cells: View, Detail: View>: View {
    let isExpanded: Bool
    let action: () -> Void
    @ViewBuilder let cells: () -> Cells
    @ViewBuilder let detail: () -> Detail
    @State private var hovered = false

    var body: some View {
        VStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0)).frame(width: 10)
                    cells()
                }
                .frame(height: 42).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityValue(isExpanded ? L("Expanded", "已展开") : L("Collapsed", "已收起"))
            if isExpanded { detail().padding(.bottom, 12) }
        }
        .background { RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous).fill(Color.primary.opacity(hovered || isExpanded ? 0.035 : 0)).padding(.horizontal, -8).padding(.vertical, 1) }
        .onHover { hovered = $0 }
    }
}

/// 表格里的小走势：每天一根，今天最亮。
struct TrendBars: View {
    let values: [Double]
    let tint: Color

    var body: some View {
        Canvas { context, size in
            guard let peak = values.max(), peak > 0 else { return }
            let slot = size.width / CGFloat(values.count)
            for (index, value) in values.enumerated() {
                let height = value > 0 ? max(2, size.height * value / peak) : 1
                let bar = CGRect(x: CGFloat(index) * slot, y: size.height - height, width: max(1, slot - 1), height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 0.8), with: .color(value > 0 ? tint.opacity(index == values.count - 1 ? 1 : 0.62) : .secondary.opacity(0.25)))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Activity

private struct UsageActivity: View {
    let days: [UsageDay]
    let byCost: Bool
    let focus: UsageStatsView.Focus?
    let onFocus: (UsageStatsView.Focus) -> Void
    @State private var width: CGFloat = 288

    var body: some View {
        let weeks = ActivityGrid.weeks(in: width), shown = days.suffix(weeks * 7)
        let active = shown.filter { value($0) > 0 }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("Activity", "活跃")).font(AppFont.bodyStrong).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Text(L("Last \(weeks) weeks", "近 \(weeks) 周")).font(AppFont.note).foregroundStyle(.tertiary)
            }
            .frame(height: 30)
            ActivityGrid(days: days.map { day in
                .init(date: day.date, value: value(day), detail: day.amounts.map { family, amount in
                    .init(id: family.rawValue, name: family.displayName, color: family.tint, value: format(byCost ? amount.usd : Double(amount.tokens)))
                }.sorted { $0.name < $1.name })
            }, format: format, selected: focus.map(\.range.lowerBound), onSelect: { date in
                let column = UsageDays.Column(start: date, isMonth: false, isCurrent: false, amounts: [:])
                onFocus(.init(range: column.range, title: UsageChart.title(column)))
            })
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .zIndex(1)
            HStack(alignment: .top, spacing: 24) {
                StatFigure(title: L("Active days", "活跃天数"), value: "\(active.count) / \(shown.count)")
                StatFigure(title: L("Streak", "连续"), value: L("\(streak) d", "\(streak) 天"))
                StatFigure(title: L("Busiest day", "最高一天"), value: format(active.map(value).max() ?? 0))
            }
        }
        .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .appPanel()
    }

    private func value(_ day: UsageDay) -> Double { day.total(byCost: byCost) }
    private func format(_ value: Double) -> String { byCost ? formatCurrency(value) : formatCompactNumber(value) }

    /// 到今天为止连续多少天有用量；今天还没用过时从昨天算起。
    private var streak: Int {
        var rest = days[...]
        if let today = rest.last, value(today) <= 0 { rest = rest.dropLast() }
        return rest.reversed().prefix { value($0) > 0 }.count
    }
}

#Preview {
    UsageStatsView().frame(width: 1_080, height: 760)
}
