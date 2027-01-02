# AIUsage Architecture

## Overview

AIUsage is a macOS-native SwiftUI application that monitors AI subscription quotas across multiple providers, runs four native proxy tracks, and can manage the official CLIProxyAPI binary as a separately updatable CPA Gateway sidecar. The codebase consists of two main modules: the **AIUsage app** (SwiftUI frontend + state management, proxy and CPA lifecycle) and the **QuotaBackend** SwiftPM package (provider engines, normalizers, proxy runtime).

## Directory Structure

```
AIUsage/
├── AIUsageApp.swift              # @main, scene setup, EnvironmentObject wiring
├── Models/
│   ├── AppState.swift            # Thin facade: UI navigation + coordinator references
│   ├── AppSettings.swift         # UserDefaults-backed preferences (ObservableObject)
│   ├── AccountStore.swift        # Account registry & credential management
│   ├── CLIProxyGatewayModels.swift # CPA settings/auth, native account identity, safe dedup plans, model/route identity
│   ├── ProviderModels.swift      # App-side ProviderData, alerts, etc.
│   ├── ProxyConfiguration.swift  # Proxy node config model (legacy, kept for compat) + NodeType / ProxyNodeFamily
│   └── NodeProfile.swift         # File-based node profile (_metadata + full settings.json)
├── Services/
│   ├── APIService.swift          # HTTP client for remote QuotaServer
│   ├── SecureAccountVault.swift  # Account registry; stored inside AccountCredentialStore's encrypted vault
│   ├── SystemProxyDetector.swift # Detects macOS system proxy (Codex no_proxy fix)
│   ├── CodexNoProxyFixer.swift   # Writes/removes managed route, API identity, and no_proxy block in ~/.codex/.env
│   ├── CLIProxyBinaryStore.swift # Versioned official CPA install, validation, activation and rollback
│   ├── CLIProxyConfigStore.swift # Surgical config merge that preserves CPA/user-owned fields
│   ├── CLIProxyManagementClient.swift # Typed loopback Management API and public model transport
│   ├── CLIProxyRuntimeController.swift # Sidecar lifecycle, health, LAN addresses and batched logs
│   ├── CLIProxyReleaseClient.swift # Official release discovery and asset selection
│   ├── ProviderAuthManager.swift # Auth flow orchestration (slim router)
│   └── ProviderAuth/
│       ├── ProviderAuthTypes.swift
│       ├── ProviderManagedImportStore.swift
│       ├── CLIExecutableResolver.swift
│       ├── LoginPhase.swift              # Shared login phase enum for all login coordinators
│       ├── CodexLoginCoordinator.swift   # Browser login (CLI subprocess in its own CODEX_HOME; Codex opens the browser)
│       ├── GeminiLoginCoordinator.swift  # Browser login (loopback OAuth)
│       ├── AntigravityLoginCoordinator.swift # Browser login (loopback OAuth)
│       ├── CopilotLoginCoordinator.swift # GitHub device flow
│       ├── KiroLoginCoordinator.swift    # AWS SSO device flow
│       ├── ProviderAuthCandidateDiscovery.swift
│       └── ProviderAuthParsing.swift
├── ViewModels/
│   ├── ProviderRefreshCoordinator.swift  # Refresh engine, timers, data pipeline
│   ├── ProviderActivationManager.swift   # CLI account switching and active account detection
│   ├── ProviderActivationManager+LoginFiles.swift # Finds an account's sign-in, keeps the one being replaced
│   ├── ProxyViewModel.swift              # Proxy node lifecycle (dual track: Claude + Codex) & process management
│   ├── CodexConfigManager.swift          # ~/.codex/config.toml surgical merge + backup/restore
│   ├── NodeProfileStore.swift            # File-based profile CRUD (~/.config/aiusage/profiles/)
│   ├── AgentNodeCatalog.swift            # Nodes of Harness / Pi / OpenClaw / Hermes, read from their own config
│   ├── AgentRouter.swift                 # "Use this node and model": client default or global proxy
│   ├── ClientModelLists.swift            # Models of the providers a client ships with, asked from the client
│   ├── AgentGlobalProxyAdapter.swift     # Their global proxy tracks
│   ├── AgentProxyUsageStore.swift        # Usage per node: session ledgers + proxy logs
│   ├── AgentLinkStore.swift              # API provider → Pi / OpenClaw / Hermes node links
│   ├── CLIProxyGatewayManager.swift       # CPA install/update, accounts, model catalog and proxy distribution
│   ├── ClientRestartCenter.swift         # What a client still needs after a config change: restart notices and button, or a short hint (rules: QuotaBackend/Clients)
│   └── ClaudeSettingsManager.swift       # ~/.claude/settings.json full write + backup/restore
└── Views/
    ├── ContentView.swift           # NavigationSplitView shell; routes AppSection → detail view
    ├── AgentUsageViews.swift       # Usage summary and per-node totals on the Harness, Pi, OpenClaw and Hermes pages
    ├── ClientRestartViews.swift    # Restart notices and hints: main window bottom bar + menu bar panel
    ├── SidebarNavigation.swift     # Single source of truth for sidebar nav items (drives ContentView list + Settings visibility toggles)
    ├── DashboardView.swift         # Main dashboard
    ├── ProviderCard.swift          # Rich quota card UI
    ├── ProvidersView.swift         # Subscriptions (.accounts) + API Providers (.apiProviders) — split of legacy "Providers"
    ├── GatewayView.swift           # CPA page shell: header, power switch, notices, four tabs
    ├── GatewayOverview.swift       # Accounts → gateway → clients diagram, addresses, model catalog
    ├── GatewayAccounts.swift       # Account list, rows and inspector (data: ViewModels/GatewayPoolModel.swift)
    ├── GatewayTrafficView.swift    # Request records (shares ProxyTrafficBoard with the proxy pages)
    ├── GatewaySettings.swift       # Running, account order, network, keys, versions, log
    ├── GatewayAddAccount.swift     # Add-account sheet; GatewayImport.swift imports sign-in files
    ├── AgentManagementView.swift   # Pi / OpenClaw / Hermes page (config access: AgentTools/AgentProfile.swift)
    ├── AgentNodeList.swift         # Node list shared by Harness, Pi, OpenClaw and Hermes
    ├── AgentAccountsSection.swift  # Subscriptions signed in to those clients (API keys are nodes, see AgentTools/AgentKeySources.swift)
    ├── AgentGlobalProxySection.swift
    ├── NodeEditorSheet.swift       # Node editor shared by Harness, Pi, OpenClaw and Hermes
    ├── CallAnalyticsView.swift     # "Call Analytics" entry (proxy request inspection)
    ├── StatsHubView.swift          # "Usage Stats" entry (thin wrapper over ProxyStatsView)
    ├── ProxyManagementView.swift   # Proxy node list (family-filtered: .claude / .codex) + gesture drag-to-reorder
    ├── CodexProxyManagementView.swift # Codex proxy menu (wraps ProxyManagementView(family: .codex))
    ├── OpenCodeManagementView.swift # OpenCode proxy menu (node list + resolved config takeover; JSONC-preserving editor)
    ├── CodexProxyEditorView.swift  # Codex node editor (single model)
    ├── SystemProxyWarningBanner.swift # System-proxy notice in Codex menu
    ├── ProxyStatsView.swift        # Proxy usage statistics (family-aware)
    ├── SettingsView.swift          # Settings shell and search (pages: SettingsPages / SettingsMenuBar / SettingsDevices; rows: SettingsKit)
    ├── JSONRawEditorView.swift     # Raw JSON editor for node profiles
    ├── SettingsVisualEditorView.swift # Visual settings.json editor
    ├── ProfileExportView.swift     # Batch profile export UI
    ├── ProviderAccountEditorView.swift # "Connect account" sheet (per provider)
    ├── ProviderLoginStatusCard.swift   # Unified login card shared by all 5 login flows
    └── ...

QuotaBackend/Sources/
├── QuotaBackend/
│   ├── ProviderProtocol.swift    # Core protocols & types
│   ├── Engine/
│   │   ├── ProviderEngine.swift          # Concurrent provider orchestration
│   │   ├── ProviderRegistry.swift        # Static provider list
│   │   ├── AccountCredentialStore.swift  # Credential vault (one SealedStore entry)
│   │   ├── SealedStore.swift             # Encrypted files; master key via /usr/bin/security
│   │   └── BrowserDiscovery.swift        # Browser profile helpers
│   ├── Clients/
│   │   ├── ClientConfigHistory.swift    # Digest of each client's config before and after every write; decides whether a running client is current, needs a new session or needs a restart
│   │   └── ClientProcesses.swift        # Running clients, their start time and host app
│   ├── Providers/
│   │   ├── ClaudeProvider.swift         # Claude proxy usage archive reader
│   │   ├── CodexProvider.swift          # OpenAI Codex API (multi-workspace)
│   │   ├── CodexCostProvider.swift      # Codex proxy archive + non-proxy JSONL token ledger
│   │   ├── CopilotProvider.swift        # GitHub Copilot
│   │   ├── CursorProvider.swift         # Cursor IDE
│   │   ├── GeminiProvider.swift         # Google Gemini CLI
│   │   ├── DroidProvider.swift          # Droid (+API, +Auth, +Helpers, +Parsing)
│   │   ├── KimiProvider.swift           # Kimi Code subscription (/usages: weekly + rate-limit windows)
│   │   ├── KiroProvider.swift           # Kiro (+Auth, +Parsing)
│   │   ├── MiniMaxProvider.swift        # MiniMax Token Plan (/token_plan/remains: 5h + weekly)
│   │   ├── WarpProvider.swift           # Warp
│   │   └── AntigravityProvider.swift    # Antigravity (multi-workspace)
│   ├── Normalizer/
│   │   ├── UsageNormalizer.swift        # Raw → ProviderSummary + DashboardOverview
│   │   ├── UsageNormalizer+<Provider>.swift  # Per-provider normalizers (11 files)
│   │   └── ProviderSummary.swift        # Normalized summary structs
│   ├── ClaudeProxy/
│   │   ├── Canonical/             # Unified middle layer (production pipeline)
│   │   ├── Runtime/               # Proxy service, upstream client (+ CodexProxyConfiguration/Service)
│   │   ├── Conversion/            # Legacy converters (reference impl)
│   │   ├── Models/                # API model definitions
│   │   └── Utilities/             # SSE encoder
│   └── Utilities/
│       └── DateFormatting.swift   # Shared formatters (SharedFormatters, DateFormat)
└── QuotaServer/
    ├── main.swift                          # CLI entry point (PROXY_TARGET=codex selects Codex proxy)
    ├── QuotaHTTPServer.swift               # NWListener HTTP server + StreamingResponse
    ├── QuotaHTTPServer+ClaudeProxy.swift   # Claude API routing & streaming bridge
    ├── QuotaHTTPServer+CodexProxy.swift    # Codex /v1/responses + /v1/models faithful passthrough
    └── QuotaHTTPServer+Passthrough.swift   # Anthropic passthrough proxy
```

