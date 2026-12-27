import AgentTools
import Foundation
import QuotaBackend

// MARK: - Tool Usage

/// 每个 MCP 服务和技能的使用情况，按名字和工具库对上。
nonisolated struct ToolUsageIndex: Sendable {
    struct Key: Hashable, Sendable {
        let isSkill: Bool
        let name: String

        /// 各家日志会把名字里的点、空格等换成下划线，插件技能还带 `插件:` 前缀；统一后再比较。
        init(isSkill: Bool, name: String) {
            self.isSkill = isSkill
            let base = isSkill ? name.split(separator: ":").last.map(String.init) ?? name : name
            self.name = String(base.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "_" })
        }

        init(_ install: ToolInstall) { self.init(isSkill: install.kind == .skill, name: install.name) }
    }

    struct Usage: Equatable, Sendable {
        /// 最近 30 天每天的次数，最后一项是今天。
        var daily = Array(repeating: 0, count: ToolUsageIndex.days)
        /// 最近 30 天各客户端的次数。
        var clients: [CallSourceKind: Int] = [:]
        var lastUsed = Date.distantPast
        var recent: Int { daily.reduce(0, +) }
    }

    static let days = 30
    private(set) var tools: [Key: Usage] = [:]
    /// 日志最早从哪天开始。记录太短时，不能说一个工具很久没用。
    private(set) var firstDay: Date?
    /// 有过调用记录的客户端。
    private(set) var activeClients: Set<CallSourceKind> = []

    init() {}

    init(_ snapshot: CallAnalyticsSnapshot, now: Date, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        var dates: [String: (date: Date, offset: Int)] = [:]
        for entry in snapshot.entries {
            if dates[entry.dayKey] == nil, let parsed = BucketDateParser.parseOptional(entry.dayKey) {
                let date = calendar.startOfDay(for: parsed)
                dates[entry.dayKey] = (date, calendar.dateComponents([.day], from: date, to: today).day ?? .max)
            }
            guard let day = dates[entry.dayKey] else { continue }
            firstDay = min(firstDay ?? day.date, day.date)
            activeClients.insert(entry.source)
            guard entry.kind == .mcp || entry.kind == .skill else { continue }
            let key = Key(isSkill: entry.kind == .skill, name: entry.kind == .mcp ? entry.server ?? entry.name : entry.name)
            var usage = tools[key] ?? Usage()
            usage.lastUsed = max(usage.lastUsed, day.date)
            if (0..<Self.days).contains(day.offset) {
                usage.daily[Self.days - 1 - day.offset] += entry.count
                usage.clients[entry.source, default: 0] += entry.count
            }
            tools[key] = usage
        }
    }

    subscript(install: ToolInstall) -> Usage? { tools[Key(install)] }

    // MARK: Unused

    struct Unused: Identifiable, Sendable {
        let install: ToolInstall
        let lastUsed: Date?
        var id: String { install.location }
    }

    /// 装了但很久没用的工具：两个月内没有调用，且读它的客户端确实有调用记录。
    /// 刚装不到两周的技能、项目级的 MCP 不算；日志不足一个月时不下结论。
    func unused(in inventory: ToolInventory, now: Date, calendar: Calendar = .current) -> [Unused] {
        guard let firstDay, let month = calendar.date(byAdding: .day, value: -30, to: now), firstDay <= month,
              let limit = calendar.date(byAdding: .day, value: -60, to: now), let grace = calendar.date(byAdding: .day, value: -14, to: now) else { return [] }
        return inventory.locations.filter { $0.scope == nil && $0.readers.contains { activeClients.contains($0.callSourceKind) } }.compactMap { install in
            let last = self[install]?.lastUsed
            if let last, last >= limit { return nil }
            if install.kind == .skill, let created = try? FileManager.default.attributesOfItem(atPath: install.path)[.creationDate] as? Date, created > grace { return nil }
            return Unused(install: install, lastUsed: last)
        }
        .sorted { ($0.lastUsed ?? .distantPast, $0.install.name) < ($1.lastUsed ?? .distantPast, $1.install.name) }
    }
}

extension ToolAgent {
    nonisolated var callSourceKind: CallSourceKind {
        switch self {
        case .codex: .codex
        case .claude: .claude
        case .openCode: .opencode
        case .harness: .harness
        case .pi: .pi
        case .openClaw: .openclaw
        case .hermes: .hermes
        }
    }
}

// MARK: - Page

