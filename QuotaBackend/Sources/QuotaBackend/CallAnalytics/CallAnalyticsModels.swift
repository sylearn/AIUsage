import Foundation

// MARK: - Call Analytics Models
// 「调用分析」的统一数据模型：把各客户端本地会话日志里的
// 工具调用、MCP 调用、Skill 调用归一化为同一套结构，供 UI 做 Top-N / 热力图 / 零调用检测。
// 数据来源（只读、零埋点）：
//   • Claude: ~/.claude/projects/**/*.jsonl 的 assistant.message.content[].tool_use
//   • Codex:  ~/.codex/sessions/**/*.jsonl 的 function_call / mcp_tool_call_end
//   • OpenCode: opencode.db 的 part 表（type==tool）
//   • Harness: ~/.dsh/sessions/**/session.v*.jsonl.zstd 的 tool/call 与 tool/result
//   • Pi / OpenClaw / Hermes: 见 Sessions/AgentUsageLedger.swift
// 设计见 docs/CALL_ANALYTICS_DESIGN.md。

/// 调用类别。MCP 与 Skill 是本功能的高价值主线；内置工具量大价值低，单列便于 UI 折叠。
public enum CallKind: String, Codable, Sendable, CaseIterable {
    case mcp
    case skill
    case builtin
    case webSearch
    case other
}

/// 数据来源（哪个 CLI）。顺序与 App 侧栏一致。
public enum CallSourceKind: String, Codable, Sendable, CaseIterable {
    case codex
    case claude
    case opencode
    case harness
    case pi
    case openclaw
    case hermes

    public var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .opencode: return "OpenCode"
        case .harness: return "DeepSeek Harness"
        case .pi: return "Pi"
        case .openclaw: return "OpenClaw"
        case .hermes: return "Hermes"
        }
    }
}

/// 一条按「日 × 来源 × 类别 × 名称(× MCP server)」聚合后的调用计数。
///
/// Phase 2：在 `count` 之外追加「成功率 / 平均耗时」的可累加分量。两者**分母独立**——
/// 只对真正提供该信号的样本计入（`outcomeKnownCount` / `durationSampleCount`），
/// 缺信号的来源（如 Claude 无逐工具计时）不会被计入分母，避免把均值/成功率拉低或显示成 0。
public struct CallAnalyticsEntry: Codable, Sendable, Hashable {
    public let source: CallSourceKind
    public let kind: CallKind
    /// 展示名：MCP=`server/tool`，Skill=技能名，其它=工具名。
    public let name: String
    /// 仅 MCP 有值，便于「按 server 折叠」。
    public let server: String?
    /// 执行该调用的 agent：Claude 与 Harness 为 `"main"` / `"subagent"`（按 isSidechain 或 subagents/ 路径判定）；
    /// 其余来源无此概念为 nil。仅用于 Claude 的「按 agent 分组」，不影响既有排行（排行按名聚合时忽略）。
    public let agent: String?
    public let dayKey: String        // yyyy-MM-dd（本地时区）
    public var count: Int
    /// 有「成功/失败」结果信号的样本数（成功率分母）。无信号来源为 0。
    public var outcomeKnownCount: Int
    /// 其中判定为成功的样本数（成功率分子）。
    public var successCount: Int
    /// 有耗时数据的样本数（平均耗时分母）。无计时来源为 0。
    public var durationSampleCount: Int
    /// 耗时总和（毫秒，平均耗时分子）。
    public var durationMsTotal: Double

    public init(
        source: CallSourceKind,
        kind: CallKind,
        name: String,
        server: String?,
        agent: String? = nil,
        dayKey: String,
        count: Int,
        outcomeKnownCount: Int = 0,
        successCount: Int = 0,
        durationSampleCount: Int = 0,
        durationMsTotal: Double = 0
    ) {
        self.source = source
        self.kind = kind
        self.name = name
        self.server = server
        self.agent = agent
        self.dayKey = dayKey
        self.count = count
        self.outcomeKnownCount = outcomeKnownCount
        self.successCount = successCount
        self.durationSampleCount = durationSampleCount
        self.durationMsTotal = durationMsTotal
    }

    /// 成功率（0...1）。无结果信号时为 nil（UI 应显式留白，而非显示 0%）。
    public var successRate: Double? {
        outcomeKnownCount > 0 ? Double(successCount) / Double(outcomeKnownCount) : nil
    }