## Singleton Architecture

```mermaid
graph TD
    AppState["AppState (facade)"] --> AppSettings
    AppState --> AccountStore
    AppState --> RefreshCoordinator["ProviderRefreshCoordinator"]
    AppState --> ActivationManager["ProviderActivationManager"]
    GatewayManager["CLIProxyGatewayManager"] --> GatewayRuntime["CLIProxyRuntimeController"]
    GatewayManager --> AccountStore

    RefreshCoordinator --> AccountStore
    RefreshCoordinator --> AppSettings
    RefreshCoordinator --> Engine["ProviderEngine"]
    ActivationManager --> AccountStore
    ActivationManager --> AppSettings
```

| Singleton | Responsibility |
|-----------|---------------|
| **AppState** | UI navigation state, selected providers, read-through forwarding, `objectWillChange` aggregation |
| **AppSettings** | UserDefaults-backed preferences: theme, language, refresh intervals, backend mode |
| **AccountStore** | Account registry, credential lifecycle, normalization/dedup, vault persistence |
| **ProviderRefreshCoordinator** | Refresh timers, `ProviderEngine` orchestration, local/remote fetch, data merging |
| **ProviderActivationManager** | CLI active account detection (Codex/Gemini), auth file I/O |
| **CLIProxyGatewayManager** | CPA release lifecycle, account-pool operations, manifest/native-identity reconciliation, canonical model catalog, provider plugin management and distribution into existing proxy tracks |
| **CLIProxyRuntimeController** | CPA process/config/secret lifecycle, loopback health checks, optional LAN addresses and throttled diagnostic logs |

