<h1 align="center">AIUsage</h1>

<p align="center">
  <strong>在 Mac 菜单栏管理 Codex、Claude Code 和 OpenCode。</strong><br>
  查看剩余额度和输出速度，切换账号与模型，继续上次的会话。
</p>

<p align="center">
  <a href="https://github.com/sylearn/AIUsage/releases/latest"><strong>下载 Mac 版</strong></a> · <a href="#界面预览">操作演示</a> · <a href="#功能">演示图集</a> · <a href="#安装">快速开始</a> · <a href="README.md">English</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: light)" srcset="docs/images/dashboard-overview-light.png">
    <img src="docs/images/dashboard-overview.png" alt="AIUsage 主窗口的三张用量热力图和低额度提醒，右侧菜单栏显示账号、输出速度、费用和最近会话" width="100%">
  </picture>
  <br>
  <sub>截图与操作演示均使用示例数据。高清原图：<a href="docs/images/dashboard-overview.png">深色</a> · <a href="docs/images/dashboard-overview-light.png">浅色</a> · <a href="docs/images/menu_bar.png">菜单栏</a></sub>
</p>

<p align="center">
  <a href="https://github.com/sylearn/AIUsage/releases"><img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111827?style=flat&logo=apple&logoColor=white"></a>
  <img alt="SwiftUI" src="https://img.shields.io/badge/SwiftUI-Native-444952?style=flat&logo=swift&logoColor=white">
  <a href="https://github.com/sylearn/AIUsage/releases/latest"><img alt="版本" src="https://img.shields.io/github/v/release/sylearn/AIUsage?style=flat&color=1476e5&label=release"></a>
  <a href="LICENSE"><img alt="许可证" src="https://img.shields.io/badge/license-Apache%202.0-444952?style=flat"></a>
  <a href="https://github.com/sylearn/AIUsage/stargazers"><img alt="Stars" src="https://img.shields.io/github/stars/sylearn/AIUsage?style=flat&color=444952"></a>
  <a href="https://github.com/sylearn/AIUsage/releases"><img alt="下载量" src="https://img.shields.io/github/downloads/sylearn/AIUsage/total?style=flat&color=444952&label=downloads"></a>
</p>

<h3 align="center">❤️ 赞助商</h3>

<p align="center"><sub>感谢以下合作伙伴对 AIUsage 的支持。</sub></p>

<details open>
<summary><strong>查看赞助商</strong></summary>
<br>

<table>
  <tr>
    <td width="132" align="center">
      <a href="https://api-models.com/sign-up?aff=mfLW"><img src="docs/images/api-models-logo-light.png" alt="API Models" width="88"></a><br>
      <strong>API Models</strong>
    </td>
    <td>
      <strong>100+ 模型，一套 API，最高节省 98%。</strong><br>
      接入 OpenAI、Anthropic、Gemini、Grok、DeepSeek、GLM、Kimi、Qwen 等主流模型。<br>
      受邀用户充值即可获得 <strong>5% 推荐奖励</strong>，收益可转为 API 余额或提取 USDT。<br>
      <a href="https://api-models.com/sign-up?aff=mfLW"><strong>用 API Models 降低模型成本 →</strong></a>
    </td>
  </tr>
  <tr>
    <td width="132" align="center">
      <a href="https://api-aimodels.com/register?channel=c_tinvzu4g"><img src="https://r2.sucloud.vip/sucloud_web_logo.png" alt="Sucloud" width="72"></a><br>
      <strong>Sucloud</strong>
    </td>
    <td>
      <strong>覆盖文本、图像、视频与音乐的 400+ 模型平台。</strong><br>
      多渠道模型聚合、价格透明，覆盖 Claude 官方渠道、AWSB、CCMax、Kiro、Seedance、Kling、Veo、HappyHorse 等。<br>
      <a href="https://api-aimodels.com/register?channel=c_tinvzu4g"><strong>访问 Sucloud →</strong></a>
    </td>
  </tr>
</table>
</details>

## 功能

