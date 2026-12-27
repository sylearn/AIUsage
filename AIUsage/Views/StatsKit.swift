import SwiftUI

// MARK: - Stats Kit
// 用量统计、调用分析和工具库共用的零件：大数字、占比条、可排序表头、活跃格子。

// MARK: - Period

/// 自选日期，两个统计页共用同一段。
@propertyWrapper
struct CustomDates: DynamicProperty {
    @AppStorage("callAnalytics.customStart") private var start = 0.0
    @AppStorage("callAnalytics.customEnd") private var end = 0.0

    /// 首日到末日的次日；没选过时是最近 7 天。
    var wrappedValue: Range<Date> {
        get {
            let calendar = Calendar.current, today = calendar.startOfDay(for: Date())
            func day(_ stored: Double, back: Int) -> Date {
                stored > 0 ? calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: stored)) : calendar.date(byAdding: .day, value: -back, to: today) ?? today
            }
            let a = day(start, back: 6), b = day(end, back: 0), last = max(a, b)
            return min(a, b)..<(calendar.date(byAdding: .day, value: 1, to: last) ?? last)
        }
        nonmutating set {
            start = newValue.lowerBound.timeIntervalSinceReferenceDate
            end = newValue.upperBound.addingTimeInterval(-3_600).timeIntervalSinceReferenceDate
        }
    }
}

/// 今日、本周、本月、全部，外加自选日期。
struct StatsPeriodPicker: View {
    @Binding var period: DistributionPeriod
    @CustomDates private var dates
    @State private var picksDates = false

    var body: some View {
        AppSegmented(segments: DistributionPeriod.allCases.map { item in
            item == .custom
                ? .init(value: item, title: period == .custom ? Self.label(dates) : L("Choose dates", "自选日期"), systemImage: "calendar", iconOnly: period != .custom)
                : .init(value: item, title: item.label)
        }, selection: Binding(get: { period }, set: { period = $0; picksDates = $0 == .custom }))
        .popover(isPresented: $picksDates, arrowEdge: .bottom) { editor }
    }

    private var lastDay: Date { dates.upperBound.addingTimeInterval(-3_600) }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                ForEach([7, 14, 30, 90], id: \.self) { days in
                    Button(L("\(days) days", "\(days) 天")) { recent(days) }.buttonStyle(AppButtonStyle(isCompact: true))
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text(L("From", "从")).foregroundStyle(.secondary)
                    DatePicker("", selection: Binding(get: { dates.lowerBound }, set: { dates = $0..<max(dates.upperBound, $0.addingTimeInterval(86_400)) }),
                               in: ...lastDay, displayedComponents: .date)
                }
                GridRow {
                    Text(L("To", "到")).foregroundStyle(.secondary)
                    DatePicker("", selection: Binding(get: { lastDay }, set: { dates = dates.lowerBound..<$0.addingTimeInterval(7_200) }),
                               in: dates.lowerBound...Date(), displayedComponents: .date)
                }
            }
            .labelsHidden().datePickerStyle(.field).font(AppFont.body)
        }
        .padding(16)
    }

    private func recent(_ days: Int) {
        let calendar = Calendar.current, today = calendar.startOfDay(for: Date())
        dates = (calendar.date(byAdding: .day, value: 1 - days, to: today) ?? today)..<today.addingTimeInterval(7_200)
    }

    static func label(_ dates: Range<Date>) -> String {
        let last = dates.upperBound.addingTimeInterval(-3_600)
        func text(_ date: Date) -> String { date.formatted(.dateTime.month(.defaultDigits).day().locale(UsageChart.locale)) }
        return Calendar.current.isDate(last, inSameDayAs: dates.lowerBound) ? text(last) : "\(text(dates.lowerBound)) – \(text(last))"
    }
}

/// 一个指标：标题在上，数字在下。
struct StatFigure: View {
    let title: String
    let value: String
    var isHero = false
    var tint: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(AppFont.note).foregroundStyle(.secondary)
            Text(value).font(isHero ? AppFont.figure : AppFont.number(17)).foregroundStyle(tint ?? .primary)
        }
        .lineLimit(1).fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// 图例；带数字时兼作各客户端的合计。
struct ChartLegend: View {
    struct Item: Identifiable {
        let id: String
        let name: String
        let color: Color
        var value: String?
    }

