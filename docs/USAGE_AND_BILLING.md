# 用量与计费统计说明

本文说明 AIUsage 里 Codex、Claude Code、OpenCode、DeepSeek Harness、Pi、OpenClaw、Hermes 和 Antigravity 的用量从哪里来、token 和费用怎么算、怎样归档，以及已知限制。

## 总原则

- 代理请求发生时就冻结成本：App 根据当时节点里的模型价格计算 `estimatedCostUSD`，之后统计层只汇总，不按新价格回溯改历史。
- token breakdown 保持分字段：`input`、`output`、`cacheRead`、`cacheCreate` 不互相合并。计费时 `input` 必须是 non-cached input，缓存读取只走 `cacheRead` 价格。
- 短期明细和永久统计分离：`proxy-logs` 是可裁剪的请求明细，`usage-archive` 是统计页和热力图的事实源。
- 清空日志只清明细，不清永久归档。删除节点前也会先把当前内存日志折叠入永久归档，避免历史统计丢失。

## Claude Code

Claude Code 统计也是双轨合并。

代理轨读取 AIUsage 的代理归档，费用在请求发生时冻结，包括 OpenAI Proxy 和 Anthropic Passthrough 两种模式：

```text
~/.config/aiusage/usage-archive/proxy-usage-claude-v1.json
```

非代理轨读取 Claude Code 的本机会话日志，按响应标识去重，扣除代理轨已经记过的请求，只统计 token，不估算订阅费用。账本只保存响应标识、日期、模型和 token，不保存会话正文：

```text
~/.config/aiusage/usage-archive/claude-token-ledger-v1.json
```

早期日期无法确认来自代理还是直连的 token 不计入合计，页面上会单独注明数量。

字段含义：

- `inputTokens`: 普通输入 token。
- `outputTokens`: 输出 token。
- `cacheReadTokens`: 缓存读取 token。
- `cacheCreateTokens`: 缓存写入 token。
- `costUSD`: 请求发生时按节点定价冻结后的美元成本。
- `pricingResolvedRequests`: 该模型当天有多少请求在发生时找到了定价；用于区分“未配置价格”和“价格刻意配置为 0”。

Claude/Anthropic 的 usage 语义里 `input_tokens`、`cache_read_input_tokens`、`cache_creation_input_tokens` 是独立字段，不是 OpenAI Responses 那种 `cached_tokens` 嵌在 `input_tokens` 里的子集。因此 Claude 这里不存在“缓存读取被并入输入再计费一次”的 double count 问题。

## Codex

Codex 统计是双轨合并。

### 代理轨 Proxy

数据源：

```text
~/.config/aiusage/usage-archive/proxy-usage-codex-v1.json
```

这条轨道只来自 AIUsage Codex 代理请求。成本在请求发生时按节点定价冻结，模型名在统计层加 ` (Proxy)` 后缀。归档同时保存每个请求的 Codex `session-id` / `thread-id`、日期、请求模型与 token 明细，供 JSONL 扫描精确去重。

OpenAI Responses 的 `input_tokens_details.cached_tokens` 是 `input_tokens` 的子集。AIUsage 代理在写日志前会规范化：

```text
inputTokens = max(input_tokens - cached_tokens, 0)
cacheReadTokens = min(cached_tokens, input_tokens)
```

所以代理成本不会把 cached input 同时按 input 和 cache read 两种价格计费。

### 非代理轨 Non-Proxy

数据源：

```text
~/.codex/sessions/**/*.jsonl
~/.codex/archived_sessions/**/*.jsonl
~/.config/aiusage/usage-archive/codex-non-proxy-usage-v1.json
```

账号和 AIUsage API 都使用内置 `openai` provider，所以同一会话可以混合两种来源。非代理轨按「JSONL token 总量 − 同会话/日期/模型的代理归档覆盖」计算；剩余部分包括 Codex 订阅账号和第三方直连，只统计 token、成本恒为 0，模型名加 ` (Non-Proxy)` 后缀。今天的数据会随 JSONL 重算；今天之前的数据会冻结进 `codex-non-proxy-usage-v1.json`，删除本地 JSONL 后历史 token 不丢。

