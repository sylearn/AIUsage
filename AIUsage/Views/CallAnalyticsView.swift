import AgentTools
import QuotaBackend
import SwiftUI

// MARK: - Call Analytics
// 调用分析：各客户端用了哪些 MCP、技能和工具，成不成功、快不快，以及哪些装了却没用。
// 数据来自本机会话日志；筛选和整理在后台做，页面只画结果。

struct CallAnalyticsView: View {
    private var store = CallAnalyticsStore.shared
    private var library = ToolInventoryStore.shared
    @AppStorage("callAnalytics.period") private var period = DistributionPeriod.month
    @AppStorage("callAnalytics.scope") private var storedSource = "all"
    @ObservedObject private var settings = AppSettings.shared
    @CustomDates private var dates
    @State private var focus: UsageStatsView.Focus?
    @State private var data: CallPageData?
    @State private var unused: [ToolUsageIndex.Unused] = []
    @State private var lens = CallLedger.Lens.mcp
    @State private var filter = ""
    @State private var showsSources = false
    @State private var width: CGFloat = 1_000
    @Environment(\.colorScheme) private var scheme

    private var hidden: Set<CallSourceKind> { AgentVisibility.hiddenCallSources(hidden: settings.hiddenStatisticsSections) }
    /// 选中的客户端被隐藏时回到「全部」，不改写偏好。
    private var source: CallSourceKind? { CallSourceKind(rawValue: storedSource).flatMap { hidden.contains($0) ? nil : $0 } }
    private var isWide: Bool { width >= 940 }

    private var query: CallPageData.Query {
        .init(version: store.version, source: source, hidden: hidden, period: period,
              span: UsageDays.span(period, custom: dates, now: Date()), focus: focus?.range)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppSpace.l) {
                VStack(alignment: .leading, spacing: 14) { header; filters }
                content
            }
            .padding(.horizontal, isWide ? AppSpace.page : 20).padding(.top, 18).padding(.bottom, AppSpace.xl)
            .frame(maxWidth: 1_320).frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .appPageBackground(scheme)
        .task { openRevealed(); async let tools: Void = library.refresh(); await store.refresh(); await tools }
        .task(id: query) {
            guard store.hasLoaded else { return }
            let snapshot = store.snapshot, query = query
            let next = await Task.detached(priority: .userInitiated) { CallPageData(snapshot, query: query, now: Date()) }.value
            if !Task.isCancelled { data = next }
        }
        .task(id: [store.version, library.version]) {
            let usage = store.toolUsage, inventory = library.inventory
            unused = await Task.detached(priority: .utility) { usage.unused(in: inventory, now: Date()) }.value
        }
        .onChange(of: [storedSource, period.rawValue, "\(dates)"]) { focus = nil }
    }

    /// 从工具库跳过来：看最近 30 天用得到的「全部」，并筛出那一个。
    private func openRevealed() {
        guard let target = store.reveal else { return }
        store.reveal = nil
        lens = target.isSkill ? .skill : .mcp
        filter = target.name
        storedSource = "all"
        period = .overall
    }

    // MARK: Header

    private var header: some View {
        AppPageHeader(title: L("Call Analytics", "调用分析"), status: status) {
            StatsPeriodPicker(period: $period)
            Button { Task { await store.refresh() } } label: {
                if store.isRefreshing { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
            }
            .buttonStyle(AppButtonStyle()).keyboardShortcut("r", modifiers: .command).disabled(store.isRefreshing)
            .help(L("Rescan session logs", "重新扫描会话日志") + "  ⌘R").accessibilityLabel(L("Rescan session logs", "重新扫描会话日志"))
            Button { showsSources = true } label: { Image(systemName: "info") }
                .buttonStyle(AppButtonStyle()).help(L("Where the data comes from", "数据从哪里来")).accessibilityLabel(L("Where the data comes from", "数据从哪里来"))
                .popover(isPresented: $showsSources, arrowEdge: .bottom) { CallSourcesNote(sources: store.snapshot.sources.filter { !hidden.contains($0.source) }) }
        }
    }

    private var status: String {
        guard store.hasLoaded else { return L("Reading session logs…", "正在读取会话日志…") }
        let failed = store.snapshot.sources.filter { !hidden.contains($0.source) && $0.errorCode != nil && $0.errorCode != "legacy_identity_unknown" }
        if !failed.isEmpty { return L("Couldn't read \(failed.map(\.source.displayName).joined(separator: ", "))", "没能读取 \(failed.map(\.source.displayName).joined(separator: "、")) 的日志") }
        if store.isRefreshing { return L("Reading new sessions…", "正在读取新增的会话…") }
        let updated = formatRelativeRefreshTime(store.snapshot.generatedAt, language: settings.language)
        return L("From session logs on this Mac · updated \(updated.midSentence)", "来自本机会话日志 · \(updated)更新")
    }

    private var filters: some View {
        AppSegmented(segments: [.init(value: "all", title: L("All", "全部"))] + CallSourceKind.allCases.filter { !hidden.contains($0) }.map {
            .init(value: $0.rawValue, title: $0.family.displayName, providerIcon: $0.family.iconName)
        }, selection: Binding(get: { source?.rawValue ?? "all" }, set: { storedSource = $0 }), isCompact: width < 760)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let data, store.hasLoaded {
            if store.snapshot.isEmpty {
                PanelPlaceholder(icon: "point.3.connected.trianglepath.dotted", title: L("No calls yet", "还没有调用记录"),
                                 message: L("Calls appear after a coding agent uses a tool, a skill or an MCP server on this Mac.",
                                            "编程工具在这台 Mac 上用过工具、技能或 MCP 后，这里会显示。"))
                    .appPanel()
            } else {
                CallHero(data: data, isWide: isWide, focus: focus) { focus = focus == $0 ? nil : $0 }
                let layout = isWide ? AnyLayout(HStackLayout(alignment: .top, spacing: AppSpace.l)) : AnyLayout(VStackLayout(spacing: AppSpace.l))
                layout {
                    CallLedger(data: data, lens: $lens, filter: $filter, focus: focus, onClear: { focus = nil }).frame(maxWidth: .infinity)
                    CallAdvice(unused: unused, problems: data.problems, hasInventory: library.hasLoaded) { server in lens = .mcp; filter = server }
                        .frame(width: isWide ? 300 : nil)
                }
            }
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 320)
        }
    }
}

