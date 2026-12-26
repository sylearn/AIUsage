import AgentTools
import SwiftUI

private extension HarnessNode.API {
    var title: String {
        switch self {
        case .chat: "OpenAI Chat"
        case .responses: "OpenAI Responses"
        case .messages: "Anthropic Messages"
        case .gemini: "Gemini API"
        }
    }

    var shortName: String {
        switch self {
        case .chat: ProxyProtocolName.chat
        case .responses: ProxyProtocolName.responses
        case .messages: ProxyProtocolName.anthropic
        case .gemini: "Gemini"
        }
    }

    var tint: Color {
        switch self {
        case .chat: ProxyTint.openAI
        case .responses: ProxyTint.codex
        case .messages: ProxyTint.anthropic
        case .gemini: ProxyTint.gemini
        }
    }

    /// 连通性测试复用 OpenCode 的探测器；Gemini 原生接口暂不支持。
    var probeProtocol: OpenCodeProtocol? {
        switch self {
        case .chat: .openAICompatible
        case .responses: .openAIResponses
        case .messages: .anthropic
        case .gemini: nil
        }
    }
}

private func harnessProfileTitle(_ id: String) -> String {
    switch id {
    case "web": "Web"
    case "desktop": "Desktop"
    default: id
    }
}

struct HarnessManagementView: View {
    @State private var name = "web"
    @State private var profiles = ["web", "desktop"]
    @State private var profile: HarnessProfile?
    @State private var editing: HarnessNode?
    @State private var deleting: HarnessNode?
    @State private var expandedID: String?
    @State private var search = ""
    @State private var connectivity: [String: ProxyConnectivityTestState] = [:]
    @State private var problem: String?
    @State private var flash: AppFlash?
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var providers = APIProviderStore.shared

    private var routeStatus: ProxyRouteStatus {
        guard let profile else { return .init(phase: .failed, text: L("Configuration unavailable", "配置不可用")) }
        guard let model = profile.defaultModel else {
            return .init(phase: .idle, text: L("New sessions use the Harness preset", "新会话使用 Harness 预设"))
        }
        let node = profile.nodes.first { $0.id == profile.defaultProvider }
        let route = [node?.name, model].compactMap { $0 }.joined(separator: "  ›  ")
        return .init(phase: .live, text: L("New sessions  ›  \(route)", "新会话  ›  \(route)"))
    }