The core provider singletons forward `objectWillChange` to `AppState`. CPA views observe `CLIProxyGatewayManager.shared` and `CLIProxyRuntimeController.shared` directly so frequent runtime/model updates do not invalidate the entire app shell.

## Data Flow: Provider Refresh

```mermaid
sequenceDiagram
    participant UI as View
    participant AS as AppState
    participant RC as RefreshCoordinator
    participant ENG as ProviderEngine
    participant P as Provider
    participant N as UsageNormalizer

    UI->>AS: refreshAllProviders()
    AS->>RC: refreshAllProviders()
    RC->>RC: set isRefreshingAllProviders
    RC->>ENG: fetchAll(ids:)
    ENG->>P: fetch(credential:)
    P-->>ENG: ProviderUsage
    ENG->>N: normalize(usages:)
    N-->>ENG: [ProviderSummary] + DashboardOverview
    ENG-->>RC: results
    RC->>RC: merge providers, reconcile AccountStore
    RC-->>AS: objectWillChange
    AS-->>UI: SwiftUI re-render
```

## Main Navigation & Sidebar (v0.11+)

The main window is a `NavigationSplitView` (`ContentView`) whose sidebar is driven by a single
source of truth — `SidebarNavigation` (`Views/SidebarNavigation.swift`). That same model also feeds
the **Settings → General** sidebar-visibility toggles, so item titles/icons/order never drift between
the two places.

