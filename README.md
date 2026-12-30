<p align="center"><img src="docs/images/app-icon.png" alt="" width="96"></p>

<h1 align="center">AIUsage</h1>

<p align="center">
  <strong>Codex, Claude Code, OpenCode, DeepSeek Harness, Pi, OpenClaw and Hermes, from your Mac menu bar.</strong><br>
  See how much quota is left, switch accounts and models, pick up any session, and know what it all costs.
</p>

<p align="center">
  <a href="https://github.com/sylearn/AIUsage/releases/latest"><strong>Download for Mac</strong></a> · <a href="https://github.com/user-attachments/assets/a909b0d1-5d6b-4cf0-b4ff-555ae8036777"><strong>▶ Watch demo (54s, Chinese)</strong></a> · <a href="#menu-bar">Features</a> · <a href="#install">Install</a> · <a href="README.zh-CN.md">中文</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-dark.webp">
  <img src="docs/images/hero-light.webp" alt="The AIUsage dashboard with seven clients, a timeline of quota resets, accounts that need attention, monthly usage and recent sessions. The menu bar panel is open on the right." width="100%">
</picture>

<p align="center">
  <a href="https://github.com/sylearn/AIUsage/releases/latest"><img alt="Release" src="https://img.shields.io/github/v/release/sylearn/AIUsage?style=flat&color=2F62BD&label=release"></a>
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-444952?style=flat&logo=apple&logoColor=white">
  <img alt="Apple silicon and Intel" src="https://img.shields.io/badge/Apple_silicon_%26_Intel-444952?style=flat">
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/badge/license-Apache%202.0-444952?style=flat"></a>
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

## Menu bar

Each account shows what is left and when it resets. The small mark on the bar is how much time is left, so a bar shorter than its mark means quota is going faster than time. Green is fine. Yellow and red mean it may run out before the reset, or little is left.

When the account in use won't last until its reset, AIUsage suggests the account with the most quota left. One click switches, and you can undo it.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/menu-bar-still.webp">
  <img src="docs/images/menu-bar.webp" alt="Switch Codex from Work to Studio, turn on Kimi next to DeepSeek in OpenCode, then open Hermes." width="100%">
</picture>

## Subscriptions

Codex, Claude, Copilot, Grok Build (formerly Cursor), Antigravity, Kiro, Warp, Kimi Code, MiniMax Token Plan, Droid and Gemini CLI (Code Assist Standard or Enterprise), in one list. Add several accounts per service, drag them into your own order, and pin the ones you want in the menu bar.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/accounts-dark.webp">
  <img src="docs/images/accounts-light.webp" alt="24 sample accounts grouped by service. The Work account is selected, with its quota windows, reset cards and credit balance on the right." width="100%">
</picture>

## Sessions

Every client's local sessions, with the ones still running on top. Chats with OpenClaw and Hermes from Telegram and other apps are here, too. Search titles, projects and prompts, or turn on full-text search to include replies and tool calls. Then find a word inside the conversation and resume it in your terminal.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/sessions-still.webp">
  <img src="docs/images/sessions.webp" alt="Search for calendar, open the session, find the word arrow and step to the next match." width="100%">
</picture>

<details>
<summary>Full-text search, active sessions and terminals</summary>

- **Full-text search is off by default.** The index stays in `~/Library/Caches/AIUsage` and is deleted when you turn it off.
- **Active sessions** are marked *In progress* or *Waiting for input*. Resuming one asks first, because two processes would write to the same session.
- **Resume** in Terminal, iTerm2, Ghostty, Warp, WezTerm, Kaku, kitty or Alacritty, copy the command, or export Markdown. Harness has no link to a single session, so AIUsage opens Harness and you pick it there. OpenClaw sessions need its gateway to be running.
- Claude Code deletes sessions after 30 days by default (`cleanupPeriodDays` in `settings.json`). Codex sessions that only remain as compressed archives can't be previewed but can still be resumed.

</details>

## Tool library

MCP servers and skills installed on this Mac, one row per tool, with a switch for each client. Turning a client on shows exactly what will be written. Turning it off keeps a copy, so you can bring the tool back.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/tools-still.webp">
  <img src="docs/images/tools.webp" alt="Turn on the swiftui skill for Claude Code, review the files and the shared folder, and see it enabled for Claude Code and OpenCode." width="100%">
</picture>