    private var visibleNodes: [HarnessNode] {
        let nodes = profile?.nodes ?? []
        guard let query = search.nilIfBlank else { return nodes }
        return nodes.filter { node in
            ([node.name, node.baseURL] + node.models).contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        ProxyPageScroll {
            ProxyPageHeader(icon: "dsh-desktop", title: "DeepSeek Harness", status: routeStatus) {
                Menu {
                    Picker(L("Profile", "配置档"), selection: $name) {
                        ForEach(profiles, id: \.self) { Text(harnessProfileTitle($0)).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    HStack(spacing: 6) {
                        Text(harnessProfileTitle(name))
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                    }
                }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(ProxyToolbarButtonStyle()).fixedSize()
                .help(L("Profile: ", "配置档：") + (profile?.patch.path ?? ""))
                .accessibilityLabel(L("Profile", "配置档")).accessibilityValue(harnessProfileTitle(name))
                ProxyMoreMenu {
                    Button(L("Reload configuration", "重新读取配置"), systemImage: "arrow.clockwise") { reload() }
                    if let patch = profile?.patch, FileManager.default.fileExists(atPath: patch.path) {
                        Button(L("Show in Finder", "在访达中显示"), systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([patch])
                        }
                    }
                }
                ProxyNewNodeButton(isDisabled: profile == nil) { editing = HarnessNode() }
            }
            if let problem {
                ProxyNotice(icon: "exclamationmark.triangle.fill", tint: .orange,
                            title: L("Harness configuration needs attention", "Harness 配置需要处理"), message: problem) {
                    Button(L("Reload", "重新读取")) { reload() }
                }
            }
            if let profile {
                if profile.nodes.isEmpty {
                    ProxyEmptyState(
                        icon: "dsh",
                        title: L("Connect your first model", "接入第一个模型"),
                        message: L("Distribute a saved provider in one click, or add an endpoint for Harness only.",
                                   "已有 API 提供商可以一键分发过来，也可以单独为 Harness 添加接口。")
                    ) {
                        Button(L("Add Node", "添加节点")) { editing = HarnessNode() }.buttonStyle(ProxyToolbarButtonStyle(isPrimary: true))
                        Button(L("Open API Providers", "打开 API 提供商")) { appState.selectedSection = .apiProviders }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ProxySectionHeader(title: L("Nodes", "节点"), count: profile.nodes.count, search: $search)
                        if visibleNodes.isEmpty { ProxyNoMatches { search = "" } }
                        ForEach(visibleNodes) { row($0, in: profile) }
                        Label(L("Keys stay in Harness's own credential file. Nodes you added inside Harness are not listed.",
                                "密钥保存在 Harness 自己的凭据文件中；在 Harness 内添加的节点不在此显示。"), systemImage: "lock")
                            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4).padding(.top, 4)
                    }
                }
            }
        }
        .appFlashOverlay(flash)
        .onAppear { reload() }
        .onChange(of: name) { expandedID = nil; reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // 用户可能刚在 Harness 里改过设置；编辑中不刷新，交给保存时的冲突检查。
            if editing == nil { reload() }
        }
        .sheet(item: $editing) { node in
            if let profile { HarnessNodeEditor(profile: profile, node: node) { didSave(L("Node saved", "节点已保存")) } }
        }
        .alert(L("Remove node?", "移除节点？"), isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { node in
            Button(L("Remove", "移除"), role: .destructive) {
                if let profile { apply(L("Node removed", "节点已移除")) { try profile.remove(node) } }
            }
            Button(L("Cancel", "取消"), role: .cancel) {}
        } message: { node in
            Text(L("Remove \(node.name) from the \(harnessProfileTitle(name)) profile? Its key is deleted when no other profile uses it. If selected, the default returns to the profile preset.",
                   "从 \(harnessProfileTitle(name)) 配置档移除 \(node.name)；没有其他配置档使用时，密钥也会一并删除。如果它是默认节点，将恢复配置档预设。"))
        }
    }

    private func row(_ node: HarnessNode, in profile: HarnessProfile) -> some View {
        let isDefault = profile.defaultProvider == node.id
        let source = providers.providers.first { HarnessNode.linkedID(for: $0.id) == node.id }
        return ProxyNodeRow(
            content: .init(
                name: node.name,
                upstream: node.baseURL,
                endpoint: proxyHostLabel(node.baseURL),
                protocolName: node.api.shortName,
                protocolTint: node.api.tint,
                badges: source == nil ? [] : [.init(text: L("Linked", "已链接"), tint: .secondary,
                                                   help: L("Follows the API provider", "内容跟随 API 提供商"))],
                models: node.models,
                currentModel: isDefault ? profile.defaultModel : node.models.count == 1 ? node.models.first : nil,
                tint: ProxyTint.harness,
                isOn: isDefault,
                toggleHelp: isDefault ? L("Return new sessions to the Harness preset", "新会话恢复 Harness 预设")
                    : L("Use for new sessions", "用于新会话"),
                connectivity: connectivity[node.id],
                isExpanded: expandedID == node.id
            ),
            onToggle: {
                if isDefault {
                    apply(L("Default restored to the preset", "已恢复预设")) { try profile.clearSelection() }
                } else if let model = node.models.first {
                    select(model, node: node, in: profile)
                }
            },
            onSelectModel: { select($0, node: node, in: profile) },
            onTest: node.api.probeProtocol == nil ? nil : { test(node, in: profile) },
            onEdit: { edit(node, linkedTo: source) },
            onExpand: { withAnimation(.easeInOut(duration: 0.2)) { expandedID = expandedID == node.id ? nil : node.id } },
            menu: {
                if node.api.probeProtocol != nil {
                    Button(L("Test connectivity", "测试连通性"), systemImage: "bolt.horizontal.circle") { test(node, in: profile) }
                }
                Button(source == nil ? L("Edit…", "编辑…") : L("Edit in API Providers", "在 API 提供商中编辑"),
                       systemImage: "square.and.pencil") { edit(node, linkedTo: source) }
                Divider()
                Button(L("Remove…", "移除…"), systemImage: "trash", role: .destructive) { deleting = node }
            },
            detail: {
                ProxyDetailGrid(rows: [
                    ("Base URL", node.baseURL), (L("Protocol", "协议"), node.api.title),
                    (L("Models", "模型"), node.models.joined(separator: ", ")),
                    (L("Config file", "配置文件"), (profile.patch.path as NSString).abbreviatingWithTildeInPath)
                ])
            }
        )
    }

    private func edit(_ node: HarnessNode, linkedTo source: APIProvider?) {
        // 链接节点的内容由提供商决定，在这里改会被下次同步覆盖。
        if source == nil { editing = node } else { appState.selectedSection = .apiProviders }
    }

    private func select(_ model: String, node: HarnessNode, in profile: HarnessProfile) {
        apply(L("New sessions use \(model)", "新会话将使用 \(model)")) { try profile.save(node, key: nil, select: model) }
    }

    private func test(_ node: HarnessNode, in profile: HarnessProfile) {
        guard let protocolType = node.api.probeProtocol, connectivity[node.id]?.isTesting != true else { return }
        connectivity[node.id, default: .init()].isTesting = true
        let model = profile.defaultProvider == node.id ? profile.defaultModel ?? "" : node.models.first ?? ""
        let probe = OpenCodeNode(id: node.id, name: node.name, baseURL: node.baseURL, apiKey: profile.key(for: node) ?? "",
                                 protocolType: protocolType, modelEntries: node.models.map { .init(id: $0) }, defaultModel: model)
        Task { connectivity[node.id] = await OpenCodeConnectivityTester.test(node: probe) }
    }

    private func apply(_ message: String, _ action: () throws -> Void) {
        do { try action(); didSave(message) } catch { problem = harnessMessage(error) }
    }

    private func didSave(_ message: String) {
        reload()
        HarnessLinkStore.shared.refresh()
        if problem == nil { AppFlashPresenter.present(.success(message), into: $flash) }
    }

    private func reload() {
        profiles = ["web", "desktop"] + HarnessProfile.installedNames().filter { !["web", "desktop"].contains($0) }
        do {
            profile = try HarnessProfile(name: name)
            problem = nil
        } catch {
            profile = nil
            problem = harnessMessage(error)
        }
    }
}

private struct HarnessNodeEditor: View {
    let profile: HarnessProfile
    let saved: () -> Void
    private let original: HarnessNode?
    @State private var node: HarnessNode
    @State private var key = ""
    @State private var filledAddress: String?
    @State private var catalog: String
    @State private var selection: String
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var providers = APIProviderStore.shared
    @ObservedObject private var gateway = CLIProxyGatewayManager.shared

    init(profile: HarnessProfile, node: HarnessNode, saved: @escaping () -> Void) {
        self.profile = profile
        self.saved = saved
        original = profile.nodes.first { $0.id == node.id }
        _node = State(initialValue: node)
        _catalog = State(initialValue: node.models.joined(separator: "\n"))
        _selection = State(initialValue: profile.defaultProvider == node.id ? profile.defaultModel ?? "" : "")
    }

    private var models: [String] {
        var seen = Set<String>()
        return catalog.split(whereSeparator: { $0.isNewline || $0 == "," || $0 == "，" })
            .compactMap { String($0).nilIfBlank }.filter { seen.insert($0).inserted }
    }

    private var needsKey: Bool { original?.endpoint != node.endpoint }

    private var addressExample: String {
        switch node.api {
        case .chat, .responses: "https://gateway.example/v1"
        case .messages: "https://gateway.example"
        case .gemini: "https://gateway.example/v1beta"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                ProviderIconView("dsh-desktop", size: 34).accessibilityHidden(true)
                Text(original == nil ? L("Add node", "添加节点") : L("Edit node", "编辑节点"))
                    .font(.title3.weight(.semibold))
                GatewayQuietBadge(text: harnessProfileTitle(profile.name))
                Spacer()
                Menu(L("Fill from", "从现有配置填入")) {
                    Button(gateway.runtime.state.isRunning ? L("Local CPA", "本机 CPA")
                           : L("Local CPA · stopped", "本机 CPA · 未启动")) { Task { await fillCPA() } }
                        .disabled(!gateway.runtime.state.isRunning)
                    Divider()
                    ForEach(providers.providers.filter { $0.id != CLIProxyGatewayManager.managedProviderID }) { source in
                        Button(source.displayName) { fill(source) }
                    }
                }.fixedSize()
            }
            GatewayCard(padding: 14) {
                VStack(spacing: 12) {
                    Picker(L("API", "协议"), selection: $node.api) {
                        ForEach(HarnessNode.API.allCases, id: \.self) { api in
                            Text(api.shortName).tag(api).help(api.title)
                        }
                    }
                    .labelsHidden().pickerStyle(.segmented)
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                        GridRow {
                            Text(L("Name", "节点名称"))
                            TextField(L("Node name", "节点名称"), text: $node.name)
                        }
                        GridRow {
                            Text("Base URL")
                            TextField("Base URL", text: $node.baseURL, prompt: Text(addressExample))
                        }
                        GridRow {
                            Text("API Key")
                            SecureField("API Key", text: $key, prompt: Text(needsKey
                                ? L("Required", "必填") : L("Leave blank to keep current key", "留空保留当前密钥")))
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                }
            }
            .onChange(of: node.baseURL) {
                if let filledAddress, node.baseURL != filledAddress {
                    key = ""
                    self.filledAddress = nil
                }
            }
            GatewayCard(padding: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(L("Models", "模型 ID"), systemImage: "cube").fontWeight(.medium)
                        GatewayQuietBadge(text: String(models.count), tint: node.api.tint)
                        Spacer()
                        Text(L("One per line or comma-separated", "每行一个，也可用逗号分隔"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    TextEditor(text: $catalog)
                        .font(.body.monospaced())
                        .scrollContentBackground(.hidden)
                        .frame(height: 76)
                        .padding(7)
                        .background(.background, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary).allowsHitTesting(false))
                        .accessibilityLabel(L("Model IDs", "模型 ID"))
                    HStack {
                        Text(L("New sessions", "新会话默认模型"))
                        Spacer()
                        Picker(L("New sessions", "新会话默认模型"), selection: $selection) {
                            if profile.defaultProvider != node.id || models.isEmpty {
                                Text(L("Keep current default", "保持原设置")).tag("")
                            }
                            ForEach(models, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 280, alignment: .trailing)
                        .disabled(models.isEmpty)
                    }
                }
            }
            .onChange(of: catalog) {
                if !models.contains(selection) {
                    selection = profile.defaultProvider == node.id ? models.first ?? "" : ""
                }
            }
            if let problem { GatewayErrorBanner(message: problem) }
            HStack {
                Label(L("Key stored in Harness credentials", "密钥存入 Harness 凭据文件"), systemImage: "lock")
                    .foregroundStyle(.secondary).font(.caption)
                Spacer()
                Button(L("Cancel", "取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Save", "保存")) {
                    node.models = models
                    node.name = node.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    node.baseURL = node.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    do {
                        try profile.save(node, key: key.nilIfBlank, select: selection.nilIfBlank)
                        saved()
                        dismiss()
                    } catch { problem = harnessMessage(error) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(node.name.nilIfBlank == nil || node.baseURL.nilIfBlank == nil || models.isEmpty
                          || (needsKey && key.nilIfBlank == nil))
            }
        }
        .padding(22)
        .frame(width: 520)
    }

    private func fill(_ source: APIProvider) {
        node.name = source.displayName
        node.baseURL = source.baseURL
        node.api = source.format.harnessAPI
        node.baseURL = node.endpoint
        filledAddress = node.baseURL
        key = source.apiKey
        catalog = source.models.map(\.name).joined(separator: "\n")
        selection = profile.defaultProvider == node.id ? source.effectiveDefaultModel : ""
        problem = nil
    }

    private func fillCPA() async {
        await gateway.refreshAvailableModels()
        guard let secret = gateway.runtime.managedProviderClientAPIKey, gateway.runtime.state.isRunning else {
            problem = L("Start CPA before importing.", "请先启动 CPA。")
            return
        }
        node.name = "CPA"
        node.baseURL = gateway.runtime.baseURL.appendingPathComponent("v1").absoluteString
        node.api = .chat
        filledAddress = node.baseURL
        key = secret
        catalog = gateway.availableModels.map(\.id).joined(separator: "\n")
        selection = profile.defaultProvider == node.id ? models.first ?? "" : ""
        problem = nil
    }
}