<p align="center">
  <a href="#界面预览">菜单栏</a> · <a href="#订阅账号">账号</a> · <a href="#用量与费用">用量</a> · <a href="#工具库">Skill &amp; MCP</a> · <a href="#cpa-网关">CPA</a> · <a href="#代理">代理</a> · <a href="#会话中心">会话</a> · <a href="#调用分析">分析</a>
</p>

AIUsage 是用 SwiftUI 开发的原生 Mac 应用。账号凭证保存在 macOS 钥匙串里，会话浏览和调用分析都在本机完成。

<details>
<summary>查看全部素材：15 段操作演示与 20 张高清图片</summary>

| 功能 | 操作演示 · GIF | 高清原图 |
| --- | --- | --- |
| 菜单栏 | [切换三款 CLI 的节点](docs/images/menu-switch.gif) | [PNG](docs/images/menu_bar.png) |
| 订阅账号 | [查找 Copilot 账号](docs/images/accounts.gif) | [PNG](docs/images/provider-monitoring.png) |
| Skill | [安装到共享目录](docs/images/skill-install.gif) | [PNG](docs/images/tool-library-installed-zh.png) |
| MCP | [给 Claude Code 添加服务](docs/images/mcp-install.gif) | [PNG](docs/images/tool-library-discover-zh.png) |
| CPA 网关 | [查找模型 ID](docs/images/cpa-models.gif) | [PNG](docs/images/CPA.png) |
| CPA 路由实况 | [按渠道查看请求](docs/images/cpa-routing.gif) | [PNG](docs/images/cpa-traffic.png) |
| API 提供商 | [分发到四个客户端](docs/images/provider-link.gif) | [PNG](docs/images/api-providers.png) |
| Codex | [切换订阅与 API](docs/images/codex-switch.gif) | [PNG](docs/images/Codex-Proxy-stats.png) |
| OpenCode | [同时启用多个节点](docs/images/opencode-nodes.gif) | [PNG](docs/images/Opencode-Proxy-stats.png) |
| Claude Code | [调整思考强度](docs/images/claude-code.gif) | [PNG](docs/images/Claude-Code.png) |
| Claude Desktop | [开启 1M 标记](docs/images/desktop-models.gif) | [PNG](docs/images/Claude-Desktop.png) |
| Claude Science | [启动本地工作区](docs/images/science-workspace.gif) | [PNG](docs/images/Claude-Science.png) |
| 全局代理 | [固定端口切换上游](docs/images/global-switch.gif) | [PNG](docs/images/global-proxy.png) |
| 会话中心 | [搜索会话](docs/images/session-search.gif) | [PNG](docs/images/sessions.png) |
| 调用分析 | [查看工具排行](docs/images/call-rankings.gif) | [PNG](docs/images/Call_analytics.png) |

更多原图：[深色主图](docs/images/dashboard-overview.png) · [浅色主图](docs/images/dashboard-overview-light.png) · [多账号海报](docs/images/account-collection.png) · [用量统计](docs/images/proxy-stats.png) · [Claude 节点库](docs/images/claude-nodes.png)

</details>

## 界面预览

**一个菜单栏，三款 CLI。** 点开当前账号或节点名称，为 Codex 选择订阅账号或 API 节点，给 OpenCode 再启用一个节点，或把 Claude Code 切到 DeepSeek。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/dashboard-overview.png">
  <img src="docs/images/menu-switch.gif" alt="Codex 从 Studio Pro 切到 OpenAI，OpenCode 启用 Kimi，Claude Code 从 Anthropic 切到 DeepSeek。" width="100%">
</picture>

## 订阅账号

按应用或账号名搜索，并排比较剩余额度和重置时间。常用账号可以固定到菜单栏，额度不足时，仪表盘会提醒你。

![24 个示例账号中选取的 12 张卡片，涵盖 Codex、Claude、Copilot、Grok Build（原 Cursor）、Antigravity、Kiro、Warp、Kimi、MiniMax、Droid 和 Gemini CLI。](docs/images/account-collection.png)

<details>
<summary>演示：从 24 个账号里找出三个 Copilot 账号</summary>

