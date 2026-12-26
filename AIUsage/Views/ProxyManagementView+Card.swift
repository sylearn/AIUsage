import SwiftUI
import QuotaBackend

// MARK: - Configuration Card (Equatable)

enum ClaudeCodeNodeRoute: Equatable {
    case direct
    case gateway
}

struct ClaudeNodeUsage: Equatable {
    var codeRoute: ClaudeCodeNodeRoute?
    var codeRunning = false
    var desktop = false
    var desktopRunning = false
    var science = false
    var scienceRunning = false

    static let none = ClaudeNodeUsage()
    var isEmpty: Bool { codeRoute == nil && !desktop && !science }
}

enum CodexNodeRoute: Equatable {
    case direct
    case gateway
}

struct CodexNodeUsage: Equatable {
    var route: CodexNodeRoute?
    var running = false

    static let none = CodexNodeUsage()
    var isEmpty: Bool { route == nil }
}

/// Standalone Equatable View so SwiftUI can skip re-rendering cards whose inputs haven't changed.
/// When `selectedConfigId` changes, only the previously-selected and newly-selected cards re-render;
/// the rest are skipped entirely. Same optimization applies during drag-and-drop state changes.
struct ConfigurationCardView: View, Equatable {
    let config: ProxyConfiguration
    let isActive: Bool
    let isProxyOnlyRunning: Bool
    let isRuntimeManuallyHeld: Bool
    let showsActivationControl: Bool
    let isBusy: Bool
    let isActivationManaged: Bool
    let claudeUsage: ClaudeNodeUsage
    let codexUsage: CodexNodeUsage
    let deletionBlockReason: String?
    let isSelected: Bool
    let statsRequests: Int
    let statsSuccessRate: Double
    let recentRate: OutputRate?
    let lastRequestAt: Date?
    let connectivityState: ProxyConnectivityTestState?