/// 调用分析页的一次筛选结果，在后台算好。
nonisolated struct CallPageData: Sendable {
    struct Query: Hashable, Sendable {
        var version = 0
        var source: CallSourceKind?
        var hidden: Set<CallSourceKind> = []
        var period = DistributionPeriod.month
        var span: Range<Date>?
        /// 表格只看其中一段；图表仍显示整个时间段。
        var focus: Range<Date>?
    }

    struct Row: Identifiable, Sendable {
        let id: String
        let name: String
        var count = 0
        var known = 0
        var succeeded = 0
        var timed = 0
        var milliseconds = 0.0
        var clients: [CallSourceKind: Int] = [:]
        var children: [Row] = []

        var successRate: Double? { known > 0 ? Double(succeeded) / Double(known) : nil }
        var averageMilliseconds: Double? { timed > 0 ? milliseconds / Double(timed) : nil }
        var failures: Int { known - succeeded }

        mutating func add(_ entry: CallAnalyticsEntry) {
            count += entry.count
            known += entry.outcomeKnownCount
            succeeded += entry.successCount
            timed += entry.durationSampleCount
            milliseconds += entry.durationMsTotal
            clients[entry.source, default: 0] += entry.count
        }
    }

    /// 失败偏多的 MCP 服务，以及失败集中在哪个工具。
    struct Problem: Identifiable, Sendable {
        let server: String
        let failures: Int
        let rate: Double
        let tool: String?
        var id: String { server }
    }

    var query = Query()
    var total = 0
    var servers: [Row] = []
    var skills: [Row] = []
    var tools: [Row] = []
    var agents: [Row] = []
    var mcpCount = 0
    var skillCount = 0
    var toolCount = 0
    var families: [StatsDataAdapter.SourceFamily] = []
    var columns: [UsageDays.Column] = []
    var problems: [Problem] = []

    init() {}

    init(_ snapshot: CallAnalyticsSnapshot, query: Query, now: Date) {
        self.query = query
        let calendar = UsageDays.calendar
        var dates: [String: Date] = [:]
        func date(_ key: String) -> Date? {
            if let known = dates[key] { return known }
            guard let parsed = BucketDateParser.parseOptional(key).map(calendar.startOfDay) else { return nil }
            dates[key] = parsed
            return parsed
        }
        func shows(_ source: CallSourceKind) -> Bool { query.source.map { $0 == source } ?? !query.hidden.contains(source) }

        var serverRows: [String: Row] = [:], toolRows: [String: [String: Row]] = [:]
        var skillRows: [String: Row] = [:], builtinRows: [String: Row] = [:], agentRows: [String: Row] = [:]
        var amounts: [Date: [StatsDataAdapter.SourceFamily: UsageDay.Amount]] = [:]
        let rows = query.focus ?? query.span
        for entry in snapshot.entries where shows(entry.source) {
            guard let day = date(entry.dayKey) else { continue }
            amounts[day, default: [:]][entry.source.family, default: .init()].tokens += entry.count
            if query.span?.contains(day) ?? true {
                total += entry.count
                switch entry.kind {
                case .mcp: mcpCount += entry.count
                case .skill: skillCount += entry.count
                default: toolCount += entry.count
                }
            }
            guard rows?.contains(day) ?? true else { continue }
            switch entry.kind {
            case .mcp:
                let server = entry.server ?? entry.name
                let tool = entry.name.hasPrefix(server + "/") ? String(entry.name.dropFirst(server.count + 1)) : entry.name
                serverRows[server, default: Row(id: server, name: server)].add(entry)
                toolRows[server, default: [:]][tool, default: Row(id: "\(server)/\(tool)", name: tool)].add(entry)
            case .skill:
                skillRows[entry.name, default: Row(id: entry.name, name: entry.name)].add(entry)
            default:
                builtinRows[entry.name, default: Row(id: entry.name, name: entry.name)].add(entry)
            }
        }
        for item in snapshot.agentInvocations where shows(item.source) {
            guard let day = item.dayKey.flatMap(date), rows?.contains(day) ?? true else { continue }
            agentRows[item.agent, default: Row(id: item.agent, name: item.agent)].count += item.count
            agentRows[item.agent]?.clients[item.source, default: 0] += item.count
        }
        servers = Self.ranked(serverRows.map { server, row in
            var row = row
            row.children = Self.ranked(Array((toolRows[server] ?? [:]).values))
            return row
        })
        skills = Self.ranked(Array(skillRows.values))
        tools = Self.ranked(Array(builtinRows.values))
        agents = Self.ranked(Array(agentRows.values))
        problems = servers.compactMap { row in
            guard row.known >= 20, let rate = row.successRate, rate < 0.97 else { return nil }
            let worst = row.children.max { $0.failures < $1.failures }
            return Problem(server: row.name, failures: row.failures, rate: rate,
                           tool: worst.flatMap { Double($0.failures) >= Double(row.failures) * 0.5 && row.children.count > 1 ? $0.name : nil })
        }
        .sorted { $0.failures > $1.failures }

        let present = Set(amounts.values.flatMap(\.keys))
        families = StatsDataAdapter.SourceFamily.ledgerFamilies.filter(present.contains)
        columns = UsageDays.columns(UsageDays.fill(amounts, now: now), period: query.period, span: query.span, now: now)
    }

    /// 次数多的在前，相同时按名字，免得每次刷新换位置。
    private static func ranked(_ rows: [Row]) -> [Row] { rows.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name } }
}
