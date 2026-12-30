<p align="center"><img src="docs/images/app-icon.png" alt="" width="96"></p>

<h1 align="center">AIUsage</h1>

<p align="center">
  <strong>在 Mac 菜单栏里管好 Codex、Claude Code、OpenCode、DeepSeek Harness、Pi、OpenClaw 和 Hermes。</strong><br>
  看额度还剩多少，换账号和模型，接着上次的会话做，也清楚钱花在了哪里。
</p>

<p align="center">
  <a href="https://github.com/sylearn/AIUsage/releases/latest"><strong>下载 Mac 版</strong></a> · <a href="https://github.com/user-attachments/assets/a909b0d1-5d6b-4cf0-b4ff-555ae8036777"><strong>▶ 观看演示（54 秒）</strong></a> · <a href="#菜单栏">功能</a> · <a href="#安装">安装</a> · <a href="README.md">English</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-dark-zh.webp">
  <img src="docs/images/hero-light-zh.webp" alt="AIUsage 仪表盘：七个客户端的现状、额度恢复时间轴、需要处理的账号、本月用量和最近会话；右侧是展开的菜单栏面板。" width="100%">
</picture>

<p align="center">
  <a href="https://github.com/sylearn/AIUsage/releases/latest"><img alt="Release" src="https://img.shields.io/github/v/release/sylearn/AIUsage?style=flat&color=2F62BD&label=release"></a>
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-444952?style=flat&logo=apple&logoColor=white">
  <img alt="Apple silicon and Intel" src="https://img.shields.io/badge/Apple_silicon_%26_Intel-444952?style=flat">
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/badge/license-Apache%202.0-444952?style=flat"></a>
  <a href="https://github.com/sylearn/AIUsage/releases"><img alt="Downloads" src="https://img.shields.io/github/downloads/sylearn/AIUsage/total?style=flat&color=444952&label=downloads"></a>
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

## 菜单栏

每个账号还剩多少、什么时候恢复，一行看完。余量条上的小竖线表示剩余时间：条比竖线短，说明额度用得比时间快；够用是绿色；可能撑不到恢复，或剩得不多时，会变黄、变红。

正在用的账号撑不到恢复时，AIUsage 会推荐余量最多的那个。点一下就换，换错了可以撤销。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/menu-bar-still-zh.webp">
  <img src="docs/images/menu-bar-zh.webp" alt="把 Codex 从 Work 换到 Studio，在 OpenCode 里同时启用 DeepSeek 和 Kimi，再打开 Hermes。" width="100%">
</picture>

## 订阅账号

Codex、Claude、Copilot、Grok Build（原 Cursor）、Antigravity、Kiro、Warp、Kimi Code、MiniMax Token Plan、Droid 和 Gemini CLI（Code Assist 标准版或企业版）都在一个列表里。同一个服务可以加多个账号，拖动就能排序，常用的固定到菜单栏。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/accounts-dark-zh.webp">
  <img src="docs/images/accounts-light-zh.webp" alt="按服务分组的 24 个示例账号，选中 Work 后，右侧显示它的额度窗口、重置卡和积分余额。" width="100%">
</picture>

## 会话

各个客户端在本机的会话都在这里，还在运行的排在最前。在 Telegram 等聊天软件里和 OpenClaw、Hermes 的对话也一起列出。可以搜标题、项目和提问，开启全文搜索后也能搜回复和工具调用。打开后继续在正文里查找，再回到终端接着做。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/sessions-still-zh.webp">
  <img src="docs/images/sessions-zh.webp" alt="搜索「日历」，打开会话，在正文里查找「方向键」并跳到下一处。" width="100%">
</picture>

<details>
<summary>全文搜索、进行中的会话和支持的终端</summary>

- **全文搜索默认关闭。** 索引只存在 `~/Library/Caches/AIUsage`，关闭时一并删除。
- **进行中的会话**会标出「进行中」或「等待输入」。继续这类会话前会先问一句，因为两个进程会同时写同一份记录。
- **继续对话**支持 Terminal、iTerm2、Ghostty、Warp、WezTerm、Kaku、kitty 和 Alacritty，也可以复制命令或导出 Markdown。Harness 不能直接打开某一个会话，AIUsage 会打开 Harness，由你在里面选择。继续 OpenClaw 的会话需要它的网关正在运行。
- Claude Code 默认只保留 30 天的会话（`settings.json` 里的 `cleanupPeriodDays`）。Codex 只剩压缩归档的会话无法预览，但仍可继续。

</details>

## 工具库

本机装的 MCP 和技能，一个工具一行，每个客户端一个开关。打开前先看清会写入什么；关掉时会留一份副本，随时可以恢复。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/tools-still-zh.webp">
  <img src="docs/images/tools-zh.webp" alt="为 Claude Code 打开 swiftui 技能，核对文件和共用的目录，随后它在 Claude Code 和 OpenCode 中启用。" width="100%">
</picture>

