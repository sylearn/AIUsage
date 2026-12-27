import SwiftUI
import QuotaBackend

// MARK: - 概览
// 从左到右就是请求走的路：账号 → 网关 → 客户端。下面是手动接入要用的地址、密钥和模型名。

struct GatewayOverview: View {
    @ObservedObject var manager: CLIProxyGatewayManager
    @ObservedObject var runtime: CLIProxyRuntimeController
    @Binding var flash: AppFlash?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppSpace.l) {
                GatewayFlow(manager: manager, runtime: runtime, flash: $flash)
                GatewayEndpoints(runtime: runtime)
                GatewayModels(manager: manager, isRunning: runtime.state.isRunning)
            }
            .frame(maxWidth: GatewayView.maxWidth)
            .padding(.horizontal, 20).padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .task(id: runtime.state.isRunning) {
            guard runtime.state.isRunning else { return }
            await manager.refreshAvailableModels(quietly: true)
        }
    }
}

// MARK: - Flow

private struct GatewayFlow: View {
    @ObservedObject var manager: CLIProxyGatewayManager
    @ObservedObject var runtime: CLIProxyRuntimeController
    @Binding var flash: AppFlash?
    @ObservedObject private var pool = GatewayPoolModel.shared
    @ObservedObject private var navigation = CLIProxyGatewayNavigation.shared
    @State private var busy: ProxyTarget?
    /// 关闭会删掉客户端里的网关节点，先确认。
    @State private var removing: ProxyTarget?
    @State private var width: CGFloat = 900
    @Environment(\.colorScheme) private var scheme

    private static let row: CGFloat = 42
    private static let maxSources = 6

    private var isOn: Bool { runtime.state.isRunning }
    @ObservedObject private var presence = AgentPresence.shared
    private var clients: [ProxyTarget] { ProxyTarget.localProxyTargets }

    var body: some View {
        let sources = Array(pool.groups.prefix(Self.maxSources)), hidden = pool.groups.count - sources.count
        let count = max(sources.count + (hidden > 0 ? 1 : 0), clients.count, 4)
        // 标题和内容用同一套列宽，才能上下对齐。
        VStack(spacing: 6) {
            columns(sources: caption(L("Accounts", "账号")), before: Color.clear, hub: Color.clear, after: Color.clear, clients: caption(L("Clients", "客户端")))
                .frame(height: 18)
            columns(
                sources: sourceColumn(sources, hidden: hidden),
                before: wires(count: sources.count + (hidden > 0 ? 1 : 0), leading: true) { $0 < sources.count ? sources[$0].usable > 0 : true },
                hub: hub,
                after: wires(count: clients.count, leading: false) { manager.currentDistributionTargets.contains(clients[$0]) },
                clients: clientColumn
            )
            .frame(height: Self.row * CGFloat(count))
        }
        .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 14)
        .appPanel()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .alert(L("Stop using the gateway in \(removing?.displayName ?? "")?", "\(removing?.displayName ?? "") 不再使用网关？"),
               isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { target in
            Button(L("Remove", "移除"), role: .destructive) { connect(target, on: false) }
            Button(L("Cancel", "取消"), role: .cancel) {}
        } message: { _ in
            Text(L("The gateway node there is removed, along with any changes you made to it. Other nodes stay.", "那里的网关节点会被移除，你对它做的修改也会丢失。其他节点不受影响。"))
        }
    }

    private var isNarrow: Bool { width < 780 }

