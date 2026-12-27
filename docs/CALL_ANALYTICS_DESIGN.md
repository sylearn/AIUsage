# 调用分析（MCP / Skill / 工具）技术设计

> 对应 issue [#23](https://github.com/sylearn/AIUsage/issues/23)。
> 分支：`feature/call-analytics`。
> 本文是实现的唯一事实源：数据口径、解析规则、文件级改动清单、分阶段范围都以此为准。
> 文中所有 schema / 字段均为在本机真实日志上实测得到（Claude Code、Codex、OpenCode 1.2.x）。
>
> **状态（2026-06）**：Phase 1 + Phase 2（成功率 / 平均耗时 / Claude agent 分组 / MCP server 钻取）均已实现并落地。
> 本文已对齐实际实现（类型/文件名/刷新接入），并补入实测新结论：① Codex 自 2025/12 起原生支持 Skills，但**无离散调用事件**，
> 只能靠读取 `SKILL.md` 启发式计数；② 排行同分项采用「次数降序→名称升序」稳定排序；③ 成功率/耗时**分母独立**——
> 只对真正提供该信号的样本计入，缺信号来源（如 Claude 无逐工具计时）不入分母，绝不把均值/成功率拉低；
> ④ Claude 用同文件 `tool_use`↔`tool_result` 配对得成功率（`is_error`），用 `isSidechain`/`subagents/` 路径分 main/subagent，
> 并读取 `agent-<id>.meta.json` 的 `agentType` 把子代理细分到具体类型（Explore / Plan / …）。
> 下文凡与早期规划不同处均以「实现」为准（旧规划名保留在括注中以便对照 git 历史）。
>
> **状态（2026-12，0.21）**：新增 Pi、OpenClaw、Hermes，调用与 token 共用 `AgentUsageLedger`。Pi 与 OpenClaw 没有专门的技能工具，读一份 `SKILL.md` 算用了一次技能；Hermes 按 `skill_view` 计。
>
> **状态（2026-12，0.20）**：新增 DeepSeek Harness，调用与 token 共用 `HarnessUsageLedger`。页面改为每日图表加一张可按时间、客户端筛选的表格，
> 「可以清理」直接使用工具库的清单；下文的热力图、排行卡片和独立清单扫描已移除。

## 1. 背景与结论

issue #23 请求新增「MCP 工具调用 / Skill 调用 / 规则（Rules）命中」的次数与分析能力，类似 cc-switch 的 Usage Dashboard，但聚焦调用频次而非 token 费用，且**只解析本地 session 历史、不额外埋点**。

调研结论（实测三家本地日志）：

- **MCP 调用 + Skill 调用 + 工具调用 = 数据可得**，是高价值主线。MCP 在三家都以可解析的结构记录；`mcp__<server>__<tool>` / Codex `invocation.{server,tool}` 让「按 server / 按 tool」拆分天然成立。
- **Skill 三家都有，但口径不同**：Claude 是离散 `Skill` 工具（强信号）；OpenCode 是 `part.tool=="skill"`（强信号）；**Codex 自 2025/12 起原生支持 Skills**（`$skill-installer`，存 `~/.codex/skills`，SKILL.md 开放标准），但会话日志里**没有 skill 专属事件**（实测事件类型仅 `response_item`/`event_msg`/`function_call`/`mcp_tool_call_end`/`custom_tool_call` 等），技能靠「渐进式披露 → 用到才读全文」体现为 `exec_command` 读取 `skills/<name>/SKILL.md`，故 Codex skill 为**启发式弱信号**（每个读取命令计一次，行内去重，排除 `.system`）。
- **「规则命中」在原理上取不到**。规则（CLAUDE.md / AGENTS.md / `.cursor/rules`）是注入到上下文的静态内容，不是离散调用事件，日志里无任何 per-rule 触发信号。本设计**不实现「命中次数」**，改为「技能/MCP 清单 + 零调用检测」（见 §7）。
- **「平均耗时」口径不统一**：OpenCode（`state.time`）与 Codex MCP（`invocation.duration`）有精确耗时，Claude **无逐工具计时**。耗时定义为「可选指标，仅在数据源提供时展示」，归入 Phase 2。
- 现有用量统计栈（`CostSummary` / `StatsDataAdapter`）是 token/模型中心的，**无法承载调用计数**；调用分析需要独立的解析层、聚合模型与视图，但 UI 接入与刷新管线可大量复用。

分三阶段：

| 阶段 | 范围 | 状态 |
|------|------|------|
| Phase 1 | 三家的 MCP / Skill / 工具调用次数 + Top-N 排行 + 每日趋势 + 零调用检测 | ✅ 已实现 |
| Phase 2 | 成功率、耗时（仅有数据的源）、Claude subagent 分组、按 server 钻取 | ✅ 已实现（见 §10；Codex 普通工具耗时仍留待后续） |
| Phase 3（可选） | 导出（JSON/CSV）、与用量统计页的交叉联动 | 仅列方向 |

## 2. 数据源事实（实测）

### 2.1 可得性总览

| 维度 | Claude Code | Codex | OpenCode |
|------|-------------|-------|----------|
| 数据源 | `~/.claude/projects/**/*.jsonl` | `~/.codex/sessions/**/*.jsonl`（+ `archived_sessions`） | `opencode.db` 的 `part` 表 |
| 工具调用 | ✅ `message.content[].name` | ✅ `function_call.name` | ✅ `part.tool` |
| MCP 调用 | ✅ `mcp__<server>__<tool>` | ✅ `mcp_tool_call_end.invocation.{server,tool}` | ✅ `part.tool`（mcp 前缀） |
| Skill 调用 | ✅ `Skill` 工具，名在 `input.skill` | 🔶 原生支持但无离散事件 → 启发式：`exec_command` 读取 `skills/<name>/SKILL.md` | ✅ `part.tool == "skill"`，名在 `state.input.name` |
| 成功/状态 | ⚠️ 配对 `tool_result.is_error` | ✅ `function_call_output` / MCP `result.Ok\|Err` | ✅ `part.state.status` |
| 耗时 | ❌ 无逐工具计时 | ✅ MCP `invocation.duration`；普通工具需由事件时间戳推算 | ✅ `part.state.time.{start,end}` |
| 现状 | ✅ 已实现独立轻量扫描器（`ClaudeCallEventSource`） | ✅ 独立扫描器（`CodexCallEventSource`），含 skill 启发式 | ✅ 独立 `part` 查询（`OpenCodeCallEventSource`） |

### 2.2 Claude Code（`~/.claude/projects/**/*.jsonl`）

每行一条事件，`type` 取值：`assistant` / `user` / `system` / `attachment` / `file-history-snapshot` 等。工具调用在 assistant 行：

```jsonc
// type == "assistant"
{
  "type": "assistant",
  "timestamp": "2026-06-13T...Z",
  "sessionId": "....",
  "message": {
    "model": "claude-...",
    "content": [
      { "type": "thinking", ... },
      { "type": "tool_use", "id": "toolu_...", "name": "Bash", "input": { ... } },
      { "type": "tool_use", "id": "toolu_...", "name": "mcp__context7__query-docs", "input": { ... } },
      { "type": "tool_use", "id": "toolu_...", "name": "Skill", "input": { "skill": "smart-search", "args": "..." } }
    ]
  }
}
```

提取规则：
- **工具名**：`message.content[] | select(.type=="tool_use") | .name`。
- **MCP**：名形如 `mcp__<server>__<tool>`，按 `__` 切分得 server 与 tool（tool 内可能再含 `_`，按前两段切分，第三段起拼回）。
- **Skill**：`name == "Skill"`，技能名取 `input.skill`（实测值：`run` / `smart-search` / `opencli-autofix`）。
- **成功率**（Phase 2）：下一条 `type=="user"` 行的 `content[] | select(.type=="tool_result")`，按 `tool_use_id` 配对，`is_error`（实测分布：false 365 / null 355 / true 64；null 视为「未知/成功」）。
- **耗时**：无。Claude jsonl 不记录逐工具时长。
- **subagent**：路径含 `subagents/` 目录的文件标记为 subagent 来源，可作 Phase 2 分组维度。

实测样本（本机 88 个文件）的工具分布（节选）：`Bash 390 / Read 202 / Edit 63 / WebSearch 16 / mcp__ccd_directory__request_directory 4 / mcp__context7__* 2 / Skill 3 …`。**MCP/Skill 绝对量很低**——这正是「僵尸技能/低频 MCP」检测的价值所在。

> 背景：0.8.0（commit `907b4ff`）曾删除 Claude 的 jsonl 扫描管线（`+Scanning`/`+FileParsing`/`+Discovery` 等）。本功能**已新建一个只为调用分析服务**的轻量扫描器（`ClaudeCallEventSource` + `CallAnalyticsLineReader`），与已删的用量管线无关、只取 `tool_use`。目录发现沿用历史逻辑：`CLAUDE_CONFIG_DIR`（逗号分隔）→ 否则 `~/.config/claude/projects` 与 `~/.claude/projects`，递归收集 `*.jsonl`。

### 2.3 Codex（`~/.codex/sessions/**/*.jsonl`）

每行 `type` ∈ `event_msg` / `response_item` / `session_meta` / `turn_context`。两类有用记录：

普通函数/工具调用（`response_item`）：

```jsonc
{ "type": "response_item",
  "payload": { "type": "function_call", "name": "exec_command", "call_id": "...", "arguments": "..." } }
{ "type": "response_item",
  "payload": { "type": "function_call_output", "call_id": "...", "output": "..." } }
```

MCP 调用（`event_msg`，结构最完整，**自带 server/tool/duration/result**）：

```jsonc
{ "type": "mcp_tool_call_end",
  "call_id": "call_...",
  "invocation": { "server": "codebase-memory-mcp", "tool": "list_projects", "arguments": {} },
  "duration": { "secs": 0, "nanos": 16286375 },
  "result": { "Ok": { "content": [ ... ] } } }   // 失败为 { "Err": ... }
```

提取规则：
- **工具名**：`response_item.payload(type=="function_call").name`（实测：`exec_command 328 / js 18 / web_search_exa 16 / get_code_snippet 15 …`）。
- **MCP**：`mcp_tool_call_end.invocation.{server,tool}`；`result.Ok`=成功、`result.Err`=失败；`duration` = `secs + nanos/1e9`。
- **成功率**：普通工具看 `function_call_output`（无显式 success 字段，可用「有 output 即完成」近似，或 Phase 2 解析 exit 信息）；MCP 看 `result.Ok|Err`。
- **耗时**：MCP 直接有 `duration`；普通工具需由 call 与 output 的行时间戳差推算（Phase 2）。
- **Skill（启发式）**：Codex 自 2025/12 原生支持 Skills（`~/.codex/skills`，SKILL.md 开放标准；参考 [OpenAI Codex Skills 文档](https://developers.openai.com/codex/skills)）。但**会话日志无 skill 专属事件**——实测顶层事件类型只有 `response_item`/`event_msg`/`function_call`/`mcp_tool_call_end`/`custom_tool_call` 等，搜 `*skill*` 事件零命中，`turn_context` 也不列激活技能。技能采用「渐进式披露：用到才读全文」，体现为 `exec_command` 读取 `skills/<name>/SKILL.md`。故识别规则：在 `function_call` 行内匹配 `skills/<name>/SKILL.md`，取父目录名为技能名，**每个读取命令计一次**（行内 `Set` 去重），排除 `.system` 系统技能与含 glob/非法字符的名。`function_call_output`（文件内容输出行）不含闭合的 `"function_call"` 串，天然不被命中，避免文件内容造成的重复计数。属**弱信号、可能有少量噪声**。
- 复用：`CodexCostProvider+Discovery.swift` 已实现 `~/.codex/sessions` + `archived_sessions`（或 `$CODEX_HOME`）的发现与增量扫描，扩展时**复用同一遍文件扫描**，避免二次遍历。

### 2.4 OpenCode（`opencode.db` 的 `part` 表）

数据目录解析顺序与 OpenCode `Global.Path.data` 对齐：`$XDG_DATA_HOME/opencode` → `~/.local/share/opencode` → `~/Library/Application Support/opencode`（已在 `OpenCodeCostProvider+Discovery.swift` 实现，直接复用）。

现有解析只读 `message` 表（token/cost）。调用数据在 **`part` 表**（同一个 db）：

```sql
-- part 表的 data(JSON) 中 type 分布（实测）：text / step-start / step-finish / tool / reasoning
SELECT data FROM part;
```

工具 part 示例：

```jsonc
{ "type": "tool", "tool": "glob", "callID": "call_95501845",
  "state": { "status": "completed", "time": { "start": 1767339068099, "end": 1767339068373 } } }
// skill：{ "type":"tool", "tool":"skill", "state": { "status":"completed", "input": { "name": "<技能名>" } } }
```

提取规则：
- **工具名**：`part.data(type=="tool").tool`（实测：`webfetch 56 / read 33 / bash 32 / write 9 / glob 8 / edit 7 / skill 1 / question 1`）。
- **MCP**：tool 名带 mcp 前缀（OpenCode 的 MCP 工具命名）；按前缀识别归类。
- **Skill**：`tool == "skill"`，技能名取 `state.input.name`。
- **成功率**：`state.status`（completed / error 等）。
- **耗时**：`state.time.end - state.time.start`（毫秒）。
- **时间桶**：part 自身无独立 created；可 join `message.time_created`（part 属于某 message）或用 part 所在 message 的时间。
- 复用：`OpenCodeCostProvider+Database.swift` 已封装「复制 db/-wal/-shm 到临时目录只读打开」，加一条 `SELECT data FROM part` 即可。

## 3. 数据可得性逐项裁决

| 子需求 | 裁决 | 落地说明 |
|--------|------|----------|
| MCP 调用次数 / 按 server·tool 排行 | ✅ Phase 1 | 三家全可取，最高价值 |
| Skill 调用统计 | ✅ Phase 1 | Claude / OpenCode 强信号；Codex 启发式（读 SKILL.md） |
| 工具调用总览 | ✅ Phase 1（顺带） | 解析时一并得到 |
| 零调用检测（僵尸 skill / MCP） | ✅ Phase 1 | 已装清单（§7）与已用集合求差；**可清理仅限用户自建技能** |
| 成功率 | ✅ Phase 2 | OpenCode `state.status`、Codex MCP `result.Ok/Err`、Claude 同文件 `tool_use`↔`tool_result`（`is_error`）；Codex 普通工具暂不计 |
| 平均耗时 | ✅ Phase 2 | OpenCode `state.time`、Codex MCP `duration`；Claude 无逐工具计时 → 留白 |
| 规则命中次数 | ❌ 不实现 | 原理无信号；改为「规则清单/状态」可选展示 |
| 按 agent 分组 | ✅ Phase 2 | 仅 Claude：主会话 + 各具体子代理类型（Explore/Plan/…，取自 `agent-<id>.meta.json` 的 `agentType`；缺失则归通用 subagent）。其它来源无此概念 |

## 4. 规范化中间模型（实现）

所有源归一化到统一**聚合条目**，集中在 `QuotaBackend/.../CallAnalytics/CallAnalyticsModels.swift`。
Phase 1 产出「按 日×来源×类别×名称(×server) 聚合好的计数条目」；Phase 2 在此之上追加
**成功率 / 平均耗时的可累加分量**（分母独立）与 **agent 维度**（Claude main/subagent）。

```swift
public enum CallKind: String, Codable, Sendable, CaseIterable {
    case mcp        // mcp__server__tool / invocation
    case skill      // Skill 工具 / SKILL.md 读取
    case builtin    // Read/Edit/Bash/Glob/...
    case webSearch  // WebSearch / WebFetch（单列更直观）
    case other
}

public enum CallSourceKind: String, Codable, Sendable, CaseIterable {
    case claude, codex, opencode   // 含 displayName
}

/// 一条按「日 × 来源 × 类别 × 名称(× MCP server)(× agent)」聚合后的调用计数。
public struct CallAnalyticsEntry: Codable, Sendable, Hashable {
    public let source: CallSourceKind
    public let kind: CallKind
    public let name: String      // MCP=server/tool，Skill=技能名，其它=工具名
    public let server: String?   // 仅 MCP
    public let agent: String?    // 仅 Claude："main" / 具体子代理类型（Explore/Plan…）/ 兜底 "subagent"；其余来源 nil
    public let dayKey: String    // yyyy-MM-dd（本地时区）
    public var count: Int
    // Phase 2：成功率 / 平均耗时分量。分母独立——只对提供该信号的样本计入。
    public var outcomeKnownCount: Int   // 有成功/失败信号的样本数（成功率分母）
    public var successCount: Int          // 其中成功数（成功率分子）
    public var durationSampleCount: Int  // 有耗时的样本数（均值分母）
    public var durationMsTotal: Double    // 耗时总和（ms）
    public var successRate: Double? { outcomeKnownCount > 0 ? Double(successCount)/Double(outcomeKnownCount) : nil }
    public var avgDurationMs: Double? { durationSampleCount > 0 ? durationMsTotal/Double(durationSampleCount) : nil }
}
```

聚合在 `CallEventAccumulator`（`CallAnalyticsSupport.swift`）内完成：以
`(source, kind, name, server, agent, dayKey)` 为键累加 `count`，并按可选 `success`/`durationMs`
**有信号才计入对应分母**，最终 `entries()` 吐出 `[CallAnalyticsEntry]`。
快照 `CallAnalyticsSnapshot`（schema v6）额外携带 `installedSkills` / `installedMCPServers`（均为带来源的 `[InstalledItem]`，零调用按应用用）、
`agentInvocations`（Claude 各 agent 被调用次数）、每源 `sources: [CallSourceStatus]`（区分「无数据/未安装」与「采集失败」）、`rangeKey`、`schemaVersion`、`generatedAt`。
（schema 历史：v2 清单带来源 → v3 加成功率/耗时分量 → v4 加 agent 维度 → v5 加 agentInvocations → v6 时间范围由滚动天数 `windowDays` 改日历口径 `rangeKey`，每次变更自动失效旧缓存。）

> 旧规划里的 `ToolCallEvent`（逐事件）/ `CallAnalyticsBucket` / `CallAggKey` 已不复存在——
> 聚合直接发生在采集累加器里，省一层中间事件，模型更精简。

归一化要点：
- MCP 展示名统一为 `server/tool`；`server` 单独留字段便于「按 server 折叠」（见 `CallAnalyticsNaming`）。
- Claude `mcp__a__b__c` → server=`a`，tool=`b__c`（仅切前两段）。
- 计数永远 +1；成功率/耗时（Phase 2）将按「有数据才计入分母」，避免 Claude 的 nil 拉低可信度。

## 5. 解析层设计（实现）

三个采集源各是一个 `struct`（非协议），统一暴露 `collect(cutoff:) -> (entries:[CallAnalyticsEntry], status:CallSourceStatus)`，
由 `CallAnalyticsEngine`（`public actor`）串行调度。早期规划的 `CallEventSource` 协议未采用——
三家实现差异大（jsonl 流式 vs SQLite 查询），统一签名后协议抽象收益有限，直接用具名结构更直观。

| 实现（结构） | 文件 | 数据来源 / 复用 |
|------|------|------|
| `ClaudeCallEventSource` | `QuotaBackend/.../CallAnalytics/ClaudeCallEventSource.swift` | 自建轻量 jsonl 扫描；目录发现：`CLAUDE_CONFIG_DIR`→`~/.config/claude/projects`/`~/.claude/projects`，递归 `*.jsonl` |
| `CodexCallEventSource` | `QuotaBackend/.../CallAnalytics/CodexCallEventSource.swift` | `~/.codex/sessions`+`archived_sessions`（或 `$CODEX_HOME`）；含 MCP + skill 启发式 |
| `OpenCodeCallEventSource` | `QuotaBackend/.../CallAnalytics/OpenCodeCallEventSource.swift` | `opencode.db` 临时只读快照，查 `part` 表 |

公共支撑在 `CallAnalyticsSupport.swift`：`CallAnalyticsClock`（日期/dayKey）、`CallAnalyticsLineReader`（流式按行 + 子串预筛 + maxLineBytes 上限）、`CallAnalyticsJSON`（字节级取字段，避免大行整体反序列化）、`CallEventAccumulator`（聚合）、`CallAnalyticsNaming`（MCP 名归一化）。

性能策略（已落地）：
- 全程 `actor`（`CallAnalyticsEngine`）化、后台执行；解析结果合并成快照后才回主线程。
- 时间范围裁剪：日历口径 `today`/`week`/`month`/`all`（与用量统计同口径）。`cutoff` 非空时先按文件 `mtime` / 库时间跳过窗外文件（省 IO），再对**每条事件**按 `dayKey` 精确闭区间过滤（`cutoff`…`end`），保证「今日」不被跨天会话串味；引擎入参为 `(rangeKey, cutoff, end)`，`end` 仅自定义区间用。
- 流式按行解析，避免一次性载入大文件；先做廉价子串预筛（`tool_use` / `function_call` / `mcp_tool_call_end`）再 JSON 解析；Claude 单行给 4MB、Codex 给 256KB 缓冲上限。
- OpenCode 复制 db/-wal/-shm 到临时目录只读打开，`SELECT data FROM part`。

> 注：早期规划的「`(path,size,mtime)` 指纹增量缓存」Phase 1 未实现——当前是窗口内全量重扫 + 整份快照落盘缓存（§6）。文件量大时再按 §11 引入增量。

## 6. 聚合、存储与刷新接入（实现）

- **聚合**：三源各自在 `CallEventAccumulator` 内聚合为 `[CallAnalyticsEntry]`，`CallAnalyticsEngine.computeSnapshot(rangeKey:cutoff:end:)` 合并 + 按事件日期精确过滤成 `CallAnalyticsSnapshot`（各源 `eventCount` 以过滤后条目重算，与页脚一致）。
- **存储**：调用分析**无成本冻结需求**（不像代理用量要逐条冻结价格），因此**不做永久归档**，整份快照落盘缓存到 `~/.config/aiusage/cache/call-analytics-v<schema>.json`（ISO8601 编码，schema 不匹配则丢弃重建）。冷启动先读缓存即时显示，再后台刷新。
- **刷新接入**：实现为**独立的** `@MainActor` 单例 `CallAnalyticsStore.shared`（`AIUsage/ViewModels/CallAnalyticsStore.swift`），不挂在 `ProviderRefreshCoordinator` 上——语义不同（调用计数 vs token/成本）、刷新时机不同（按时间范围切换/手动）。它持有 `@Published snapshot` / `@Published isRefreshing`，`refreshIfNeeded(window:)`（首进或时间范围变化）与 `refresh(window:)`（强制）按 `CallWindow` 算出 `cutoff` 后调度 `CallAnalyticsEngine.shared`，回主线程发布并落盘。

## 7. 零调用检测（清单源，按来源归属，实现）

「已用集合」来自 §2 聚合；「已装清单」由 `CallAnalyticsInventory` 枚举本地安装项，**按来源（Claude/Codex/OpenCode）归属**，与「已用」求差得到「装了但从未调用」。清单项为 `InstalledItem{source, name}`，同名项装在多家则各算一条：

| 来源 | Skill 目录 | MCP 配置（格式） |
|------|-----------|------------------|
| Claude | `~/.claude/skills` 下 `*/SKILL.md` | `~/.claude.json`（JSON，含 `projects.*.mcpServers`） |
| Codex | `~/.codex/skills` 下 `*/SKILL.md` | `~/.codex/config.toml`（**TOML**：`[mcp_servers.NAME...]` 取首段 NAME） |
| OpenCode | `~/.config/opencode/skills` 下 `*/SKILL.md` | `~/.config/opencode/opencode.json(c)` 的 `mcp`/`mcpServers` 块 |

- **按应用口径（关键）**：零调用卡与上方 KPI **同口径、跟随顶部「来源」筛选**。选某应用 → 只看该应用自己装的技能/MCP，且必须被该应用调用过才算「已用」，否则即该应用的僵尸；选「全部」→ 取三家并集、任一工具用过即「已用」。修复了此前「KPI 跟随筛选、卡片写死全部来源」导致的数字不一致。
- **只覆盖三家 CLI**：不扫 `~/.cursor`（技能/MCP）——Cursor 自身用量不在这些日志里，否则其条目永远显示为僵尸、误导。`CallSourceKind` 也只有 claude/codex/opencode 三档。
- **可清理 = 仅用户自建技能**：内置（`~/.cursor/skills-cursor`）和插件缓存（`~/.claude/plugins/cache` 等）里的捆绑子技能由工具/插件托管，用户无法单独清理，故**不计入清单**——但其**调用仍由各事件源正常统计**，用过照样进排行、在「已用」里显示绿色（实测本机插件缓存约 38 个捆绑技能）。
- 零调用卡 `skillStatuses()` / `serverStatuses()` 取「该 scope 已装清单 ∪ 该 scope 实际用过的名」，已用绿色、未用（仅用户技能）橙色虚线标为可清理；排序「已用在前→次数降序→名称升序」。
- 清单探测做成「尽力而为」：找不到某来源就跳过，不阻塞主统计。

## 8. UI 设计

### 8.1 导航接入（仅改 3 处）

```swift
// AIUsage/Models/AppSettings.swift —— AppSection 加一枚
enum AppSection: String, Hashable {
    case dashboard, providers, costTracking
    case callAnalytics            // 新增
    case proxyManagement, codexProxyManagement, opencodeManagement, inbox, settings
}
```

- `AIUsage/Views/SidebarNavigation.swift`：在 `primary` 数组加一条 `SidebarNavItem(section: .callAnalytics, titleEn: "Call Analytics", titleZh: "调用分析", localizationKey: "nav.call_analytics", icon: .system("puzzlepiece.extension"), tint: .purple, isHideable: true)`。`isHideable: true` 让它自动出现在「设置 → 侧边栏」隐藏开关里（复用 #22 机制）。
- `AIUsage/Views/ContentView.swift`：`switch` 加 `case .callAnalytics: CallAnalyticsView()`。

### 8.2 页面结构（复用现有组件）

```
CallAnalyticsView（CallAnalyticsView.swift + CallAnalyticsDerived.swift 派生层）
├─ 控制区            来源(all/claude/codex/opencode) × 维度 lens(MCP/技能/工具) × 窗口(7/30/90/全部)
├─ KPI 条            总调用 / MCP 调用 / Skill 调用 / 活跃 server / 僵尸技能
├─ 每日趋势          按日总调用横向条（自定义，非热力图；复用 LazyVGrid 模式）
├─ Top-N 排行        CallAnalyticsView+Rankings.swift：lens 分段 + 列含义图例 + 自定义 Capsule 条形 + 成功率/耗时徽章 + 来源圆点（仅「全部」范围）
├─ 按 Agent 分组     CallAnalyticsView.swift `agentCard`：仅 Claude 有子代理活动时显示；主会话置顶、子代理「↳」缩进
└─ 零调用卡          CallAnalyticsView+ZeroCall.swift：技能/MCP 两组芯片（已用绿 / 可清理橙），FlowLayout 自适应
```

排行榜与 Agent 卡的可读性细节（实现）：
- **列含义图例**（`rankingLegend`）：卡顶一行说明「▮ 调用次数 · % 成功率 · ● 来源」，按上下文自适应——无成功率信号的维度不显示「%」段，非「全部」范围不显示来源段。
- **来源圆点仅「全部」范围显示**：单应用筛选（claude/codex/opencode）时所有圆点同色、零信息量，故整列隐藏；仅 `scope == .all` 时显示，用于区分调用来自哪个应用。
- **Agent 卡层级**（`agentRow` + `agentStyle`）：主会话齐左、加粗、条更高；子代理整体右移、带「↳」线索、字号/条高更小，凸显从属。图标按类型名关键词匹配（explore→放大镜、plan→列表、review→印章…），未匹配的新类型兜底 `person.2`；颜色一律按类型名 FNV-1a 哈希从 8 色板取，保证同名恒色、跨重启稳定。

派生层 `CallAnalyticsDerived`（`AIUsage/Views/CallAnalyticsDerived.swift`）：把快照按来源 scope 过滤后产出 KPI、`ranking(for:lens)`（MCP 按 server 折叠）、`dailyCounts`、`skillStatuses()`/`serverStatuses()`。排行同分用 `rankOrder`（次数降序→名称升序）稳定排序，避免字典遍历顺序导致位次抖动。

UI 实现选择：
- **每日趋势用自定义横向条**，未复用 `LocalTokenUsageHeatmap`（计数信号稀疏，热力图意义不大）。
- **Top-N 用自定义 `Capsule` 进度条**，不引入 Swift Charts `BarMark`（轻、可控；当前 App 仅饼图用到 Charts）。
- **零调用芯片用自研 `FlowLayout`（`Layout` 协议，macOS 13+）**：芯片按内容宽度排布、自动换行，长名整行完整显示；取代等宽 `LazyVGrid(.adaptive)`（后者固定列宽会把长 MCP 名截断，拉宽窗口也无解）。
- 复用：`summaryStrip/summaryCell`（`ProxyStatsView+Summary.swift`）、`ViewThatFits` 弹性布局（#20）。

## 9. 文件级改动清单（实测落地）

新增（QuotaBackend，`Sources/QuotaBackend/CallAnalytics/`）：
- `CallAnalyticsModels.swift`（`CallKind` / `CallSourceKind` / `CallAnalyticsEntry` / `CallSourceStatus` / `CallAnalyticsSnapshot`）
- `CallAnalyticsSupport.swift`（`CallAnalyticsClock` / `CallAnalyticsLineReader` / `CallAnalyticsJSON` / `CallEventAccumulator` / `CallAnalyticsNaming`）
- `ClaudeCallEventSource.swift`
- `CodexCallEventSource.swift`（含 MCP + skill 启发式）
- `OpenCodeCallEventSource.swift`
- `CallAnalyticsInventory.swift`（零调用清单探测；早期名 `InstalledInventory`）
- `CallAnalyticsEngine.swift`（`public actor` 编排，早期规划未单列此文件）

新增（App）：
- `AIUsage/ViewModels/CallAnalyticsStore.swift`（`@MainActor` 单例：快照 + 刷新 + 缓存读写）
- `AIUsage/Views/CallAnalyticsView.swift`（主视图）
- `AIUsage/Views/CallAnalyticsView+Rankings.swift`（早期名 `+TopN`）
- `AIUsage/Views/CallAnalyticsView+ZeroCall.swift`（含自研 `FlowLayout`）
- `AIUsage/Views/CallAnalyticsDerived.swift`（派生层：KPI/排行/趋势/零调用，早期规划未单列）

修改：
- `AIUsage/Models/AppSettings.swift`（`AppSection` 加 `callAnalytics`）
- `AIUsage/Views/SidebarNavigation.swift`（加导航项）
- `AIUsage/Views/ContentView.swift`（switch 加 case）
- `AIUsage.xcodeproj/project.pbxproj`（登记上述 App 端新文件；QuotaBackend 走 SPM 自动纳入，无需登记）

> 与早期规划差异：未改 `ProviderRefreshCoordinator`（改用独立 `CallAnalyticsStore`，见 §6）；多出 `CallAnalyticsEngine` / `CallAnalyticsDerived` / `CallAnalyticsSupport` 三个文件以保持单一职责、控制单文件规模。

## 10. 分阶段范围

- **Phase 1（MVP）✅ 已实现**：三家 MCP/Skill/工具计数（Codex skill 启发式）+ Top-N 排行（稳定排序）+ 每日趋势 + 零调用检测（可清理仅限用户技能）；不做规则命中。
- **Phase 2 ✅ 已实现**：
  - 成功率：OpenCode `state.status`、Codex MCP `result.Ok/Err`、Claude 同文件 `tool_use`↔`tool_result`（`is_error`，缺省/未配对不计入分母）；Codex 普通工具暂不计。
  - 平均耗时：OpenCode `state.time`、Codex MCP `duration`；Claude 无逐工具计时 → 留白。
  - Claude agent 分组：主会话 + 各具体子代理类型（取 `agent-<id>.meta.json` 的 `agentType`，缺失归通用 subagent），UI 单列「按 Agent 分组」卡（仅有 subagent 活动时显示，主会话恒置顶）。
  - MCP server 钻取：排行点 server 展开其具体 tool（含各自次数/成功率/耗时）。
  - 排行行按需显示「成功率 · 平均耗时」徽章（无信号留白；技能/工具维度通常无 → 不占位）。
  - **每应用按自身优势定制**：不强行三家对齐，缺信号的指标在该来源显式留白而非显示 0。
- **Phase 2 余项（待后续）**：Codex 普通工具耗时（call↔output 时间戳推算）、可选「跨工具同名技能合并」、可选「(path,size,mtime) 增量缓存」。
- **Phase 3（可选）**：导出 JSON/CSV；与用量统计页交叉联动（如某 MCP 的调用次数 vs token）。

## 11. 性能与风险

| 项 | 说明 | 对策 |
|----|------|------|
| 文件量大 | Codex 数百会话、Claude 数十文件，全量扫描会卡 | 后台 actor + 子串预筛 + maxLineBytes 上限 + 窗口裁剪（增量指纹缓存待 Phase 2） |
| Claude 解析重建 | 0.8.0 曾删，已新建独立轻量扫描器 | 只取 tool_use，不碰 token；与用量栈解耦 |
| 耗时口径不一 | Claude 无计时 | Phase 2 定义为可选指标，缺失显式标注 |
| 信号稀疏 | MCP/Skill 绝对量低 | UI 偏「洞察/清理建议」，弱化趋势热闹度 |
| Codex 技能弱信号 | 无离散事件，靠读 SKILL.md 推断 | 行内去重 + 排除 `.system`/glob；UI 可注明为估算 |
| 仅覆盖三家 CLI | Cursor 自身用量不在这些日志 | 文档与 UI 注明数据范围 |

## 12. 决策记录（Phase 1 已定）

1. **规则命中** → ✅ 不做命中次数，改为「技能/MCP 清单 + 零调用检测」（原理无 per-rule 信号）。
2. **耗时** → Phase 1 不展示，归 Phase 2（仅 OpenCode/Codex-MCP 有数据，Claude 标注无）。
3. **内置工具** → 保留，单列「工具」lens（与 MCP / 技能并列），不混入 MCP/技能榜。
4. **时间范围** → 日历口径选择器（今日/本周/本月/全部，与用量统计 `ChartTimeRange` 同口径，v6 起取代旧的 7/30/90 滚动天数）；引擎按 `cutoff`/`end` 对每条事件精确过滤。
5. **Codex 技能（实现后新增决策）** → 启发式按读取 `SKILL.md` 计数（无离散事件，弱信号）；实测确认无更精确信号，不再深挖。
6. **零调用「可清理」范围（实现后新增决策）** → 仅用户自建技能；插件/内置捆绑技能仍计调用但不算可清理候选。
7. **零调用按来源归属（实现后新增决策）** → 清单升级为带来源的 `InstalledItem`，零调用卡跟随顶部筛选、与 KPI 同口径（修数字不一致）；技能/MCP 按目录与配置归属到 Claude/Codex/OpenCode（补扫 OpenCode 技能目录、Codex 的 TOML MCP），不再扫 `~/.cursor`（非三家 CLI，避免永久误报僵尸）。schema 升 v2 自动失效旧缓存。
8. **成功率/耗时分母独立（Phase 2）** → 只对真正提供该信号的样本计入分母（`outcomeKnownCount` / `durationSampleCount`），缺信号来源不入分母；UI 无数据显式留白，不显示 0%/0ms。
9. **Claude 成功率口径（Phase 2）** → 同文件按 `tool_use_id` 配对 `tool_result`，`is_error==true` 为失败，`false`/缺省为成功；未配到 tool_result（含大行被 4MB 截断、跨文件）→ 成功率未知、不计入分母。
10. **Claude agent 分组（Phase 2）** → 文件路径含 `/subagents/` 判为子代理，并读取同名边车 `agent-<id>.meta.json` 的 `agentType` 细分到具体类型（Explore/Plan/…，拿不到归通用 `subagent`）；常规文件按行内 `isSidechain==true` 兜底为 subagent，否则 main。schema 升 v3（成功率/耗时）→ v4（agent）自动失效旧缓存。

## 13. 已知限制与噪声

- **Codex 技能为弱信号**：靠读 `SKILL.md` 推断，无法区分「真激活」与「只是查看 SKILL.md」；同一技能多次读取会多次计数。Claude/OpenCode 是强信号（离散事件）。
- **同名技能跨工具不合并**：同名技能在 Claude/Codex/OpenCode 各自计数，排行里按名聚合时会合并三家计数（来源圆点区分），但「来源不同的同名异技能」无法区分。Phase 2 评估归一化。
- **OpenCode MCP server 归属**：工具名形如 `<server>_<tool>`，优先用 opencode.json 里已装 server 名做最长前缀匹配（兼容 server 名含 `_`/`-`），匹配不到才回退「首个下划线切分」。极少数未配置且含下划线的 server 名仍可能切错（弱信号）。
- **仅覆盖三家 CLI**：Cursor/IDE 自身的技能与 MCP 调用不在这些日志里，不纳入统计。
- **无增量缓存**：当前窗口内全量重扫；文件极多时刷新偏慢，按 §11 再引入指纹增量。
- **成功率/耗时覆盖不均（Phase 2）**：OpenCode 全类别有 status+time；Codex 仅 MCP 有 result+duration（普通工具暂不计）；Claude 仅成功率（配对 tool_result）、无耗时。缺信号处一律留白，不补 0。
- **Claude 成功率为部分样本**：大行 tool_result 被 4MB 截断或跨文件未配对的调用，成功率未知、不计入分母；故 Claude 成功率分母可能小于其总调用数。
- **Claude 子代理类型依赖边车文件**：具体类型取自 `agent-<id>.meta.json` 的 `agentType`；老会话或缺边车时该子代理只能归通用 `subagent`。旧格式（主文件 `isSidechain` 行）与新格式（`subagents/` 独立文件）并存时沿用既有计数口径。

## 14. 排障速查（症状 → 责任代码 → 原始信号 → 验证）

出现「数字不对/不显示/对不上」时，按下表从**症状**定位到**责任文件**，再用**验证命令**在真实日志里核对原始信号，区分「解析 bug」与「数据本身如此」。先看缓存口径（见末条），很多“没刷新”其实是缓存命中。

| 症状 | 责任代码 | 原始信号 / 口径 | 本机验证命令 |
|------|----------|------------------|--------------|
| 某 MCP/技能/工具**次数**偏多或偏少 | 对应 `*CallEventSource.classify/parseLine` + `CallAnalyticsLineReader` 的子串预筛与 `maxLineBytes` 上限 | Claude `tool_use.name`；Codex `function_call.name`/`mcp_tool_call_end`；OpenCode `part.data.tool` | Claude：`rg -o '"name":"[^"]+"' ~/.claude/projects/**/*.jsonl \| sort \| uniq -c`；Codex：`rg -o '"name":"[^"]+"' ~/.codex/sessions/**/*.jsonl` |
| **成功率** 0%/100% 看着不对 | `CallEventAccumulator.add(success:)`（分母独立）+ 各源 `outcome` 解析 | Claude `tool_result.is_error`；Codex MCP `result.Ok\|Err`；OpenCode `state.status` | Claude：`rg -o '"is_error":(true\|false)' <file> \| sort \| uniq -c`；先确认是否**小样本**（n=1 时 0/100% 属正常，非 bug） |
| 成功率**整列不显示** | `rankingCard` 的 `showMetrics`（无任一行有 `successRate` 即不显示） | 该 lens/scope 下所有条目 `outcomeKnownCount==0` | 切到有成功率信号的来源（OpenCode/Codex MCP/Claude）验证 |
| **平均耗时**留白 | `add(durationMs:)`；Claude 无逐工具计时、Codex 普通工具未计 | OpenCode `state.time.{start,end}`；Codex MCP `duration{secs,nanos}` | OpenCode part：`state.time`；Codex：`rg -o '"duration":\{[^}]*\}' <file>` |
| **Agent 卡不出现** | `hasSubagentActivity`（需存在 `agent != nil && != "main"` 且 count>0 的 Claude 条目） | 仅 Claude 有 agent 维度；无子代理活动则整卡隐藏 | `find ~/.claude/projects -type d -name subagents` 看是否有子代理会话 |
| 子代理显示「子代理」而非**具体类型**（Explore/Plan） | `ClaudeCallEventSource.readSubagentType`（读边车 `agentType`） | `subagents/agent-<id>.meta.json` 的 `agentType` | `cat ~/.claude/projects/**/subagents/agent-*.meta.json`，确认有无 `agentType` |
| **僵尸技能数与列表对不上** / 跟筛选不一致 | `CallAnalyticsDerived.skillStatuses/serverStatuses` + KPI 同口径（§7）；`CallAnalyticsInventory` 清单探测 | 已装清单 ∩ 实际调用，**按 scope 归属**；可清理仅用户自建技能 | 切「全部」vs 单应用对比；查清单目录：`ls ~/.claude/skills ~/.codex/skills ~/.config/opencode/skills` |
| **MCP server 切错**（下划线处） | `CallAnalyticsNaming` + OpenCode 最长前缀匹配回退 | Claude `mcp__a__b__c`→server=a；OpenCode `<server>_<tool>` 用已装 server 名最长前缀 | 对照 `~/.config/opencode/opencode.json` 的 `mcp` 段确认 server 名 |
| **来源圆点消失** | `rankingRow` 的 `if scope == .all`（设计行为，非 bug） | 单应用范围隐藏来源点 | 切到「全部」范围圆点应恢复 |
| 数字**跨重启不变/改了代码不生效** | `CallAnalyticsStore` 缓存读写；`schemaVersion` 不匹配才重建 | 缓存 `~/.config/aiusage/cache/call-analytics-v<schema>.json` | 改了解析口径但没升 schema 时：删缓存或点刷新；`ls ~/.config/aiusage/cache/call-analytics-*.json` |

排障要点：
- **先分清「解析 bug」还是「数据如此」**：成功率/耗时/次数都先用上表的 `rg` 命令在原始日志里数一遍，再判断 UI 是否错。小样本（单次调用）下 0%/100% 是统计正常现象。
- **缓存优先级最高**：UI 读的是落盘快照；改了解析逻辑务必同步升 `CallAnalyticsSnapshot.currentSchemaVersion`（否则旧缓存继续命中，看似“没生效”）。手动点刷新会强制重算。
- **分母独立是有意为之**：成功率/耗时只统计有该信号的样本，缺信号来源不入分母（不是丢数据）；所以 Claude 成功率分母可能 < 总调用数、Claude 耗时永远留白。