这组示例涵盖 Codex、Claude、Copilot、Grok Build（原 Cursor）、Antigravity、Kiro、Warp、Kimi Code、MiniMax Token Plan、Droid 和 Gemini CLI（Code Assist Standard / Enterprise）。同一服务的多个账号可以分别刷新。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/provider-monitoring.png">
  <img src="docs/images/accounts.gif" alt="搜索 Copilot，对比 Engineering、Research 和 Studio 的额度，再清除搜索。" width="100%">
</picture>

<sub><a href="docs/images/provider-monitoring.png">订阅账号高清原图</a></sub>

</details>

## 用量与费用

从三张热力图看一年的使用节奏，再按来源和模型拆开看。切换「费用」和「Token」，就能分清哪个模型用得最多、哪个模型花费最高。

![三款工具在 364 天内共使用约 114 亿示例 Token，下方按模型拆分费用、占比和近 30 天趋势。](docs/images/proxy-stats.png)

查看 [Token、缓存与费用的统计口径](docs/USAGE_AND_BILLING.md)。OpenCode 用量来自本机会话账本，按 [models.dev](https://models.dev) 的价格估算。

## 工具库

在「发现」中搜索 [skills.sh](https://skills.sh) 和 [MCP Registry](https://registry.modelcontextprotocol.io)，或添加自定义 MCP 服务、导入本地 Skill。

**安装一次，两个客户端都能用。** 选择 Frontend Design，点 Codex 旁的「安装」。预览会列出文件、目标路径，以及同样能读取该目录的 OpenCode。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/tool-library-installed-zh.png">
  <img src="docs/images/skill-install.gif" alt="选中 Frontend Design，预览 SKILL.md 和共享目录，确认后 Codex、OpenCode 均显示已托管。" width="100%">
</picture>

**给 Claude Code 添加 Context7。** 筛选 MCP，选择客户端，核对即将写入的配置。确认安装后，新建会话即可使用。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/tool-library-discover-zh.png">
  <img src="docs/images/mcp-install.gif" alt="给 Claude Code 安装 Context7，确认路径与配置，并查看已托管标记。" width="100%">
</picture>

<sub><a href="docs/images/tool-library-discover-zh.png">发现</a> · <a href="docs/images/tool-library-installed-zh.png">已安装</a></sub>

<details>
<summary>已有工具如何纳管？卸载后如何恢复？</summary>

- **管理以前装好的工具。** 在「已安装」中逐项或批量纳入管理。登记时不修改原文件；如果多个客户端共用一个 Skill 目录，详情里能看到卸载会影响谁。
- **恢复卸载的工具。** 卸载后可以立即「撤销」，也可以稍后从「最近卸载」把 MCP 定义或 Skill 恢复到原位置。如果已有同名项，恢复会停止，不会覆盖它。

[支持的路径和配置格式](docs/AGENT_TOOL_LIBRARY.md)

</details>

## CPA 网关

**把多个订阅接到同一个本地 API。** 在「CPA 网关」安装并启动 [CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI)，添加账号，再连接 Codex、OpenCode 或 Claude。其他客户端可以直接复制接口地址。

开启「路由实况」采集，从模型切到渠道，查看成功率、首个 Token 延迟和输出速度。选中渠道，再展开一条请求核对上游。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/cpa-traffic.png">
  <img src="docs/images/cpa-routing.gif" alt="从 CPA 概览进入路由实况，按渠道筛选 Studio，展开单次请求。" width="100%">
</picture>

<sub><a href="docs/images/CPA.png">网关概览</a> · <a href="docs/images/cpa-traffic.png">路由实况</a></sub>

<details>
<summary>演示：查找同一个模型在不同 API 下的模型 ID</summary>

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/CPA.png">
  <img src="docs/images/cpa-models.gif" alt="搜索 Claude Opus，在模型详情中查看各协议对应的 ID。" width="100%">
</picture>

</details>

<details>
<summary>账号池、应用接入与局域网设置</summary>

| 能力 | 说明 |
| --- | --- |
| **账号池** | 添加 OAuth 账号、安装官方插件或配置 API Key 上游。也可以从 AIUsage 复制 Codex 和 Antigravity 账号，或批量导入认证文件并自动去重 |
| **额度与流式测试** | 账号行显示已获取的剩余额度。点「… → 流式测试」可选模型发送「你好」，查看回复和首字耗时。账号与上游 Key 直接测试，客户端密钥通过本机 CPA 测试 |
| **连接五款应用** | 将 CPA 作为 Codex、OpenCode、Claude Code、Claude Desktop 和 Claude Science 的上游 |
| **原生客户端 API** | 在接入详情中完整查看并复制 OpenAI Responses / Chat、Anthropic Messages 与 Gemini 接口，并在支持路由列表中查看 legacy 与高级路径 |
| **统一模型目录** | 将已知 CPA 协议别名归并为一个逻辑模型，显示可识别厂商 Logo，并在模型详情中提供 OpenAI、Anthropic、Gemini 客户端各自需要的准确模型 ID |
| **独立更新** | 在 AIUsage 内安装、校验、试运行、提升或回滚官方 CPA 版本，同时保留运行数据与配置 |
| **访问范围** | 默认只允许本机访问。开启局域网访问后，管理接口仍只供本机使用，管理密钥单独保存 |

[CPA 网关架构与设置](docs/CLIPROXYAPI_INTEGRATION_DESIGN.md)

</details>

## 代理

<p align="center">
  <a href="#codex-代理">Codex</a> · <a href="#opencode-代理">OpenCode</a> · <a href="#deepseek-harness">DeepSeek Harness</a> · <a href="#claude-code-代理">Claude Code</a> · <a href="#claude-desktop-网关">Desktop</a> · <a href="#claude-science-代理">Science</a> · <a href="#全局代理">全局代理</a>
</p>

### 统一 API 提供商

**同一个上游，用在不同的工具里。** 在「API 提供商」保存地址、协议、密钥和模型，再点一下客户端图标即可分发。这里把 Codex 和 OpenCode 已在使用的 OpenAI 配置也分发给 Claude Code 和 DeepSeek Harness。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/api-providers.png">
  <img src="docs/images/provider-link.gif" alt="OpenAI 提供商已用于 Codex 和 OpenCode，再依次点亮 Claude Code 和 DeepSeek Harness 图标。" width="100%">
</picture>

<sub><a href="docs/images/api-providers.png">API 提供商</a> · <a href="docs/images/claude-nodes.png">Claude 节点库</a> · <a href="docs/images/global-proxy.png">全局代理</a></sub>

上游地址或模型变更后，关联节点会自动同步。在单个节点单独修改的字段会保留本地值。

<details>
<summary>分发目标、协议兼容性和本地覆盖</summary>

Codex 需要 Responses 接口。Claude、OpenCode 和 CPA 还可选用 Anthropic Messages 或 OpenAI Chat Completions。

| 能力 | 说明 |
|------|------|
| **配置一次、分发多处** | 选择 Codex、Claude、OpenCode、DeepSeek Harness 或 CPA 作为目标，也可以在列表上点击客户端图标直接分发。不可用的组合会标明原因 |
| **继承 + 局部覆盖** | 链接节点跟随主配置并随其变更同步；在某个节点改了共享字段即转为本地覆盖，不再跟随 |
| **更新与删除** | 重复分发不会创建重复节点。删除提供商时，可以一起删除关联节点，也可以只解除关联 |

</details>

### Codex 代理

在账号列表和 API 节点间切换。同一时间只有一个身份生效；切回订阅时，原有的配置依然保留。

<details>
<summary>演示：从 Pro 订阅切到 API 节点，再切回来</summary>

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/Codex-Proxy-stats.png">
  <img src="docs/images/codex-switch.gif" alt="从 Pro 订阅切到 API 节点，再切回来" width="100%">
</picture>

<sub><a href="docs/images/Codex-Proxy-stats.png">高清原图</a> · <a href="docs/images/api-providers.png">API 提供商</a></sub>

打开 **Codex → 新建节点**，填写支持 Responses 的上游并启用。也可以从「…」菜单导入 cc-switch 节点。

| 能力 | 说明 |
|------|------|
| **OpenAI 兼容上游** | 让 Codex CLI 走任意 `responses` 兼容端点 |
| **账号与节点** | 在同一处切换订阅账号（`~/.codex/auth.json`）与 API 节点（`config.toml`） |
| **保留原有配置** | 向 `~/.codex/config.toml` 注入受管理块、保留你的原有配置；通用配置片段 + 节点级 TOML 覆盖 |
| **cc-switch 一键同步** | 从本地 cc-switch 一键导入 Codex 供应商（上游 / 模型 / Key），保真保留 `model_reasoning_effort`、`mcp_servers` 等配置；确定性 ID 去重，重复同步不建重复节点（与 Claude 对称） |

</details>

### OpenCode 代理

同时启用多个节点，指定默认模型。每个节点单独统计请求、Token 和费用。

<details>
<summary>演示：保留 DeepSeek，临时启用 Kimi</summary>

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/Opencode-Proxy-stats.png">
  <img src="docs/images/opencode-nodes.gif" alt="保留 DeepSeek，临时启用 Kimi" width="100%">
</picture>

<sub><a href="docs/images/Opencode-Proxy-stats.png">高清原图</a> · <a href="docs/images/api-providers.png">API 提供商</a></sub>

打开 **OpenCode → 新建节点**，设置协议、模型和定价，再打开节点开关。用量统计需要 OpenCode 1.2 或更高版本。

| 能力 | 说明 |
|------|------|
| **多协议** | OpenAI 兼容（`@ai-sdk/openai-compatible`）、Anthropic（`@ai-sdk/anthropic`）、OpenAI Responses（`@ai-sdk/openai`）—— npm 包随节点协议自动选择 |
| **直连 / 代理两种模式** | 直连改写 `opencode.json` 直达上游；代理模式指向本地透传进程以记录请求级日志（用量/费用仍取自 `opencode.db`） |
| **节点级用量** | 每个节点写入独立的受管 `providerID`，本地会话账本据此把 Token 与按 models.dev 定价的费用归因到对应节点 |
| **模型库与定价** | 每节点维护模型列表 + 各模型独立定价（美元/人民币）；从模型库选默认模型，可在节点卡片直接切换 |
| **cc-switch 一键同步** | 从本地 cc-switch 一键导入 OpenCode 供应商（上游 / 模型 / Key / 定价），确定性 ID 去重，cc-switch 目录可配置 |

</details>

### DeepSeek Harness

在「代理 → DeepSeek Harness」选择 Web、Desktop 或本机已有的配置档，点「新建节点」。可手填地址、密钥和模型，也可从 API 提供商或运行中的 CPA 填入一份副本。支持 OpenAI Chat、OpenAI Responses、Anthropic Messages 和 Gemini API。打开节点开关或在节点上选择模型，即可设为新会话默认模型；关闭开关恢复 Harness 预设。已有会话继续使用原模型。

**用 DeepSeek 账号代替 API Key。** 点「登录…」打开 Harness，在那里点「登录」并在浏览器中授权。登录后，账号会作为一个来源出现，可以打开开关并选择模型，费用从 DeepSeek 账户余额扣。登录信息由 Harness 保存，发消息时也只有它自己能用；AIUsage 只用它查询余额，显示在账号这一行。

在「API 提供商」点击 Harness 图标，可以把提供商直接分发到已安装的 Web 和 Desktop 配置档。这类节点会随提供商更新。

配置写入 `$DSH_HOME/profiles/<配置档>/cordis.patch.yml`，密钥单独保存在 `$DSH_HOME/.credentials.yaml`。默认目录为 `~/.dsh`。只管理 AIUsage 创建的节点。手动填入的副本不会自动更新，来源变更后可重新填入。

### Claude Code 代理

在 **Claude → Code** 设置模型映射和默认思考强度。默认强度在下次启动时生效，当前会话保留自己的设置。

<details>
<summary>演示：将默认思考强度从自动调到 High、XHigh</summary>

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/Claude-Code.png">
  <img src="docs/images/claude-code.gif" alt="将默认思考强度从自动调到 High、XHigh" width="100%">
</picture>

<sub><a href="docs/images/Claude-Code.png">高清原图</a> · <a href="docs/images/claude-nodes.png">Claude 节点库</a></sub>

先在 **Claude → 节点** 新建或导入节点，再到 **Code** 选择上游并接入。智能路由支持热切换，完整节点目录模式需重启 Claude Code。

| 模式 | 说明 |
|------|------|
| **OpenAI 代理** | Claude API → OpenAI 格式转换，支持 DeepSeek、GPT、Azure、Ollama 等 |
| **Anthropic 透传** | 请求原样转发，记录输入/输出/缓存 Token，精确追踪费用 |

</details>

### Claude Desktop 网关

在 **Claude → Desktop** 复用已有节点，按模型开启 1M 上下文标记。模型能力设置由 Code 和 Desktop 共用。

<details>
<summary>演示：为支持长上下文的 Opus 开启 1M 标记</summary>

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/Claude-Desktop.png">
  <img src="docs/images/desktop-models.gif" alt="为支持长上下文的 Opus 开启 1M 标记" width="100%">
</picture>

<sub><a href="docs/images/Claude-Desktop.png">高清原图</a> · <a href="docs/images/claude-nodes.png">Claude 节点库</a></sub>

打开 **Claude → Desktop**，选择节点并接入。端口、恢复和排障步骤见 [Claude Desktop 使用指南](docs/CLAUDE_DESKTOP_USER_GUIDE.md)。

| 能力 | 说明 |
|------|------|
| **模型目录** | 使用 Desktop 支持的路由 ID，显示实际的上游模型名称 |
| **逐模型 1M 开关** | 只为用户明确开启的模型声明可选 1M 上下文版本 |
| **本机安全边界** | 独立客户端密钥与 localhost HTTPS 监听，Desktop profile 不保存真实上游凭证 |
| **恢复配置** | 保存接入前的配置，检测外部修改，断开时恢复原状态 |
| **验证连接** | 区分本地服务已就绪和已收到 Desktop 请求两种状态 |

</details>

### Claude Science 代理

从 Claude 节点库选择上游，在独立工作区中使用 [Claude Science](https://claude.com)。各工作区分别保存对话、技能和 MCP 连接器。

<details>
<summary>演示：选择 Science，确认工作区并启动</summary>

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/Claude-Science.png">
  <img src="docs/images/science-workspace.gif" alt="选择 Science，确认工作区并启动" width="100%">
</picture>

<sub><a href="docs/images/Claude-Science.png">高清原图</a> · <a href="docs/images/claude-nodes.png">Claude 节点库</a></sub>

打开 **Claude → Science**，确认工作区、上游和可用模型，再点「一键开始」。[集成说明](docs/CLAUDE_SCIENCE_INTEGRATION.md) · 仅供个人学习研究。

| 能力 | 说明 |
|------|------|
| **技能与 MCP** | 本地技能创建、导入、编辑及自定义 MCP 无需 Claude 登录；保留内置技能，预览保持独立 origin，大型 MCP App 资源分块转发 |
| **思考强度** | 默认与非默认模型均保留用户选择的 effort，兼容 Anthropic、OpenAI Chat Completions 和 Responses 请求路径 |
| **复用节点池** | 与 Claude Code 代理共享 Claude 家族节点；运行时热切换上游，Science 无感 |

</details>

### 全局代理

给 CLI 一个固定的本地入口。从菜单栏切换上游时，本地端口保持不变，费用仍然记在实际处理请求的节点上。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/global-proxy.png">
  <img src="docs/images/global-switch.gif" alt="从 OpenAI 切到 Team API，保留端口 14399" width="100%">
</picture>

<details>
<summary>端口、局域网和节点计费</summary>

在 Codex 面板中开启「全局代理」，再选择目标节点。

| 能力 | 说明 |
|------|------|
| **固定入口** | 每个客户端连接固定的本地端口，切换后新请求发往新的上游 |
| **局域网访问（可选）** | 可将全局代理绑定到 `0.0.0.0`，让局域网内其他设备通过本机 IP 访问（默认关闭） |
| **切换上游** | 在支持热切换的模式下，CLI 无需重启。Claude Code 使用完整节点目录时，切换后需重启 |
| **按节点归因** | 费用与用量记到真实的激活节点与模型上，而非笼统的全局桶；端口在三套轨道间自动仲裁避免冲突 |

<sub><a href="docs/images/global-proxy.png">高清原图</a> · <a href="docs/images/api-providers.png">API 提供商</a></sub>

</details>

## 会话中心

**接着上次的任务工作。** 按项目分组或按客户端筛选，搜索标题、目录、分支和提问。点开结果读原对话，再用常用终端回到原项目目录。最近四个会话也可以从菜单栏继续。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/sessions.png">
  <img src="docs/images/session-search.gif" alt="筛选 Codex，搜索「日历」，定位对话和「在 Ghostty 中继续」入口。" width="100%">
</picture>

<sub><a href="docs/images/sessions.png">会话中心高清原图</a></sub>

<details>
<summary>本地全文搜索、进行中标记与支持的终端</summary>

| 能力 | 说明 |
|------|------|
| **统一列表** | Claude Code、Codex、OpenCode、DeepSeek Harness 的会话按时间（置顶、今天、昨天、本周、更早）或项目分组；按标题、目录、分支、会话 ID 和提问内容搜索 |
| **全文搜索**（需开启） | 回复和工具调用（命令、文件路径、报错）也能搜到。结果里显示命中的那一句，点开直接跳到那里并高亮；中文不用分词也能搜。索引放在 `~/Library/Caches/AIUsage`，关闭即删除 |
| **进行中** | 正被 Claude Code 进程使用的会话标出「进行中」或「等待输入」；Codex、OpenCode、Harness 有一轮没结束的会话也会标出。对这类会话点继续会先确认，免得两个进程同时写同一份记录 |
| **阅读视图** | 提问与回复分开排版，工具调用折叠成一行摘要（几步、读改了几个文件），失败步骤橙色标出并给出原因；右侧大纲点击跳转 |
| **一键继续** | 回到原项目目录继续这段会话，支持系统终端、iTerm2、Ghostty、Warp、WezTerm、Kaku、kitty、Alacritty（只列出已安装的）；也可以复制恢复命令或导出 Markdown。Harness 没有直达某个会话的链接，会打开 Harness，再由你在侧边栏选择 |
| **菜单栏** | 最近 4 个会话，不打开主窗口也能继续 |

> Claude Code 默认只保留 30 天会话（`settings.json` 的 `cleanupPeriodDays` 可调）；Codex 只剩压缩记录的会话无法预览，但仍可继续。设计与后续规划见 [docs/SESSION_CENTER_DESIGN.md](docs/SESSION_CENTER_DESIGN.md)。

</details>

## 调用分析

按客户端和日期筛选，比较 MCP、Skill 和内置工具的调用次数。对照下方的零调用列表，看看哪些工具装了却没用过。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/Call_analytics.png">
  <img src="docs/images/call-rankings.gif" alt="从 MCP 服务切换到技能、内置工具排行，并检查零调用项目。" width="100%">
</picture>

<sub><a href="docs/images/Call_analytics.png">调用分析高清原图</a></sub>

分析只读取本机会话日志。Codex 没有独立的 Skill 调用事件，次数根据读取 `SKILL.md` 的记录估算。

## 安装

**macOS 14 或更高版本** · 支持 Apple Silicon 和 Intel Mac。

1. 从 [GitHub Releases](https://github.com/sylearn/AIUsage/releases/latest) 下载 `.dmg` 或 `.zip`，将 AIUsage 拖到「应用程序」。
2. 打开 **订阅账号 → 添加应用**，选择常用服务并连接账号。
3. 将常用账号固定到菜单栏，或打开[工具库](#工具库)添加第一个 Skill。

---

## 致谢

CPA 网关会按需运行官方 [`router-for-me/CLIProxyAPI`](https://github.com/router-for-me/CLIProxyAPI) 发布版，并可独立更新。CLIProxyAPI 仍是采用其自身许可证的独立上游项目，详情见[第三方声明](THIRD_PARTY_NOTICES.md)。

产品思路与实现参考包括 [`CodexBar`](https://github.com/steipete/CodexBar) 与 [`Quotio`](https://github.com/nguyenphutrong/quotio)。

## 友链

- [Linux.do 社区](https://linux.do)

## 许可证

[Apache License 2.0](LICENSE)

## Star 趋势

[![Stargazers over time](https://starchart.cc/sylearn/AIUsage.svg)](https://starchart.cc/sylearn/AIUsage)