**`AppSection`** (`Models/AppSettings.swift`) is the selected-section enum. The legacy single
`providers` entry was split into two sections in v0.11; its old rawValue (`"providers"`) is retained
**only** for migrating persisted state (hidden flags etc.) and is no longer a valid section.

| Section (`AppSection`) | Sidebar title (EN / 中文) | Detail view | Pinned? |
|------------------------|---------------------------|-------------|---------|
| `.dashboard`            | Dashboard / 仪表盘          | `DashboardView` | ✅ always |
| `.providerAccounts`     | Subscriptions / 订阅账号     | `ProvidersView(category: .accounts)` | hideable |
| `.subscriptionGateway`  | CPA Gateway / CPA 网关       | `GatewayView` | hideable |
| `.apiProviders`         | API Providers / API 提供商   | `ProvidersView(category: .apiProviders)` | hideable |
| `.codexProxyManagement` | Codex Proxy / Codex 代理     | `CodexProxyManagementView` | hideable |
| `.opencodeManagement`   | OpenCode Proxy / OpenCode 代理 | `OpenCodeManagementView` | hideable |
| `.proxyManagement`      | Claude Code Proxy / Claude Code 代理 | `ProxyManagementView` | hideable |
| `.harnessManagement`    | DeepSeek Harness            | `HarnessManagementView` | hideable |
| `.piManagement` / `.openClawManagement` / `.hermesManagement` | Pi / OpenClaw / Hermes | `AgentManagementView(client:)` | hideable, shown once found (`AgentPresence`) |
| `.costTracking`         | Usage Stats / 用量统计       | `StatsHubView` | hideable |
| `.callAnalytics`        | Call Analytics / 调用分析    | `CallAnalyticsView` | hideable |
| `.inbox`                | Inbox / 消息                | `InboxView` (unread badge) | hideable |
| `.settings`             | Settings / 设置             | `SettingsView` | ✅ always |

- **Grouping**: an untitled block (dashboard → API providers), then “Tools & Stats / 工具与统计”
  (`SidebarNavigation.insights`: tool library, usage stats, call analytics), then “Proxies / 代理”
  with one item per client. These render above a divider;
  `SidebarNavigation.secondary` (inbox + settings) below it.
- **Three independent proxy entries**: Claude Code / Codex / OpenCode each get their own sidebar item
  (brand icon), matching the three independent proxy tracks (see Proxy Subsystem).
- **User-hideable visibility**: every item except Dashboard and Settings (`isHideable == false`) can be
  hidden via right-click → Hide or Settings → General. Hidden sections live in
  `AppSettings.hiddenSidebarSections` (UserDefaults). Hiding the current section falls back to Dashboard.
- The macOS **menu-bar** surface (`MenuBarView`, status item) is a separate entry point that reuses the
  same `AppState` data and can deep-link back into these sections via `AppState.presentMainWindow(section:)`.

## CPA Gateway Subsystem (v0.14+)

Detailed lifecycle, security, account synchronization, model identity and UI decisions live in [CLIPROXYAPI_INTEGRATION_DESIGN.md](CLIPROXYAPI_INTEGRATION_DESIGN.md).

CPA is a managed upstream gateway, not a replacement for the Codex, Claude Code, OpenCode or Claude Science proxy tracks. AIUsage installs signed/ad-hoc-validated official release assets into versioned directories, keeps the active version behind a `current` symlink, writes only owned config paths, and can promote or roll back CPA without an AIUsage update.