**Discover** finds more tools in the [MCP Registry](https://registry.modelcontextprotocol.io) and on [skills.sh](https://skills.sh). [Supported paths and formats](docs/AGENT_TOOL_LIBRARY.md)

## Usage

What each day cost, by client and by model. Click a day and the table narrows to it. Expand a model for input, output and cache tokens.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/usage-still.webp">
  <img src="docs/images/usage.webp" alt="Daily cost for seven clients. Point at December 22 for its breakdown, click it to filter the table, then expand a model." width="100%">
</picture>

Proxy requests are priced when they happen. Pi, OpenClaw and Hermes use the costs they recorded themselves. OpenCode, Harness and requests without a recorded cost use public prices from [models.dev](https://models.dev). Usage covered by a subscription shows tokens only. [How tokens and costs are counted](docs/USAGE_AND_BILLING.md)

## Call analytics

Which MCP servers, skills and tools get used, how often they fail and how long they take. It also lists tools nobody has called for 60 days, one click away from the tool library. Codex skill counts are estimates.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/calls-dark.webp">
  <img src="docs/images/calls-light.webp" alt="Calls per day by client, MCP servers ranked by calls with success rate and average time, and three unused tools." width="100%">
</picture>

## API providers

Save an API once, with its address, key and models. Then click the clients that should use it. Changes to the provider reach every linked node.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/providers-still.webp">
  <img src="docs/images/providers.webp" alt="Click the Claude Code and Hermes icons on the OpenAI provider, which Codex, OpenCode and Pi already use." width="100%">
</picture>

## Every client, its own page

<table>
<tr>
<td width="50%" valign="top">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/images/codex-dark.webp">
<img src="docs/images/codex-light.webp" alt="Codex accounts and API nodes in one list" width="100%">
</picture>
<br><strong>Codex</strong><br>Switch between subscription accounts and API nodes. Your own settings in <code>config.toml</code> stay as they are.
</td>
<td width="50%" valign="top">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/images/claude-dark.webp">
<img src="docs/images/claude-light.webp" alt="Claude Code gateway, model mapping and default effort" width="100%">
</picture>
<br><strong>Claude</strong><br>Map models and set the default effort for Claude Code. Claude Desktop and Claude Science can use the same nodes.
</td>
</tr>
<tr>
<td width="50%" valign="top">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/images/opencode-dark.webp">
<img src="docs/images/opencode-light.webp" alt="OpenCode with two nodes active" width="100%">
</picture>
<br><strong>OpenCode</strong><br>Keep several nodes on at once, choose the default model, and see requests, speed and cost per node.
</td>
<td width="50%" valign="top">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/images/harness-dark.webp">
<img src="docs/images/harness-light.webp" alt="DeepSeek Harness with a DeepSeek account and three nodes" width="100%">
</picture>
<br><strong>DeepSeek Harness</strong><br>Use your DeepSeek account or any API node for new sessions, and check the balance.
</td>
</tr>
</table>

<table>
<tr>
<td width="33%" valign="top">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/images/pi-dark.webp">
<img src="docs/images/pi-light.webp" alt="Pi with two nodes from AIUsage and one that was added in Pi" width="100%">
</picture>
<br><strong>Pi</strong><br>Switch between accounts signed in to Pi and your APIs. Providers and API keys you set up in Pi are listed as nodes, and you can pick any model they offer.
</td>
<td width="33%" valign="top">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/images/openclaw-dark.webp">
<img src="docs/images/openclaw-light.webp" alt="OpenClaw with its own default model and one DeepSeek node" width="100%">
</picture>
<br><strong>OpenClaw</strong><br>Turn a node on to use it, and off to go back to the model you had before.
</td>
<td width="33%" valign="top">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/images/hermes-dark.webp">
<img src="docs/images/hermes-light.webp" alt="Hermes using DeepSeek, with today and this month in tokens and cost" width="100%">
</picture>
<br><strong>Hermes</strong><br>Usage and sessions from the terminal and from chat apps. Comments in its config stay as they are.
</td>
</tr>
</table>

Pi, OpenClaw and Hermes show up on their own once they're on your Mac.

<details>
<summary>Protocols, ports and details for each client</summary>

| | What to know |
| --- | --- |
| **Codex** | Works with any endpoint that supports Responses. AIUsage adds its own block to `~/.codex/config.toml`. Providers can be imported from cc-switch. |
| **OpenCode** | OpenAI-compatible, Anthropic and Responses nodes. Connect directly, or through a local proxy to log each request. Usage needs OpenCode 1.2 or later. |
| **Claude Code** | OpenAI-format upstreams are translated, and Anthropic upstreams are passed through. Smart routing switches models live. The full node catalog needs a restart. |
| **Claude Desktop** | Connects through a local HTTPS listener with its own key. Disconnecting restores the previous configuration. [Guide](docs/CLAUDE_DESKTOP_USER_GUIDE.md) |
| **Claude Science** | Runs in a local workspace with its own conversations, skills and MCP connectors. For personal study and research only. [Details](docs/CLAUDE_SCIENCE_INTEGRATION.md) |
| **DeepSeek Harness** | Chat, Responses, Anthropic Messages and Gemini nodes for the Web, Desktop or any local profile. Harness keeps the account sign-in; AIUsage only reads the balance. |
| **Pi** | Chat, Responses, Anthropic Messages and Gemini nodes, saved in `~/.pi/agent/models.json`. In `/model` they start with `aiusage-`. |
| **OpenClaw** | Same protocols, saved in `~/.openclaw/openclaw.json`. Comments and fallback models are kept. Set OpenClaw up once before adding nodes. |
| **Hermes** | Chat, Responses and Anthropic Messages nodes, saved in `~/.hermes/config.yaml`. Sessions and usage cover every named agent; nodes go to the default one. |
| **Global proxy** | One fixed local port per client, so sessions that are already open can change nodes and models at any time. AIUsage must keep running while it is on. LAN access is off by default. |

</details>

## CPA gateway

Turn several subscriptions into one local API with [CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI). Turn on a client and it shares the accounts. When one runs out, the next takes over. For any other tool, copy the address and key.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/gateway-still.webp">
  <img src="docs/images/gateway.webp" alt="Turn on Hermes in the gateway diagram of seven clients, look at the quota left in each account, open one whose sign-in expired, then see which account answered each request." width="100%">
</picture>

AIUsage installs, updates and rolls CPA back for you. It listens on this Mac only, unless you allow other devices. [Architecture and settings](docs/CLIPROXYAPI_INTEGRATION_DESIGN.md)

## Settings

Short pages, and a search box for when you can't remember where something is. Turn on alerts to hear when an account in use runs low, or when a day's spending passes your limit.

<table>
<tr>
<td width="50%" valign="top">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/images/settings-menu-dark.webp">
<img src="docs/images/settings-menu-light.webp" alt="Menu bar settings with a live preview, chosen accounts and spending" width="100%">
</picture>
<br><strong>Menu bar</strong><br>Choose what to show and see it in the preview. Drag accounts to reorder them.
</td>
<td width="50%" valign="top">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/images/settings-alerts-dark.webp">
<img src="docs/images/settings-alerts-light.webp" alt="Refresh intervals and alerts for low quotas and daily spending" width="100%">
</picture>
<br><strong>Refresh and alerts</strong><br>At most one alert per account and reset period.
</td>
</tr>
</table>

## Install

Requires macOS 14 or later, on Apple silicon or Intel.

With [Homebrew](https://brew.sh):

```bash
brew install --cask sylearn/tap/aiusage
```

Or download the `.dmg` from [Releases](https://github.com/sylearn/AIUsage/releases/latest) and drag AIUsage to Applications.

1. **Allow the first launch.** AIUsage isn't notarized by Apple, so macOS blocks it once. Open it, then go to **System Settings → Privacy & Security** and click **Open Anyway**.
2. Open **Subscriptions**, click **Add Account** and connect a service.
3. Pin an account to see its quota in the menu bar.

AIUsage updates itself after that. Account credentials are encrypted on your Mac, with the key in Keychain. Sessions, usage and calls are read on your Mac and never uploaded.

<sub>All screenshots use sample data.</sub>

## Acknowledgements

CPA gateway runs the official [`router-for-me/CLIProxyAPI`](https://github.com/router-for-me/CLIProxyAPI) release as an optional, separately updated local sidecar. CLIProxyAPI remains an independent upstream project under its own license; see [Third-Party Notices](THIRD_PARTY_NOTICES.md).

Product inspiration and implementation references include [`CodexBar`](https://github.com/steipete/CodexBar) and [`Quotio`](https://github.com/nguyenphutrong/quotio).

## Friendly Links

- [Linux.do Community](https://linux.do)

## License

[Apache License 2.0](LICENSE)