    /// 平均耗时（毫秒）。无计时数据时为 nil。
    public var avgDurationMs: Double? {
        durationSampleCount > 0 ? durationMsTotal / Double(durationSampleCount) : nil
    }
}

/// 一个 agent 被「启动」的次数（Claude、Harness、Pi、OpenClaw 与 Hermes）。
/// 主会话 `"main"` = 根会话文件数；子代理 = `subagents/` 下该 `agentType` 的会话数
/// （一份 `agent-<id>.jsonl` = 一次调用）。与「该 agent 调了多少工具」无关——
/// 纯文本输出、不调任何工具的子代理也会被计入，自定义子代理类型同样如此。
public struct AgentInvocationCount: Codable, Sendable, Hashable {
    public let source: CallSourceKind
    /// `"main"` 或具体 `agentType`（Explore / Plan / ui-sketcher…，读不到类型时为 `"subagent"`）。
    public let agent: String
    public let count: Int
    /// 快照里标明是哪一天；归档按天分桶存放，桶内不重复记。
    public let dayKey: String?

    public init(source: CallSourceKind, agent: String, count: Int, dayKey: String? = nil) {
        self.source = source
        self.agent = agent
        self.count = count
        self.dayKey = dayKey
    }
}

/// 单个来源的采集状态，供 UI 区分「无数据」与「采集失败」。
public struct CallSourceStatus: Codable, Sendable {
    public let source: CallSourceKind
    /// 数据目录/文件是否存在（未安装该 CLI 时为 false）。
    public let available: Bool
    public let eventCount: Int
    public let filesScanned: Int
    /// 采集失败时的错误码（如 db_open_failed）；成功为 nil。
    public let errorCode: String?

    public init(source: CallSourceKind, available: Bool, eventCount: Int, filesScanned: Int, errorCode: String?) {
        self.source = source
        self.available = available
        self.eventCount = eventCount
        self.filesScanned = filesScanned
        self.errorCode = errorCode
    }
}

/// 调用分析快照（可缓存落盘、可整份重建，无成本冻结需求）。
public struct CallAnalyticsSnapshot: Codable, Sendable {
    // v2：installedSkills / installedMCPServers 从 [String] 升级为带来源的 [InstalledItem]，支持按应用做零调用检测。
    // v3：CallAnalyticsEntry 追加成功率 / 平均耗时聚合分量（Phase 2 第一批）。
    // v4：CallAnalyticsEntry 追加 agent 维度（Claude main/subagent，Phase 2 第二批）。版本号变更会令旧缓存自动失效、整份重建。
    // v5：新增 agentInvocations（Claude 各 agent 的「被调用次数」，按会话计），「按 Agent 分组」改用此口径——
    //     不再受「子代理是否调过工具」影响，纯文本输出 / 自定义子代理也能显示。
    // v6：解析窗口从「滚动天数 windowDays」改为「日历口径 rangeKey」（today/week/month/all，与用量统计同口径），
    //     并按事件日期精确过滤。字段类型变更会令旧缓存自动失效、整份重建。
    // v7：来源加入 DeepSeek Harness；agentInvocations 按天给出；已装清单改由工具库提供，不再放在这里。
    public static let currentSchemaVersion = 7

    public let schemaVersion: Int
    public let generatedAt: Date
    /// 解析时间范围标识：`today` / `week` / `month` / `all`，或自定义区间键（如 `custom:2026-06-01:2026-06-10`）。
    /// 仅作缓存/快照身份标识用；实际裁剪由引擎按 cutoff/end 精确完成。
    public let rangeKey: String
    public let entries: [CallAnalyticsEntry]
    /// 各 agent 每天的被调用次数（Claude 与 Harness）。
    public let agentInvocations: [AgentInvocationCount]
    public let sources: [CallSourceStatus]

    public init(
        schemaVersion: Int = CallAnalyticsSnapshot.currentSchemaVersion,
        generatedAt: Date,
        rangeKey: String,
        entries: [CallAnalyticsEntry],
        agentInvocations: [AgentInvocationCount] = [],
        sources: [CallSourceStatus]
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.rangeKey = rangeKey
        self.entries = entries
        self.agentInvocations = agentInvocations
        self.sources = sources
    }

    public static let empty = CallAnalyticsSnapshot(
        generatedAt: .distantPast,
        rangeKey: "all",
        entries: [],
        agentInvocations: [],
        sources: []
    )

    public var isEmpty: Bool { entries.isEmpty }
    public var totalCalls: Int { entries.reduce(0) { $0 + $1.count } }
}
