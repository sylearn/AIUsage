import SwiftUI

/// 按客户端堆叠的柱状图，悬停看当天明细。
/// 所有柱子在一个 Canvas 里一次画完；悬停只重画，不改动布局。
struct StackedBarChart: View {
    struct Series: Identifiable, Equatable {
        let id: String
        let name: String
        let color: Color
    }

    struct Column: Equatable {
        /// 浮层标题，例如「12 月 17 日」。
        let title: String
        /// 与 series 一一对应。
        let values: [Double]
        var isCurrent = false
        var total: Double { values.reduce(0, +) }
    }

    let series: [Series]
    let columns: [Column]
    /// 横轴文字：柱子序号和内容。
    let ticks: [(index: Int, text: String)]
    let format: (Double) -> String
    var height: CGFloat = 122
    var showsScale = false
    /// 刻度用的写法，不给就和浮层一样。
    var scaleFormat: ((Double) -> String)?
    /// 点一根柱子，再点一次取消。为 nil 时不可点。
    var onSelect: ((Int) -> Void)?
    var selected: Int?
    @State private var hovered: Int?
    @State private var width: CGFloat = 0
    @Environment(\.colorScheme) private var scheme

    private var peak: Double { Self.niceCeiling(columns.map(\.total).max() ?? 0) }
    private var plotWidth: CGFloat { max(0, width - (showsScale ? 48 : 0)) }

    var body: some View {
        VStack(spacing: 6) {
            Canvas { context, _ in draw(in: context) }
                .frame(height: height)
                .onContinuousHover { phase in
                    if case .active(let point) = phase { hovered = index(at: point.x) } else { hovered = nil }
                }
                .contentShape(Rectangle())
                .onTapGesture { point in if let onSelect, let index = index(at: point.x), columns[index].total > 0 { onSelect(index) } }
                .overlay(alignment: .topTrailing) { if showsScale, peak > 0 { scale } }
                .overlay(alignment: .topLeading) { tooltip }
            axis
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Bar chart", "柱状图"))
        .accessibilityValue(columns.last.map { "\($0.title) \(format($0.total))" } ?? "")
    }

    private var slot: CGFloat { columns.isEmpty ? 0 : plotWidth / CGFloat(columns.count) }

    private func index(at x: CGFloat) -> Int? {
        guard slot > 0, x >= 0, x < plotWidth else { return nil }
        return min(columns.count - 1, Int(x / slot))
    }

    private func draw(in context: GraphicsContext) {
        guard slot > 0 else { return }
        let gap = min(5, slot * 0.24), barWidth = min(44, max(1, slot - gap))
        for (index, column) in columns.enumerated() {
            let x = CGFloat(index) * slot + (slot - barWidth) / 2
            guard peak > 0, column.total > 0 else {
                // 没有用量的日子留一条底线，看得出是零而不是缺数据。
                context.fill(Path(CGRect(x: x, y: height - 1.5, width: barWidth, height: 1.5)), with: .color(.secondary.opacity(0.3)))
                continue
            }
            var context = context
            context.opacity = (hovered ?? selected).map { $0 == index || index == selected ? 1 : 0.42 } ?? (column.isCurrent ? 1 : 0.78)
            let total = max(2, height * column.total / peak)
            context.clip(to: Path(roundedRect: CGRect(x: x, y: height - total, width: barWidth, height: total + 4), cornerRadius: min(3, barWidth / 3)))
            var y = height
            for (part, value) in column.values.enumerated() where value > 0 {
                let part = (part, total * value / column.total)
                y -= part.1
                context.fill(Path(CGRect(x: x, y: y, width: barWidth, height: max(0.5, part.1 - (part.1 > 3 ? 1 : 0)))), with: .color(series[part.0].color))
            }
        }
    }

    private var scale: some View {
        ZStack(alignment: .topTrailing) {
            Text((scaleFormat ?? format)(peak)).offset(y: -2)
            Text((scaleFormat ?? format)(peak / 2)).offset(y: height / 2 - 7)
        }
        .font(AppFont.tick).monospacedDigit().foregroundStyle(AppContent.tertiary(scheme)).allowsHitTesting(false)
    }

    /// 刻度画在浮层里：位置由测得的宽度算出，若参与布局，窗口缩小时会反过来把图撑宽。
    private var axis: some View {
        Color.clear.frame(height: 14).overlay(alignment: .topLeading) { tickLabels }
    }

    private var tickLabels: some View {
        ZStack(alignment: .topLeading) {
            // 占住原点，否则整排文字会以最左边那个为起点。
            Color.clear.frame(width: 0, height: 0)
            ForEach(ticks, id: \.index) { tick in
                Text(tick.text).font(AppFont.tick).monospacedDigit().foregroundStyle(AppContent.tertiary(scheme)).fixedSize()
                    // 对准柱子中间；两头放不下时贴边。
                    .alignmentGuide(.leading) { size in
                        -max(0, min(plotWidth - size.width, (CGFloat(tick.index) + 0.5) * slot - size.width / 2))
                    }
            }
        }
    }

    @ViewBuilder
    private var tooltip: some View {
        if let hovered, columns.indices.contains(hovered) {
            let column = columns[hovered], center = (CGFloat(hovered) + 0.5) * slot
            ChartTooltip(title: column.title, value: format(column.total), rows: zip(series, column.values).filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
                .map { .init(id: $0.id, name: $0.name, color: $0.color, value: format($1)) })
                // 放在柱子旁边，靠右放不下就换到左边。
                .offset(x: center + slot / 2 + 8 + ChartTooltip.width > width ? max(0, center - slot / 2 - 8 - ChartTooltip.width) : center + slot / 2 + 8, y: 4)
        }
    }

    /// 刻度取整：$86 → $90，1,234 → 1,500。
    static func niceCeiling(_ value: Double) -> Double {
        guard value > 0, value.isFinite else { return 0 }
        let magnitude = pow(10, floor(log10(value)))
        let steps: [Double] = [1, 1.2, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 9, 10]
        return (steps.first { $0 * magnitude >= value } ?? 10) * magnitude
    }
}

/// 图表旁的浮层：标题、合计，再逐项列出。
struct ChartTooltip: View {
    struct Row: Identifiable {
        let id: String
        let name: String
        let color: Color
        let value: String
    }