// MARK: - Hero

private struct CallHero: View {
    let data: CallPageData
    let isWide: Bool
    let focus: UsageStatsView.Focus?
    let onFocus: (UsageStatsView.Focus) -> Void

    var body: some View {
        let columns = data.columns, period = data.query.period
        let layout = isWide ? AnyLayout(HStackLayout(alignment: .top, spacing: 40)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
        layout {
            VStack(alignment: .leading, spacing: 14) {
                StatFigure(title: period == .custom ? L("Calls", "调用") : L("\(period.label) calls", "\(period.label)调用"), value: formatNumber(data.total), isHero: true)
                HStack(spacing: 24) {
                    StatFigure(title: "MCP", value: formatNumber(data.mcpCount))
                    StatFigure(title: L("Skills", "技能"), value: formatNumber(data.skillCount))
                    StatFigure(title: L("Built-in tools", "内置工具"), value: formatNumber(data.toolCount))
                }
            }
            .frame(minWidth: 232, alignment: .leading)
            VStack(alignment: .leading, spacing: 10) {
                StackedBarChart(series: UsageChart.series(data.families), columns: UsageChart.columns(columns, families: data.families, byCost: false),
                                ticks: UsageChart.ticks(columns), format: { formatNumber(Int($0)) }, height: 104, showsScale: true,
                                onSelect: { onFocus(.init(range: columns[$0].range, title: UsageChart.title(columns[$0]))) },
                                selected: focus.flatMap { focus in columns.firstIndex { $0.range == focus.range } })
                if data.families.count > 1 {
                    ChartLegend(items: data.families.map { .init(id: $0.rawValue, name: $0.displayName, color: $0.tint) })
                }
            }
        }
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 14)
        .appPanel()
    }
}

