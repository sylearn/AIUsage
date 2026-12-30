import SwiftUI

// MARK: - Global Proxy Section Scaffold
// 三轨（Codex / Claude / OpenCode）「全局统一代理」配置卡片的统一外壳：
//   头部：图标 + 标题/状态 + 按需配置按钮 + 主开关；停用时整张卡只有这一行；
//   路由条：「节点 → 真实模型」，启用后可热切换，停用时展开配置也能预先选好；
//   摘要行：可点击复制的入口地址，以及接口、客户端模型等连接信息；
//   配置区：默认收起，仅停用态由用户显式展开编辑。
//   错误行：操作失败提示。
// 各轨通过 nodeControl / config / runningSummary 三个 @ViewBuilder 注入差异内容；通用控件样式见下方
// GlobalProxyChipMenu / GlobalProxySummaryChip / GlobalProxyField / GlobalProxyInlineLabel / GlobalProxyTip。

struct GlobalProxySectionScaffold<NodeControl: View, Config: View, Summary: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let brand: Color
    let title: String
    let subtitle: String
    let isEnabled: Bool
    let isRunning: Bool
    /// True when another consumer owns this shared runtime. The visible track
    /// toggle remains off, but connection settings must stay locked.
    let isRuntimeOwnedByAnotherConsumer: Bool
    let otherConsumerStatus: String?
    let isBusy: Bool
    let port: Int
    let bindHost: String
    let allowLAN: Binding<Bool>
    let hasNodes: Bool
    var showsDedicatedRoute = false
    let emptyHint: String
    let errorText: String?
    let toggle: Binding<Bool>
    @ViewBuilder let nodeControl: () -> NodeControl
    @ViewBuilder let config: () -> Config
    @ViewBuilder let runningSummary: () -> Summary

    @State private var isConfigurationExpanded = false
    @State private var copiedEndpoint = false

    private var showsRoute: Bool { isEnabled || isRuntimeOwnedByAnotherConsumer || isConfigurationExpanded }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if showsRoute {
                Divider().opacity(0.6).padding(.top, 11)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        if hasNodes, showsDedicatedRoute { nodeControl().fixedSize() }
                        Spacer(minLength: 12)
                        summaryLine.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 9) {
                        if hasNodes, showsDedicatedRoute { nodeControl() }
                        summaryLine
                    }
                }
                .padding(.top, 10)
            }

            if !hasNodes {
                emptyStateHint
            }

            if isConfigurationExpanded, !isConfigurationLocked {
                Divider()
                    .opacity(0.55)
                    .padding(.top, 12)
                configBlock
                    .padding(.top, 12)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if let errorText {
                errorLine(errorText)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(AppSurface.card(colorScheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            let active = isEnabled || isRuntimeOwnedByAnotherConsumer
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(active ? brand.opacity(0.55) : AppStroke.card(colorScheme), lineWidth: active ? 1.5 : 1)
                .allowsHitTesting(false)
        }
        .animation(.easeInOut(duration: 0.2), value: isEnabled)
        .animation(.easeInOut(duration: 0.18), value: isConfigurationExpanded)
        .onChange(of: isEnabled) { _, enabled in
            if enabled { isConfigurationExpanded = false }
        }
        .onChange(of: isRuntimeOwnedByAnotherConsumer) { _, owned in
            if owned { isConfigurationExpanded = false }
        }
    }

    // MARK: - Header (title + master toggle)

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(brand)
                .frame(width: 34, height: 34)
                .background(brand.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                    statusBadge
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 12)

            if hasNodes, !showsDedicatedRoute {
                nodeControl()
            }
            if isBusy {
                ProgressView().controlSize(.small)
            }
            configurationButton
            Toggle("", isOn: toggle)
                .labelsHidden()
                .toggleStyle(ProxyActivationToggleStyle(brandColor: brand, isBusy: isBusy))
                // 仅在「无节点且当前未启用」时禁止开启；已启用时永远允许关闭，避免卡死无法停用。
                .disabled((!hasNodes && !isEnabled) || isBusy)
                .help(isEnabled
                      ? L("Turn off the global proxy", "停用全局代理")
                      : L("Turn on the global proxy", "启用全局代理"))
                .accessibilityLabel(isEnabled
                                    ? L("Turn off global proxy", "停用全局代理")
                                    : L("Turn on global proxy", "启用全局代理"))
        }
    }

    private var statusBadge: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(statusColor)
                .frame(width: 6, height: 6)
            Text(statusText)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(statusColor)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(statusColor.opacity(0.11)))
    }

    private var statusColor: Color {
        if isBusy { return .orange }
        if isEnabled, isRunning { return .green }
        if isEnabled { return .orange }
        if isRuntimeOwnedByAnotherConsumer, isRunning { return brand }
        if isRuntimeOwnedByAnotherConsumer { return .orange }
        return .secondary
    }

    private var statusText: String {
        if isBusy { return L("Working", "处理中") }
        if isEnabled, isRunning { return L("Running", "运行中") }
        if isEnabled { return L("Waiting", "等待启动") }
        if isRuntimeOwnedByAnotherConsumer, isRunning {
            return otherConsumerStatus ?? L("Shared", "共享中")
        }
        if isRuntimeOwnedByAnotherConsumer { return L("Waiting", "等待启动") }
        return L("Off", "未启用")
    }

    private var isConfigurationLocked: Bool {
        isEnabled || isRuntimeOwnedByAnotherConsumer
    }

    private var configurationButton: some View {
        Button {
            isConfigurationExpanded.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isConfigurationLocked ? "lock.fill" : "slider.horizontal.3")
                    .font(.system(size: 10, weight: .semibold))
                Text(isConfigurationExpanded ? L("Done", "完成") : L("Configure", "配置"))
                    .font(.system(size: 11, weight: .semibold))
                if !isConfigurationLocked {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(isConfigurationExpanded ? 180 : 0))
                }
            }
            .foregroundStyle(isConfigurationLocked ? Color.secondary : brand)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.primary.opacity(0.045)))
            .overlay(Capsule().stroke(Color.primary.opacity(0.07), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(isConfigurationLocked || isBusy)
        .help(isConfigurationLocked
              ? L("Disconnect every consumer of this runtime before editing connection settings",
                  "请先断开此运行时的所有消费者，再修改连接设置")
              : L("Edit connection settings", "编辑连接设置"))
        .accessibilityLabel(isConfigurationExpanded
                            ? L("Collapse global proxy settings", "收起全局代理设置")
                            : L("Configure global proxy", "配置全局代理"))
    }

    // MARK: - Always-visible summary / on-demand editor

    private var summaryLine: some View {
        HStack(spacing: 6) {
            Button(action: copyEndpoint) {
                GlobalProxySummaryChip(
                    label: copiedEndpoint ? L("Copied", "已复制") : L("Endpoint", "入口"),
                    value: "\(bindHost):\(port)",
                    systemImage: copiedEndpoint ? "checkmark" : "doc.on.doc"
                )
            }
            .buttonStyle(.plain)
            .help(L("Copy endpoint", "复制入口地址"))
            if allowLAN.wrappedValue {
                GlobalProxySummaryChip(label: L("LAN", "局域网"), value: L("On", "已开放"))
            }
            runningSummary()
        }
    }

    private func copyEndpoint() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("http://\(bindHost):\(String(port))", forType: .string)
        copiedEndpoint = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copiedEndpoint = false
        }
    }

    private var configBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Label(L("Connection Settings", "连接设置"), systemImage: "network")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle(L("LAN Access", "局域网访问"), isOn: allowLAN)
                    .font(.system(size: 11, weight: .medium))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .help(L(
                        "Off keeps the proxy available only on this Mac. Turn it on only when another device on your local network must connect.",
                        "关闭时仅本机可用；只有同一局域网中的其它设备需要连接时才开启。"
                    ))
            }
            lanWarning
            config()
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(brand.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(brand.opacity(0.10), lineWidth: 1)
        )
    }

    @ViewBuilder private var lanWarning: some View {
        if allowLAN.wrappedValue {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(L(
                    "Other devices on your local network can now reach this proxy.",
                    "同一局域网中的其它设备现在可以访问此代理。"
                ))
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.orange.opacity(0.1)))
        }
    }

    private var emptyStateHint: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.orange)
            Text(emptyHint)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.top, 10)
    }

    private func errorLine(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(text)
                .font(.caption2)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 10)
    }
}