    var handle: NodeDragHandle?
    var onToggleActivation: () -> Void = {}
    var onToggleProxyOnly: () -> Void = {}
    var onCopyLaunchCommand: () -> Void = {}
    var onTestConnectivity: () -> Void = {}
    var onEdit: () -> Void = {}
    var onDelete: () -> Void = {}
    var onDuplicate: () -> Void = {}
    var onSelectDefaultModel: (String) -> Void = { _ in }
    var onToggleSelection: () -> Void = {}

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.config == rhs.config &&
        lhs.handle?.isEnabled == rhs.handle?.isEnabled &&
        lhs.isActive == rhs.isActive &&
        lhs.isProxyOnlyRunning == rhs.isProxyOnlyRunning &&
        lhs.isRuntimeManuallyHeld == rhs.isRuntimeManuallyHeld &&
        lhs.showsActivationControl == rhs.showsActivationControl &&
        lhs.isBusy == rhs.isBusy &&
        lhs.isActivationManaged == rhs.isActivationManaged &&
        lhs.claudeUsage == rhs.claudeUsage &&
        lhs.codexUsage == rhs.codexUsage &&
        lhs.deletionBlockReason == rhs.deletionBlockReason &&
        lhs.isSelected == rhs.isSelected &&
        lhs.statsRequests == rhs.statsRequests &&
        lhs.statsSuccessRate == rhs.statsSuccessRate &&
        lhs.recentRate == rhs.recentRate &&
        lhs.lastRequestAt == rhs.lastRequestAt &&
        lhs.connectivityState == rhs.connectivityState
    }

    // MARK: - Activation Labels
    // Codex 节点写 ~/.codex/config.toml，Claude 家族节点写 ~/.claude/settings.json，文案按目标区分。

    /// 选中态跟随所在页面的客户端，协议色只用于协议标签。
    private var tint: Color { config.nodeType.isCodex ? ProxyTint.codex : ProxyTint.anthropic }

    private var protocolTint: Color {
        switch config.nodeType {
        case .anthropicDirect: ProxyTint.anthropic
        case .openaiProxy: config.openAIUpstreamAPI == .responses ? ProxyTint.codex : ProxyTint.openAI
        case .codexProxy: ProxyTint.codex
        }
    }

    private var protocolName: String {
        switch config.nodeType {
        case .anthropicDirect: ProxyProtocolName.anthropic
        case .openaiProxy: config.openAIUpstreamAPI == .responses ? ProxyProtocolName.responses : ProxyProtocolName.chat
        case .codexProxy: ProxyProtocolName.responses
        }
    }

    private var upstreamURL: String {
        config.nodeType == .anthropicDirect ? config.anthropicBaseURL : config.normalizedUpstreamBaseURL
    }

    private var balanceTarget: APIKeyBalanceTarget? {
        APIKeyBalanceTarget(
            baseURL: config.nodeType == .anthropicDirect ? config.anthropicBaseURL : config.upstreamBaseURL,
            apiKey: config.nodeType == .anthropicDirect ? config.anthropicAPIKey : config.upstreamAPIKey)
    }

    private var targetName: String { config.nodeType.isCodex ? "Codex" : "Claude Code" }

    private var productRuntimeOwners: [String] {
        var owners: [String] = []
        if claudeUsage.codeRoute == .gateway { owners.append("Code") }
        if claudeUsage.desktop { owners.append("Desktop") }
        if claudeUsage.science { owners.append("Science") }
        return owners
    }

    private var runtimeStopIsProductOwned: Bool {
        !showsActivationControl && isProxyOnlyRunning && !isRuntimeManuallyHeld && !productRuntimeOwners.isEmpty
    }

    /// 有接入开关时开关管接入，否则（Claude 节点页）管节点运行时。
    private var isOn: Bool { showsActivationControl ? isActive : isProxyOnlyRunning }

    private var toggleHelp: String {
        guard !showsActivationControl else {
            if isActivationManaged { return L("Claude Code is managed by Code Gateway", "Claude Code 正由 Code 网关管理") }
            return isActive ? L("Disconnect \(targetName)", "断开 \(targetName)") : L("Apply to \(targetName)", "接入 \(targetName)")
        }
        if runtimeStopIsProductOwned {
            let owners = productRuntimeOwners.joined(separator: " · ")
            return L("This node is currently used by \(owners)", "该节点正由 \(owners) 使用")
        }
        return isProxyOnlyRunning
            ? L("Turn off this node", "关闭节点")
            : L("Turn on this node for Code, Desktop and Science", "开启节点，供 Code、Desktop 与 Science 使用")
    }

    // MARK: - Models

    private var libraryModels: [String] { config.modelCatalog.models.filter { !$0.isEmpty } }

    /// 当前生效模型：Codex = config.toml 的 model；Claude 家族 = settings.json 的 model。
    private var currentModel: String { config.nodeType.isCodex ? config.codexModel : config.defaultModel }

    /// 当前模型不在目录中（手输的自定义名）时补到首位，避免选中态丢失。
    private var modelOptions: [String] {
        currentModel.isEmpty || libraryModels.contains(currentModel) ? libraryModels : [currentModel] + libraryModels
    }

    var body: some View {
        ProxyNodeRow(
            content: .init(
                name: config.name,
                upstream: upstreamURL,
                endpoint: proxyHostLabel(upstreamURL),
                protocolName: protocolName,
                protocolTint: protocolTint,
                badges: badges,
                metrics: metrics,
                models: modelOptions,
                currentModel: currentModel.nilIfBlank,
                tint: tint,
                status: status,
                isOn: isOn,
                isBusy: isBusy,
                isToggleDisabled: showsActivationControl
                    ? isActivationManaged : (!config.needsProxyProcess || isActive || runtimeStopIsProductOwned),
                toggleHelp: toggleHelp,
                connectivity: connectivityState,
                balance: balanceTarget,
                isExpanded: isSelected
            ),
            handle: handle,
            onToggle: showsActivationControl ? onToggleActivation : onToggleProxyOnly,
            onSelectModel: onSelectDefaultModel,
            onTest: onTestConnectivity,
            onEdit: onEdit,
            onExpand: onToggleSelection,
            menu: { menuItems },
            detail: { ProxyDetailGrid(rows: detailRows) }
        )
    }

    private var status: Color? {
        if codexUsage.route != nil { return codexUsage.running ? .green : .orange }
        return isActive || isProxyOnlyRunning ? .green : nil
    }

    private var metrics: [ProxyNodeMetric] {
        guard config.needsProxyProcess, statsRequests > 0 else { return [] }
        var items = [
            ProxyNodeMetric(value: formatCompactNumber(Double(statsRequests)), label: L("requests", "请求"),
                            help: L("Total requests: \(statsRequests)", "累计请求 \(statsRequests) 次")),
            ProxyNodeMetric(value: String(format: statsSuccessRate >= 99.95 ? "%.0f%%" : "%.1f%%", statsSuccessRate), label: L("success", "成功率"),
                            tint: statsSuccessRate >= 90 ? .primary : (statsSuccessRate >= 50 ? .orange : .red))
        ]
        if let rate = recentRate, rate.value != nil {
            items.append(ProxyNodeMetric(value: rate.text, label: "tok/s", help: L("Last request · output speed", "最近一次请求的输出速率")))
        }
        return items
    }

    /// 只标出正在使用此节点的客户端；Codex 页只有一个客户端，由开关表达即可。
    private var badges: [ProxyNodeBadge] {
        let pendingHelp = L("Configured, but its runtime is not ready", "已配置，但运行时尚未就绪")
        var items: [ProxyNodeBadge] = []
        if codexUsage.route != nil, !codexUsage.running {
            items.append(.init(text: L("Starting", "启动中"), tint: .orange, isPending: true, help: pendingHelp))
        }
        if isProxyOnlyRunning, !isActive, showsActivationControl {
            items.append(.init(text: L("Proxy only", "仅代理"), tint: .teal,
                               help: L("The local proxy runs without changing \(targetName)", "本地代理运行中，未接管 \(targetName)")))
        }
        if claudeUsage.codeRoute != nil {
            items.append(.init(text: "Code", tint: .indigo, isPending: !claudeUsage.codeRunning,
                               help: claudeUsage.codeRunning ? L("In use by Claude Code", "Claude Code 正在使用") : pendingHelp))
        }
        if claudeUsage.desktop {
            items.append(.init(text: "Desktop", tint: ProxyTint.anthropic, isPending: !claudeUsage.desktopRunning,
                               help: claudeUsage.desktopRunning ? L("In use by Claude Desktop", "Claude Desktop 正在使用") : pendingHelp))
        }
        if claudeUsage.science {
            items.append(.init(text: "Science", tint: .purple, isPending: !claudeUsage.scienceRunning,
                               help: claudeUsage.scienceRunning ? L("In use by Claude Science", "Claude Science 正在使用") : pendingHelp))
        }
        return items
    }

    // MARK: - Menu

    @ViewBuilder
    private var menuItems: some View {
        if showsActivationControl {
            Button(isActive ? L("Disconnect \(targetName)", "断开 \(targetName)") : L("Apply to \(targetName)", "接入 \(targetName)"),
                   systemImage: isActive ? "stop.circle" : "power", action: onToggleActivation)
                .disabled(isBusy || isActivationManaged)
        }
        if config.needsProxyProcess {
            Button(proxyOnlyTitle, systemImage: "antenna.radiowaves.left.and.right", action: onToggleProxyOnly)
                .disabled(isBusy || isActive || runtimeStopIsProductOwned)
        }
        Button(L("Copy launch command", "复制启动命令"), systemImage: "terminal", action: onCopyLaunchCommand)
        if config.needsProxyProcess {
            Button(L("Copy local address", "复制本地地址"), systemImage: "link") { copyLocalAddress() }
        }
        Divider()
        Button(L("Test connectivity", "测试连通性"), systemImage: "bolt.horizontal.circle", action: onTestConnectivity)
            .disabled(isBusy || connectivityState?.isTesting == true)
        Button(L("Update models & prices", "更新模型与价格"), systemImage: "arrow.down.circle") {
            ModelAutoSyncCoordinator.shared.syncNow(.profile(config.id))
        }
        NodeBalanceMenu(target: balanceTarget)
        Button(L("Edit…", "编辑…"), systemImage: "square.and.pencil", action: onEdit)
        Button(L("Duplicate", "创建副本"), systemImage: "plus.square.on.square", action: onDuplicate)
        Divider()
        Button(L("Delete…", "删除…"), systemImage: "trash", role: .destructive, action: onDelete)
            .disabled(isBusy || deletionBlockReason != nil)
        if let deletionBlockReason { Text(deletionBlockReason) }
    }

    private var proxyOnlyTitle: String {
        if showsActivationControl {
            return isProxyOnlyRunning ? L("Stop local proxy", "停止本地代理") : L("Start local proxy only", "仅启动本地代理")
        }
        return isProxyOnlyRunning ? L("Turn off node", "关闭节点") : L("Turn on node", "开启节点")
    }

    private var localAddress: String {
        "http://\(config.host):\(config.port)" + (config.nodeType.isCodex ? "/v1" : "")
    }

    private func copyLocalAddress() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(localAddress, forType: .string)
    }

    // MARK: - Detail

    private var detailRows: [(label: String, value: String)] {
        var rows: [(label: String, value: String)] = [(L("Upstream", "上游"), upstreamURL)]
        if config.nodeType == .openaiProxy {
            rows.append((L("Upstream API", "上游接口"), config.openAIUpstreamAPI == .chatCompletions ? "Chat Completions" : "Responses"))
            rows.append((L("Model Mapping", "模型映射"),
                         "Opus → \(config.modelMapping.bigModel.name) · Sonnet → \(config.modelMapping.middleModel.name) · Haiku → \(config.modelMapping.smallModel.name)"))
        }
        rows.append((L("Local address", "本地地址"), localAddress))
        rows.append((L("LAN Access", "局域网访问"), config.allowLAN ? L("Enabled", "已启用") : L("Disabled", "已禁用")))
        if let date = lastRequestAt ?? config.lastUsedAt {
            rows.append((L("Last Used", "最后使用"), formatRelativeRefreshTime(date, language: AppSettings.shared.language)))
        }
        return rows
    }
}