AIUsage 启动时会把自己旧版本写入的 `model_provider = aiusage-proxy` 会话元数据原位迁移为 `openai`。迁移 journal 保留时间截点，截点前已由代理归档负责的 JSONL 行仍会被排除；其它第三方 provider 不会被改写。

旧路径 `codex-subscription-usage-v1.json` 会读取并迁移到新非代理归档。旧模型后缀 ` (Sub)` 会迁移为 ` (Non-Proxy)`，旧 ` (API)` 行会丢弃，避免把代理历史误放进非代理轨。

## OpenCode

OpenCode 是双源合并，两源互斥、不双计：

### 直连 / 路线 B（opencode.db）

数据源：

```text
~/.local/share/opencode/opencode.db
```

OpenCode 自 v1.2 起把每条 assistant 消息连同 token 明细与按 [models.dev](https://models.dev) 定价预计算的 `cost` 写入本地 SQLite。直连节点与「路线 B 每节点透传代理」的请求都落在这里，按消息 `providerID` 归因到节点（受管键恒为 `aiusage-<slug>`）。成本直接采用 db 的冻结 `cost`，与统计页同口径。

路线 B 的代理日志**仅作观测**（成功/失败计数与失败明细），不参与计费——计费以 db 为准，避免代理旁路与 db 账本双计。

### 全局统一代理（代理日志归档）

数据源：

```text
~/.config/aiusage/usage-archive/proxy-usage-opencode-v1.json   # 热力图 / 用量统计（按天 × 真实上游模型聚合）
~/.config/aiusage/opencode-global-usage.json                   # 节点卡片用（按节点永久累计）
```

全局统一代理是常驻固定端口、随激活节点热切换的单进程，对 CLI 暴露固定虚拟模型名（见 OPENCODE_INTEGRATION_DESIGN.md §12）。它接管 `opencode.json` 时注入裸 `aiusage` 受管 provider，因此这部分流量在 db 里记在 `providerID = "aiusage"` 名下——该 provider 被 `OpenCodeCostProvider` 与 `OpenCodeNodeStatsFetcher` **双双排除**，改由代理日志计费，杜绝双计。

口径与 Codex/Claude 代理轨一致：

- 成本在请求发生时按**激活节点**定价冻结（`PROXY_LOG → ProxyRequestLog.estimatedCostUSD`），改价不回溯历史。
- token 分字段 `input/output/cacheRead/cacheCreate`，`input` 为非缓存输入。
- 归因到日志携带的真实 `node_id` + 真实上游模型；**归档模型键与 db 完全一致**（`aiusage-<slug>/<model>`），故同节点同模型经「全局代理」与「直连/路线 B」两条路径在热力图/用量统计**合并为一行**，不再拆分。
- 节点卡片（请求数/费用/统计网格/最近请求）= db 直连归因 **+** 全局代理永久累计两源相加，故大部分时间走全局代理时，每个节点的用量与费用依然持续更新。

### 模型名展示口径

OpenCode 受管节点的模型键带内部归因前缀 `aiusage-<slug>/<model>`（`aiusage-` 是注入 `opencode.json` 的归因标记，数据键保留以做节点归因 + 跨路径合并）。**展示层统一剥掉 `aiusage-` 前缀**（`StatsDataAdapter.displayModelLabel`），热力图 tooltip / 模型分布 / 模型详情显示为 `<slug>/<model>`。非受管的第三方 provider（如用户自配的 `deepseek/...`）不带前缀，原样展示。

### 已知限制（OpenCode 专属）

- 全局代理归档自功能启用起累积，启用前无历史可回填（同 Claude/Codex 代理轨）。
- 同节点同模型已按 `aiusage-<slug>/<model>` 合并；不同节点（不同 slug）的同名模型仍按节点分行，保留归因。
- 未计价节点（节点编辑器未填单价）的全局代理请求成本记 0，提示用户补单价后新请求才有金额。

## DeepSeek Harness

数据来自本机会话日志。同一份账本同时记录 token 和工具调用，供用量统计和调用分析使用：

```text
~/.config/aiusage/usage-archive/harness-ledger-v1.json   # 每个会话每天的 token 与调用
~/.config/aiusage/usage-archive/harness-prices-v1.json   # 按日期保存的单价
```

- Harness 的日志只有 token，没有金额。费用按 [models.dev](https://models.dev) 的公开单价估算，不是账单金额。
- 单价带生效日期，调价不影响之前的日期。用过 Harness 时每天核对一次；没有用过就不联网。
- 分叉会话会带上父会话的历史，这部分只在父会话里计一次。
- 会话被删除后，已经记下的用量仍然保留。
- 找不到单价的模型只显示 token。

## Pi、OpenClaw 与 Hermes

三家共用 `AgentUsageLedger`，做法与 Harness 相同：读本机会话，一份账同时记 token 和工具调用，会话删除后已经记下的仍然保留。

```text
~/.config/aiusage/usage-archive/pi-ledger-v1.json
~/.config/aiusage/usage-archive/openclaw-ledger-v1.json
~/.config/aiusage/usage-archive/hermes-ledger-v1.json
```

| | 来源 | 金额 |
|---|---|---|
| Pi | `sessions/**/*.jsonl` 里每条回答的 `usage` | 用 `usage.cost.total` |
| OpenClaw | 每个代理的 `openclaw-agent.sqlite`，格式与 Pi 相同 | 同上 |
| Hermes | `state.db` 的 `session_model_usage`，是每个会话每个模型的累计值 | 实际金额，其次是它自己的估算 |

- 客户端记下的金额大于 0 就直接用；为 0 说明它没有这个模型的价格，改按 models.dev 估算，和 Harness 共用同一份价目表。通过 AIUsage 添加的节点会带上提供商里填的价格。
- 走全局代理的请求在会话里只有固定的入口名（`aiusage` / `LLM`），不从会话计用量，改用代理日志的归档 `proxy-usage-<客户端>-v1.json`，按真实节点和真实模型计；Harness 相同。节点没有配价格的请求按价目表估算。工具调用仍从会话统计。
- Hermes 没有逐条用量。两次读取之间的增量，按这段时间里各天的回答条数分摊，合计不变；第一次导入的历史也是这样分到各天，所以单日数字是近似值。
- 分叉会话带来的历史、OpenClaw 重写历史时再写一遍的消息，只计一次。
- OpenClaw 借 Claude Code 或 Codex 命令行完成的回答（记为 `api: "cli"`）不计用量，因为它们自己的日志里已经有了；工具调用照常计入。
- 子代理、定时任务的用量计入，但不出现在会话列表里。

## Antigravity

读取本机的会话记录，只统计 token，不估算费用。

## UI 口径

用量统计里的 Codex 和 Claude 使用 `UsageTrack`：

- `Combined`: 合计。Codex token = Proxy + Non-Proxy，成本 = Proxy 成本。
- `Proxy`: 只看代理轨，展示费用和 token。
- `Non-Proxy`: 只看非代理轨，只展示 token，费用相关 UI 隐藏。

模型表、每日图表和热力图都保留 input/output/cacheRead/cacheCreate。单轨展示时会剥离 ` (Proxy)` / ` (Non-Proxy)` 后缀，只在需要区分来源时保留轨道标签。

## 未定价提示

未定价提示只看今天，避免历史 0 成本模型永久干扰。

- 若代理请求发生时没有找到模型定价，且今天仍有 token，用量卡片会提示未定价模型。
- 若用户主动把模型价格配置为 0，新日志会记录 `pricingResolvedRequests`，不会再被误报为未定价。
- 旧归档没有 `pricingResolvedRequests` 字段时，只能按旧规则兼容：`costUSD == 0 && token > 0` 会被视为可能未定价。

## 已知限制

- AIUsage 是本地用量账本，不是官方账单。官方平台可能有折扣、阶梯价、免费额度、税费或舍入规则，本项目不会替代官方账单。
- 代理成本冻结后不会因改价自动重算历史。补充缺失定价只会回填仍在本地保留期内、且请求发生时未解析定价的明细。
- 代理永久归档自功能启用后累积。已被裁剪且从未折叠入归档的更早明细无法恢复。
- 非代理 Codex 没有账号级计费信息，本项目只做 token 统计，不估算订阅或第三方直连成本。