// MARK: - Claude Product Gateway

/// Shared compact shell for Claude Code and Claude Desktop. The products keep
/// their own attach/reload behavior, while placement, mode selection and
/// connection feedback use one visual language.
struct ClaudeProductGatewayCard<
    NodeControl: View,
    Config: View,
    ExtraAction: View,
    Message: View
>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    let brand: Color
    let systemImage: String
    let title: String
    let subtitle: String
    let statusText: String
    let statusColor: Color
    let isEnabled: Bool
    let isBusy: Bool
    let hasNodes: Bool
    let emptyHint: String
    let endpoint: String
    let mode: ClaudeDesktopCatalogMode
    let effectText: String
    let effectSymbol: String
    let effectColor: Color
    let isToggleDisabled: Bool
    let toggle: Binding<Bool>
    let onModeSelect: (ClaudeDesktopCatalogMode) -> Void
    @ViewBuilder let nodeControl: () -> NodeControl
    @ViewBuilder let config: () -> Config
    @ViewBuilder let extraAction: () -> ExtraAction
    @ViewBuilder let message: () -> Message

    @State private var isConfigurationExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().opacity(0.6).padding(.top, 11)
            routeRow.padding(.top, 10)

            if !hasNodes {
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                    Text(emptyHint)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .padding(.top, 10)
            }

            if isConfigurationExpanded, !isEnabled {
                Divider()
                    .opacity(0.55)
                    .padding(.top, 12)
                config()
                    .padding(.top, 12)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            message()
                .padding(.top, 10)
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(AppSurface.card(colorScheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isEnabled ? brand.opacity(0.55) : AppStroke.card(colorScheme), lineWidth: isEnabled ? 1.5 : 1)
                .allowsHitTesting(false)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isEnabled)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: isConfigurationExpanded)
        .onChange(of: isEnabled) { _, enabled in
            if enabled { isConfigurationExpanded = false }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(brand)
                .frame(width: 34, height: 34)
                .background(brand.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    statusBadge
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }

            Spacer(minLength: 12)

            if isBusy { ProgressView().controlSize(.small) }
            extraAction()
            configurationButton
            Toggle("", isOn: toggle)
                .labelsHidden()
                .toggleStyle(ProxyActivationToggleStyle(brandColor: brand, isBusy: isBusy))
                .disabled(isToggleDisabled || isBusy)
                .help(isEnabled ? L("Disconnect", "断开接入") : L("Connect", "启用接入"))
                .accessibilityLabel(isEnabled ? L("Disconnect gateway", "断开网关") : L("Connect gateway", "启用网关"))
        }
    }

    /// 节点与切换方式并排；生效时机紧跟切换方式，说明这次选择何时起作用。
    private var routeRow: some View {
        HStack(spacing: 10) {
            if hasNodes {
                GlobalProxyInlineLabel(text: L("Node", "节点"))
                nodeControl().layoutPriority(1)
            }
            Spacer(minLength: 8)
            Label(effectText, systemImage: effectSymbol)
                .font(.caption.weight(.medium)).foregroundStyle(effectColor).fixedSize()
                .help(L("Local gateway · \(endpoint)", "仅本机网关 · \(endpoint)"))
            ClaudeModelModeSelector(selection: mode, brand: brand, isDisabled: isBusy, onSelect: onModeSelect)
        }
    }

    private var statusBadge: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(statusColor)
                .frame(width: 6, height: 6)
            Text(statusText)
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(statusColor)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(statusColor.opacity(0.11)))
    }

    private var configurationButton: some View {
        Button {
            isConfigurationExpanded.toggle()
        } label: {
            Image(systemName: isEnabled ? "lock.fill" : "slider.horizontal.3")
                .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(isEnabled ? Color.secondary : brand)
            .frame(width: 29, height: 29)
            .background(Circle().fill(Color.primary.opacity(0.045)))
            .overlay(Circle().stroke(Color.primary.opacity(0.07), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(isEnabled || isBusy)
        .help(isEnabled
              ? L("Disconnect before editing connection settings", "请先断开接入，再修改连接设置")
              : L("Edit local gateway settings · \(endpoint)", "编辑本机网关设置 · \(endpoint)"))
    }
}

// MARK: - Chip Picker (custom popover; unified with menu bar panel)
// 胶囊触发器 + 自定义 popover 面板：取代旧的系统 `.menu` 下拉。面板行样式与顶部菜单栏
// 节点切换面板（MenuBarPanelRowView）完全一致：激活行品牌色高亮 + 勾选 + 左侧色条 + hover。
// 数据驱动（items + selectedId + onSelect），节点选择与接口选择共用同一套观感。

/// 选择面板里的一项（节点 / 接口）。
struct GlobalProxyPickerItem: Identifiable {
    let id: String
    let name: String
}

/// Chip 菜单底部操作（新建 / 重命名 / 危险操作等）。
struct GlobalProxyChipMenuAction: Identifiable {
    let id: String
    let title: String
    var systemImage: String? = nil
    var isDestructive: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void
}

struct GlobalProxyChipMenu: View {
    let brand: Color
    let title: String
    var systemImage: String? = nil
    var isDisabled: Bool = false
    let items: [GlobalProxyPickerItem]
    let selectedId: String
    let onSelect: (String) -> Void
    var footerActions: [GlobalProxyChipMenuAction] = []
    var emptyMessage: String = L("No nodes available", "暂无可用节点")
    /// 打开时再读一次选项，读到后 items 会变多。
    var refresh: (() async -> Void)?

    @State private var isOpen = false
    @State private var query = ""

    private var visibleItems: [GlobalProxyPickerItem] {
        guard let text = query.nilIfBlank else { return items }
        return items.filter { $0.name.localizedCaseInsensitiveContains(text) }
    }

    var body: some View {
        Button {
            query = ""
            isOpen.toggle()
        } label: {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 9, weight: .bold))
                }
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .heavy))
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
                    .opacity(0.9)
            }
        }
        .buttonStyle(GlobalProxyChipButtonStyle(brand: brand, isDisabled: isDisabled))
        .disabled(isDisabled)
        .help(title)
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            panel
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            if items.count > 8 {
                TextField(L("Search", "搜索"), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        guard let first = visibleItems.first else { return }
                        onSelect(first.id)
                        isOpen = false
                    }
                    .padding([.horizontal, .top], 10)
            }
            options
        }
        .frame(width: panelWidth)
        .task { await refresh?() }
    }

    /// 名字长的时候放宽，尽量不截断。
    private var panelWidth: CGFloat {
        let longest = items.lazy.map { ($0.name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]).width }.max() ?? 0
        return min(480, max(280, longest + 70))
    }

    private var options: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                if visibleItems.isEmpty {
                    Text(items.isEmpty ? emptyMessage : L("No matches", "没有匹配项"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                } else {
                    ForEach(visibleItems) { item in
                        GlobalProxyPickerRow(
                            brand: brand,
                            name: item.name,
                            isActive: item.id == selectedId
                        ) {
                            onSelect(item.id)
                            isOpen = false
                        }
                    }
                }
                if !footerActions.isEmpty {
                    Divider().padding(.vertical, 4)
                    ForEach(footerActions) { action in
                        GlobalProxyChipFooterRow(
                            title: action.title,
                            systemImage: action.systemImage,
                            isDestructive: action.isDestructive,
                            isDisabled: action.isDisabled
                        ) {
                            guard !action.isDisabled else { return }
                            isOpen = false
                            action.action()
                        }
                    }
                }
            }
            .padding(6)
        }
        .frame(maxHeight: 360)
    }
}

