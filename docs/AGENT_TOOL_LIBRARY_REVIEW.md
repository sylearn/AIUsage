# Agent 工具库审查记录

审查分支 `review/agent-tool-library`，基于 `codex/agent-tool-library`（`ec5b0c8`）。基线：Debug 构建成功，AgentToolsTests 19 项通过。

## 方法

- 通读设计、实现清单、验证记录与相对 main 的全部改动（26 个文件，+2611 行）。
- **真实数据只读取样**：用 `ToolLibrary(home: 真实 HOME).inventory()` 统计形态，不打印名称，也不写入。结果：清单 46 条，实际只有 26 个物理位置，其中 20 个被不止一个 CLI 读取。OpenCode 自己没有 MCP 或 Skill，却因为会读 Claude 和 Codex 的共享目录，被覆盖环计为"已配置"。
- **原生窗口测试壳**：Debug 版 App 启动时会迁移真实的 `~/.codex` 会话、恢复 OpenCode 进程；`homeDirectoryForCurrentUser` 也不认 `HOME` 环境变量，所以首轮用测试壳，没有用真实目录跑完整 App。合并后的完整 App 隔离走查见文末。测试壳直接编译生产源码 `AgentToolLibraryView.swift`、`AgentToolLibraryDesign.swift`、`AgentToolSheets.swift`、`AppSurfaceTokens.swift`、`ProviderIconView.swift`，链接本地 AgentTools，在 NSWindow 中运行，HOME 指向夹具目录。
  - 夹具模拟一位首次使用者：Claude Code 有 2 个用户级 MCP（其中一个带 Authorization 请求头）、1 个项目级 MCP、2 个 Skill；Codex 有 1 个 MCP 和 1 个位于 `~/.agents/skills` 的共享 Skill；没有装 OpenCode。
  - 操作走页面自身的无障碍树（与 VoiceOver 同一层）以及进程内键鼠事件；截图来自窗口自身渲染。
