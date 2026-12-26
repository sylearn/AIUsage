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
        case .chat: "Chat"
        case .responses: "Responses"
        case .messages: "Anthropic"
        case .gemini: "Gemini"
        }
    }

    var symbol: String {
        switch self {
        case .chat: "bubble.left.and.bubble.right"
        case .responses: "text.line.first.and.arrowtriangle.forward"
        case .messages: "sun.max"
        case .gemini: "sparkles"
        }
    }

    func tint(_ scheme: ColorScheme) -> Color {
        if scheme == .dark {
            return switch self {
            case .chat: .mint
            case .responses: Color(red: 0.57, green: 0.68, blue: 1)
            case .messages: .orange
            case .gemini: Color(red: 0.84, green: 0.61, blue: 1)
            }
        }
        return switch self {
        case .chat: Color(red: 0.02, green: 0.42, blue: 0.39)
        case .responses: Color(red: 0.22, green: 0.32, blue: 0.74)
        case .messages: Color(red: 0.65, green: 0.29, blue: 0.10)
        case .gemini: Color(red: 0.50, green: 0.22, blue: 0.68)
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

private func harnessMessage(_ error: Error) -> String {
    switch error as? HarnessProfile.Problem {
    case .conflict: L("Configuration changed or contains conflicting entries. Reload before editing.",
                      "配置已变更或存在冲突，请刷新后再编辑。")
    case .credentials: L("Check the credential file. A new address requires a new key.",
                         "请检查凭据文件。新增节点或更换地址时请填写密钥。")
    case .unsafePath: L("Unsupported profile path or symbolic link.", "配置路径无效或包含符号链接。")
    case .invalid: L("Check the profile format, endpoint and model IDs.", "请检查配置格式、接口地址和模型 ID。")
    default: L("Unable to access Harness configuration.", "无法读写 Harness 配置。")
    }
}

struct HarnessManagementView: View {
    @State private var name = "web"
    @State private var profiles = ["web", "desktop"]
    @State private var profile: HarnessProfile?
    @State private var editing: HarnessNode?
    @State private var deleting: HarnessNode?
    @Environment(\.colorScheme) private var scheme
    @State private var problem: String?
    @State private var flash: AppFlash?

    private var routeTitle: String {
        guard let profile else { return L("Configuration unavailable", "配置不可用") }
        guard let model = profile.defaultModel else {
            return L("New sessions use the Harness preset", "新会话使用 Harness 预设")
        }
        let node = profile.nodes.first { $0.id == profile.defaultProvider }
        let route = [node?.name, model].compactMap { $0 }.joined(separator: "  ›  ")
        return L("New sessions: \(route)", "新会话：\(route)")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 9) {
                    ProviderIconView("dsh-desktop", size: 52).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("DeepSeek Harness").font(.title2.bold())
                        Text(routeTitle).font(.callout).foregroundStyle(.secondary)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true).help(routeTitle)
                    }
                    Spacer(minLength: 4)
                    Button { reload() } label: { Image(systemName: "arrow.clockwise").frame(width: 26, height: 26) }
                        .buttonStyle(.borderless)
                        .help(L("Reload configuration", "重新读取配置"))
                        .accessibilityLabel(L("Reload configuration", "重新读取配置"))
                    if let profile, !profile.nodes.isEmpty { addButton }
                }
                HStack(spacing: 8) {
                    Picker(L("Profile", "配置档"), selection: $name) {
                        ForEach(profiles, id: \.self) {
                            Text(harnessProfileTitle($0)).tag($0)
                        }
                    }
                    .frame(maxWidth: 220, alignment: .leading)
                    .help(profile?.patch.path ?? "")
                    Spacer()
                    if let profile {
                        Text(L(profile.nodes.count == 1 ? "1 node" : "\(profile.nodes.count) nodes",
                               "\(profile.nodes.count) 个节点"))
                            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    }
                }
                if let problem { GatewayErrorBanner(message: problem) }
                if let profile {
                    if profile.nodes.isEmpty {
                        GatewayCard {
                            VStack(spacing: 12) {
                                ProviderIconView("dsh", size: 42).accessibilityHidden(true)
                                Text(L("Connect your first model", "接入第一个模型")).font(.title3.weight(.semibold))
                                Text(L("Import a provider or local CPA, or enter your own endpoint.",
                                       "从 API 提供商或本机 CPA 填入，也可以手动配置。"))
                                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                                addButton.padding(.top, 4)
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 24)
                        }
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 282), spacing: 14)], spacing: 14) {
                            ForEach(profile.nodes) { node in
                                tile(node, in: profile)
                            }
                        }
                    }
                    Label(L("Keys are stored separately. Only nodes added by AIUsage are shown.",
                            "密钥单独保存在 Harness 凭据文件中，仅显示由 AIUsage 添加的节点。"),
                          systemImage: "lock")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 1080, alignment: .leading)
            .padding(24)
        }
        .overlay(alignment: .bottom) {
            if let flash {
                ToolOperationIsland(message: flash.message, tone: .success, actionLabel: nil, action: {})
                    .padding(.bottom, 18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .onAppear { reload() }
        .onChange(of: name) { reload() }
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
            Text(L("Remove \(node.name) and its key from Harness? If selected, the default returns to the profile preset.",
                   "从 Harness 移除 \(node.name) 和对应密钥。如果它是默认节点，将恢复配置档预设。"))
        }
    }

    private var addButton: some View {
        Button { editing = HarnessNode() } label: {
            Label(L("Add node", "添加节点"), systemImage: "plus")
        }
        .buttonStyle(.borderedProminent).fixedSize()
    }

    private func tile(_ node: HarnessNode, in profile: HarnessProfile) -> some View {
        let selected = profile.defaultProvider == node.id
        let current = selected ? profile.defaultModel : nil
        return GatewayCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 9) {
                    Image(systemName: node.api.symbol)
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(node.api.tint(scheme))
                        .frame(width: 34, height: 34)
                        .background(node.api.tint(scheme).opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
                    Text(node.name).font(.system(size: 15, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle).help(node.name)
                    if selected { GatewayQuietBadge(text: L("Default", "默认"), tint: .accentColor) }
                    Spacer(minLength: 0)
                    Menu {
                        Button(L("Edit node", "编辑节点")) { editing = node }
                        Divider()
                        Button(L("Remove node", "移除节点"), role: .destructive) { deleting = node }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 22, height: 22).contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(L("Node actions", "节点操作"))
                }
                Text(node.baseURL).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(node.baseURL)
                HStack {
                    GatewayQuietBadge(text: node.api.title, tint: node.api.tint(scheme))
                    Spacer()
                    Text(L(node.models.count == 1 ? "1 model" : "\(node.models.count) models",
                           "\(node.models.count) 个模型"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Menu {
                    ForEach(node.models, id: \.self) { model in
                        Button {
                            apply(L("Default model: \(model)", "新会话默认模型：\(model)")) {
                                try profile.save(node, key: nil, select: model)
                            }
                        } label: {
                            if model == current { Label(model, systemImage: "checkmark") }
                            else { Text(model) }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "cube")
                        Text(current ?? L("Set default model", "设为默认模型"))
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.down").font(.caption2.bold())
                    }
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 11).frame(height: 32)
                    .foregroundStyle(selected ? Color.accentColor : Color.primary)
                    .background((selected ? Color.accentColor : .secondary).opacity(0.1), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .menuStyle(.button).menuIndicator(.hidden)
                .help(current ?? L("Choose a model for new sessions", "选择新会话的默认模型"))
                .accessibilityLabel(L("Default model for \(node.name)", "\(node.name) 的默认模型"))
                .accessibilityValue(current ?? L("Not selected", "未选中"))
            }
        }
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1.5).allowsHitTesting(false)
            }
        }
    }

    private func apply(_ message: String, _ action: () throws -> Void) {
        do { try action(); didSave(message) } catch { problem = harnessMessage(error) }
    }

    private func didSave(_ message: String) {
        reload()
        if problem == nil { AppFlashPresenter.present(.success(message), into: $flash) }
    }

    private func reload() {
        let root = HarnessProfile.defaultHome.appendingPathComponent("profiles")
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                                  options: .skipsHiddenFiles)) ?? []
        // headless 禁用本地凭据插件；精简 SDK 和 CUA 也不提供这组模型设置。
        let other = dirs.filter { $0.hasDirectoryPath }.map(\.lastPathComponent)
            .filter { !["web", "desktop", "headless", "sdk-minimal", "cua-mcp"].contains($0) }
        profiles = ["web", "desktop"] + other.sorted()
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
    @Environment(\.colorScheme) private var scheme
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

    private var needsKey: Bool { original?.baseURL != node.baseURL }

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
                            TextField("Base URL", text: $node.baseURL, prompt: Text(node.api == .gemini
                                ? "https://gateway.example/v1beta" : "https://gateway.example/v1"))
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
                        GatewayQuietBadge(text: String(models.count), tint: node.api.tint(scheme))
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
        node.api = switch source.format {
        case .openAIChatCompletions: .chat
        case .openAIResponses: .responses
        case .anthropic: .messages
        }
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