private struct GlobalProxyChipFooterRow: View {
    let title: String
    let systemImage: String?
    let isDestructive: Bool
    let isDisabled: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 12))
                        .foregroundStyle(isDestructive ? Color.red.opacity(isDisabled ? 0.4 : 0.9) : Color.secondary)
                        .frame(width: 16)
                }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isDestructive ? Color.red.opacity(isDisabled ? 0.4 : 1) : Color.primary.opacity(isDisabled ? 0.4 : 1))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(hovered && !isDisabled ? Color.primary.opacity(0.06) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovered = $0 }
    }
}

/// 面板内一行：与菜单栏 MenuBarPanelRowView 同款（激活高亮 + 勾选 + 左侧色条 + hover）。
private struct GlobalProxyPickerRow: View {
    let brand: Color
    let name: String
    let isActive: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13))
                    .foregroundStyle(isActive ? brand : Color.secondary.opacity(0.45))
                Text(name)
                    .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isActive ? brand.opacity(0.16)
                          : (hovered ? Color.primary.opacity(0.06) : Color.clear))
            )
            .overlay(alignment: .leading) {
                if isActive {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(brand)
                        .frame(width: 3, height: 16)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(name)
    }
}

/// 胶囊触发器外观由 ButtonStyle 绘制，保证边框/底色一定可见。
private struct GlobalProxyChipButtonStyle: ButtonStyle {
    let brand: Color
    let isDisabled: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundColor(isDisabled ? Color.secondary : brand)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(
                Capsule().fill(brand.opacity(isDisabled ? 0.08 : 0.20))
            )
            .overlay(
                Capsule().stroke(brand.opacity(isDisabled ? 0.25 : 0.65), lineWidth: 1.2)
            )
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}