The live model catalog intentionally separates three concepts:

- **logical model** — the canonical row shown once in Overview;
- **vendor brand** — resolved from model metadata/identity, never from the API format used to reach it;
- **route ID** — the exact OpenAI, Anthropic or Gemini identifier shown in the model detail sheet.

Known CPA compatibility aliases are collapsed into one logical entry while every protocol-specific route ID remains available. Account candidate discovery, compatibility checks and credential-file conversion run outside SwiftUI rendering; published snapshots are indexed in memory. CPA stdout/stderr is redacted off the main actor and published in 200 ms batches, removing the two high-frequency render invalidation paths that previously delayed top-level tab selection. Explicit full account reconciliation remains an asynchronous management operation rather than a render-time task.

CPA account reconciliation uses provider-native identity instead of display email or imported-file path. Codex identity is the normalized ChatGPT account/workspace ID plus a user discriminator (`chatgpt_user_id`, explicit `user_id`, then JWT `sub`); plan and email remain display metadata, so a plan upgrade does not create another identity while two workspaces for one email stay separate. Antigravity identity is project ID plus normalized email, preserving multiple projects for one Google account. Keys are provider-prefixed SHA-256 digests of those non-secret claims and never include tokens or the AIUsage credential ID. Incomplete or contradictory claims are weak identities and are never automatically merged. The Accounts UI exposes plan/workspace or project summaries so visually identical emails remain understandable.

`account-sync-manifest.json` keeps the existing schema version compatible by decoding its new optional native-identity key with `decodeIfPresent`. A missing manifest starts empty; an existing manifest that is malformed, unsupported, or internally invalid marks reconciliation unhealthy and blocks sync writes, record migration, and destructive cleanup. Legacy provider/credential/file-name linkage remains a compatibility fallback only.

Historical `aiusage-*.json` convergence is deliberately fail-closed. A pure plan accepts only strong native identity plus strong AIUsage ownership, then requires every copy to have the same destructive safety fingerprint: a SHA-256 refresh-token lineage and the same persistent CPA settings (`disabled`, `note`, `priority`, `websockets`, and other non-volatile fields). Access/id tokens, expiry/timestamp fields, request counters, and the AIUsage marker are excluded. Different or missing fingerprints produce a visible retained-conflict count and no deletion. Before execution, canonical and duplicate payloads are downloaded and checked again; rollback payloads live only in memory for that operation and are released afterward. AIUsage intentionally creates no second on-disk OAuth backup directory.

LAN mode binds the CPA data listener to all interfaces only after explicit opt-in. `remote-management.allow-remote` remains disabled, the management key is separate and never shown, and AIUsage itself always calls management and health endpoints through loopback.

## Proxy Subsystem

详细架构文档见 [PROXY_ARCHITECTURE.md](PROXY_ARCHITECTURE.md)。
Claude Code / Codex 的用量统计、计费、缓存和归档口径见 [USAGE_AND_BILLING.md](USAGE_AND_BILLING.md)。

三条相互独立、可同时激活的代理面（各有独立的侧边栏入口与激活状态）：

- **Claude Code 轨道**（`.anthropicDirect` / `.openaiProxy`）：写 `~/.claude/settings.json`。由 `ProxyViewModel` 用 `activatedConfigId` 跟踪。
- **Codex 轨道**（`.codexProxy`）：写 `~/.codex/config.toml`（`CodexConfigManager` 外科式合并），详见 PROXY_ARCHITECTURE.md「Codex 代理」章。由 `ProxyViewModel` 用 `activatedCodexConfigId` 跟踪。Claude/Codex 互斥仅限同家族 `ProxyNodeFamily`。
- **OpenCode 轨道**：由 `OpenCodeNodeStore` + `OpenCodeConfigManager` 独立管理（不经 `ProxyViewModel`），通过 `OpenCodeConfigResolver` 按 OpenCode 的真实顺序合并全局 `config.json → opencode.json → opencode.jsonc`，并报告 `OPENCODE_CONFIG`、`OPENCODE_CONFIG_DIR`、`OPENCODE_CONFIG_CONTENT` 等后续层；接管期间使用 durable session 固定管理目标，`JSONCEditor` 做局部文本更新并保留用户注释。

**Process lifecycle** (managed by `ProxyViewModel` + `ProxyRuntimeService`):