// MARK: - Ledger

struct CallLedger: View {
    enum Lens: String { case mcp, skill, tool, agent }
    enum Sort: Hashable { case name, count, rate, time }
    typealias Row = CallPageData.Row

    let data: CallPageData
    @Binding var lens: Lens
    @Binding var filter: String
    let focus: UsageStatsView.Focus?
    let onClear: () -> Void
    @State private var sort = Sort.count
    @State private var ascending = false
    @State private var expanded: Set<String> = []
    @State private var showsAll = false
    @State private var width: CGFloat = 700
    @Environment(\.colorScheme) private var scheme

    private var sources: [CallSourceKind] { CallSourceKind.allCases.filter { data.families.contains($0.family) } }

    private static let limit = 12
    private var showsMetrics: Bool { lens != .agent && width >= 520 }

    var body: some View {
        let rows = rows, peak = Double(rows.map(\.count).max() ?? 0)
        VStack(alignment: .leading, spacing: 0) {
            controls.padding(.bottom, 8)
            if rows.isEmpty {
                PanelPlaceholder(icon: filter.isEmpty ? "tray" : "magnifyingglass", title: filter.isEmpty ? L("No calls in this period", "这段时间没有调用") : L("No matches", "没有匹配的项"),
                                 message: filter.isEmpty ? L("Pick another period or client above.", "换一个时间段或客户端看看。") : L("Clear the filter to see everything.", "清除筛选后可以看到全部。"))
            } else {
                columnHeaders.frame(height: 28)
                ForEach(showsAll ? rows : Array(rows.prefix(Self.limit))) { row in
                    Divider()
                    LedgerRow(isExpanded: expanded.contains(row.id), action: { if expanded.remove(row.id) == nil { expanded.insert(row.id) } }) {
                        cells(row, peak: peak)
                    } detail: { detail(row, peak: peak) }
                }
                if rows.count > Self.limit {
                    Divider()
                    Button(showsAll ? L("Show less", "收起") : L("Show \(rows.count - Self.limit) more", "再显示 \(rows.count - Self.limit) 个")) { showsAll.toggle() }
                        .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
            }
        }
        .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 6)
        .onGeometryChange(for: CGFloat.self) { $0.size.width - 36 } action: { width = $0 }
        .appPanel()
        .onChange(of: lens) { expanded = []; showsAll = false }
    }

