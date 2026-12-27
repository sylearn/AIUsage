import Foundation

/// 按天、按客户端的用量。仪表盘、菜单栏和用量统计的柱状图共用。
nonisolated struct UsageDay: Identifiable, Equatable, Sendable {
    struct Amount: Equatable, Sendable {
        var usd = 0.0
        var tokens = 0
    }

    let date: Date
    var amounts: [StatsDataAdapter.SourceFamily: Amount] = [:]
    var id: Date { date }

    func total(byCost: Bool) -> Double {
        amounts.values.reduce(0) { $0 + (byCost ? $1.usd : Double($1.tokens)) }
    }
}

nonisolated enum UsageDays {
    /// 一周从周一开始，与账本的「本周」合计一致，不随系统地区变化。
    static var calendar: Calendar {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        return calendar
    }

    /// 从有记录的第一天到今天，每天一项，没有用量的日子补零。
    static func build(_ points: [CostTimelinePoint], family: StatsDataAdapter.SourceFamily, now: Date) -> [UsageDay] {
        let calendar = calendar
        var amounts: [Date: [StatsDataAdapter.SourceFamily: UsageDay.Amount]] = [:]
        for point in points where point.usd != 0 || point.tokens != 0 {
            guard let date = BucketDateParser.parseOptional(point.bucket).map(calendar.startOfDay) else { continue }
            amounts[date, default: [:]][family, default: .init()].usd += point.usd
            amounts[date]?[family]?.tokens += point.tokens
        }
        return fill(amounts, now: now)
    }

    /// 把几个客户端各自的记录并到一起。每份都止于今天，起点可以不同。
    static func merge(_ parts: [[UsageDay]]) -> [UsageDay] {
        var result = parts.max { $0.count < $1.count } ?? []
        for part in parts where !part.isEmpty {
            let offset = result.count - part.count
            for (index, day) in part.enumerated() { result[offset + index].amounts.merge(day.amounts) { first, _ in first } }
        }
        return result
    }

    /// 图上的一根柱子：一天，或时间跨度很长时的一个月。
    struct Column: Equatable, Sendable {
        let start: Date
        let isMonth: Bool
        let isCurrent: Bool
        var amounts: [StatsDataAdapter.SourceFamily: UsageDay.Amount]

        /// 这根柱子覆盖的日期。
        var range: Range<Date> {
            start..<(UsageDays.calendar.date(byAdding: isMonth ? .month : .day, value: 1, to: start) ?? start.addingTimeInterval(86_400))
        }
    }

    /// 时间段对应的日期；「全部」不设限。
    static func span(_ period: DistributionPeriod, custom: Range<Date>, now: Date) -> Range<Date>? {
        let calendar = calendar, today = calendar.startOfDay(for: now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) else { return nil }
        switch period {
        case .today: return today..<tomorrow
        case .week: return (calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today)..<tomorrow
        case .month: return (calendar.dateInterval(of: .month, for: today)?.start ?? today)..<tomorrow
        case .overall: return nil
        case .custom: return custom
        }
    }

    /// 图表的柱子：平时一天一根，超过三个月时一个月一根。
    static func columns(_ days: [UsageDay], period: DistributionPeriod, span: Range<Date>?, now: Date) -> [Column] {
        let calendar = calendar, today = calendar.startOfDay(for: now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) else { return [] }
        // 账本没有小时粒度；看今天时给出最近两周，才有参照。
        let start = period == .today ? calendar.date(byAdding: .day, value: -13, to: today) ?? today : span?.lowerBound ?? days.first?.date ?? today
        let range = start..<max(start, min(span?.upperBound ?? tomorrow, tomorrow))
        let shown = range.lowerBound == days.first?.date && range.upperBound == tomorrow ? days : days.filter { range.contains($0.date) }
        if (calendar.dateComponents([.day], from: range.lowerBound, to: range.upperBound).day ?? 0) > 92 {
            var months: [Column] = []
            for day in shown {
                let start = calendar.dateInterval(of: .month, for: day.date)?.start ?? day.date
                if months.last?.start != start {
                    months.append(.init(start: start, isMonth: true, isCurrent: calendar.isDate(start, equalTo: today, toGranularity: .month), amounts: [:]))
                }
                months[months.count - 1].amounts.merge(day.amounts) { .init(usd: $0.usd + $1.usd, tokens: $0.tokens + $1.tokens) }
            }
            return months
        }
        let known = Dictionary(shown.map { ($0.date, $0.amounts) }, uniquingKeysWith: { first, _ in first })
        return dates(in: range).map { .init(start: $0, isMonth: false, isCurrent: $0 == today, amounts: known[$0] ?? [:]) }
    }

    /// 从有记录的第一天到今天，没有用量的日子补零。
    static func fill(_ amounts: [Date: [StatsDataAdapter.SourceFamily: UsageDay.Amount]], now: Date) -> [UsageDay] {
        let today = calendar.startOfDay(for: now)
        guard let first = amounts.keys.min(), first <= today, let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) else { return [] }
        return dates(in: first..<tomorrow).map { UsageDay(date: $0, amounts: amounts[$0] ?? [:]) }
    }

    private static func dates(in range: Range<Date>) -> [Date] {
        let calendar = calendar
        var date = range.lowerBound, result: [Date] = []
        while date < range.upperBound {
            result.append(date)
            guard let next = calendar.date(byAdding: .day, value: 1, to: date) else { break }
            date = next
        }
        return result
    }

    /// 本周或本月到今天，与上一周期同样天数相比的变化；今天与昨天全天相比。上一周期没有完整记录时不比较。
    static func change(_ days: [UsageDay], period: DistributionPeriod, byCost: Bool, now: Date, calendar: Calendar = UsageDays.calendar) -> Double? {
        let today = calendar.startOfDay(for: now), unit: Calendar.Component
        switch period {
        case .today: unit = .day
        case .week: unit = .weekOfYear
        case .month: unit = .month
        case .overall, .custom: return nil
        }
        guard let start = calendar.dateInterval(of: unit, for: now)?.start, let previous = calendar.date(byAdding: unit, value: -1, to: start),
              let first = days.first?.date, first <= previous else { return nil }
        let elapsed = calendar.dateComponents([.day], from: start, to: today).day ?? 0
        guard let sameDay = calendar.date(byAdding: .day, value: elapsed, to: previous) else { return nil }
        func sum(_ matches: (Date) -> Bool) -> Double { days.reduce(0) { $0 + (matches($1.date) ? $1.total(byCost: byCost) : 0) } }
        let before = sum { $0 >= previous && $0 <= sameDay && $0 < start }
        return before > 0 ? (sum { $0 >= start } - before) / before : nil
    }
}

/// 统计页的时间段。
nonisolated enum DistributionPeriod: String, CaseIterable, Identifiable, Sendable {
    case today, week, month, overall, custom
    var id: String { rawValue }

    @MainActor var label: String {
        switch self {
        case .today:   return L("Today", "今日")
        case .week:    return L("Week", "本周")
        case .month:   return L("Month", "本月")
        case .overall: return L("All", "全部")
        case .custom:  return L("Custom", "自选")
        }
    }
}
