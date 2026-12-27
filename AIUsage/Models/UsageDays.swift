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
    /// 从有记录的第一天到今天，每天一项，没有用量的日子补零。
    static func build(_ timelines: [(family: StatsDataAdapter.SourceFamily, points: [CostTimelinePoint])], now: Date,
                      calendar: Calendar = .current) -> [UsageDay] {
        var days: [Date: UsageDay] = [:]
        for (family, points) in timelines {
            for point in points where point.usd != 0 || point.tokens != 0 {
                guard let parsed = BucketDateParser.parseOptional(point.bucket) else { continue }
                let date = calendar.startOfDay(for: parsed)
                var amount = days[date]?.amounts[family] ?? .init()
                amount.usd += point.usd
                amount.tokens += point.tokens
                days[date, default: UsageDay(date: date)].amounts[family] = amount
            }
        }
        let today = calendar.startOfDay(for: now)
        guard var date = days.keys.filter({ $0 <= today }).min() else { return [] }
        var result: [UsageDay] = []
        while date <= today {
            result.append(days[date] ?? UsageDay(date: date))
            guard let next = calendar.date(byAdding: .day, value: 1, to: date) else { break }
            date = next
        }
        return result
    }

    /// 图上的一根柱子：一天，或时间跨度很长时的一个月。
    struct Column: Equatable, Sendable {
        let start: Date
        let isMonth: Bool
        let isCurrent: Bool
        var amounts: [StatsDataAdapter.SourceFamily: UsageDay.Amount]
    }

    static func columns(_ days: [UsageDay], period: DistributionPeriod, now: Date, calendar: Calendar = .current) -> [Column] {
        let today = calendar.startOfDay(for: now)
        func daily(from start: Date) -> [Column] {
            let known = Dictionary(days.map { ($0.date, $0.amounts) }, uniquingKeysWith: { first, _ in first })
            var date = start, result: [Column] = []
            while date <= today {
                result.append(.init(start: date, isMonth: false, isCurrent: date == today, amounts: known[date] ?? [:]))
                guard let next = calendar.date(byAdding: .day, value: 1, to: date) else { break }
                date = next
            }
            return result
        }
        switch period {
        case .today:
            // 账本没有小时粒度；给出最近两周，今天才有参照。
            return daily(from: calendar.date(byAdding: .day, value: -13, to: today) ?? today)
        case .week:
            return daily(from: calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today)
        case .month:
            return daily(from: calendar.dateInterval(of: .month, for: today)?.start ?? today)
        case .overall:
            guard days.count > 92 else { return daily(from: days.first?.date ?? today) }
            var months: [Column] = []
            for day in days {
                let start = calendar.dateInterval(of: .month, for: day.date)?.start ?? day.date
                if months.last?.start != start {
                    months.append(.init(start: start, isMonth: true, isCurrent: calendar.isDate(start, equalTo: today, toGranularity: .month), amounts: [:]))
                }
                months[months.count - 1].amounts.merge(day.amounts) { .init(usd: $0.usd + $1.usd, tokens: $0.tokens + $1.tokens) }
            }
            return months
        }
    }

    /// 本月到今天，与上个月同样天数相比的变化；上个月没有记录时不比较。
    static func monthChange(_ days: [UsageDay], byCost: Bool, now: Date, calendar: Calendar = .current) -> Double? {
        guard let month = calendar.dateInterval(of: .month, for: now)?.start,
              let previous = calendar.date(byAdding: .month, value: -1, to: month) else { return nil }
        let elapsed = calendar.dateComponents([.day], from: month, to: calendar.startOfDay(for: now)).day ?? 0
        guard let end = calendar.date(byAdding: .day, value: elapsed, to: previous), let first = days.first?.date, first <= previous else { return nil }
        let before = days.filter { $0.date >= previous && $0.date <= min(end, month.addingTimeInterval(-1)) }.reduce(0) { $0 + $1.total(byCost: byCost) }
        let current = days.filter { $0.date >= month }.reduce(0) { $0 + $1.total(byCost: byCost) }
        return before > 0 ? (current - before) / before : nil
    }
}