    private var controls: some View {
        HStack(spacing: AppSpace.s) {
            AppSegmented(segments: [.init(value: .mcp, title: "MCP"), .init(value: .skill, title: L("Skills", "技能")), .init(value: .tool, title: L("Tools", "工具"))]
                + (data.agents.isEmpty ? [] : [.init(value: .agent, title: L("Agents", "子代理"))]), selection: $lens)
            if let focus {
                Button(action: onClear) {
                    HStack(spacing: 5) { Text(focus.title); Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                }
                .buttonStyle(AppButtonStyle(kind: .tinted, isCompact: true)).help(L("Show the whole period", "看整个时间段"))
            }
            Spacer(minLength: 0)
            AppSearchField(prompt: L("Filter", "筛选"), text: $filter).frame(maxWidth: 190)
        }
    }

    // MARK: Columns

    private func columns<Name: View, Calls: View, Rate: View, Time: View, Clients: View>(
        name: Name, calls: Calls, rate: Rate, time: Time, clients: Clients
    ) -> some View {
        HStack(spacing: 14) {
            name.frame(maxWidth: .infinity, alignment: .leading)
            calls.frame(width: width >= 600 ? 190 : sources.count > 4 ? 90 : 130)
            if showsMetrics {
                rate.frame(width: 58, alignment: .trailing)
                time.frame(width: 72, alignment: .trailing)
            }
            clients.frame(width: ClientIcons.width(sources.count), alignment: .trailing)
        }
    }

    private var columnHeaders: some View {
        columns(name: SortHeader(title: title, key: Sort.name, sort: $sort, ascending: $ascending, alignment: .leading),
                calls: SortHeader(title: lens == .agent ? L("Sessions", "会话") : L("Calls", "调用"), key: Sort.count, sort: $sort, ascending: $ascending),
                rate: SortHeader(title: L("Success", "成功率"), key: Sort.rate, sort: $sort, ascending: $ascending),
                time: SortHeader(title: L("Average", "平均耗时"), key: Sort.time, sort: $sort, ascending: $ascending),
                clients: Text(L("Clients", "客户端")).foregroundStyle(.secondary))
            .font(AppFont.note).lineLimit(1)
    }

    private var title: String {
        switch lens {
        case .mcp: L("Server", "服务")
        case .skill: L("Skill", "技能")
        case .tool: L("Tool", "工具")
        case .agent: L("Agent", "代理")
        }
    }

    private func cells(_ row: Row, peak: Double, isChild: Bool = false) -> some View {
        columns(
            name: Text(name(row)).font(isChild ? AppFont.note : AppFont.bodyStrong).foregroundStyle(isChild ? .secondary : .primary)
                .lineLimit(1).truncationMode(.middle).help(row.name),
            calls: HStack(spacing: 10) {
                ShareBar(fraction: peak > 0 ? Double(row.count) / peak : 0, tint: AppAccent.control(scheme).opacity(isChild ? 0.5 : 1))
                Text(formatNumber(row.count)).font(AppFont.number(13, weight: isChild ? .medium : .semibold)).frame(width: 52, alignment: .trailing)
            },
            rate: Text(row.successRate.map(Self.percent) ?? "—").font(AppFont.number(13, weight: .medium))
                .foregroundStyle(row.successRate.map { $0 < 0.97 && row.known >= 20 ? AppSignal.fast : .secondary } ?? Color.secondary.opacity(0.6))
                .help(row.known > 0 ? L("\(formatNumber(row.failures)) of \(formatNumber(row.known)) failed", "\(formatNumber(row.known)) 次里失败 \(formatNumber(row.failures)) 次")
                    : L("The log doesn't record results", "日志里没有记录结果")),
            time: Text(row.averageMilliseconds.map(Self.duration) ?? "—").font(AppFont.number(13, weight: .medium)).foregroundStyle(row.averageMilliseconds == nil ? .tertiary : .secondary)
                .help(row.averageMilliseconds == nil ? L("The log doesn't record timing", "日志里没有记录耗时") : ""),
            clients: ClientIcons(clients: row.clients, sources: sources)
        )
    }

    /// MCP 展开看各个工具；其余展开看各客户端分别用了多少。
    @ViewBuilder
    private func detail(_ row: Row, peak: Double) -> some View {
        if lens == .mcp {
            VStack(spacing: 0) {
                ForEach(row.children) { child in cells(child, peak: peak, isChild: true).frame(height: 30).padding(.leading, 18) }
            }
        } else {
            WrapLayout(spacing: 26, lineSpacing: 8) {
                ForEach(CallSourceKind.allCases.filter { row.clients[$0] != nil }, id: \.self) { source in
                    HStack(spacing: 7) {
                        ProviderIconView(source.family.iconName, size: 14)
                        Text(source.family.displayName).foregroundStyle(.secondary)
                        Text(formatNumber(row.clients[source] ?? 0)).font(AppFont.number())
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(AppFont.note).padding(.leading, 18)
        }
    }

    private func name(_ row: Row) -> String {
        guard lens == .agent else { return row.name }
        return switch row.name {
        case "main": L("Main session", "主会话")
        case "subagent": L("Subagent", "子代理")
        default: row.name
        }
    }

    // MARK: Rows

    private var rows: [Row] {
        let source = switch lens {
        case .mcp: data.servers
        case .skill: data.skills
        case .tool: data.tools
        case .agent: data.agents
        }
        let term = filter.trimmingCharacters(in: .whitespaces)
        // 从工具库跳来的名字统一写成下划线，这里也按同样的写法比一次。
        func matches(_ text: String) -> Bool {
            text.localizedCaseInsensitiveContains(term) || ToolUsageIndex.Key(isSkill: false, name: text).name == ToolUsageIndex.Key(isSkill: false, name: term).name
        }
        let shown = term.isEmpty ? source : source.filter { row in matches(name(row)) || row.children.contains { matches($0.name) } }
        if sort == .count && !ascending { return shown }
        return shown.sorted { a, b in
            switch sort {
            case .name: return (a.name.localizedStandardCompare(b.name) == .orderedAscending) != ascending
            case .count: return a.count != b.count ? (a.count > b.count) != ascending : a.name < b.name
            // 没有数据的排在最后，不论升降序。
            case .rate: return Self.ordered(a.successRate, b.successRate, ascending) ?? (a.count > b.count)
            case .time: return Self.ordered(a.averageMilliseconds, b.averageMilliseconds, ascending) ?? (a.count > b.count)
            }
        }
    }

    private static func ordered(_ a: Double?, _ b: Double?, _ ascending: Bool) -> Bool? {
        guard let a, let b else { return a == nil && b == nil ? nil : a != nil }
        return a == b ? nil : (a > b) != ascending
    }

    static func percent(_ rate: Double) -> String { rate >= 1 ? "100%" : String(format: "%.1f%%", min(99.9, rate * 100)) }

    static func duration(_ milliseconds: Double) -> String {
        if milliseconds < 1_000 { return L("\(Int(milliseconds.rounded())) ms", "\(Int(milliseconds.rounded())) 毫秒") }
        let seconds = milliseconds / 1_000
        if seconds < 60 { return L(String(format: "%.1f s", seconds), String(format: "%.1f 秒", seconds)) }
        return L(String(format: "%.1f min", seconds / 60), String(format: "%.1f 分", seconds / 60))
    }
}

/// 用过的客户端图标。位置固定，上下行对得齐；没用过的留空。
struct ClientIcons: View {
    let clients: [CallSourceKind: Int]
    /// 要留位置的客户端：这段时间里有记录的那些。
    let sources: [CallSourceKind]

    static func width(_ count: Int) -> CGFloat { max(52, CGFloat(count) * 20 - 6) }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(sources, id: \.self) { source in
                if clients[source] != nil { ProviderIconView(source.family.iconName, size: 14) } else { Color.clear.frame(width: 14, height: 14) }
            }
        }
        .help(CallSourceKind.allCases.compactMap { source in clients[source].map { "\(source.displayName)：\(formatNumber($0))" } }.joined(separator: "\n"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CallSourceKind.allCases.filter { clients[$0] != nil }.map(\.displayName).joined(separator: ", "))
    }
}

// MARK: - Advice

/// 右侧：装了却没用的工具，和失败偏多的服务。
private struct CallAdvice: View {
    let unused: [ToolUsageIndex.Unused]
    let problems: [CallPageData.Problem]
    let hasInventory: Bool
    let onProblem: (String) -> Void
    @State private var showsAll = false

    private static let limit = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(L("Not being used", "可以清理")).font(AppFont.bodyStrong).accessibilityAddTraits(.isHeader)
                if !unused.isEmpty { Text("\(unused.count)").font(AppFont.number(12, weight: .medium)).foregroundStyle(.tertiary) }
            }
            .frame(height: 30)
            if unused.isEmpty {
                Text(hasInventory ? L("Everything installed has been used in the last 60 days.", "装着的工具近 60 天都用过。") : L("Checking installed tools…", "正在核对已安装的工具…"))
                    .font(AppFont.note).foregroundStyle(.secondary).padding(.vertical, 6)
            } else {
                ForEach(showsAll ? unused : Array(unused.prefix(Self.limit))) { item in
                    row(item)
                    if item.id != (showsAll ? unused.last?.id : unused.prefix(Self.limit).last?.id) { Divider() }
                }
                if unused.count > Self.limit {
                    Button(showsAll ? L("Show less", "收起") : L("Show \(unused.count - Self.limit) more", "再显示 \(unused.count - Self.limit) 个")) { showsAll.toggle() }
                        .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).padding(.top, 2)
                }
            }
            if !problems.isEmpty {
                Divider().padding(.vertical, 12)
                Text(L("Worth a look", "值得留意")).font(AppFont.bodyStrong).accessibilityAddTraits(.isHeader).padding(.bottom, 6)
                VStack(alignment: .leading, spacing: 10) { ForEach(problems.prefix(4)) { problem($0) } }
            }
        }
        .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .appPanel()
    }

    private func row(_ item: ToolUsageIndex.Unused) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.install.kind.librarySymbol).font(.system(size: 13)).foregroundStyle(.tertiary).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.install.name).font(AppFont.bodyStrong).lineLimit(1).truncationMode(.middle)
                Text((item.install.kind == .skill ? L("Skill", "技能") : "MCP") + " · " + Self.lastUsed(item.lastUsed)).font(AppFont.note).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(L("View", "查看")) {
                ToolInventoryStore.shared.reveal = item.install.location
                AppState.shared.selectedSection = .agentTools
            }
            .buttonStyle(AppButtonStyle(isCompact: true)).help(L("Open in Tool Library", "在工具库中打开"))
        }
        .frame(height: 50)
    }

    private static func lastUsed(_ date: Date?) -> String {
        guard let date else { return L("no calls on record", "没有调用记录") }
        let sameYear = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
        let text = date.formatted((sameYear ? Date.FormatStyle.dateTime.month() : .dateTime.year().month()).locale(UsageChart.locale))
        return L("last used in \(text)", "上次使用在 \(text)")
    }

    private func problem(_ item: CallPageData.Problem) -> some View {
        Button { onProblem(item.server) } label: {
            (Text(item.server).fontWeight(.semibold)
                + Text(item.tool.map { L(" failed \(formatNumber(item.failures)) times, mostly in \($0).", " 失败 \(formatNumber(item.failures)) 次，集中在 \($0)。") }
                       ?? L(" failed \(formatNumber(item.failures)) times.", " 失败 \(formatNumber(item.failures)) 次。")).foregroundStyle(.secondary))
                .font(AppFont.body).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(L("Show this server in the list", "在左侧列表中查看"))
    }
}