// MARK: - Read-only summary chip (running state)

struct GlobalProxySummaryChip: View {
    let label: String
    let value: String
    var systemImage: String?

    var body: some View {
        HStack(spacing: 5) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(value)
            if let systemImage {
                Image(systemName: systemImage).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.primary.opacity(0.05)))
        .overlay(Capsule().stroke(Color.primary.opacity(0.06), lineWidth: 1))
    }
}

// MARK: - Shared Field Components
// 三轨配置区共用的字段样式，确保「端口 / 接口 / 模型」在三套卡片里完全一致。

/// 小标签在上、控件在下的竖排字段（端口 / 模型 / 接口）。
struct GlobalProxyField<Content: View>: View {
    let label: String
    var fillWidth: Bool = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: fillWidth ? .infinity : nil, alignment: .leading)
    }
}

/// 客户端模型名。长度不限：输入框先随内容变宽，一行放不下就换行，始终看得到完整的名字。
struct GlobalProxyClientModelField: View {
    let client: String
    let name: String
    let save: (String) -> Void
    /// 保存时会去掉首尾空格；直接绑定的话，打到一半的空格会被吃掉、光标会跳。
    @State private var draft: String

    init(client: String, name: String, save: @escaping (String) -> Void) {
        self.client = client; self.name = name; self.save = save
        _draft = State(initialValue: name)
    }

