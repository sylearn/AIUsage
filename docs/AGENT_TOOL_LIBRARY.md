# Agent 工具库：设计与交付记录

基线 82e51b3；独立 worktree，分支 codex/agent-tool-library。工具库回答「可以安装什么、装在哪里、怎样移除」；代理与调用分析分别保留路由和统计职能。

## 参考与取舍

- [Skills Manager](https://github.com/xingkongliang/skills-manager)：借鉴发现与按客户端部署、区分现有安装；本版不引入多机同步、预设或独立守护进程。
- [MCPHub](https://github.com/samanhappy/mcphub)：借鉴按来源浏览 MCP；不启动服务器或增加一跳网关。
- [cc-switch](https://github.com/farion1231/cc-switch)：借鉴统一条目、分别写入客户端。使用原生 SwiftUI 和独立的 SwiftPM 库，未移植参考项目代码。
- 协议依据：[Codex MCP](https://developers.openai.com/codex/mcp/)、[Codex Skills](https://developers.openai.com/codex/skills/)、[Claude MCP](https://code.claude.com/docs/en/mcp)、[Claude Skills](https://code.claude.com/docs/en/skills)、[OpenCode MCP](https://opencode.ai/docs/mcp-servers/)、[OpenCode Skills](https://opencode.ai/docs/skills/)。

## 首版范围与数据流

1. 全局工作区：可搜索离线精选、在线 MCP Registry / skills.sh、浏览本机已有项；支持本地 Skill 文件夹、自定义 MCP。一次操作针对一个明确的 CLI，不在后台同步。
2. 网络目录只返回候选；明确选择后准备安装预览。MCP 支持无需自定义请求头的 HTTPS、无需额外参数或必填变量且钉选版本的 npm/stdio 包，以及手动输入的 stdio 命令；不能直接安装的注册表条目要给出原因。Skill 下载锁定 GitHub commit 并检查文件清单，拒绝符号链接/越界/超大文件。安装时不运行包或脚本。
3. 目标适配：Claude JSON、Codex TOML、OpenCode 的现有 resolver + JSONCEditor。写前重新解析，保留无关配置、注释和权限；遇到代理接管或其他层冲突时停止。Skill 使用客户端发现目录；显示共享目录的影响。
4. 本机是安装状态的依据；收据记录来源、目标和内容指纹。相同名字的已有安装不覆盖；用户可以确认后将本机条目纳入管理；预览后配置变化则重新预览。单次单目标，写入失败不得报告成功。
5. 展示与文件 I/O 分层。界面只显示所选条目的来源、安装内容、目标和操作结果，不回显现有配置中的凭据。

## 交互及视觉

采用原生 macOS 工作台布局：左上是当前工具的身份卡，右上是来自本机清单的客户端覆盖环；下方左侧保留可用方向键浏览的原生 List，右侧放安装位置和操作。选中项时，身份卡与安装位置一起更新。窄窗优先保留目录和安装操作，摘要缩成一行。没有操作时不显示活动浮层。

    工具库                        发现 / 已安装   添加
    [搜索工具或发布者 ……]          全部 / MCP / Skill
    ┌─ 当前工具 · 类型、来源与说明 ────┐ ┌─ 本机 · 客户端覆盖环 ─┐
    └─────────────────────────┘ └────────────────┘
    ┌─ 目录 ─────────┐ ┌─ 安装位置 ─────────────────┐
    │ 可键盘导航的列表 │ │ Codex / Claude Code / OpenCode │
    └───────────────┘ └──────────────────────────┘
                   操作期间：悬浮状态胶囊

沿用 AppSurface 雾蓝灰底 #F0F3F7 与原生 SF，正文用系统语义色。MCP 身份卡用深海蓝 #123C47、青瓷 #75D8CF；Skill 身份卡用墨紫 #37304F、淡紫 #C9B5FD。只给身份卡使用接线 / 分页的矢量图形，不把每个工具都做成海报。徽章只表达协议或真实状态；覆盖环使用已读取的配置，不把检测不到的客户端判成未安装。按钮保留键盘焦点与无障碍文字；活动胶囊遵从系统减少动态效果和透明度设置。

## 实现清单（按依赖顺序）

- [x] 独立模型、配置适配、带收据的安装/卸载与临时目录回归。
- [x] 离线、在线和本地来源；限制包大小，校验来源和下载内容。
- [x] 侧栏入口、搜索与筛选、安装预览和已安装管理，中英双语。
- [x] 回归测试、原生应用构建、界面取样和交付记录。

## 边界

本版不管理项目级配置、外部项的强制删除、OAuth 凭据、自动升级或 MCP 进程。后续可在同一适配层扩展项目作用域、凭据与更新；不作为本次成功条件。验收看三个客户端的真实落盘格式、发现 → 预览 → 安装 → 刷新 → 卸载闭环和外部编辑保护。

## 实现记录

| 阶段 | 分支提交 | 结果 |
|---|---|---|
| 设计 | `803a744` | 在编码前确认范围、参考、视觉方案和验收条件 |
| 核心 | `444a0af` | 独立 AgentTools SwiftPM 产品；配置适配、安装收据、本地与在线来源、边界回归 |
| 界面 | `5226366` | 顶层可隐藏入口、目录与检查器、双语预览、安装和卸载 |
| 收尾 | `bc35456` | 拒绝相对配置根、经符号链接的写入以及不能直接配置的 HTTP 请求头 |

源文件在 `QuotaBackend/Sources/AgentTools/`：`ToolCatalog` 读取来源，`SkillBundle` 核对文件，`MCPDocument` 负责三种配置格式，`ToolLibrary` 串行执行预览、提交与回读。生产页面在 `AIUsage/Views/AgentToolLibraryView.swift` 与 `AgentToolSheets.swift`。App 直接链接该库；QuotaServer 不负责安装，也不增加后台服务。

| 目标 | MCP 全局配置 | 新 Skill 的默认位置 |
|---|---|---|
| Codex | `$CODEX_HOME/config.toml`，默认 `~/.codex/config.toml` | `~/.agents/skills/<name>`；另列出现有 Codex 私有目录中的 Skill |
| Claude Code | 默认 `~/.claude.json`；复用现存旧位置或显式配置目录中的 `.claude.json` | `$CLAUDE_CONFIG_DIR/skills/<name>`，默认 `~/.claude/skills/<name>` |
| OpenCode | 由 OpenCodeConfigResolver 决定，识别 XDG、JSONC、叠加层和 v2 结构 | XDG 配置目录的 `opencode/skills/<name>`；列出默认兼容目录中的条目 |

收据位于 `~/.config/aiusage/tool-library/receipts/`。安装时使用私有临时文件/目录，目标独立生效；收据写入失败时尝试按当前内容回退。卸载受管 Skill 时将原目录移入 `~/.config/aiusage/tool-library/Removed/<操作 ID>/`，保留用户可取回的副本。MCP 只移除当前服务器，不动同一文件里的其他服务器。对于未托管的项，可查看路径、在访达定位或逐项「纳入管理」。已托管项在外部发生变化后会标为「已修改」，不会按旧记录卸载。写入前会比对预览快照，但不对并发写入的第三方进程提供跨进程事务保证。

在线 Skill 通过 skills.sh 定位仓库、从 GitHub 按 commit 获取文件并校验 Git blob 哈希，不安装整个仓库。支持能唯一定位、带 `SKILL.md` 的普通文件目录；不展开子模块、符号链接或隐藏资源，单文件上限 4 MiB、总大小 24 MiB、最多 256 个文件。网络不可用或受限时仍可用精选条目、已有安装和本地导入；精选 GitHub Skill 首次下载仍需联网。npm 配置要求目标 CLI 可以找到 `npx`，由 CLI 在加载服务时启动，AIUsage 不替用户下载或运行 npm 工具。

## 验证记录（2026-11-29，macOS / arm64）

- 完整构建：`xcodebuild -project AIUsage.xcodeproj -scheme AIUsage -configuration Debug -derivedDataPath .derived-data CODE_SIGNING_ALLOWED=NO build` 成功。未发布或覆盖 /Applications 中的应用。
- SwiftPM：先用 `swift build --package-path QuotaBackend --build-system native --product QuotaServer` 编译 helper，再将该可执行文件的绝对路径传给 `AIUSAGE_TEST_CLAUDE_HELPER`，运行 `swift test --package-path QuotaBackend --build-system native`。共 **516 项，0 失败**，其中工具库 12 项。单独复测：`swift test --package-path QuotaBackend --build-system native --filter AgentToolsTests`。
- 安装验收覆盖三种目标的 MCP 和 Skill、独立实例重载收据、共享技能目录、安装冲突、文件变化、符号链接、损坏的配置、代理接管、OpenCode 叠加层、旧/新 schema、权限与原有注释、网络包篡改或越界。实测时修正了 macOS 枚举临时目录时 /var 和 /private/var 导致的收据误判。
- 真实来源取样：MCP Registry 搜索 `context7` 返回 3 项；skills.sh 搜索 `doc-coauthoring` 返回 38 项。下载 Anthropic Skill `doc-coauthoring`（`anthropics/skills@e4bb5d960d87126ff3b3a8af1a104b7db67560ba`），校验后在隔离的 Claude 目录完成安装、回读和卸载。目录数量仅记录当次结果。
- 原生 CLI 读回：隔离配置分别经 `codex mcp get aiusage-fixture --json`、`claude mcp get aiusage-fixture`、`opencode debug config` 读到相同的测试 endpoint。验的是配置能被 CLI 消费；未运行第三方包，未验证远端服务的认证及调用。
- 界面：使用真实 SwiftUI 页面、虚构用户目录离屏渲染中文浅色（840 × 600 pt）及英文深色（700 × 600 pt），核对结果列表、选中项、目录路径及三个安装按钮。见[中文预览](images/Agent_tool_library_zh.png)、[英文预览](images/Agent_tool_library_en.png)。

## 原生界面迭代与验收

- 工具库采用自适应 Bento 布局，沿用 AIUsage 页面/卡片色阶和系统字体。MCP 与 Skill 用 SwiftUI Canvas 绘制不同图形。胶囊筛选、选中项来源、安装路径和状态徽章均与当前数据联动。
- 概览环按客户端计数：至少有一个可见 MCP 或 Skill 即计入；即使有多个工具，同一 CLI 也只占一段。暂无已知配置且清单读取失败时用虚线和下限表示；它不测量 MCP 的在线状态。
- 下载准备、在线搜索和写入反馈共用底部浮层。成功提示 6 秒后收起；错误保留并可查看完整文本。VoiceOver 开启时不自动关闭，减少动态效果时不使用滑动转场。macOS 26 使用系统玻璃材质，旧系统使用 Material，减少透明度时使用实色。确认仍使用原生 sheet。
- 本轮验证：macOS arm64 Debug 构建成功；AgentToolsTests 12 项全部通过。用真实 SwiftUI 页面离屏渲染中文浅色 840 × 600、英文深色 700 × 600、窄窗 535 × 600 pt。对测试窗口发送鼠标事件切换 Skill 胶囊、打开并确认 OpenCode 安装；读回收据后覆盖环由 2/3 变为 3/3。打开卸载确认窗并用默认键确认后，OpenCode 收据移除，已有 Claude 外部条目仍在。均使用临时用户目录，没有连接或运行 MCP 服务。见[操作反馈截图](images/Agent_tool_library_activity_zh.png)。

## 已有安装纳入管理

在「工具库 → 已安装」选中一个本机 MCP 或 Skill，点「纳入管理…」，确认实际客户端与路径；「发现」中对应的安装位置也提供同一入口。登记时不下载、执行或重写第三方配置，也不假定同名目录条目就是原来的来源。MCP 预览显示现有主机名或可执行文件名，不回显请求头、环境变量或命令参数。

- MCP：先在内存中试算能否单独移除目标，确认后仅创建收据。Claude JSON、OpenCode JSONC 和 Codex 原有 TOML 块均可登记；拒绝重复键、无法单独拆分的混合 TOML 内联表及冲突的配置层。OpenCode 的附加/内联层继续由其原来源管理。
- Skill：支持现有全局目录、Codex 旧目录和顶层软链接。共享位置只登记一次，确认页列出使用该位置的 CLI；卸载普通目录会归档原目录，卸载软链接只归档链接本身。预览后内容或链接指向发生变化，操作会停止。
- 验证：Debug 应用构建成功；全套 SwiftPM 523 项通过（工具库 19 项）。在临时 HOME 的原生窗口点击 Claude Code 的「纳入管理」，确认后核对配置逐字节不变，再从同一行卸载，Codex 的同名条目仍在。[中文界面](images/Agent_tool_library_zh.png) · [纳管后的反馈](images/Agent_tool_library_activity_zh.png)。