1. User activates a proxy node in the UI
2. `ProxyViewModel` executes transactional activation:
   - Loads full settings from `NodeProfileStore` profile (v0.5.0+) or legacy `ProxyConfiguration`
   - **Claude track**: writes complete `~/.claude/settings.json` via `ClaudeSettingsManager.writeFullSettings()` (auto-backup to `settings.backup.json`)
   - **Codex track**: spawns `QuotaServer(PROXY_TARGET=codex)`, then injects `model_provider = "openai"` + `forced_login_method = "api"` + local `openai_base_url` into `~/.codex/config.toml`; the ChatGPT identity is stashed while a proxy-only `auth.json` and `.env` block route the client to QuotaServer
   - Spawns `QuotaServer` process (via `ProxyRuntimeService`)
   - Persists `activatedConfigId` / `activatedCodexConfigId` only after all steps succeed
3. Pipes stdout/stderr, parses `PROXY_LOG:` JSON lines for stats. Stats ingestion is main-thread-light:
   cache invalidation + `objectWillChange` are throttled to 0.5s, and all persistence (log shards,
   statistics, usage archive) is encoded and written on a background serial queue (`ProxyPersistence.queue`)
4. On deactivation: kills process, restores `settings.json` / `config.toml` (+ `.env`) from backup, rolls back state

**Proxy modes**:
- **OpenAI Convert** (Claude track): Claude API → Canonical Middle Layer → OpenAI `chat/completions` or `responses` → upstream
- **Anthropic Passthrough** (Claude track): Transparent forwarding with token usage logging
- **Codex Faithful Passthrough**: OpenAI Responses inbound forwarded verbatim to an OpenAI-compatible upstream (no Canonical rewrite; only model + auth adjusted)

**Conversion pipeline**: Claude-track protocol conversion goes through a Canonical Middle Layer (see [CANONICAL_MIDDLE_LAYER_DESIGN.md](CANONICAL_MIDDLE_LAYER_DESIGN.md)). The Codex track is passthrough-only in Phase B.

## Storage Locations