    private var idealWidth: CGFloat {
        max(180, (draft as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]).width + 28)
    }

    var body: some View {
        TextField(GlobalProxyConfig.defaultClientModel, text: $draft, axis: .vertical)
            .textFieldStyle(.roundedBorder).lineLimit(1...6).frame(minWidth: 180, maxWidth: idealWidth)
            .help(L("The only model name shown in \(client). Any length works.", "\(client) 里显示的唯一模型名称，长度不限。"))
            .onChange(of: draft) {
                // 粘贴进来的换行不属于名字。
                let line = draft.filter { !$0.isNewline }
                if line != draft { draft = line } else { save(line) }
            }
            .onChange(of: name) { if name != draft.trimmingCharacters(in: .whitespacesAndNewlines) { draft = name } }
            .layoutPriority(1)
    }
}

/// 横排「标签 + 控件」里的标签（用于头部「激活节点」）。
struct GlobalProxyInlineLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
    }
}

/// 配置区底部的浅色说明（模型名可任意取名等）。
struct GlobalProxyTip: View {
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "info.circle")
                .font(.system(size: 10, weight: .medium))
            Text(text)
                .font(.system(size: 10))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(.tertiary)
        .help(text)
    }
}

/// 修改客户端入口名会同时影响代理模型目录与客户端配置，因此用醒目的重启提示单独说明。
struct GlobalProxyRestartNotice: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "arrow.clockwise.circle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.orange)
            Text(text)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.orange.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(Color.orange.opacity(0.18), lineWidth: 1)
        )
        .help(text)
    }
}

// MARK: - Claude Model Mode Selector