    let items: [Item]

    var body: some View {
        HStack(spacing: 16) {
            ForEach(items) { item in
                HStack(spacing: 6) {
                    Circle().fill(item.color).frame(width: 7, height: 7)
                    Text(item.name).foregroundStyle(.secondary)
                    if let value = item.value { Text(value).font(AppFont.number(12)) }
                }
                .fixedSize()
            }
        }
        .font(AppFont.note)
    }
}

/// 占比条，fraction 在 0 到 1 之间。
struct ShareBar: View {
    let fraction: Double
    let tint: Color
    var height: CGFloat = 5

    var body: some View {
        Canvas { context, size in
            let y = (size.height - height) / 2
            context.fill(Path(roundedRect: CGRect(x: 0, y: y, width: size.width, height: height), cornerRadius: height / 2), with: .color(AppSignal.track))
            guard fraction > 0 else { return }
            let width = max(height, size.width * min(1, fraction))
            context.fill(Path(roundedRect: CGRect(x: 0, y: y, width: width, height: height), cornerRadius: height / 2), with: .color(tint))
        }
        .frame(height: 12).accessibilityHidden(true)
    }
}

/// 点一下按这一列排序，再点一下反过来。
struct SortHeader<Key: Hashable>: View {
    let title: String
    let key: Key
    @Binding var sort: Key
    @Binding var ascending: Bool
    var alignment = Alignment.trailing
    @State private var hovered = false

    var body: some View {
        Button {
            if sort == key { ascending.toggle() } else { sort = key; ascending = false }
        } label: {
            HStack(spacing: 3) {
                Text(title)
                if sort == key { Image(systemName: ascending ? "arrow.up" : "arrow.down").font(.system(size: 9, weight: .bold)) }
            }
            .foregroundStyle(sort == key || hovered ? .primary : .secondary)
            .frame(maxWidth: .infinity, alignment: alignment).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .help(L("Sort by \(title)", "按\(title)排序"))
        .accessibilityAddTraits(sort == key ? .isSelected : [])
    }
}

/// 页内的空状态：说明为什么是空的，以及怎么会有内容。
struct PanelPlaceholder: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 24, weight: .light)).foregroundStyle(.tertiary).padding(.bottom, 4)
            Text(title).font(AppFont.bodyStrong)
            Text(message).font(AppFont.note).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity, minHeight: 180).padding(.vertical, AppSpace.l)
    }
}

// MARK: - Activity

/// 每天一格的活跃图，周一在最上面。宽度能放下几周就画几周；悬停看当天，点一格选中那天。
struct ActivityGrid: View {
    struct Day: Equatable {
        let date: Date
        let value: Double
        let detail: [ChartTooltip.Row]

        static func == (lhs: Day, rhs: Day) -> Bool { lhs.date == rhs.date && lhs.value == rhs.value }
    }

    /// 从早到晚、每天一项，最后一项是今天。
    let days: [Day]
    let format: (Double) -> String
    var selected: Date?
    let onSelect: (Date) -> Void
    @State private var width: CGFloat = 0
    @State private var hovered: Int?
    @Environment(\.colorScheme) private var scheme

    static let cell: CGFloat = 14, gap: CGFloat = 4
    private static let pitch = cell + gap
    static func weeks(in width: CGFloat) -> Int { min(53, max(1, Int((width + gap) / pitch))) }