- 对照项目：
  - [skills-manager](https://github.com/xingkongliang/skills-manager)：每张 Skill 卡片显示已启用的 agent 徽章，可以 adopt 外部已装的 Skill，应用变更前先做 Git 快照。
  - [CC Switch](https://github.com/farion1231/cc-switch)：MCP 按工具单独开关，可以导入已有配置，首次改写前备份原配置，卸载 Skill 前留副本。
  - [MCPHub](https://github.com/samanhappy/mcphub)：服务端网关，以分组或端点路由，不编辑客户端配置。
  - 可借鉴：每个工具显示"哪些客户端在用"；写入或删除前留可取回的副本；导入已有配置。不照搬：中心仓库加软链接分发（会在用户目录里制造新的共享关系），以及常驻网关（违背"不增加后台服务"的边界）。

## 问题清单（按影响排序）

### 一、数据安全

**1. 卸载 MCP 不留任何副本。**
- 卸载 Skill 时会把目录移入 `Removed/`。卸载 MCP 却直接删掉整段定义，包括用户手写的请求头、环境变量和参数。纳管后再卸载，这些内容无法找回。
- 复现：夹具 `~/.claude.json` 的 `github` 条目带 `Authorization`，依次点「纳入管理…」→ 确认 →「卸载…」→ 确认。之后该条目消失，`~/.config/aiusage/tool-library` 下没有任何副本。
- 验收：卸载前把被移除条目的原始定义写入 `Removed/<操作 ID>/`，目录权限 0700，文件权限 0600，写入成功才改配置。结果浮层可以在访达中显示副本。回归测试核对副本内容与原条目一致。

**2. 共享目录和软链接目录：受影响的 CLI 按路径字符串判断，会漏报，也会制造重名。**
- a. OpenCode 已在 `~/.config/opencode/skills/x` 装了 x，再把 x 装到 Codex（`~/.agents/skills`）。预检通过，OpenCode 从此能看到两个 x。
- b. 用户把 `~/.claude/skills` 软链接到 `~/.agents/skills`（多 CLI 共用 Skill 的常见做法）：
  - 从 Codex 卸载时，确认页只列出 Codex 和 OpenCode，Claude 也会失去它，却没被提到。
  - Claude 一侧显示为另一份"未托管"的同名项，点纳入管理只会得到「名称、路径无效」。
- c. 安装 Skill 的确认页从不说明还有哪些 CLI 会加载它。设计文档要求"显示共享目录的影响"，界面只有一句静态提示。
- 验收：按目录实体（设备号加 inode）判断谁会读取某个位置，同一目录只登记一次。
  - 安装前检查所有读取方的全部发现目录，有同名就拒绝，并说明是谁、在哪里。
  - 安装和卸载确认页都列出全部受影响的 CLI。
  - 以上用回归测试覆盖。

**3. 软链接配置文件被判为"非法"，整个客户端的 MCP 从清单消失。**
- 用 dotfiles 管理 `~/.codex/config.toml`、`~/.claude.json` 的用户，只能看到「名称、路径无效，或文件类型不受支持」，看不到任何已有 MCP。
- 验收：清单可以穿过软链接读取，条目照常列出并标为只读，注明"指向 X 的软链接，AIUsage 不改写"。安装、纳管、卸载都在打开预览前就给出这个原因。

**4. 预览后要求整个配置文件逐字节不变，Claude Code 一改无关字段就作废。**
- `~/.claude.json` 由 Claude Code 自己频繁改写（启动计数、项目统计等），本次会话中就被改写过。用户在预览和确认之间开一个 Claude 会话，确认时就会得到「目标已变化」。
- 验收：
  - 确认时重新读取。只要目标条目与预览时一致（安装时仍不存在；卸载或纳管时指纹相同），就在最新内容上重做同一编辑，保留其他程序刚写入的内容。
  - 目标条目本身被改动时仍然拒绝。
  - 回归测试覆盖两种情况。

### 二、状态真实性与职责边界

**5. 界面自行推断状态和可执行操作。**
- 涉及的逻辑：
  - 「可卸载」由视图比较来源字符串得出；
  - 现有安装靠 `.first { $0.name == … }` 按名字配对；
  - 共享目录说明是写死的一句话；
  - 覆盖环由视图对原始条目计数。
- 后果：规则与 AgentTools 的实际判断不一致时，界面会给出做不到的按钮，比如第 2 条里的"纳入管理"。
- 验收：
  - AgentTools 为每个物理位置给出读取方、托管方、状态、配置摘要，以及下一步操作或不可操作的原因；为目录中的工具给出每个 CLI 的目标、现有安装、共享读取方和可执行操作。
  - 视图里不再有状态推断。用单元测试覆盖这些规则。

**6. 覆盖环把"读得到共享目录"算作"已配置"，条目数按客户端重复计算。**
- 夹具里没有装 OpenCode，覆盖环仍是 3/3，"9 条工具记录"实际是 6 个工具；真实数据是 46 条对 26 个。
- 验收：
  - 总数按物理位置计；每个客户端分别显示自有数和共享数；未检测到的客户端注明。
  - 点某个客户端，可直接筛出它在用的工具。

**7. Claude Code 项目级 MCP 完全不可见。**
- `claude mcp add` 默认写入 `~/.claude.json` 的 `projects[路径].mcpServers`，首次使用者的工具常常在这里。
- 验收：只读列出这些条目，标明项目路径，并说明本版只管理用户级配置。不改写，不纳管。

**8. 客户端规则分散在 3 个文件约 8 处 `switch`，新增一个 CLI 要逐处补。**
- 验收：发现目录、配置位置、作用域变量、默认安装目录、检测依据收拢到一个按客户端定义的布局里，读取方判断全部从这里取。

### 三、原生交互与视觉

**9. 页头控件与 App 其他页不一致。**
- 「发现/已安装」是系统分段控件，「添加」是带蓝色箭头的系统菜单，刷新是无边框图标。搜索框是胶囊形，其他页面用 8pt 圆角。
- 会话和用量统计页使用 App 自己的分段行、图标按钮和搜索框，也支持 ⌘F。工具库没有 ⌘F 和 ⌘R。
- 验收：与会话页同一套页头语汇：标题、图标按钮、分段行、8pt 搜索框，分段带数量。⌘F 聚焦搜索，Esc 清空，⌘R 刷新。

**10. 「已安装」按"客户端 × 条目"重复列出。**
- `code-review` 和 `pdf-tools` 各出现两行，看不出它们是同一个目录。
- 列表行没有状态，要逐个点开；检查器里也看不到 MCP 连的是什么。
- 验收：
  - 每个物理位置一行，副标题写位置和使用者，行尾显示托管状态。
  - 检查器分「位置、使用者、管理、配置」四项，给出唯一的下一步操作，并说明它影响谁。
  - 配置摘要只显示传输方式、主机名或可执行文件名，以及参数、环境变量、请求头的个数，不显示值。

**11. 首屏约 40% 被身份卡和覆盖环占据。**
- 在「已安装」里，身份卡只显示名字和客户端名；未检测到的 OpenCode 也照样给出「安装…」。
- 验收：
  - 身份卡缩成紧凑的标题块，放进详情栏。
  - 覆盖环换成可点击的客户端分布。
  - 未检测到的客户端注明「未检测到」，按钮降为次要样式。

**12. 安装确认页的信息不全。**
- 看不到将写入的配置原文；目标路径在尾部被截断（`.claude.json` 看不到）；也不说明共享影响。
- 验收：显示将写入的条目原文（JSON 或 TOML），路径缩写为 `~` 并从中间截断，列出全部受影响的 CLI。

**13. 在线结果缺少判断依据。**
- 不能直接安装的注册表条目，和可安装的看起来完全一样。skills.sh 返回的安装量（如 118 万对 2390）没有使用，fork 版排在官方版前面也无从分辨。两个来源串行请求。
- 验收：
  - 行尾显示「需手动配置」或安装量。
  - 两个来源并行请求，单个来源出错不影响另一个的结果。

**14. VoiceOver 与键盘。**
- 三个「安装…」读出来完全一样，不说装到哪里。
- 装饰图标被读成「用点线三角形路径连接的三个点」，客户端图标是无标签图片，搜索框没有标签。
- 列表行不读状态。选中行里的类型图标在蓝底上几乎看不见。
- 验收：
  - 按钮读作「安装到 Claude Code…」这类完整说法，装饰图隐藏。
  - 列表行合并读出「名称，类型，位置，状态」。
  - 选中行图标随选中态反白。
  - 以测试壳无障碍树逐项核对。

## 处理记录

验证基线：完整 SwiftPM 套件 **534 项，0 失败**（原 523 项，加新增 11 项：`ToolReviewRegressionTests` 9 项、`ToolBatchAdoptionTests` 2 项），Debug 应用构建成功，工具库文件无新警告。界面复验都在原生窗口测试壳中完成，夹具相同；改前一列用 `ec5b0c8` 的原始源码编译。

| # | 处理 | 复验 |
|---|---|---|
| 1 | 卸载 MCP 前，把原定义写入 `Removed/<操作 ID>/<名称>.mcp.json`（目录 0700，文件 0600），写入成功才改配置。Codex 另存被移除的 TOML 原文。确认窗显示备份位置，完成浮层提供「显示备份」 | `testRemovingMCPArchivesOriginalDefinitionPrivately`；测试壳卸载 `github` 后，备份为 `-rw-------`，Authorization 请求头保留 |
| 2 | 读取方按设备号与 inode 判断，写入落在实体目录。安装前检查所有读取方的全部发现目录，有同名就拒绝并说明。安装、卸载、纳管的确认页都列出全部受影响的 CLI | `testSkillInstallRefusesNameAlreadyLoadedByAnotherReader`、`testLinkedSkillRootIsOneLocationForEveryReader`；Skill 确认页写明「Codex 和 OpenCode 都会加载它」 |
| 3 | 清单穿过软链接读取，条目标为只读并写明链接目标。写入路径上任何一级软链接都会在打开预览前给出具体原因 | `testLinkedConfigurationIsListedReadOnly`、更新后的 `testMissingChildUnderLinkedDirectoryAndRelativeOverridesDoNotWrite` |
| 4 | 提交时只核对目标条目的指纹，并在最新内容上重做同一编辑；目标条目在预览后出现或被改动则拒绝 | `testStalePreviewRebasesUnrelatedEditsButRejectsTargetChanges`、`testAdoptionAndRemovalSurviveUnrelatedRewrites` |
| 5 | 新增 `ToolInstall.readers/owner/scope/summary/blocker/nextAction`、`ToolInventory.locations/usage(of:)/detected` 与 `ToolLibrary.targets(for:in:)`。视图删去来源比较、按名字配对和写死的共享提示 | `testTargetsCarryRulesTheViewUsedToGuess` |
| 6 | 移除覆盖环，改为按客户端的分布与筛选（自有、共享分开计数，未检测到的客户端淡化）。真实数据只读核对：46 条归并为 26 个位置，读取耗时 32 ms | `testInventoryCountsSharedSkillsOnce` |
| 7 | 只读列出 `projects[*].mcpServers`，标「项目级」，并给出 `claude mcp remove … -s local` 提示 | `testClaudeProjectServersAreVisibleButReadOnly`（同时断言清单不携带任何配置值） |
| 8 | 发现目录、配置位置、作用域变量、默认安装目录、检测依据收拢到 `ClientLayout`。三种配置格式的读写仍在 `MCPDocument` 中按客户端分支，新增 CLI 时还需补一个格式分支 | 现有 MCP 与 Skill 往返测试全部通过 |
| 9 | 页头改用会话页语汇（`SessionSegmentRow`、`SessionIconButtonStyle`、`ProviderActionLabel`、8pt 搜索框），支持 ⌘F、Esc、⌘R | 测试壳：⌘F 后输入进入搜索框，Esc 清空，Tab 在搜索框与列表间切换，方向键切换选中项并同步身份卡。对照图 1、2 |
| 10 | 「已安装」每个物理位置一行，副标题先写使用者再写位置，行尾为状态胶囊。详情分「位置、使用者、管理、配置 / 说明」，底部只给一个下一步操作和一句影响说明 | 对照图 2、3 |
| 11 | 身份卡缩为约 96pt 的紧凑标题块；未检测到的客户端标「未检测到」，安装按钮降为次要样式；窄窗改为上下排列 | 对照图 1、4 |
| 12 | 安装确认显示将写入的条目原文（JSON 或 TOML），路径缩写为 `~` 并从中间截断 | 对照图 5、6 留在本地，未入库：改前版本的确认窗显示未缩写的临时目录绝对路径 |
| 13 | 在线行尾显示「需手动配置」或安装量；两个来源并行请求，单个来源失败不影响另一个 | `testParallelSearchKeepsOrderAndIsolatesFailures`；[在线结果](images/agent-tool-library-review/9-online-results.png) |
| 14 | 列表行合并读作「名称，类型，使用者 · 位置，状态」；按钮读作「安装到 Claude Code…」「从 Codex 卸载…」；装饰图标隐藏；搜索框有标签；选中行的图标和胶囊随选中态反白 | 测试壳无障碍树逐项核对（改前列表行先读「合上的书上的文字，实心」，再读名称和客户端，没有状态） |
| 新增 | **一键纳管**：首次使用且尚未托管任何工具时只询问一次，「已安装」顶部常驻入口 | `testAdoptAllRegistersEveryUnmanagedLocationWithoutChangingFiles`（夹具文件前后逐字节一致）、`testAdoptAllSkipsOnlyTheEntryThatChangedAfterPreview`；[首次询问](images/agent-tool-library-review/8-first-run-adopt-all.png) |

两条路径的实际走查：

- **路径一，搜索 → 预览 → 安装。**
  - 在线搜索 `context7`，返回 42 项。
  - 选中注册表里的 `io.github.upstash/context7`，装到 Claude Code。确认页显示将写入的 stdio 条目，确认后以 `HOME=夹具 claude mcp get context7` 读回，作用域为 User config。读回由 Claude CLI 完成，它在检查连接时会通过 npx 拉起该包。
  - 精选 Skill `doc-coauthoring` 按 commit `e4bb5d9` 下载并校验，装到 Codex；完成提示「OpenCode 也会加载」。
- **路径二，首次使用者纳管 → 卸载。**
  - 首次打开即询问是否纳管 6 项（项目级 `postgres` 保持只读），确认后夹具文件哈希不变。
  - 选中 `github` 查看配置摘要「HTTP · api.githubcopilot.com · 1 个请求头（值已隐藏）」，卸载后从浮层打开备份。

对照截图（左为改前，右为改后）：

- [发现](images/agent-tool-library-review/1-discover.png)
- [已安装](images/agent-tool-library-review/2-installed.png)
- [深色](images/agent-tool-library-review/3-installed-dark.png)
- [窄窗英文](images/agent-tool-library-review/4-narrow-en.png)
- [卸载之后](images/agent-tool-library-review/7-removed.png)

## 合并后复验（0.17.0）

| 原遗留项 | 处理与验收 |
|---|---|
| 配置写入与其他程序冲突 | 新建使用独占改名；替换已有配置使用原子交换，核对换下的内容，遇到变化尝试换回并提示重新预览。回归在交换前注入另一进程的写入，核对对方的内容保留，失败的卸载不进入历史。 |
| 访达启动与终端使用不同的配置位置 | 首次使用时从登录 shell 补读工具库支持的路径变量；4 秒没有结果就回退到进程环境。夹具验证自定义 Codex 路径和变量筛选。 |
| 卸载后取回工具 | 完成提示提供「撤销」，页头的「最近卸载」可逐项预览、恢复并重新纳管。回归覆盖三种 MCP 格式、Skill 目录、相对软链接及目标重名。 |
| 扩展客户端 | 每个客户端在 `ClientLayout` 选择配置格式；兼容现有格式的客户端可复用 `MCPFormat`，无需改读写算法。当前产品支持 Codex、Claude Code、OpenCode。 |
| 中英文本地化 | 只同步工具库和导航相关静态资源；每种语言 115 个当前键，两个资源均通过 `plutil -lint`。 |

- 完整合并后的 SwiftPM 套件 **540 项，0 失败**，其中工具库 **36 项**。Claude 代理、Science 认证代理、CLIProxy 更新器三项发布回归均通过。
- 用单独签名的 Debug 副本运行完整 App，启用 macOS App Sandbox 和独立应用标识，在独立容器内写入一条合成的 Claude Code HTTP MCP 配置。从首次启动进入侧边栏工具库，界面识别该项并显示夹具路径；实际点击全部纳管、卸载、最近卸载、预览并恢复。已托管数为 1 → 0 → 1，恢复后的 MCP 定义与夹具一致，卸载历史中未留下已恢复的记录。此走查不执行 MCP 服务。
- Debug、Release 和本地打包通过；主 App 与内嵌 QuotaServer 都包含 arm64、x86_64。线上发行包的签名与更新订阅由发布工作流验证。

## 仍有的边界

- 与第三方 CLI 没有跨进程锁。测试覆盖一次竞争写入；连续多个写入者、进程在交换后崩溃、卷不支持交换或回换失败，不具备跨进程事务保证。
- shell 初始化失败或超时会使用进程已有的路径；不会推测未读到的自定义目录。与现有格式不兼容的新客户端仍需实现相应适配。