/// Shared Code/Desktop mode control. The layout is deliberately content-sized:
/// the two choices read as one product decision instead of two full-width cards.
struct ClaudeModelModeSelector: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let selection: ClaudeDesktopCatalogMode
    let brand: Color
    let isDisabled: Bool
    let onSelect: (ClaudeDesktopCatalogMode) -> Void

    var body: some View {
        HStack(spacing: 2) {
            option(
                .smartRoutes,
                title: L("Hot switch", "热切换"),
                symbol: "arrow.triangle.2.circlepath"
            )
            option(
                .fullNodeCatalog,
                title: L("Node models", "节点模型"),
                symbol: "square.stack.3d.up"
            )
        }
        .padding(3)
        .background(Capsule().fill(Color.primary.opacity(0.055)))
        .overlay(Capsule().stroke(Color.primary.opacity(0.07), lineWidth: 1))
        .fixedSize(horizontal: true, vertical: false)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selection)
    }

    private func option(
        _ mode: ClaudeDesktopCatalogMode,
        title: String,
        symbol: String
    ) -> some View {
        let selected = selection == mode
        return Button {
            guard !selected else { return }
            onSelect(mode)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(selected ? brand : Color.secondary)
            .padding(.horizontal, 10)
            .frame(height: 27)
            .background(
                Capsule()
                    .fill(selected ? brand.opacity(0.15) : Color.clear)
            )
            .overlay(
                Capsule()
                    .stroke(selected ? brand.opacity(0.34) : Color.clear, lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(mode == .smartRoutes
            ? L("Keep four stable model names and switch routes live", "保留四个固定模型名称并实时切换路由")
            : L("Expose real node model names", "使用节点真实模型名称"))
    }
}

// MARK: - Shared Claude Model Catalog

/// A compact, adaptive model directory shared by Code, Desktop and Science.
/// Keeping this visual grammar identical makes a real upstream catalog
/// recognizable across products while each product retains its own behavior.
struct ClaudeModelCatalogItem: Identifiable, Equatable {
    let id: String
    let title: String
    var subtitle: String? = nil
    var badge: String? = nil
    var help: String? = nil
    var isDefault = false
}

struct ClaudeModelCatalogGrid: View {
    let items: [ClaudeModelCatalogItem]
    let brand: Color
    @Binding var showAll: Bool
    var collapsedLimit = 6

    private var visibleItems: ArraySlice<ClaudeModelCatalogItem> {
        showAll ? items[...] : items.prefix(collapsedLimit)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 220, maximum: 320), spacing: 8)],
                alignment: .leading,
                spacing: 8
            ) {
                ForEach(visibleItems) { item in
                    row(item)
                }
            }

            if items.count > collapsedLimit {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { showAll.toggle() }
                } label: {
                    Label(
                        showAll
                            ? L("Show less", "收起")
                            : L("Show all \(items.count) models", "显示全部 \(items.count) 个模型"),
                        systemImage: showAll ? "chevron.up" : "chevron.down"
                    )
                    .font(.caption.weight(.semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(brand)
            }
        }
    }

    private func row(_ item: ClaudeModelCatalogItem) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: item.isDefault ? "star.fill" : "circle.fill")
                .font(.system(size: item.isDefault ? 10 : 5, weight: .semibold))
                .foregroundStyle(item.isDefault ? brand : Color.secondary.opacity(0.55))
                .frame(width: 14, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                if let subtitle = item.subtitle?.nilIfBlank, subtitle != item.title {
                    Text(subtitle)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let badge = item.badge?.nilIfBlank {
                Text(badge)
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(brand)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(brand.opacity(0.10)))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035)))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(item.isDefault ? brand.opacity(0.24) : Color.primary.opacity(0.055), lineWidth: 1)
        )
        .help(item.help ?? item.subtitle ?? item.title)
    }
}

/// Searchable catalog surface used when a product exposes the selected node's
/// full model list instead of four semantic application routes.
struct ClaudeSearchableModelDirectory: View {
    let items: [ClaudeModelCatalogItem]
    let brand: Color
    let title: String

    @State private var searchText = ""
    @State private var showAll = false

    private var filteredItems: [ClaudeModelCatalogItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return items }
        return items.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || ($0.subtitle?.localizedCaseInsensitiveContains(query) ?? false)
                || ($0.badge?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Label(title, systemImage: "square.stack.3d.up.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("\(items.count)")
                    .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(brand)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(brand.opacity(0.10)))
                Spacer(minLength: 10)
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextField(L("Search models", "搜索模型"), text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .frame(width: 220, height: 29)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.045)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.065)))
            }

            if filteredItems.isEmpty {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                    Text(L("No matching models", "没有匹配的模型"))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 64)
            } else {
                ClaudeModelCatalogGrid(
                    items: filteredItems,
                    brand: brand,
                    showAll: $showAll
                )
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color.primary.opacity(0.022))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(brand.opacity(0.12))
        )
        .onChange(of: searchText) { _, _ in showAll = false }
    }
}