// MARK: - Sources

private struct CallSourcesNote: View {
    let sources: [CallSourceStatus]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Where the data comes from", "数据从哪里来")).font(AppFont.heading)
            VStack(spacing: 9) {
                ForEach(sources, id: \.source) { status in
                    HStack(spacing: 8) {
                        ProviderIconView(status.source.family.iconName, size: 15)
                        Text(status.source.displayName).font(AppFont.body)
                        Spacer(minLength: 12)
                        Text(Self.detail(status)).font(AppFont.note).monospacedDigit().foregroundStyle(status.errorCode == nil ? .secondary : AppSignal.fast)
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text(L("Counts come from the session logs these clients keep on this Mac. Calls already counted stay even if the session is deleted. Traffic from Claude Desktop and Science isn't included.",
                       "次数来自这些客户端在本机留下的会话日志。已经统计过的调用，删除会话后仍会保留。不包含 Claude Desktop 与 Science 的流量。"))
                Text(L("Claude Code doesn't log timing, and Codex logs results only for MCP calls, so some cells are empty.",
                       "Claude Code 不记录耗时，Codex 只记录 MCP 的结果，所以有些格子是空的。"))
                Text(L("Codex has no explicit skill calls; reading a skill's SKILL.md counts as one use.", "Codex 没有专门的技能调用记录，读取一次 SKILL.md 算用了一次。"))
            }
            .font(AppFont.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(18).frame(width: 380)
    }

    private static func detail(_ status: CallSourceStatus) -> String {
        if status.errorCode == "legacy_identity_unknown" { return L("\(formatNumber(status.eventCount)) calls, some older ones estimated", "\(formatNumber(status.eventCount)) 次，部分旧记录为估算") }
        if status.errorCode != nil { return L("Couldn't be read", "没能读取") }
        return status.available || status.eventCount > 0 ? L("\(formatNumber(status.eventCount)) calls", "\(formatNumber(status.eventCount)) 次") : L("No sessions found", "没有会话")
    }
}

#Preview {
    CallAnalyticsView().frame(width: 1_080, height: 760)
}