// MARK: - Proxy Activation Toggle Style

// 代理相关页面统一使用这一种开关。
struct ProxyActivationToggleStyle: ToggleStyle {
    let brandColor: Color
    let isBusy: Bool

    private let trackWidth: CGFloat = 36
    private let trackHeight: CGFloat = 21
    private let thumbDiameter: CGFloat = 17
    private let thumbPadding: CGFloat = 2

    func makeBody(configuration: Configuration) -> some View {
        let isOn = configuration.isOn

        Button {
            guard !isBusy else { return }
            configuration.isOn.toggle()
        } label: {
            ZStack {
                Capsule()
                    .fill(isOn ? brandColor : Color.gray.opacity(0.35))
                    .frame(width: trackWidth, height: trackHeight)

                Capsule()
                    .strokeBorder(isOn ? brandColor.opacity(0.6) : Color.gray.opacity(0.2), lineWidth: 0.5)
                    .frame(width: trackWidth, height: trackHeight)

                HStack {
                    if isOn { Spacer() }

                    Group {
                        if isBusy {
                            ProgressView()
                                .controlSize(.mini)
                                .frame(width: thumbDiameter, height: thumbDiameter)
                        } else {
                            Circle()
                                .fill(.white)
                                .shadow(color: .black.opacity(0.15), radius: 1, y: 1)
                                .frame(width: thumbDiameter, height: thumbDiameter)
                        }
                    }

                    if !isOn { Spacer() }
                }
                .padding(.horizontal, thumbPadding)
                .frame(width: trackWidth)
            }
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isOn)
        // 自绘按钮对辅助功能呈现为真正的开关。
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}