在「发现」里可以从 [MCP Registry](https://registry.modelcontextprotocol.io) 和 [skills.sh](https://skills.sh) 找到更多工具。[支持的路径与格式](docs/AGENT_TOOL_LIBRARY.md)

## 用量统计

每天花了多少，按客户端和模型分开看。点一天，表格就只看那天；展开一个模型，能看到输入、输出和缓存。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/usage-still-zh.webp">
  <img src="docs/images/usage-zh.webp" alt="七个客户端每天的费用。指向 12 月 22 日查看明细，点击后表格只看这一天，再展开一个模型。" width="100%">
</picture>

走代理的请求在发生时就算好费用；Pi、OpenClaw 和 Hermes 用它们自己记下的金额；OpenCode、Harness 和没有记金额的请求按 [models.dev](https://models.dev) 的公开价格计算；订阅内的用量只统计 Token。[Token 和费用怎么算](docs/USAGE_AND_BILLING.md)

## 调用分析

哪些 MCP、技能和工具用得多，失败率多高，平均要多久。60 天没人调用的工具也会列出来，点一下就能到工具库处理。Codex 的技能次数是估算值。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/calls-dark-zh.webp">
  <img src="docs/images/calls-light-zh.webp" alt="各客户端每天的调用次数、按次数排列的 MCP 服务及其成功率和平均耗时，以及三个很久没用的工具。" width="100%">
</picture>

## API 提供商

一个 API 只需配置一次：地址、密钥和模型。然后点一下客户端图标，就能在那里使用。以后改动提供商，关联的节点会一起更新。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/providers-still-zh.webp">
  <img src="docs/images/providers-zh.webp" alt="OpenAI 已经用于 Codex、OpenCode 和 Pi，再点一下图标，加上 Claude Code 和 Hermes。" width="100%">
</picture>

## 每个客户端都有自己的一页

<table>
<tr>
<td width="50%" valign="top">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/images/codex-dark-zh.webp">
<img src="docs/images/codex-light-zh.webp" alt="Codex 的订阅账号和 API 节点在同一个列表里" width="100%">
</picture>
<br><strong>Codex</strong><br>在订阅账号和 API 节点之间切换，<code>config.toml</code> 里你自己的设置不受影响。
</td>
<td width="50%" valign="top">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/images/claude-dark-zh.webp">
<img src="docs/images/claude-light-zh.webp" alt="Claude Code 网关、模型映射和默认思考强度" width="100%">
</picture>
<br><strong>Claude</strong><br>为 Claude Code 设置模型映射和默认思考强度。Claude Desktop 与 Claude Science 可以共用同一批节点。
</td>
</tr>
<tr>
<td width="50%" valign="top">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/images/opencode-dark-zh.webp">
<img src="docs/images/opencode-light-zh.webp" alt="OpenCode 同时启用两个节点" width="100%">
</picture>
<br><strong>OpenCode</strong><br>同时启用多个节点，选好默认模型，按节点查看请求、速度和费用。
</td>
<td width="50%" valign="top">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/images/harness-dark-zh.webp">
<img src="docs/images/harness-light-zh.webp" alt="DeepSeek Harness 的账号和三个节点" width="100%">
</picture>
<br><strong>DeepSeek Harness</strong><br>新会话可以用 DeepSeek 账号，也可以用任意 API 节点，还能查看余额。
</td>
</tr>
</table>

<table>
<tr>
<td width="33%" valign="top">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/images/pi-dark-zh.webp">
<img src="docs/images/pi-light-zh.webp" alt="Pi 里两个由 AIUsage 添加的节点，以及一个在 Pi 里添加的提供商" width="100%">
</picture>
<br><strong>Pi</strong><br>在 Pi 里登录的账号和自己的 API 之间一键切换。你在 Pi 里添加的提供商和 API Key 也会列成节点，接口提供的模型都能选。
</td>
<td width="33%" valign="top">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/images/openclaw-dark-zh.webp">
<img src="docs/images/openclaw-light-zh.webp" alt="OpenClaw 自己的默认模型和一个 DeepSeek 节点" width="100%">
</picture>
<br><strong>OpenClaw</strong><br>打开开关就用这个账号或节点，关掉后恢复成之前的模型。
</td>
<td width="33%" valign="top">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/images/hermes-dark-zh.webp">
<img src="docs/images/hermes-light-zh.webp" alt="Hermes 正在使用 DeepSeek，上方是今天和本月的用量" width="100%">
</picture>
<br><strong>Hermes</strong><br>终端和聊天软件里的会话、用量都能看到。配置文件里的注释原样保留。
</td>
</tr>
</table>

Pi、OpenClaw 和 Hermes 装好后会自动出现。

<details>
<summary>各客户端的协议、端口和注意事项</summary>

| | 需要知道的 |
| --- | --- |
| **Codex** | 支持任何提供 Responses 接口的服务。AIUsage 只在 `~/.codex/config.toml` 里写自己的一段。可以从 cc-switch 导入。 |
| **OpenCode** | 支持 OpenAI 兼容、Anthropic 和 Responses 节点。可以直连，也可以经本地代理记录每次请求。用量统计需要 OpenCode 1.2 或更高版本。 |
| **Claude Code** | OpenAI 格式的上游会自动转换，Anthropic 上游原样转发。智能路由切换模型立即生效；使用完整节点目录时需要重启。 |
| **Claude Desktop** | 通过本机 HTTPS 接入，使用单独的密钥。断开后恢复原来的配置。[使用指南](docs/CLAUDE_DESKTOP_USER_GUIDE.md) |
| **Claude Science** | 在本地工作区运行，会话、技能和 MCP 连接器互相独立。仅限个人学习与研究。[集成说明](docs/CLAUDE_SCIENCE_INTEGRATION.md) |
| **DeepSeek Harness** | 支持 Chat、Responses、Anthropic Messages 和 Gemini 节点，可用于 Web、桌面版或任意本地配置档。账号登录由 Harness 保管，AIUsage 只查询余额。 |
| **Pi** | 支持 Chat、Responses、Anthropic Messages 和 Gemini 节点，保存在 `~/.pi/agent/models.json`，在 `/model` 里以 `aiusage-` 开头。 |
| **OpenClaw** | 协议同上，保存在 `~/.openclaw/openclaw.json`，注释和备用模型都保留。添加节点前需要先完成一次 OpenClaw 的初始设置。 |
| **Hermes** | 支持 Chat、Responses 和 Anthropic Messages 节点，保存在 `~/.hermes/config.yaml`。会话和用量包含所有命名代理，节点加在默认的那个里。 |
| **全局代理** | 每个客户端一个固定的本地端口，已经打开的会话也能随时换节点和模型。启用期间需要 AIUsage 保持运行。局域网访问默认关闭。 |

</details>

## CPA 网关

用 [CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI) 把多个订阅合成一个本地 API。打开哪个客户端的开关，它就能共用这些账号；一个用完，自动换下一个。其他工具复制地址和密钥就能接入。

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/gateway-still-zh.webp">
  <img src="docs/images/gateway-zh.webp" alt="在列出七个客户端的网关图里打开 Hermes，查看每个账号的余量，点开一个登录失效的账号，再看每个请求由谁完成。" width="100%">
</picture>

CPA 的安装、更新和回退都由 AIUsage 完成。默认只在本机监听，允许后其他设备才能连接。[架构与设置](docs/CLIPROXYAPI_INTEGRATION_DESIGN.md)

## 设置

每页都很短，记不住在哪就直接搜。打开提醒后，正在用的账号额度不足，或当天费用超出上限时，会收到通知。

<table>
<tr>
<td width="50%" valign="top">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/images/settings-menu-dark-zh.webp">
<img src="docs/images/settings-menu-light-zh.webp" alt="菜单栏设置：顶部是实时预览，下面是选中的账号和费用" width="100%">
</picture>
<br><strong>菜单栏</strong><br>选好显示什么，预览里马上能看到。账号可以拖动排序。
</td>
<td width="50%" valign="top">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/images/settings-alerts-dark-zh.webp">
<img src="docs/images/settings-alerts-light-zh.webp" alt="刷新间隔，以及额度不足和当天费用的提醒" width="100%">
</picture>
<br><strong>刷新与提醒</strong><br>同一个账号每个周期最多提醒一次。
</td>
</tr>
</table>

## 安装

需要 macOS 14 或更高版本，支持 Apple 芯片和 Intel。

用 [Homebrew](https://brew.sh) 安装：

```bash
brew install --cask sylearn/tap/aiusage
```

或者从 [Releases](https://github.com/sylearn/AIUsage/releases/latest) 下载 `.dmg`，把 AIUsage 拖到「应用程序」。

1. **允许首次打开**：AIUsage 没有经过 Apple 公证，macOS 会拦一次。先打开它，再到「系统设置 → 隐私与安全性」点「仍要打开」。
2. 打开「订阅账号」，点「添加账号」连接一个服务。
3. 把账号固定到菜单栏，就能随时看到额度。

之后 AIUsage 会自己更新。账号凭据加密保存在本机，密钥放在钥匙串里。会话、用量和调用记录都在本机读取，不会上传。

<sub>截图均使用示例数据。</sub>

## 致谢

CPA 网关会按需运行官方 [`router-for-me/CLIProxyAPI`](https://github.com/router-for-me/CLIProxyAPI) 发布版，并可独立更新。CLIProxyAPI 仍是采用其自身许可证的独立上游项目，详情见[第三方声明](THIRD_PARTY_NOTICES.md)。

产品思路与实现参考包括 [`CodexBar`](https://github.com/steipete/CodexBar) 与 [`Quotio`](https://github.com/nguyenphutrong/quotio)。

## 友链

- [Linux.do 社区](https://linux.do)

## 许可证

[Apache License 2.0](LICENSE)
