<h1 align="center">AIUsage</h1>

<p align="center">
  <strong>Manage Codex, Claude Code, and OpenCode from the Mac menu bar.</strong><br>
  Check quotas and output speed, switch accounts and models, and pick up where you left off.
</p>

<p align="center">
  <a href="https://github.com/sylearn/AIUsage/releases/latest"><strong>Download for Mac</strong></a> · <a href="#preview">Watch the demos</a> · <a href="#features">Gallery</a> · <a href="#install">Get started</a> · <a href="README.zh-CN.md">中文</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: light)" srcset="docs/images/dashboard-overview-light_en.png">
    <img src="docs/images/dashboard-overview_en.png" alt="AIUsage dashboard with three activity heatmaps and low quotas, alongside menu bar accounts, output speed, costs, and recent sessions" width="100%">
  </picture>
  <br>
  <sub>Screenshots and demos use sample data. Full resolution: <a href="docs/images/dashboard-overview_en.png">Dark</a> · <a href="docs/images/dashboard-overview-light_en.png">Light</a> · <a href="docs/images/menu_bar_en.png">Menu bar</a></sub>
</p>

<p align="center">
  <a href="https://github.com/sylearn/AIUsage/releases"><img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111827?style=flat&logo=apple&logoColor=white"></a>
  <img alt="SwiftUI" src="https://img.shields.io/badge/SwiftUI-Native-444952?style=flat&logo=swift&logoColor=white">
  <a href="https://github.com/sylearn/AIUsage/releases/latest"><img alt="Release" src="https://img.shields.io/github/v/release/sylearn/AIUsage?style=flat&color=1476e5&label=release"></a>
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/badge/license-Apache%202.0-444952?style=flat"></a>
  <a href="https://github.com/sylearn/AIUsage/stargazers"><img alt="Stars" src="https://img.shields.io/github/stars/sylearn/AIUsage?style=flat&color=444952"></a>
  <a href="https://github.com/sylearn/AIUsage/releases"><img alt="Downloads" src="https://img.shields.io/github/downloads/sylearn/AIUsage/total?style=flat&color=444952&label=downloads"></a>
</p>

<h3 align="center">❤️ Sponsors</h3>

<p align="center"><sub>Thanks to these partners for supporting AIUsage.</sub></p>

<details open>
<summary><strong>View sponsors</strong></summary>
<br>

<table>
  <tr>
    <td width="132" align="center">
      <a href="https://api-models.com/sign-up?aff=mfLW"><img src="docs/images/api-models-logo-light.png" alt="API Models" width="88"></a><br>
      <strong>API Models</strong>
    </td>
    <td>
      <strong>100+ models. One API. Save up to 98%.</strong><br>
      Access leading models from OpenAI, Anthropic, Gemini, Grok, DeepSeek, GLM, Kimi, Qwen, and more.<br>
      <strong>Earn 5% referral rewards</strong> on invited users' recharges—use them as API credit or withdraw in USDT.<br>
      <a href="https://api-models.com/sign-up?aff=mfLW"><strong>Start saving with API Models →</strong></a>
    </td>
  </tr>
  <tr>
    <td width="132" align="center">
      <a href="https://api-aimodels.com/register?channel=c_tinvzu4g"><img src="https://r2.sucloud.vip/sucloud_web_logo.png" alt="Sucloud" width="72"></a><br>
      <strong>Sucloud</strong>
    </td>
    <td>
      <strong>400+ models across text, image, video, and music.</strong><br>
      A multi-channel model hub with transparent pricing and broad coverage, including Claude official channels, AWSB, CCMax, Kiro, Seedance, Kling, Veo, HappyHorse, and more.<br>
      <a href="https://api-aimodels.com/register?channel=c_tinvzu4g"><strong>Visit Sucloud →</strong></a>
    </td>
  </tr>
</table>
</details>

## Features