    var body: some View {
        let grid = Grid(days: days, weeks: Self.weeks(in: width))
        VStack(alignment: .leading, spacing: 6) {
            Canvas { context, _ in draw(grid, in: context) }
                .frame(height: Self.pitch * 7 - Self.gap)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case .active(let point) = phase { hovered = grid.index(at: point) } else { hovered = nil }
                }
                .onTapGesture { point in if let index = grid.index(at: point), days[index].value > 0 { onSelect(days[index].date) } }
                .overlay(alignment: .topLeading) { tooltip(grid) }
                .zIndex(1)
            Color.clear.frame(height: 14).overlay(alignment: .topLeading) { months(grid) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Activity by day", "每日活跃"))
        .accessibilityValue(L("\(days.filter { $0.value > 0 }.count) active days", "\(days.filter { $0.value > 0 }.count) 个活跃日"))
    }

    private struct Grid {
        let first: Int
        let leading: Int
        let columns: Int
        let count: Int
        let thresholds: [Double]

        init(days: [Day], weeks: Int) {
            count = days.count
            guard let today = days.last?.date else { first = 0; leading = 0; columns = 0; thresholds = []; return }
            // 今天所在的列从周一开始；往前数 weeks 列。
            let weekday = (Calendar.current.component(.weekday, from: today) + 5) % 7
            let wanted = (weeks - 1) * 7 + weekday + 1
            first = max(0, count - wanted)
            leading = max(0, wanted - count)
            columns = weeks
            let values = days[first...].map(\.value).filter { $0 > 0 }.sorted()
            thresholds = values.isEmpty ? [] : [0.25, 0.5, 0.75].map { values[Int(Double(values.count - 1) * $0)] }
        }

        func position(_ index: Int) -> (column: Int, row: Int) {
            let slot = index - first + leading
            return (slot / 7, slot % 7)
        }

        func index(at point: CGPoint) -> Int? {
            let column = Int(point.x / ActivityGrid.pitch), row = Int(point.y / ActivityGrid.pitch)
            guard point.x >= 0, point.y >= 0, column < columns, row < 7 else { return nil }
            let index = column * 7 + row - leading + first
            return index >= first && index < count ? index : nil
        }

        func level(_ value: Double) -> Int { value <= 0 ? 0 : 1 + thresholds.filter { value > $0 }.count }
    }

    private func draw(_ grid: Grid, in context: GraphicsContext) {
        let tint = AppAccent.control(scheme)
        for index in grid.first..<max(grid.first, grid.count) {
            let position = grid.position(index), day = days[index]
            let rect = CGRect(x: CGFloat(position.column) * Self.pitch, y: CGFloat(position.row) * Self.pitch, width: Self.cell, height: Self.cell)
            let shape = Path(roundedRect: rect, cornerRadius: 3.5)
            let level = grid.level(day.value)
            context.fill(shape, with: .color(level == 0 ? .secondary.opacity(0.14) : tint.opacity([0.3, 0.5, 0.74, 1][level - 1])))
            if day.date == selected || index == hovered {
                context.stroke(Path(roundedRect: rect.insetBy(dx: -1, dy: -1), cornerRadius: 4.5), with: .color(.primary.opacity(0.85)), lineWidth: 1.5)
            }
        }
    }

    /// 月份写在当月 1 号所在的那一列下面；离上一个太近或会伸出右边时不写。
    private func months(_ grid: Grid) -> some View {
        let calendar = Calendar.current
        var labels: [(column: Int, text: String)] = []
        for index in grid.first..<max(grid.first, grid.count) where calendar.component(.day, from: days[index].date) == 1 || index == grid.first {
            let column = grid.position(index).column
            if let last = labels.last, column - last.column < 3 {
                // 开头半个月和下个月挨着时，留下完整的那个月。
                guard labels.count == 1, last.column == grid.position(grid.first).column else { continue }
                labels.removeLast()
            }
            guard column <= grid.columns - 2 || grid.columns < 3 else { continue }
            labels.append((column, days[index].date.formatted(.dateTime.month().locale(UsageChart.locale))))
        }
        return ZStack(alignment: .topLeading) {
            ForEach(labels, id: \.column) { label in
                Text(label.text).font(AppFont.tick).foregroundStyle(AppContent.tertiary(scheme)).fixedSize().offset(x: CGFloat(label.column) * Self.pitch)
            }
        }
    }

    @ViewBuilder
    private func tooltip(_ grid: Grid) -> some View {
        if let hovered, days.indices.contains(hovered) {
            let day = days[hovered], position = grid.position(hovered)
            let x = CGFloat(position.column) * Self.pitch
            ChartTooltip(title: day.date.formatted(.dateTime.month().day().weekday().locale(UsageChart.locale)),
                         value: day.value > 0 ? format(day.value) : L("None", "没有"), rows: day.detail)
                .offset(x: x + Self.pitch + 6 + ChartTooltip.width > width ? x - 6 - ChartTooltip.width : x + Self.pitch + 6, y: CGFloat(position.row) * Self.pitch - 10)
        }
    }
}