// MARK: - Shared Claude Product Model Routes

/// Compact four-route editor used by product gateways. The color belongs to
/// the route role, while the surrounding brand color keeps Code and Desktop
/// visually distinct. Selecting a model never mutates the Node configuration.
struct ClaudeModelRouteBoard: View {
    let productName: String
    let brand: Color
    var showsStableRouteNames = true
    let catalog: [String]
    let nodeDefaults: ClaudeAppResolvedModels
    let resolved: ClaudeAppResolvedModels
    let overrides: ClaudeAppNodeModelOverride?
    let isDisabled: Bool
    let onSelect: (ClaudeAppModelRoute, String) -> Void
    let onReset: () -> Void

    private var hasOverrides: Bool { overrides?.isEmpty == false }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Label(L("Application model routes", "应用模型映射"), systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(L("\(catalog.count) models", "\(catalog.count) 个可选"))
                    .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 8)
                if hasOverrides {
                    Button(action: onReset) {
                        Label(L("Reset", "恢复默认"), systemImage: "arrow.counterclockwise")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(brand)
                    .disabled(isDisabled)
                }
            }

            if showsStableRouteNames {
                HStack(spacing: 6) {
                    Text(L("Shown in Claude", "Claude 中显示"))
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(brand)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(brand.opacity(0.11)))
                    Text("AIUsage  ·  AIUsage Opus  ·  AIUsage Sonnet  ·  AIUsage Haiku")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                }
                .accessibilityElement(children: .combine)
            }

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 9), GridItem(.flexible(), spacing: 9)],
                alignment: .leading,
                spacing: 9
            ) {
                ForEach(ClaudeAppModelRoute.allCases) { route in
                    routeMenu(route)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.primary.opacity(0.022)))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(brand.opacity(0.12)))
    }

    private func routeMenu(_ route: ClaudeAppModelRoute) -> some View {
        let effective = resolved.model(for: route)
        let nodeDefault = nodeDefaults.model(for: route)
        let overridden = overrides?.model(for: route) != nil
        let color = routeColor(route)

        return HStack(spacing: 9) {
            Image(systemName: routeSymbol(route))
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(color)
                .frame(width: 27, height: 27)
                .background(Circle().fill(color.opacity(0.13)))

            VStack(alignment: .leading, spacing: 1) {
                Text(route.title)
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                Text(overridden ? L("App override", "应用覆盖") : L("Node default", "节点默认"))
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(overridden ? color : Color.secondary)
            }
            .frame(width: 62, alignment: .leading)

            Image(systemName: "arrow.right")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(color.opacity(0.75))

            ClaudeRouteModelPicker(
                route: route,
                brand: color,
                catalog: catalog,
                selectedModel: effective,
                nodeDefault: nodeDefault,
                isDisabled: isDisabled,
                onSelect: { onSelect(route, $0) }
            )
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(color.opacity(overridden ? 0.085 : 0.035)))
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(color.opacity(overridden ? 0.9 : 0.45))
                .frame(width: 3, height: 28)
                .padding(.leading, 1)
        }
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(color.opacity(overridden ? 0.28 : 0.10), lineWidth: 1))
        .opacity(isDisabled ? 0.55 : 1)
        .help(L(
            "Changes only \(productName)'s route for this node. The Node default is untouched.",
            "只修改当前节点在 \(productName) 中的映射，不会改动节点默认配置。"
        ))
    }

    private func routeColor(_ route: ClaudeAppModelRoute) -> Color {
        switch route {
        case .defaultModel: return brand
        case .opus: return Color(red: 0.62, green: 0.39, blue: 0.90)
        case .sonnet: return Color(red: 0.91, green: 0.49, blue: 0.24)
        case .haiku: return Color(red: 0.18, green: 0.66, blue: 0.62)
        }
    }

    private func routeSymbol(_ route: ClaudeAppModelRoute) -> String {
        switch route {
        case .defaultModel: return "sparkles"
        case .opus: return "diamond.fill"
        case .sonnet: return "waveform.path"
        case .haiku: return "bolt.fill"
        }
    }
}