<p align="center">
  <a href="#preview">Menu bar</a> · <a href="#subscriptions">Accounts</a> · <a href="#usage-and-cost">Usage</a> · <a href="#tool-library">Skills &amp; MCP</a> · <a href="#cpa-gateway">CPA</a> · <a href="#proxies">Proxies</a> · <a href="#session-center">Sessions</a> · <a href="#call-analytics">Analytics</a>
</p>

Built with SwiftUI for macOS. AIUsage stores account credentials in Keychain and analyzes sessions and tool activity on your Mac.

<details>
<summary>Browse all 15 demos and 20 full-resolution images</summary>

| Feature | Demo · GIF | Full size |
| --- | --- | --- |
| Menu bar | [Switch CLI routes](docs/images/menu-switch_en.gif) | [PNG](docs/images/menu_bar_en.png) |
| Subscriptions | [Find Copilot accounts](docs/images/accounts_en.gif) | [PNG](docs/images/provider-monitoring_en.png) |
| Skills | [Install a shared skill](docs/images/skill-install_en.gif) | [PNG](docs/images/tool-library-installed-en.png) |
| MCP | [Add a server to Claude Code](docs/images/mcp-install_en.gif) | [PNG](docs/images/tool-library-discover-en.png) |
| CPA Gateway | [Find a model ID](docs/images/cpa-models_en.gif) | [PNG](docs/images/CPA_en.png) |
| CPA traffic | [Inspect a route](docs/images/cpa-routing_en.gif) | [PNG](docs/images/cpa-traffic_en.png) |
| API providers | [Link four clients](docs/images/provider-link_en.gif) | [PNG](docs/images/api-providers_en.png) |
| Codex | [Switch to an API node](docs/images/codex-switch_en.gif) | [PNG](docs/images/Codex-Proxy-stats_en.png) |
| OpenCode | [Use multiple nodes](docs/images/opencode-nodes_en.gif) | [PNG](docs/images/Opencode-Proxy-stats_en.png) |
| Claude Code | [Set default effort](docs/images/claude-code_en.gif) | [PNG](docs/images/Claude-Code_en.png) |
| Claude Desktop | [Set the 1M flag](docs/images/desktop-models_en.gif) | [PNG](docs/images/Claude-Desktop_en.png) |
| Claude Science | [Start a workspace](docs/images/science-workspace_en.gif) | [PNG](docs/images/Claude-Science_en.png) |
| Global proxy | [Keep the same port](docs/images/global-switch_en.gif) | [PNG](docs/images/global-proxy_en.png) |
| Sessions | [Find a session](docs/images/session-search_en.gif) | [PNG](docs/images/sessions_en.png) |
| Call analytics | [Compare tools](docs/images/call-rankings_en.gif) | [PNG](docs/images/Call_analytics_en.png) |

More screenshots: [Dark overview](docs/images/dashboard-overview_en.png) · [Light overview](docs/images/dashboard-overview-light_en.png) · [Account collection](docs/images/account-collection_en.png) · [Usage](docs/images/proxy-stats_en.png) · [Claude nodes](docs/images/claude-nodes_en.png)

</details>

## Preview

**Three CLIs, one menu bar.** Switch Codex from a subscription to an API node, enable a second node for OpenCode, then route Claude Code to DeepSeek.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/dashboard-overview_en.png">
  <img src="docs/images/menu-switch_en.gif" alt="Switch Codex from Studio Pro to OpenAI, enable Kimi in OpenCode, and route Claude Code from Anthropic to DeepSeek." width="100%">
</picture>

## Subscriptions

Search by app or account name and compare remaining quotas and reset times side by side. Pin favorites to the menu bar. The dashboard highlights accounts running low.

![Twelve cards from 24 sample accounts across Codex, Claude, Copilot, Grok Build (formerly Cursor), Antigravity, Kiro, Warp, Kimi, MiniMax, Droid, and Gemini CLI.](docs/images/account-collection_en.png)

<details>
<summary>Demo: find three Copilot accounts among 24 subscriptions</summary>