| Location | Content |
|----------|---------|
| **UserDefaults** | App preferences, selected providers, hidden sidebar sections, stats |
| `~/Library/Application Support/AIUsage/Vault/accounts.sealed` (owned by `AccountCredentialStore`) | AES-GCM encrypted: provider credentials (cookies, tokens, API keys) **plus** the account registry (emails, notes, IDs) as an auxiliary blob. `share-host-token`, `share-remote-token` and `cpa-client-keys` are separate files next to it. Written only through `SealedStore`; Debug builds use `Vault-<bundle id>`, and QuotaServer, tests and scripts get an in-memory store. |
| `~/Library/WebKit/com.aiusage.desktop/WebsiteDataStore/<UUID>/` (managed by WebKit) | One browser session per Grok Build account signed in through the built-in browser. Its token lasts an hour, so `WebSessionKeeper` opens the site in the background to renew it. The credential's `webStore` metadata names the session; deleting the account clears it. |
| **Keychain** `com.aiusage.desktop.vaultKey` | The one master key for the vault, created and read through `/usr/bin/security` so updates never prompt ([why](RELEASE_PLAYBOOK.md#为什么密钥交给系统工具保管)). Items written before 0.21.0 are moved into the vault on first read and deleted on the following launch. |
| `~/.config/aiusage/profiles/*.json` | Node profile files (`_metadata` + full `settings.json` content) |
| `~/.claude/settings.json` | Claude Code configuration (full replacement on activation) |
| `~/.claude/settings.backup.json` | Backup of `settings.json` before activation |
| `~/.config/aiusage/proxy-logs/proxy-logs-YYYY-MM-DD.json` | Short-retention proxy request log shards |
| `~/.config/aiusage/usage-archive/proxy-usage-claude-v1.json` | Claude proxy daily usage archive; token/cost fields are frozen when requests are logged |
| `~/.config/aiusage/usage-archive/proxy-usage-codex-v1.json` | Codex proxy daily usage archive; same frozen-cost semantics |
| `~/.codex/config.toml` | Codex configuration; activation keeps the permanent built-in `openai` provider and injects managed `forced_login_method=api` + local `openai_base_url` routing (chmod 0600) |
| `~/.codex/config.toml.aiusage.bak` | Backup of `config.toml` before injection (backup-as-source-of-truth; removed on restore) |
| `~/.codex/auth.json` / `~/.codex/auth.json.aiusage.bak` | Live proxy-only API identity / stashed ChatGPT account identity; restored transactionally on deactivation |
| `$XDG_CONFIG_HOME/opencode/config.json`、`opencode.json`、`opencode.jsonc`（默认 `~/.config/opencode/`） | OpenCode 全局配置层；三者按顺序深合并。AIUsage 只管理最高优先级的专用 `opencode.json[c]` 层，`config.json` 只读；编辑器保持 JSONC 注释与排版 |
| `~/.config/aiusage/opencode-takeover.json` + `opencode-takeover-backup/` | Durable takeover session：固定目标路径、原文快照、哈希、权限和恢复状态；外部修改时 fail-closed，用户明确选择后才接受或丢弃 |
| `~/.codex/.env` | Managed local `OPENAI_BASE_URL`, proxy client key, and optional loopback `no_proxy`; removed on deactivation |
| `~/Library/Application Support/AIUsage/CLIProxyAPI/` | CPA versioned binaries, `current` symlink, preserved `config.yaml`, auth directory, stable plugin data, settings and account-sync manifest. Duplicate-auth rollback payloads are memory-only; no second token-bearing backup directory is created. |
| `~/Library/Application Support/AIUsage/CLIProxyAPI/account-sync-manifest.json` | Mode, file linkage, optional provider-prefixed native-identity digest, timestamps and one-way content fingerprints; never credential JSON or token material. Existing v1 records without native identity remain readable. |
| Credential vault (`CLIProxySecretStore`) | Separate CPA client and management keys; management key is never displayed or reused as a client credential |
| `~/.codex/sessions/**/*.jsonl`, `~/.codex/archived_sessions/**/*.jsonl` | Codex mixed account/API session logs; proxy archive coverage is subtracted before the remainder enters the non-proxy token track (overridable via `$CODEX_HOME`) |
| `~/.config/aiusage/codex-session-provider-migration-v1.json` | Journal/cutoff map for the one-time in-place migration of AIUsage-owned `aiusage-proxy` rollout metadata to built-in `openai` |
| `~/Library/Caches/AIUsage/codex-cost-file-cache-v*.json` | CodexCostFileScanCache — per-file scan results, keyed on size + mtime so reopened sessions skip re-parsing |
| `~/.config/aiusage/usage-archive/codex-non-proxy-usage-v*.json` | CodexNonProxyUsageArchiveStore — frozen per-day non-proxy token totals; today is recomputed, previous days are immutable |
| `~/.config/aiusage/usage-archive/codex-subscription-usage-v*.json` | Legacy Codex non-proxy archive path; read once and migrated to `codex-non-proxy-usage-v*.json` |

## Supported Providers

| ID | Provider | Channel | Auth Method |
|----|----------|---------|-------------|
| codex | Codex (OpenAI) | CLI | `codex login` flow (system browser) |
| copilot | GitHub Copilot | IDE | GitHub device flow |
| cursor | Cursor | IDE | Browser session |
| antigravity | Antigravity | IDE | Google OAuth (loopback) |
| kiro | Kiro | IDE | AWS SSO device flow |
| warp | Warp | IDE | Auth file |
| gemini | Gemini CLI | CLI | Google OAuth |
| kimi | Kimi Code | CLI | API key (`sk-…`, manual paste or `~/.kimi/config.toml`) |
| minimax | MiniMax Token Plan | CLI | Subscription key (`sk-cp-…`, manual paste) |
| droid | Droid | CLI | Browser session / API |
| claude | Claude Code | Local | AIUsage Claude proxy usage archive |
| codex-cost | Codex | Local | Codex proxy archive + token-only non-proxy session logs |

## Account Login Flow (v0.7.1+)

Five providers use an interactive sign-in flow driven by a dedicated `*LoginCoordinator`
(Codex / Gemini / Antigravity browser-loopback, Copilot / Kiro device-code). They share:

- **`LoginPhase`** (Service layer, `ProviderAuth/LoginPhase.swift`): the single phase enum
  (`idle / launching / waitingForBrowser / waitingForCompletion / succeeded / failed`) every
  coordinator publishes. Coordinators never auto-open an embedded WebView — they open the
  **system browser** via `NSWorkspace`, matching native macOS sign-in behavior.
- **`ProviderLoginStatusCard`** (View layer): one card UI reused by all five sections. The
  view maps `LoginPhase` + the editor's `errorMessage`/`isWorking` into a single
  `ProviderLoginVisualState` where **error always wins over success** and the account-import
  step shows a distinct `connecting` state. This removes the previous bug where a green
  "completed" badge and a red error could appear at once.

`coordinator.phase == .succeeded` only means the browser/device step finished; the account is
actually connected by the subsequent `importCandidate` step in `ProviderAccountEditorView+Actions`.

## Switching Accounts

Switching writes an account's sign-in into the CLI's own file. The same account may have several copies on disk, so
`CodexLoginFiles` (QuotaBackend) and `ProviderActivationManager+LoginFiles.swift` look for files by **who they belong to**, not by where they should be.

| File | Present when |
|------|--------------|
| `AuthImports/codex/*.json` | AIUsage saved the account |
| `~/.codex/auth.json` | Codex is signed in; the CLI rotates its tokens |
| `~/.codex/auth.json.aiusage.bak` | A proxy is active and the user's sign-in was moved aside |
| `~/.codex/auth.json.bak` | The replaced sign-in is not in AIUsage (API key, hidden or removed account) |

- Take the newest copy whose workspace and user match. Trusting only the path in the credential record reports "not found" while the sign-in sits in `auth.json`.
- Keep the outgoing sign-in before overwriting it: update its saved copy, or save it if there is none. `.bak` only holds what AIUsage did not save.
- Refresh tokens work once, so a refresh updates every copy. Each write re-checks the account and never replaces a newer sign-in.
- An API key is not a sign-in: never query quota with it, and never save it as an account.
- While a browser sign-in is pending, only its own `CODEX_HOME` counts. `~/.codex/auth.json` may change at any time and belongs to the old account.
- Gemini tokens do not rotate, but `~/.gemini/oauth_creds.json` changes owner with every switch, so match the email before using it.

## Main Window Title Bar

The main window hides its title bar, so scrolled content would pass under the window buttons. `coversTitleBar(_:)` covers that strip for whichever column sits under them: the sidebar, or the page when the sidebar is collapsed or Privacy Mode is on.

## Auto-Update UX (v0.7.2+)

`SparkleController` (`AIUsageApp.swift`) wraps Sparkle with a launch-time silent probe
(`checkForUpdateInformation()`) and Sparkle 2 **gentle reminders** (`SPUStandardUserDriverDelegate`).
Scheduled/background update discovery never steals focus with a modal; instead it publishes
`availableUpdateVersion`. The sidebar footer (`SidebarFooterView` in `ContentView.swift`) always shows
the current `vX.Y.Z` in the bottom-left and reveals an animated "Update available" pill when a new
version is found. Clicking it runs the standard Sparkle flow (release notes → install → auto relaunch).

## CI/CD

Single GitHub Actions workflow (`.github/workflows/release.yml`):
- **Trigger**: push tag `v*.*.*` or manual dispatch
- **Regression gates**: QuotaBackend tests, Claude proxy regression, Claude Science auth regression, and the deterministic offline CPA updater/runtime regression
- **Steps**: checkout → validate version consistency (Info.plist + project.pbxproj + tag) → SPM resolve → regression gates → build universal release → sign with Sparkle → upload DMG/ZIP → publish GitHub Release → update appcast.xml

**Version must match in three places**: `Info.plist` (CFBundleShortVersionString + CFBundleVersion), `project.pbxproj` (MARKETING_VERSION), and Git tag.

## Settings UI Architecture (v0.5.1+)

The `SettingsView` uses a **sidebar navigation + content area** two-column layout with 7 categories:

| Category | Content |
|----------|---------|
| **General** | Language, theme, display currency, launch at login, hide dock icon, minimize to tray on close (#39), keep running in background, sidebar item visibility toggles |
| **Data & Refresh** | Backend mode (local/remote), remote host/port/token, "Share with other devices" (in-app read-only quota snapshot server, `QuotaShareServer`, token + Tailscale/LAN-only), provider/CC auto-refresh intervals |
| **Menu Bar** | Quota account pinning, cost source pinning + per-source config |
| **Card Appearance** | Quota card style (bar/ring/segments), progress meaning (remaining/used), preview |
| **Proxy** | Auto-start proxy on launch, proxy log retention |
| **Notifications** | Enable notifications, low quota alert threshold, Claude Code daily cost alert |
| **About** | Version, automatic updates, check for updates, GitHub link |

Menu bar display is hardcoded to `iconAndMetric` mode with `both` (quota% + cost) metric type. The settings sidebar navigation state is managed by a `SettingsCategory` enum.