private struct ClaudeRouteModelPicker: View {
    @Environment(\.colorScheme) private var colorScheme
    let route: ClaudeAppModelRoute
    let brand: Color
    let catalog: [String]
    let selectedModel: String
    let nodeDefault: String
    let isDisabled: Bool
    let onSelect: (String) -> Void

    @State private var isOpen = false
    @State private var searchText = ""

    private var filteredModels: [String] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return catalog }
        return catalog.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    private var visibleModels: [String] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.isEmpty else { return filteredModels }
        return filteredModels.filter { $0 != nodeDefault }
    }

    var body: some View {
        Button {
            searchText = ""
            isOpen.toggle()
        } label: {
            HStack(spacing: 7) {
                Text(selectedModel)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 2)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(AppSurface.elevated(colorScheme)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(brand.opacity(isOpen ? 0.48 : 0.16), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            pickerPanel
        }
        .accessibilityLabel(L("Model for \(route.title)", "\(route.title) 对应模型"))
        .accessibilityValue(selectedModel)
    }

    private var pickerPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: routeSymbol)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(brand)
                    .frame(width: 27, height: 27)
                    .background(Circle().fill(brand.opacity(0.12)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("Choose \(route.title) model", "选择 \(route.title) 模型"))
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(L("\(catalog.count) models from this node", "当前节点共 \(catalog.count) 个模型"))
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(12)

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                TextField(L("Search model names", "搜索模型名称"), text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.065), lineWidth: 1))
            .padding(.horizontal, 12)
            .padding(.bottom, 9)

            Divider()

            ScrollView {
                LazyVStack(spacing: 2) {
                    if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ClaudeRouteModelPickerRow(
                            brand: brand,
                            model: nodeDefault,
                            badge: L("Node default", "节点默认"),
                            isSelected: selectedModel == nodeDefault
                        ) {
                            choose(nodeDefault)
                        }
                        Divider().padding(.vertical, 4)
                    }

                    ForEach(visibleModels, id: \.self) { model in
                        ClaudeRouteModelPickerRow(
                            brand: brand,
                            model: model,
                            badge: model == nodeDefault ? L("Default", "默认") : nil,
                            isSelected: model == selectedModel
                        ) {
                            choose(model)
                        }
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 330)

            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               filteredModels.isEmpty {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                    Text(L("No matching models", "没有匹配的模型"))
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.vertical, 18)
            }
        }
        .frame(width: 350)
    }

    private var routeSymbol: String {
        switch route {
        case .defaultModel: return "sparkles"
        case .opus: return "diamond.fill"
        case .sonnet: return "waveform.path"
        case .haiku: return "bolt.fill"
        }
    }

    private func choose(_ model: String) {
        onSelect(model)
        isOpen = false
    }
}

private struct ClaudeRouteModelPickerRow: View {
    let brand: Color
    let model: String
    let badge: String?
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 12.5))
                    .foregroundStyle(isSelected ? brand : Color.secondary.opacity(0.38))
                Text(model)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                if let badge {
                    Text(badge)
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(isSelected ? brand : Color.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.primary.opacity(0.055)))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isSelected ? brand.opacity(0.13) : (isHovered ? Color.primary.opacity(0.055) : Color.clear))
            )
            .overlay(alignment: .leading) {
                if isSelected {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(brand)
                        .frame(width: 3, height: 17)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

/// Makes ownership explicit where the product itself already controls effort.
struct ClaudeEffortOwnershipRow: View {
    let productName: String
    let brand: Color
    let detail: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "brain.head.profile")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(brand)
                .frame(width: 27, height: 27)
                .background(Circle().fill(brand.opacity(0.10)))
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Reasoning effort", "思考强度"))
                    .font(.caption.weight(.semibold))
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(L("Controlled by \(productName)", "由 \(productName) 控制"))
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(brand)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Capsule().fill(brand.opacity(0.10)))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color.primary.opacity(0.025)))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.primary.opacity(0.055)))
    }
}