This example includes Codex, Claude, Copilot, Grok Build (formerly Cursor), Antigravity, Kiro, Warp, Kimi Code, MiniMax Token Plan, Droid, and Gemini CLI (Code Assist Standard or Enterprise). You can refresh accounts independently, even within the same service.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/provider-monitoring_en.png">
  <img src="docs/images/accounts_en.gif" alt="Find Copilot, compare Engineering, Research, and Studio, then clear the search." width="100%">
</picture>

<sub><a href="docs/images/provider-monitoring_en.png">Full subscriptions window</a></sub>

</details>

## Usage and cost

Scan a year of activity across Claude, Codex, and OpenCode. Switch between **Cost** and **Tokens** to see which models you use most and which cost the most.

![A sample year with 11.4B tokens, three activity heatmaps, model costs, and 30-day trends.](docs/images/proxy-stats_en.png)

[How AIUsage counts tokens, cache hits, and costs](docs/USAGE_AND_BILLING.md). OpenCode usage comes from its local session ledger, with cost estimates based on [models.dev](https://models.dev).

## Tool Library

Search [skills.sh](https://skills.sh) and the [MCP Registry](https://registry.modelcontextprotocol.io) in **Discover**, or add a custom MCP server or a local skill folder.

**Install once, use it in two clients.** Choose Frontend Design for Codex. The preview lists the files and destination, and tells you that OpenCode reads the same directory.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/tool-library-installed-en.png">
  <img src="docs/images/skill-install_en.gif" alt="Review SKILL.md and the shared folder, then see Frontend Design marked as managed for Codex and OpenCode." width="100%">
</picture>

**Add Context7 to Claude Code.** Filter by MCP, choose the client, and review the exact configuration before saving. Start a new session to use it.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/tool-library-discover-en.png">
  <img src="docs/images/mcp-install_en.gif" alt="Install Context7 for Claude Code, review the configuration, and check the Managed label." width="100%">
</picture>

<sub><a href="docs/images/tool-library-discover-en.png">Discover</a> · <a href="docs/images/tool-library-installed-en.png">Installed</a></sub>

<details>
<summary>Manage existing tools and undo a removal</summary>

- **Manage what’s already there.** In **Installed**, register supported tools individually or with **Manage All…**. Registration leaves the original files untouched. If several clients share a skill folder, the details show which clients use it.
- **Undo a removal.** Choose **Undo** immediately or open **Recently Removed** later to restore the MCP definition or skill to its original location. If the name is already in use, AIUsage leaves the existing tool alone.

[Supported paths and formats](docs/AGENT_TOOL_LIBRARY.md)

</details>

## CPA Gateway

**Use one local API for multiple subscriptions.** Install and start [CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI) in **CPA Gateway**, add accounts, then connect Codex, OpenCode, or Claude. Copy the endpoint to use it with other clients.

Enable collection in **Traffic**. Compare success rate, time to first token, and output speed by model or route. Select a route and expand a request to see the upstream model.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/cpa-traffic_en.png">
  <img src="docs/images/cpa-routing_en.gif" alt="Open Traffic, group by route, select Studio, and inspect a request." width="100%">
</picture>

<sub><a href="docs/images/CPA_en.png">Overview</a> · <a href="docs/images/cpa-traffic_en.png">Traffic</a></sub>

<details>
<summary>Demo: find the model ID to use with each API</summary>

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/CPA_en.png">
  <img src="docs/images/cpa-models_en.gif" alt="Search for Claude Opus and check protocol-specific identifiers." width="100%">
</picture>

</details>

<details>
<summary>Account pool, client connections, and LAN access</summary>

| Capability | What it does |
| --- | --- |
| **Unified account pool** | Add CPA-native OAuth accounts, install official provider plugins, configure compatible API-key upstreams, copy supported AIUsage accounts (Codex, Antigravity) into CPA, or migrate auth files with a recognized, deduplicated batch import |
| **Quota and stream tests** | See available quota on each account row. Choose **… → Stream test**, pick a model, and send “Hello” to see its reply and time to first text. Account and upstream key tests connect directly; client key tests go through local CPA. |
| **Five supported apps** | Connect Codex, OpenCode, Claude Code, Claude Desktop, and Claude Science through AIUsage's existing proxy tracks without replacing their native capabilities |
| **Native client APIs** | Copy complete OpenAI Responses / Chat, Anthropic Messages, and Gemini endpoints from setup sheets, with legacy and advanced paths in the supported-route list |
| **Unified model catalog** | Collapse known CPA protocol aliases into one logical model, show recognized vendor logos, and expose the exact model ID required by each OpenAI, Anthropic, or Gemini client in model details |
| **Independent updates** | Install, verify, dry-run, promote, and roll back official CPA builds inside AIUsage while preserving runtime data and configuration |
| **Safe network boundary** | Loopback-only by default; LAN access is explicit, keeps remote management disabled, separates the hidden management key, and makes AIUsage call management only through loopback |

[CPA Gateway architecture and settings](docs/CLIPROXYAPI_INTEGRATION_DESIGN.md)

</details>

## Proxies

<p align="center">
  <a href="#codex-proxy">Codex</a> · <a href="#opencode-proxy">OpenCode</a> · <a href="#deepseek-harness">DeepSeek Harness</a> · <a href="#claude-code-proxy">Claude Code</a> · <a href="#claude-desktop-gateway">Desktop</a> · <a href="#claude-science-proxy">Science</a> · <a href="#global-proxy">Global</a>
</p>

### Unified API Providers

**Reuse a provider across tools.** Save its endpoint, protocol, key, and models in **API Providers**, then click the clients that should use it. Here, Claude Code and DeepSeek Harness join Codex and OpenCode on the same provider.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/api-providers_en.png">
  <img src="docs/images/provider-link_en.gif" alt="Click the Claude Code and DeepSeek Harness icons on the OpenAI provider, which Codex and OpenCode already use." width="100%">
</picture>

<sub><a href="docs/images/api-providers_en.png">API providers</a> · <a href="docs/images/claude-nodes_en.png">Claude nodes</a> · <a href="docs/images/global-proxy_en.png">Global proxy</a></sub>

Linked nodes follow changes to the provider. Fields you override on a node keep their local values.

<details>
<summary>Distribution targets, protocols, and overrides</summary>

Codex requires Responses. Claude, OpenCode, and CPA also support Anthropic Messages and OpenAI Chat Completions.

| Capability | What it does |
|------------|-------------|
| **Configure once, distribute** | Select Codex, Claude, OpenCode, DeepSeek Harness, or CPA, or click a client icon in the list. Unavailable targets explain why |
| **Local overrides** | Edit a field on one node to keep that value when the provider changes |
| **Updates and removal** | Distributing again does not duplicate nodes. When removing a provider, delete its nodes or unlink them to keep them |

</details>

### Codex Proxy

Switch between subscriptions and API nodes. Only one identity is active at a time, and your own configuration is preserved.

<details>
<summary>Demo: Switch from Pro to an API node and back</summary>

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/Codex-Proxy-stats_en.png">
  <img src="docs/images/codex-switch_en.gif" alt="Switch from Pro to an API node and back" width="100%">
</picture>

<sub><a href="docs/images/Codex-Proxy-stats_en.png">Full resolution</a> · <a href="docs/images/api-providers_en.png">API providers</a></sub>

Open **Codex → New Node**, configure a Responses-compatible endpoint, and turn it on. You can also import nodes from cc-switch.

| Capability | What it does |
|------------|-------------|
| **OpenAI-compatible upstream** | Routes Codex CLI through any `responses`-compatible endpoint |
| **Unified switcher** | One toggle across subscription accounts (`~/.codex/auth.json`) and API nodes (`config.toml`) |
| **Config merge** | Injects managed blocks into `~/.codex/config.toml` while preserving your own settings; global fragment + per-node TOML override |
| **cc-switch sync** | One-click import of Codex providers from local cc-switch (upstream / model / key), preserving `model_reasoning_effort`, `mcp_servers` and other settings; deterministic-id dedup avoids duplicate nodes (symmetric with Claude) |

</details>

### OpenCode Proxy

Keep several nodes active, choose the default model, and track requests, tokens, and cost per node.

<details>
<summary>Demo: Enable Kimi while keeping DeepSeek active</summary>

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/Opencode-Proxy-stats_en.png">
  <img src="docs/images/opencode-nodes_en.gif" alt="Enable Kimi while keeping DeepSeek active" width="100%">
</picture>

<sub><a href="docs/images/Opencode-Proxy-stats_en.png">Full resolution</a> · <a href="docs/images/api-providers_en.png">API providers</a></sub>

Open **OpenCode → New Node**, set the protocol, models, and prices, then turn the node on. Usage tracking requires OpenCode 1.2 or later.

| Capability | What it does |
|------------|-------------|
| **Multi-protocol** | OpenAI-compatible (`@ai-sdk/openai-compatible`), Anthropic (`@ai-sdk/anthropic`) and OpenAI Responses (`@ai-sdk/openai`) — the npm package follows the node's protocol |
| **Direct or proxy mode** | Direct rewrites `opencode.json` to talk to the upstream; proxy mode points it at a local passthrough process for per-request logs (usage/cost still comes from `opencode.db`) |
| **Per-node usage** | Each node writes a distinct managed `providerID`, so the local OpenCode session ledger attributes tokens and models.dev-priced cost back to the right node |
| **Model library & pricing** | Per-node model list with independent per-model pricing (USD/CNY); pick the default model from the library and switch from the node card |
| **cc-switch sync** | One-click import of OpenCode providers from local cc-switch (upstream / models / key / pricing), deterministic-id dedup, configurable cc-switch directory |

</details>

### DeepSeek Harness

Choose **Proxies → DeepSeek Harness**, select Web, Desktop, or an existing local profile, and click **New Node**. Enter an endpoint, key, and model IDs, or copy settings from a saved API provider or running CPA gateway. Choose OpenAI Chat, OpenAI Responses, Anthropic Messages, or Gemini API. Turn a node on, or pick a model on it, to make it the default for new sessions. Turn it off to return to the Harness preset. Existing sessions keep their model.

**Use your DeepSeek account instead of an API key.** Click **Sign In…** to open Harness, choose **Sign in** there, and approve it in the browser. The account then appears as a source you can turn on, with its own model menu. Usage is billed to your DeepSeek balance. Harness keeps the sign-in, and only Harness can send messages with it. AIUsage uses it just to show your balance on the account row.

In **API Providers**, click the Harness icon to distribute a provider to your installed Web and Desktop profiles. These nodes follow the provider when it changes.

Profiles use `$DSH_HOME/profiles/<profile>/cordis.patch.yml`. Keys live separately in `$DSH_HOME/.credentials.yaml`. The default home is `~/.dsh`. AIUsage manages only its own nodes. Copies you filled in do not update themselves; fill the node again to pick up changes at the source.

### Claude Code Proxy

Set model routes and default effort in **Claude → Code**. The new default applies at the next launch, while a running session keeps its current effort.

<details>
<summary>Demo: Change the default effort from Auto to High and XHigh</summary>

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/Claude-Code_en.png">
  <img src="docs/images/claude-code_en.gif" alt="Change the default effort from Auto to High and XHigh" width="100%">
</picture>

<sub><a href="docs/images/Claude-Code_en.png">Full resolution</a> · <a href="docs/images/claude-nodes_en.png">Claude nodes</a></sub>

Create or import a node in **Claude → Nodes**, then connect it in **Code**. Smart routing supports live changes. Full node catalog mode requires restarting Claude Code.

| Mode | What it does |
|------|-------------|
| **OpenAI Proxy** | Translates Claude API → OpenAI format. Works with DeepSeek, GPT, Azure, Ollama, etc. |
| **Anthropic Passthrough** | Forwards requests as-is, logs input/output/cache tokens for cost tracking |

</details>

### Claude Desktop Gateway

Reuse an existing node in **Claude → Desktop**. Enable the 1M context flag per model. Code and Desktop share these capability settings.

<details>
<summary>Demo: Enable the 1M flag for a compatible Opus model</summary>

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/Claude-Desktop_en.png">
  <img src="docs/images/desktop-models_en.gif" alt="Enable the 1M flag for a compatible Opus model" width="100%">
</picture>

<sub><a href="docs/images/Claude-Desktop_en.png">Full resolution</a> · <a href="docs/images/claude-nodes_en.png">Claude nodes</a></sub>

Choose a node under **Claude → Desktop** and connect. See the [Claude Desktop guide](docs/CLAUDE_DESKTOP_USER_GUIDE.md) for ports, recovery, and troubleshooting.

| Capability | What it does |
|------------|-------------|
| **Desktop-safe catalog** | Uses Anthropic-shaped route IDs accepted by Desktop while showing the real upstream model through its display name |
| **Per-model 1M control** | Advertises the optional 1M-context variant only for models you explicitly enable |
| **Local security boundary** | A dedicated client key and localhost HTTPS listener keep the upstream credential out of the Desktop profile |
| **Transactional restore** | Snapshots the pre-existing 3P configuration, detects external edits, and restores the exact prior state when disconnected |
| **Truthful status** | Distinguishes a prepared profile and listener from a connection proven by a real Desktop request |

</details>

### Claude Science Proxy

Choose an upstream from the Claude node library and launch [Claude Science](https://claude.com) in a local workspace. Each workspace keeps its own conversations, skills, and MCP connectors.

<details>
<summary>Demo: Open Science, check the workspace, and start it</summary>

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/Claude-Science_en.png">
  <img src="docs/images/science-workspace_en.gif" alt="Open Science, check the workspace, and start it" width="100%">
</picture>

<sub><a href="docs/images/Claude-Science_en.png">Full resolution</a> · <a href="docs/images/claude-nodes_en.png">Claude nodes</a></sub>

Open **Claude → Science**, check the workspace, upstream, and models, then choose **One-Click Start**. [Integration details](docs/CLAUDE_SCIENCE_INTEGRATION.md). For personal study and research only.

| Capability | What it does |
|------------|-------------|
| **Skills and MCP** | Local skill creation/import/editing and custom MCP without Claude login; bundled skills remain available, with separate-origin previews and chunked forwarding for large MCP App resources |
| **Reasoning effort** | Preserves the selected effort for default and non-default models across Anthropic, OpenAI Chat Completions and Responses request paths |
| **Shared node pool** | Reuses the Claude-family nodes from the Claude Code proxy; hot-swap the upstream at runtime, transparent to Science |

</details>

### Global Proxy

Give a CLI a stable local endpoint. Switch the upstream in the menu bar without changing the port. Usage stays attributed to the node that handled the request.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/global-proxy_en.png">
  <img src="docs/images/global-switch_en.gif" alt="Switch from OpenAI to Team API on the same port" width="100%">
</picture>

<details>
<summary>Ports, LAN access, and billing</summary>

Enable Global Proxy in the Codex panel, then choose the new node.

| Capability | What it does |
|------------|-------------|
| **Fixed endpoint** | Each agent points at one stable local port once; switching upstreams is in-process and CLI-transparent |
| **LAN access (optional)** | Bind the global proxy to `0.0.0.0` so other devices on your LAN can reach it via your machine's IP (off by default) |
| **Switching upstreams** | Live routing applies changes without restarting the CLI. Claude Code requires a restart in full node catalog mode |
| **Per-node attribution** | Cost and usage are recorded against the real active node and model, not a generic global bucket; ports are arbitrated across all three tracks to avoid collisions |

<sub><a href="docs/images/global-proxy_en.png">Full resolution</a> · <a href="docs/images/api-providers_en.png">API providers</a></sub>

</details>

## Session Center

**Pick up where you left off.** Filter sessions by client or project, then search titles, folders, branches, or prompts. Read the conversation and resume in the original folder with your preferred terminal. The four most recent sessions are also in the menu bar.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/sessions_en.png">
  <img src="docs/images/session-search_en.gif" alt="Filter by Codex, search for calendar, and find the Resume in Ghostty button." width="100%">
</picture>

<sub><a href="docs/images/sessions_en.png">Full session window</a></sub>

<details>
<summary>Local full-text search, active sessions, and terminals</summary>

| Capability | What it does |
|------------|-------------|
| **One list** | Claude Code, Codex, OpenCode and DeepSeek Harness sessions grouped by time (pinned, today, yesterday, this week, earlier) or by project; search titles, folders, branches, session IDs and prompts |
| **Full-text search** (opt-in) | Also search replies and tool calls (commands, file paths, error messages). Results show the matching line; opening one jumps to it with the words highlighted. Works for Chinese without spaces. The index lives in `~/Library/Caches/AIUsage` and is deleted when you turn it off |
| **In progress** | Sessions open in a running Claude Code process are marked *In progress* or *Waiting for input*; Codex, OpenCode and Harness sessions with an unfinished turn are marked too. Resuming one asks first, since two processes would write to the same session |
| **Reading view** | Prompts and replies laid out separately, tool calls folded into one-line summaries (steps, files read and changed), failed steps highlighted with their error; outline on the right to jump between turns |
| **One-click resume** | Continue the session from its original project folder in Terminal, iTerm2, Ghostty, Warp, WezTerm, Kaku, kitty or Alacritty (installed ones are listed); or copy the resume command, or export Markdown. Harness has no link to a specific session, so AIUsage opens Harness and you pick the session there |
| **Menu bar** | The 4 most recent sessions, resumable without opening the main window |

> Claude Code keeps sessions for 30 days by default (`cleanupPeriodDays` in `settings.json`). Codex sessions that only remain as compressed archives can't be previewed but can still be resumed. Design and roadmap: [docs/SESSION_CENTER_DESIGN.md](docs/SESSION_CENTER_DESIGN.md).

</details>

## Call Analytics

Compare MCP servers, skills, and built-in tools by call count. Filter by client and date, then review installed tools with no recorded calls.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/Call_analytics_en.png">
  <img src="docs/images/call-rankings_en.gif" alt="Switch between MCP, skill, and built-in tool rankings and review tools with no calls." width="100%">
</picture>

<sub><a href="docs/images/Call_analytics_en.png">Full analytics window</a></sub>

AIUsage reads local session logs. Codex skill counts are estimates based on `SKILL.md` reads because Codex does not emit a separate skill invocation event.

## Install

**macOS 14 or later** · Runs natively on Apple Silicon and Intel Macs.

1. Download the `.dmg` or `.zip` from [GitHub Releases](https://github.com/sylearn/AIUsage/releases/latest) and drag AIUsage to Applications.
2. Open **Subscriptions → Add App**, choose a service, and connect an account.
3. Pin a favorite account to the menu bar or install a skill from the [Tool Library](#tool-library).

---

## Acknowledgements

CPA Gateway runs the official [`router-for-me/CLIProxyAPI`](https://github.com/router-for-me/CLIProxyAPI) release as an optional, separately updated local sidecar. CLIProxyAPI remains an independent upstream project under its own license; see [Third-Party Notices](THIRD_PARTY_NOTICES.md).

Product inspiration and implementation references include [`CodexBar`](https://github.com/steipete/CodexBar) and [`Quotio`](https://github.com/nguyenphutrong/quotio).

## Friendly Links

- [Linux.do Community](https://linux.do)

## License

[Apache License 2.0](LICENSE)

## Star History

[![Stargazers over time](https://starchart.cc/sylearn/AIUsage.svg)](https://starchart.cc/sylearn/AIUsage)