    private func columns(sources: some View, before: some View, hub: some View, after: some View, clients: some View) -> some View {
        HStack(spacing: 0) {
            sources.frame(minWidth: 150, maxWidth: 290).layoutPriority(1)
            before.frame(minWidth: 26, maxWidth: .infinity)
            hub.frame(width: isNarrow ? 172 : 204)
            after.frame(minWidth: 26, maxWidth: .infinity)
            clients.frame(width: isNarrow ? 214 : 262)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(AppFont.note).foregroundStyle(.secondary).padding(.horizontal, 10).frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Accounts

    private func sourceColumn(_ sources: [GatewayAccountGroup], hidden: Int) -> some View {
        VStack(spacing: 0) {
            if sources.isEmpty {
                VStack(spacing: 10) {
                    Text(isOn ? L("No accounts yet", "还没有账号") : L("Turn the gateway on to see accounts", "启动网关后显示账号")).font(AppFont.body).foregroundStyle(.secondary)
                    if isOn { Button(L("Add Account", "添加账号")) { navigation.isAddingAccount = true }.buttonStyle(AppButtonStyle(kind: .tinted)) }
                }
                .frame(maxWidth: .infinity)
            }
            ForEach(sources) { source in SourceRow(group: source, isOn: isOn, showsReason: !isNarrow) { navigation.showAccounts(query: source.title) }.frame(height: Self.row) }
            if hidden > 0 {
                Button(L("\(hidden) more", "还有 \(hidden) 个服务")) { navigation.showAccounts() }
                    .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).frame(maxWidth: .infinity, alignment: .leading).frame(height: Self.row)
            }
        }
    }

    private struct SourceRow: View {
        let group: GatewayAccountGroup
        let isOn: Bool
        let showsReason: Bool
        let open: () -> Void
        @State private var hovered = false

        var body: some View {
            let broken = group.items.count(where: \.needsAction), limited = group.items.count(where: \.isLimited)
            Button(action: open) {
                HStack(spacing: 10) {
                    ProviderIconView(gatewayIcon(group.id), size: 18)
                    Text(group.title).font(AppFont.bodyStrong).lineLimit(1)
                    Spacer(minLength: 6)
                    if !showsReason {
                        if broken + limited > 0 { Circle().fill(broken > 0 ? AppSignal.short : AppSignal.fast).frame(width: 7, height: 7) }
                    } else if broken > 0 {
                        Text(L("\(broken) to fix", "\(broken) 个要处理")).foregroundStyle(AppSignal.short)
                    } else if limited > 0 {
                        Text(L("\(limited) limited", "\(limited) 个受限")).foregroundStyle(AppSignal.fast)
                    }
                    Text(group.usable == group.items.count ? "\(group.items.count)" : "\(group.usable)/\(group.items.count)")
                        .font(AppFont.number(13)).foregroundStyle(group.usable == 0 ? .secondary : .primary)
                }
                .font(AppFont.note).lineLimit(1)
                .padding(.horizontal, 10).frame(height: 34)
                .background(Color.primary.opacity(hovered ? 0.05 : 0), in: RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { hovered = $0 }.opacity(isOn ? 1 : 0.5)
            .help(L("\(group.usable) of \(group.items.count) available", "\(group.items.count) 个账号，\(group.usable) 个可用"))
        }
    }

    // MARK: Hub

    private var hub: some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous)
        let address = "127.0.0.1:\(String(runtime.settings.normalized.port))"
        return VStack(spacing: 10) {
            ProviderIconView("cliproxyapi", size: 38).saturation(isOn ? 1 : 0).opacity(isOn ? 1 : 0.6)
            if isOn {
                VStack(spacing: 3) {
                    Text(address).font(AppFont.number(14)).textSelection(.enabled)
                    Text(runtime.settings.normalized.routingStrategy == .fillFirst ? L("One account at a time", "用完一个再换") : L("Accounts take turns", "账号轮流使用"))
                        .font(AppFont.note).foregroundStyle(.secondary)
                }
                if let key = runtime.clientAPIKey {
                    AppCopyButton(value: key, title: L("Copy Key", "复制密钥"), isSecret: true, kind: .plain) { runtime.acknowledgeClientKeyCopied() }
                }
            } else {
                Text(address).font(AppFont.number(14)).foregroundStyle(.secondary)
                Button(runtime.state.isTransitioning ? L("Please wait…", "请稍候…") : L("Turn On", "启动")) {
                    Task { await runtime.start(); await manager.refreshAccounts() }
                }
                .buttonStyle(AppButtonStyle(kind: .primary, isCompact: true)).disabled(runtime.state.isTransitioning)
            }
        }
        .padding(.vertical, 14).frame(maxWidth: .infinity)
        .background(AppSurface.page(scheme), in: shape)
        .overlay(shape.strokeBorder(isOn ? AppAccent.control(scheme).opacity(0.45) : AppStroke.card(scheme)))
    }

    // MARK: Wires

    /// 连线只画静态图形，不做循环动画。
    private func wires(count: Int, leading: Bool, isLive: @escaping (Int) -> Bool) -> some View {
        let live = AppAccent.control(scheme), idle = AppStroke.card(scheme), on = isOn
        return Canvas { context, size in
            for index in 0..<count {
                let y = size.height / 2 + (CGFloat(index) - CGFloat(count - 1) / 2) * Self.row
                let far = CGPoint(x: leading ? 2 : size.width - 2, y: y), near = CGPoint(x: leading ? size.width : 0, y: size.height / 2)
                var path = Path()
                path.move(to: far)
                path.addCurve(to: near, control1: CGPoint(x: size.width / 2, y: far.y), control2: CGPoint(x: size.width / 2, y: near.y))
                let active = on && isLive(index)
                context.stroke(path, with: .color(active ? live.opacity(0.55) : idle), style: StrokeStyle(lineWidth: active ? 1.5 : 1, lineCap: .round, dash: active ? [] : [3, 4]))
                context.fill(Path(ellipseIn: CGRect(x: far.x - 2.5, y: far.y - 2.5, width: 5, height: 5)), with: .color(active ? live : idle))
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: Clients

    private var clientColumn: some View {
        VStack(spacing: 0) {
            ForEach(clients) { target in
                HStack(spacing: 10) {
                    ProviderIconView(target.gatewayIcon, size: 18)
                    VStack(alignment: .leading, spacing: 0) {
                        Button { AppState.shared.selectedSection = target.section } label: {
                            Text(isNarrow && target == .harness ? "Harness" : target.displayName).font(AppFont.bodyStrong).lineLimit(1).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help(L("Open \(target.displayName)", "打开 \(target.displayName) 页面"))
                        protocolMenu(target)
                    }
                    Spacer(minLength: 4)
                    if busy == target { ProgressView().controlSize(.small) }
                    Toggle(target.displayName, isOn: Binding(get: { manager.currentDistributionTargets.contains(target) }, set: { if $0 { connect(target, on: true) } else { removing = target } }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .disabled(busy != nil || manager.isApplyingDistribution || (!isOn && !manager.currentDistributionTargets.contains(target)))
                        .help(isOn ? L("Adds or removes a gateway node there", "在那里添加或移除网关节点") : L("Turn the gateway on first", "请先启动网关"))
                }
                .padding(.horizontal, 10).frame(height: Self.row)
            }
        }
    }

    /// Claude 和 OpenCode 能选用哪种接口连网关。
    @ViewBuilder
    private func protocolMenu(_ target: ProxyTarget) -> some View {
        if manager.currentDistributionTargets.contains(target) {
            switch target {
            case .claude:
                menu(manager.managedClaudeProtocol.badgeName, options: ManagedClaudeProtocol.allCases, name: \.displayName, selected: manager.managedClaudeProtocol) {
                    manager.managedClaudeProtocol = $0
                }
            case .openCode:
                menu(manager.managedOpenCodeProtocol.badgeName, options: OpenCodeProtocol.allCases, name: \.displayName, selected: manager.managedOpenCodeProtocol) {
                    manager.managedOpenCodeProtocol = $0
                }
            case .codex, .harness, .pi, .openClaw, .hermes, .cpa: EmptyView()
            }
        }
    }

    private func menu<Value: Hashable>(_ title: String, options: [Value], name: @escaping (Value) -> String, selected: Value, apply: @escaping (Value) -> Void) -> some View {
        Menu {
            Picker(L("Connect with", "接入方式"), selection: Binding(get: { selected }, set: { apply($0); Task { await manager.reapplyClients() } })) {
                ForEach(options, id: \.self) { Text(name($0)).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 3) { Text(title).lineLimit(1); Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)) }
                .font(AppFont.tick).foregroundStyle(.secondary)
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize().disabled(!isOn)
        .help(L("How this client talks to the gateway", "这个客户端用哪种接口连接网关"))
    }

    private func connect(_ target: ProxyTarget, on: Bool) {
        busy = target
        Task {
            let error = await manager.setClient(target, connected: on)
            busy = nil
            AppFlashPresenter.present(error.map { .error($0) } ?? .success(on
                ? L("\(target.displayName) now has a gateway node", "已在 \(target.displayName) 添加网关节点")
                : L("Removed from \(target.displayName)", "已从 \(target.displayName) 移除")), into: $flash)
        }
    }
}

extension CLIProxyRoutingStrategy {
    var title: String { self == .fillFirst ? L("One at a time", "用完再换") : L("Take turns", "轮流使用") }
    var note: String { self == .fillFirst ? L("Uses one account until it runs out", "一个账号用完再换下一个") : L("Spreads requests across accounts", "请求轮流分给各账号") }
}

// MARK: - Endpoints

/// 手动接入：OpenAI、Anthropic、Gemini 三类客户端各填什么地址。
private struct GatewayEndpoints: View {
    @ObservedObject var runtime: CLIProxyRuntimeController
    @AppStorage("gateway.endpointHost") private var host = ""

    private struct Endpoint: Identifiable {
        let icon: String
        let title: String
        let note: String
        let base: String
        /// 名称、方法和路径，放在「更多」菜单里。
        let routes: [(name: String, path: String, isSocket: Bool)]
        var id: String { title }
    }

    private var addresses: [String] { [runtime.baseURL.absoluteString] + runtime.lanBaseURLs.map(\.absoluteString) }
    private var origin: String { addresses.contains(host) ? host : addresses[0] }

    var body: some View {
        SettingsGroup(title: L("Connect another client", "接入其他客户端"),
                      note: L("Fill in the address and the gateway key. All three use the same key.", "填入地址和网关密钥，三类接口共用一个密钥。")) {
            ForEach(endpoints) { row($0) }
        } accessory: {
            if addresses.count > 1 {
                SettingsMenu(title: L("Address", "地址"), selection: Binding(get: { origin }, set: { host = $0 }),
                             options: addresses.map { ($0, $0 == addresses[0] ? L("This Mac", "本机") : L("Local network · ", "局域网 · ") + (URL(string: $0)?.host ?? $0)) })
                    .controlSize(.small)
            }
        }
    }

    private func row(_ endpoint: Endpoint) -> some View {
        SettingsRow(endpoint.title, note: endpoint.note, icon: AnyView(ProviderIconView(endpoint.icon, size: 18))) {
            HStack(spacing: 2) {
                Text(origin + endpoint.base).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                    .padding(.trailing, 6)
                AppCopyButton(value: origin + endpoint.base, help: L("Copy address", "复制地址"))
                Menu {
                    Button(L("Copy cURL Example", "复制 cURL 示例")) { AppPasteboard.copy(curl(endpoint)) }
                    Section(L("Full addresses", "完整地址")) {
                        ForEach(endpoint.routes, id: \.name) { route in Button(route.name) { AppPasteboard.copy(address(route.path, isSocket: route.isSocket)) } }
                    }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).fixedSize()
                    .help(L("Copy a full address", "复制完整地址")).accessibilityLabel(L("More addresses", "更多地址"))
            }
        }
    }

    private func address(_ path: String, isSocket: Bool) -> String {
        (isSocket ? origin.replacingOccurrences(of: "http", with: "ws", options: .anchored) : origin) + path
    }

    /// 示例里不放真实密钥，免得贴到别处时泄露。
    private func curl(_ endpoint: Endpoint) -> String {
        switch endpoint.icon {
        case "claude":
            "curl \(origin)/v1/messages -H \"x-api-key: $CPA_KEY\" -H \"anthropic-version: 2023-06-01\" -H \"content-type: application/json\" -d '{\"model\":\"\(ProxyDefaultModels.Anthropic.middle)\",\"max_tokens\":256,\"messages\":[{\"role\":\"user\",\"content\":\"Hello\"}]}'"
        case "gemini":
            "curl \(origin)/v1beta/models/gemini-3.8-flash:generateContent -H \"x-goog-api-key: $CPA_KEY\" -H \"content-type: application/json\" -d '{\"contents\":[{\"parts\":[{\"text\":\"Hello\"}]}]}'"
        default:
            "curl \(origin)/v1/chat/completions -H \"authorization: Bearer $CPA_KEY\" -H \"content-type: application/json\" -d '{\"model\":\"\(ProxyDefaultModels.OpenAI.middle)\",\"messages\":[{\"role\":\"user\",\"content\":\"Hello\"}]}'"
        }
    }

    private var endpoints: [Endpoint] {
        [
            .init(icon: "openai", title: "OpenAI", note: L("Responses and Chat Completions", "Responses 和 Chat Completions"), base: "/v1", routes: [
                ("Responses", "/v1/responses", false), ("Chat Completions", "/v1/chat/completions", false), ("Completions", "/v1/completions", false),
                (L("Model list", "模型列表"), "/v1/models", false), ("Responses · WebSocket", "/v1/responses", true), (L("Responses · compact", "Responses · 压缩"), "/v1/responses/compact", false),
                (L("Codex backend", "Codex 后端"), "/backend-api/codex/responses", false), (L("Codex backend · compact", "Codex 后端 · 压缩"), "/backend-api/codex/responses/compact", false)]),
            .init(icon: "claude", title: "Anthropic", note: L("Messages. SDKs add the path themselves", "Messages，SDK 会自己补全路径"), base: "", routes: [
                ("Messages", "/v1/messages", false), (L("Count tokens", "Token 计数"), "/v1/messages/count_tokens", false)]),
            .init(icon: "gemini", title: "Gemini", note: L("For the Google GenAI SDK, drop /v1beta", "使用 Google GenAI SDK 时去掉 /v1beta"), base: "/v1beta", routes: [
                ("generateContent", "/v1beta/models/{model}:generateContent", false), ("streamGenerateContent", "/v1beta/models/{model}:streamGenerateContent", false),
                ("countTokens", "/v1beta/models/{model}:countTokens", false), ("Interactions", "/v1beta/interactions", false), (L("Model list", "模型列表"), "/v1beta/models", false)])
        ]
    }
}

// MARK: - Models

/// 可用模型，点一下复制模型名。
private struct GatewayModels: View {
    @ObservedObject var manager: CLIProxyGatewayManager
    let isRunning: Bool
    @State private var query = ""
    @State private var expanded: Set<String> = []
    private static let columns = [GridItem(.adaptive(minimum: 210), spacing: 4, alignment: .leading)]
    private static let limit = 12

    private struct Vendor: Identifiable {
        let id: String
        let title: String
        let models: [CLIProxyModelCatalogEntry]
    }

    var body: some View {
        let vendors = vendors
        SettingsGroup(title: L("Models", "模型"), note: vendors.isEmpty ? nil : L("Click a model to copy its name.", "点一下模型，复制它的名称。")) {
            VStack(alignment: .leading, spacing: 14) {
                if vendors.isEmpty {
                    PanelPlaceholder(icon: "square.stack.3d.up", title: emptyTitle, message: emptyMessage)
                }
                ForEach(vendors) { vendor in
                    let isExpanded = expanded.contains(vendor.id) || !query.isEmpty
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: AppSpace.s) {
                            ProviderIconView(gatewayIcon(vendor.id), size: 16)
                            Text(vendor.title).font(AppFont.bodyStrong)
                            Text("\(vendor.models.count)").font(AppFont.number(12, weight: .medium)).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 8).padding(.bottom, 2)
                        LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 2) {
                            ForEach(isExpanded ? vendor.models : Array(vendor.models.prefix(Self.limit))) { GatewayModelCell(entry: $0) }
                        }
                        if vendor.models.count > Self.limit, query.isEmpty {
                            Button(isExpanded ? L("Show fewer", "收起") : L("Show all \(vendor.models.count)", "显示全部 \(vendor.models.count) 个")) {
                                if isExpanded { expanded.remove(vendor.id) } else { expanded.insert(vendor.id) }
                            }
                            .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true))
                        }
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 14)
        } accessory: {
            if manager.modelCatalog.count > 8 { AppSearchField(prompt: L("Model name", "模型名称"), text: $query).frame(width: 220) }
        }
    }

    private var vendors: [Vendor] {
        let text = query.trimmingCharacters(in: .whitespaces)
        let matches = manager.modelCatalog.filter { entry in
            text.isEmpty || ([entry.model.id, entry.model.displayName ?? "", Self.title(entry.providerID)] + entry.routeIDs.values.joined())
                .contains { $0.localizedCaseInsensitiveContains(text) }
        }
        let order = ["openai", "claude", "gemini", "xai", "kimi", "minimax"]
        return Dictionary(grouping: matches, by: \.providerID)
            .map { Vendor(id: $0, title: Self.title($0), models: $1.sorted { $0.model.id.localizedStandardCompare($1.model.id) == .orderedDescending }) }
            .sorted { (order.firstIndex(of: $0.id) ?? 99, $0.title) < (order.firstIndex(of: $1.id) ?? 99, $1.title) }
    }

    private static func title(_ id: String) -> String {
        ["openai": "OpenAI", "claude": "Anthropic", "gemini": "Google", "xai": "xAI", "kimi": "Kimi", "minimax": "MiniMax"][id] ?? L("Other", "其他")
    }

    private var emptyTitle: String {
        if !query.isEmpty { return L("No model matches", "没有匹配的模型") }
        return isRunning ? L("No models yet", "还没有模型") : L("The gateway is off", "网关没有运行")
    }

    private var emptyMessage: String {
        if !query.isEmpty { return L("Try another name.", "换个名称试试。") }
        if let error = manager.modelCatalogError, isRunning { return error }
        return isRunning ? L("Models appear once an account is added.", "添加账号后会列出它能用的模型。") : L("Turn it on to see what you can use.", "启动后显示可用的模型。")
    }
}

private struct GatewayModelCell: View {
    let entry: CLIProxyModelCatalogEntry
    @State private var hovered = false
    @State private var copied = false

    /// 三类接口用的名称不一样时才需要区分。
    private var variants: [(api: String, id: String)] {
        entry.protocols.sorted { $0.sortOrder < $1.sortOrder }.flatMap { api in (entry.routeIDs[api] ?? []).map { (api.title, $0) } }
    }

    var body: some View {
        let variants = variants, differs = Set(variants.map(\.id)).union([entry.model.id]).count > 1
        HStack(spacing: 0) {
            Button { copy(entry.model.id) } label: {
                HStack(spacing: 6) {
                    Text(entry.model.id).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 11)).foregroundStyle(copied ? AppSignal.good : .secondary).opacity(hovered || copied ? 1 : 0)
                }
                .padding(.leading, 8).frame(height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if differs {
                Menu {
                    ForEach(variants, id: \.api) { variant in Button("\(variant.api) · \(variant.id)") { copy(variant.id) } }
                } label: { Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary).frame(width: 24, height: 28).contentShape(Rectangle()) }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
                    .help(L("Other names for each API", "各接口使用的名称")).accessibilityLabel(L("Names for each API", "各接口使用的名称"))
            } else {
                Color.clear.frame(width: 8, height: 1)
            }
        }
        .background(Color.primary.opacity(hovered ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onHover { hovered = $0 }
        .help(entry.model.displayName ?? entry.model.id)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L("Copy \(entry.model.id)", "复制 \(entry.model.id)"))
    }

    private func copy(_ value: String) {
        AppPasteboard.copy(value)
        copied = true
        Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
    }
}