    static let width: CGFloat = 176
    let title: String
    let value: String
    var rows: [Row] = []
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous)
        VStack(spacing: 5) {
            HStack { Text(title).foregroundStyle(.secondary); Spacer(minLength: 8); Text(value).font(AppFont.number()) }
            ForEach(rows) { row in
                HStack(spacing: 7) {
                    Circle().fill(row.color).frame(width: 7, height: 7)
                    Text(row.name).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(row.value).font(AppFont.number(12)).foregroundStyle(ChartTint.text(row.color))
                }
            }
        }
        .font(AppFont.note).lineLimit(1)
        .padding(.horizontal, 12).padding(.vertical, 10).frame(width: Self.width)
        .background(AppSurface.floatingPanel(scheme), in: shape)
        .overlay(shape.strokeBorder(AppStroke.card(scheme)))
        .shadow(color: .black.opacity(scheme == .dark ? 0.4 : 0.14), radius: 12, y: 4)
        .allowsHitTesting(false).transition(.identity)
    }
}

extension StatsDataAdapter.SourceFamily {
    var displayName: String {
        switch self {
        case .all: L("All", "全部")
        case .claude: "Claude"
        case .codex: "Codex"
        case .opencode: "OpenCode"
        case .harness: "Harness"
        case .pi: "Pi"
        case .openclaw: "OpenClaw"
        case .hermes: "Hermes"
        case .antigravity: "Antigravity"
        }
    }

    var iconName: String { self == .harness ? "dsh" : rawValue }

    /// 图表和图例里的品牌色，全应用一致。
    var tint: Color {
        switch self {
        case .all: .accentColor
        case .claude: ChartTint.claude
        case .codex: ChartTint.codex
        case .opencode: ChartTint.openCode
        case .harness: ChartTint.harness
        case .pi: ChartTint.pi
        case .openclaw: ChartTint.openClaw
        case .hermes: ChartTint.hermes
        case .antigravity: ChartTint.antigravity
        }
    }

    /// 同一品牌色的文字版。
    var textTint: Color { self == .all ? .primary : ChartTint.text(tint) }
}

/// 把按天的用量变成图表数据。
enum UsageChart {
    static func series(_ families: [StatsDataAdapter.SourceFamily]) -> [StackedBarChart.Series] {
        families.map { .init(id: $0.rawValue, name: $0.displayName, color: $0.tint) }
    }

    static func columns(_ columns: [UsageDays.Column], families: [StatsDataAdapter.SourceFamily], byCost: Bool) -> [StackedBarChart.Column] {
        columns.map { column in
            .init(title: title(column), values: families.map { family in
                let amount = column.amounts[family] ?? .init()
                return byCost ? amount.usd : Double(amount.tokens)
            }, isCurrent: column.isCurrent)
        }
    }

    static func ticks(_ columns: [UsageDays.Column]) -> [(index: Int, text: String)] {
        guard let first = columns.first, columns.count > 1 else { return columns.first.map { [(0, axisText($0))] } ?? [] }
        let last = columns.count - 1
        if first.isMonth || columns.count <= 7 { return columns.indices.map { ($0, columns.count > 14 && $0 % 2 == 1 ? "" : axisText(columns[$0])) } }
        let step = max(1, Int((Double(columns.count) / 4).rounded()))
        var result = stride(from: 0, to: last - step / 2, by: step).map { ($0, axisText(columns[$0])) }
        result.append((last, columns[last].isCurrent ? L("Today", "今天") : axisText(columns[last])))
        return result
    }

    static var locale: Locale { Locale(identifier: AppSettings.shared.language == "zh" ? "zh_CN" : "en_US") }

    static func title(_ column: UsageDays.Column) -> String {
        column.isMonth
            ? column.start.formatted(.dateTime.year().month().locale(locale))
            : column.start.formatted(.dateTime.month().day().weekday().locale(locale))
    }

    private static func axisText(_ column: UsageDays.Column) -> String {
        column.isMonth ? column.start.formatted(.dateTime.month().locale(locale)) : column.start.formatted(.dateTime.month().day().locale(locale))
    }
}
