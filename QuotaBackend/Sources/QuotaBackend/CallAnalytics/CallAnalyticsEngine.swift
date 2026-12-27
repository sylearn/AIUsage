import Foundation

// MARK: - Call Analytics Engine
// 调用分析的后台编排：运行各家来源，合并为一份快照。
// 在 actor 内串行执行（重活在后台线程，不阻塞主线程）；无成本冻结，整份可重建。
// 设计见 docs/CALL_ANALYTICS_DESIGN.md。

public actor CallAnalyticsEngine {
    public static let shared = CallAnalyticsEngine(harnessLedger: .shared, agentLedgers: AgentUsageLedger.all)

    let homeDirectory: String
    let timeZone: TimeZone
    let environment: [String: String]
    /// 永久每日冻结归档（issue #32）：删 session 后历史调用统计不丢。仅本 actor 访问，串行安全。
    private let archive: CallAnalyticsArchiveStore
    /// OpenCode 明细账本（issue #67 调用分析部分）：按 part.id upsert、读不到的不删，删 session 后调用明细不丢。
    private let opencodeLedger: OpenCodeCallLedgerStore
    private let claudeLedger: ClaudeCallLedgerStore
    private let harnessLedger: HarnessUsageLedger
    private let agentLedgers: [AgentUsageLedger]

    public init(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        timeZone: TimeZone = .current,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        harnessLedger: HarnessUsageLedger? = nil,
        agentLedgers: [AgentUsageLedger]? = nil
    ) {
        self.homeDirectory = homeDirectory
        self.timeZone = timeZone
        self.environment = environment
        self.archive = CallAnalyticsArchiveStore(homeDirectory: homeDirectory)
        self.opencodeLedger = OpenCodeCallLedgerStore(homeDirectory: homeDirectory)
        self.claudeLedger = ClaudeCallLedgerStore(homeDirectory: homeDirectory)
        self.harnessLedger = harnessLedger ?? HarnessUsageLedger(homeDirectory: homeDirectory, environment: environment, timeZone: timeZone)
        self.agentLedgers = agentLedgers ?? AgentUsageLedger.tools.map {
            AgentUsageLedger($0, homeDirectory: homeDirectory, environment: environment, timeZone: timeZone)
        }
    }

    /// 计算调用分析快照。
    /// - Parameters:
    ///   - rangeKey: 时间范围标识（`today`/`week`/`month`/`all` 或自定义键），仅作快照/缓存身份用。
    ///   - cutoff: 起始日界（含）。`nil` = 不设下限（全部历史）。文件预筛 + 按事件日期精确过滤都用它。
    ///   - end: 结束日界（含）。`nil` = 不设上限（到现在）。日历口径恒为 `nil`，仅自定义区间用到。
    ///
    /// 注：`cutoff` 既用于「按文件 mtime / 库时间」预筛跳过窗外文件（省 IO），也用于对**每条事件**按
    /// `dayKey` 精确过滤——后者保证「今日」只含今天的调用，不被跨天会话的旧调用串味。
    public func computeSnapshot(rangeKey: String, cutoff: Date?, end: Date? = nil) -> CallAnalyticsSnapshot {
        let clock = CallAnalyticsClock(timeZone: timeZone)
        let todayKey = clock.dayKey(Date())

        // OpenCode 已装 MCP server 名要回灌给其事件源做精确前缀匹配。
        let openCodeServers = CallAnalyticsInventory(homeDirectory: homeDirectory, environment: environment).openCodeServerNames()

        // Claude 按文件变化补采全目录，新增配置可补入过去日；Codex 保留既有冻结语义。
        // OpenCode 明细账本与日聚合归档是两套独立的全量导入标记，scan cutoff 也分开计算：
        // - Codex 按 archive 自身的全量标记决定是否全量；之后从上次写入归档的那天读起，更早的日子已经冻结；
        // - opencode 账本未全量时也全量；已全量则从上次成功扫描游标带安全重叠补采
        //   （不能固定只扫今天，否则 23:xx 产生、00:xx 才首次同步的调用永久漏掉）。
        //   两者互不影响，避免因 opencode 一直无法全量（如未安装）导致 Claude/Codex 每轮全量扫。
        let archiveNeedsFullImport = !archive.fullHistoryImported
        let ledgerNeedsFullImport = !opencodeLedger.fullHistoryImported
        // 上次写入时那天还没过完，之后的调用要补上，所以那天本身要重读。
        let reopenedDay = archive.lastUpdated.map { clock.calendar.startOfDay(for: $0) }
        let codexScanCutoff: Date? = archiveNeedsFullImport ? nil : [cutoff, reopenedDay].compactMap { $0 }.min()
        let openCodeScanCutoff = Self.openCodeScanCutoff(
            ledgerNeedsFullImport: ledgerNeedsFullImport,
            lastSuccessfulScanDate: opencodeLedger.lastSuccessfulScanDate,
            fallbackCutoff: cutoff
        )

        let claudeSource = ClaudeCallEventSource(homeDirectory: homeDirectory, timeZone: timeZone, environment: environment)
        let legacyClaude = archive.allDays.mapValues { bucket in
            CallAnalyticsDayBucket(entries: bucket.entries.filter { $0.source == .claude },
                agentInvocations: bucket.agentInvocations.filter { $0.source == .claude })
        }
        let claude: (days: [String: CallAnalyticsDayBucket], status: CallSourceStatus)
        do { claude = try claudeLedger.collect(source: claudeSource, legacy: legacyClaude) }
        catch {
            claude = (claudeLedger.retainedDays(legacy: legacyClaude), CallSourceStatus(source: .claude, available: false,
                eventCount: 0, filesScanned: 0, errorCode: "ledger_io_failed"))
        }
        let codex = CodexCallEventSource(homeDirectory: homeDirectory, timeZone: timeZone, environment: environment)
            .collect(cutoff: codexScanCutoff)
        let opencodeRaw = OpenCodeCallEventSource(
            homeDirectory: homeDirectory, timeZone: timeZone, environment: environment,
            knownMCPServers: openCodeServers
        ).collect(cutoff: openCodeScanCutoff)

        // OpenCode 明细账本：issue #67 调用分析部分。按 part.id upsert、读不到的不删，
        // 使删除 opencode 会话后已记录的调用明细不丢；再从账本聚合回计数条目。
        // 只有本次扫描成功（DB 快照创建+查询+解析全成功）才推进游标与全量标记，
        // 失败或目录不可用保留原状态下次重试。
        let openCodeScanSucceeded = opencodeRaw.status.available && opencodeRaw.status.errorCode == nil
        let opencodeLedgerEntries = opencodeLedger.merge(newEntries: opencodeRaw.entries, scanSucceeded: openCodeScanSucceeded)
        let opencodeEntries = OpenCodeCallLedgerStore.aggregate(opencodeLedgerEntries)

        // 实时结果按日分桶：Codex 走归档冻结；Claude 已在按文件账本中保留历史。
        // OpenCode 的过去日直接从账本聚合取——账本可补采历史日，而归档的「过去日首写冻结」
        // 会阻止补采后的展示更新，故不把 OpenCode 条目塞进 archive 冻结。
        var nonOpenCodeComputed: [String: CallAnalyticsDayBucket] = [:]
        for entry in codex.entries { nonOpenCodeComputed[entry.dayKey, default: .empty].entries.append(entry) }
        // 迁移失败时保留旧 Claude 归档，不能因 Codex 今日重算把唯一旧副本清掉。
        if claude.status.errorCode != nil || !claude.status.available {
            for (day, bucket) in legacyClaude where !bucket.isEmpty {
                nonOpenCodeComputed[day, default: .empty].entries.append(contentsOf: bucket.entries)
                nonOpenCodeComputed[day, default: .empty].agentInvocations.append(contentsOf: bucket.agentInvocations)
            }
        }

        // 冻结 Codex → 拿回全量归档日（同时保留历史版本条目供迁移）。
        let frozenDays = archive.freeze(computed: nonOpenCodeComputed, todayKey: todayKey, completedFullHistory: archiveNeedsFullImport,
                                        reopenedKey: reopenedDay.map { clock.dayKey($0) })

        // 展示组装：Claude 从文件账本，Codex 从冻结归档；
        // OpenCode 从账本聚合（含补采回的历史日，且删 session 不丢账）。
        // 旧归档 OpenCode 迁移：账本完成全量回填后，一次性计算旧归档相对账本聚合的残差并持久化，
        // 之后旧归档 OpenCode 条目让位残差（不再参与展示），避免与首次回填双计，也避免丢删会话独有记录。
        if opencodeLedger.fullHistoryImported && !opencodeLedger.legacyArchiveMigrated {
            let legacyOpenCodeEntries = frozenDays.values.flatMap { $0.entries }.filter { $0.source == .opencode }
            opencodeLedger.migrateLegacyResidual(Self.residualEntries(legacy: legacyOpenCodeEntries, ledger: opencodeEntries))
        }
        let residualOpenCodeEntries = opencodeLedger.legacyResidual
        let lowerKey = cutoff.map { clock.dayKey($0) }
        let upperKey = end.map { clock.dayKey($0) }
        var entries: [CallAnalyticsEntry] = []
        var agentInvocations: [AgentInvocationCount] = []
        for (day, bucket) in frozenDays {
            if let lowerKey, day < lowerKey { continue }
            if let upperKey, day > upperKey { continue }
            let deduped = Self.deduplicateLegacyOpenCode(
                entries: bucket.entries,
                legacyArchiveMigrated: opencodeLedger.legacyArchiveMigrated
            )
            entries.append(contentsOf: deduped.filter { $0.source != .claude })
        }
        let ledgers = [harnessLedger.refresh()] + agentLedgers.map { $0.refresh() }
        for (day, bucket) in Array(claude.days) + ledgers.flatMap({ Array($0.callDays()) }) {
            if let lowerKey, day < lowerKey { continue }
            if let upperKey, day > upperKey { continue }
            entries.append(contentsOf: bucket.entries)
            agentInvocations += bucket.agentInvocations.map { .init(source: $0.source, agent: $0.agent, count: $0.count, dayKey: day) }
        }
        for entry in opencodeEntries {
            if let lowerKey, entry.dayKey < lowerKey { continue }
            if let upperKey, entry.dayKey > upperKey { continue }
            entries.append(entry)
        }
        for entry in residualOpenCodeEntries {
            if let lowerKey, entry.dayKey < lowerKey { continue }
            if let upperKey, entry.dayKey > upperKey { continue }
            entries.append(entry)
        }

        // 各源对外展示的「调用次数」以归档展示条目为准，避免页脚 M 次调用与上方 KPI 对不上；
        // available / filesScanned / errorCode 沿用本次实时扫描状态。
        let rawStatuses = [claude.status, codex.status, opencodeRaw.status] + ledgers.map {
            CallSourceStatus(source: $0.source, available: $0.isAvailable, eventCount: 0, filesScanned: $0.sessions.count, errorCode: nil)
        }
        let statuses = rawStatuses.map { status -> CallSourceStatus in
            let count = entries.filter { $0.source == status.source }.reduce(0) { $0 + $1.count }
            return CallSourceStatus(
                source: status.source,
                available: status.available,
                eventCount: count,
                filesScanned: status.filesScanned,
                errorCode: status.errorCode
            )
        }

        return CallAnalyticsSnapshot(
            generatedAt: Date(),
            rangeKey: rangeKey,
            entries: entries,
            agentInvocations: agentInvocations,
            sources: statuses
        )
    }

    /// 后台定时同步（菜单栏常驻场景）：以「今天」为窗口跑一次完整扫描，把 OpenCode 调用明细
    /// 增量写入账本并冻结归档。不打开「调用分析」页也能持续记录，删除会话后已记录调用不丢。
    /// 复用 computeSnapshot 的账本 merge + 归档 freeze 副作用，丢弃展示快照；
    /// 频率由 App 侧 autoRefreshInterval 控制（默认 300s）。
    public func syncToday() {
        let clock = CallAnalyticsClock(timeZone: timeZone)
        let todayStart = clock.calendar.startOfDay(for: Date())
        _ = computeSnapshot(rangeKey: "today", cutoff: todayStart, end: nil)
    }

    /// OpenCode 源的扫描下限：未完成全量 → nil（扫全历史）；已完成 → 从上次成功扫描
    /// 游标带 24h 安全重叠向前补采（覆盖跨日边界漏采）；旧账本无游标时退回请求窗口下限。
    /// internal（非 private）以便单元测试直接验证补采窗口计算。
    static func openCodeScanCutoff(
        ledgerNeedsFullImport: Bool,
        lastSuccessfulScanDate: Date?,
        fallbackCutoff: Date?
    ) -> Date? {
        if ledgerNeedsFullImport {
            return nil
        }
        if let lastScan = lastSuccessfulScanDate {
            let overlap: TimeInterval = 24 * 3600
            return lastScan.addingTimeInterval(-overlap)
        }
        return fallbackCutoff
    }

    /// 旧归档 OpenCode 条目去重：迁移完成后旧归档的 OpenCode 条目全部让位残差（不再参与展示）；
    /// 迁移前（账本尚未完成全量回填或迁移尚未发生）保留原样，保证删会话独有历史不丢。
    /// internal（非 private）以便单元测试验证去重规则。
    static func deduplicateLegacyOpenCode(
        entries: [CallAnalyticsEntry],
        legacyArchiveMigrated: Bool
    ) -> [CallAnalyticsEntry] {
        guard legacyArchiveMigrated else { return entries }
        return entries.filter { $0.source != .opencode }
    }

    /// 计算旧归档 OpenCode 条目相对「迁移时账本聚合」的残差：`max(legacy - ledger, 0)`。
    /// 按 day+source+kind+name+server+agent 逐字段相减钳制（count 与成功率/耗时可累加分量各自独立）。
    /// internal（非 private）以便单元测试验证残差计算。
    static func residualEntries(
        legacy: [CallAnalyticsEntry],
        ledger: [CallAnalyticsEntry]
    ) -> [CallAnalyticsEntry] {
        struct Key: Hashable {
            let dayKey: String
            let source: CallSourceKind
            let kind: CallKind
            let name: String
            let server: String?
            let agent: String?
        }
        var ledgerByKey: [Key: CallAnalyticsEntry] = [:]
        for entry in ledger {
            ledgerByKey[Key(dayKey: entry.dayKey, source: entry.source, kind: entry.kind, name: entry.name, server: entry.server, agent: entry.agent)] = entry
        }

        var residual: [CallAnalyticsEntry] = []
        for legacyEntry in legacy {
            let key = Key(dayKey: legacyEntry.dayKey, source: legacyEntry.source, kind: legacyEntry.kind, name: legacyEntry.name, server: legacyEntry.server, agent: legacyEntry.agent)
            let ledgerEntry = ledgerByKey[key]
            let count = max(legacyEntry.count - (ledgerEntry?.count ?? 0), 0)
            let outcomeKnown = max(legacyEntry.outcomeKnownCount - (ledgerEntry?.outcomeKnownCount ?? 0), 0)
            let success = max(legacyEntry.successCount - (ledgerEntry?.successCount ?? 0), 0)
            let durationSamples = max(legacyEntry.durationSampleCount - (ledgerEntry?.durationSampleCount ?? 0), 0)
            let durationMs = max(legacyEntry.durationMsTotal - (ledgerEntry?.durationMsTotal ?? 0), 0)
            if count == 0, outcomeKnown == 0, success == 0, durationSamples == 0, durationMs == 0 {
                continue
            }
            residual.append(CallAnalyticsEntry(
                source: legacyEntry.source,
                kind: legacyEntry.kind,
                name: legacyEntry.name,
                server: legacyEntry.server,
                agent: legacyEntry.agent,
                dayKey: legacyEntry.dayKey,
                count: count,
                outcomeKnownCount: outcomeKnown,
                successCount: success,
                durationSampleCount: durationSamples,
                durationMsTotal: durationMs
            ))
        }
        return residual
    }
}
