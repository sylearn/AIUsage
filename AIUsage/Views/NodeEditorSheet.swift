import AgentTools
import QuotaBackend
import SwiftUI

extension HarnessNode.API {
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

private struct EditorPanel<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content().padding(14).frame(maxWidth: .infinity, alignment: .leading).appPanel() }
}

/// 添加或编辑一个节点。Harness、Pi、OpenClaw、Hermes 共用，保存到哪里由调用方决定。
struct NodeEditorSheet: View {
    struct Draft: Equatable {
        var name = "", api = HarnessNode.API.chat, baseURL = "", models: [String] = []
        /// 从上游获取模型时顺带查到的公开价格（美元 / 百万 token）。
        var prices: [String: AgentNode.Model.Price] = [:]

        /// Anthropic SDK 会自己拼 `/v1/messages`，地址只能留到根路径；比较地址有没有变时也按它。
        var endpoint: String { HarnessNode(api: api, baseURL: baseURL).endpoint }
    }

    let icon: String
    var badge: String?
    let apis: [HarnessNode.API]
    let original: Draft?
    /// 复制节点时预先填好的内容和密钥。
    let templateKey: String?
    /// 已保存的密钥，只用来获取模型列表。
    let savedKey: String?
    /// 全局代理开着时，新会话用谁不在这里决定。
    let choosesDefault: Bool
    /// 新会话正在用这个节点时的模型；没在用为 nil。
    let currentModel: String?
    let keyNote: String
    let describe: (Error) -> String
    /// 内容、新密钥（nil 为沿用）、要设为默认的模型（nil 为不改）、能不能调思考程度（nil 为不改）。
    let save: (Draft, String?, String?, Bool?) throws -> Void
    @State private var node: Draft
    @State private var key: String
    @State private var thinking: Bool?
    /// 用户自己动过开关后，不再跟着协议和模型变。
    @State private var choseThinking = false
    @StateObject private var fetched = ModelFetchState()
    @State private var filledAddress: String?
    @State private var catalog: String
    @State private var selection: String
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var providers = APIProviderStore.shared
    @ObservedObject private var gateway = CLIProxyGatewayManager.shared

    /// thinking 为 nil 时不显示「思考」开关：Hermes 与 Harness 自己处理。
    init(icon: String, badge: String? = nil, apis: [HarnessNode.API], original: Draft?, template: Draft? = nil, templateKey: String? = nil, savedKey: String? = nil,
         currentModel: String?, choosesDefault: Bool = true, thinking: Bool? = nil, keyNote: String,
         describe: @escaping (Error) -> String, save: @escaping (Draft, String?, String?, Bool?) throws -> Void) {
        self.icon = icon; self.badge = badge; self.apis = apis; self.original = original; self.currentModel = currentModel
        self.templateKey = templateKey; self.savedKey = savedKey; self.choosesDefault = choosesDefault
        self.keyNote = keyNote; self.describe = describe; self.save = save
        let draft = original ?? template ?? Draft()
        _node = State(initialValue: draft)
        _key = State(initialValue: original == nil ? templateKey ?? "" : "")
        _thinking = State(initialValue: thinking)
        _choseThinking = State(initialValue: original != nil)
        _filledAddress = State(initialValue: original == nil && templateKey != nil ? draft.baseURL : nil)
        _catalog = State(initialValue: draft.models.joined(separator: "\n"))
        _selection = State(initialValue: currentModel ?? "")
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
                ProviderIconView(icon, size: 34).accessibilityHidden(true)
                Text(original == nil ? L("Add node", "添加节点") : L("Edit node", "编辑节点"))
                    .font(.title3.weight(.semibold))
                if let badge { GatewayQuietBadge(text: badge) }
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
            EditorPanel {
                VStack(spacing: 12) {
                    Picker(L("API", "协议"), selection: $node.api) {
                        ForEach(apis, id: \.self) { api in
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
            EditorPanel {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(L("Models", "模型 ID"), systemImage: "cube").fontWeight(.medium)
                        GatewayQuietBadge(text: String(models.count), tint: node.api.tint)
                        Spacer()
                        if node.api == .gemini {
                            Text(L("One per line or comma-separated", "每行一个，也可用逗号分隔")).font(.caption).foregroundStyle(.secondary)
                        } else {
                            ModelFetchControls(state: fetched, baseURL: listAddress, apiKey: key.nilIfBlank ?? (needsKey ? "" : savedKey ?? ""),
                                               style: node.api == .messages ? .anthropic : .openAICompatible, requiresAPIKey: false)
                        }
                    }
                    if !fetched.availableModels.isEmpty {
                        FetchedModelAppendList(state: fetched, existingModels: Set(models), onAppend: { append([$0]) }, onAppendAll: append,
                                               priceLookup: { fetched.publicPrice(for: $0) })
                    }
                    TextEditor(text: $catalog)
                        .font(.body.monospaced())
                        .scrollContentBackground(.hidden)
                        .frame(height: 76)
                        .padding(7)
                        .background(.background, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary).allowsHitTesting(false))
                        .accessibilityLabel(L("Model IDs", "模型 ID"))
                        .help(L("One per line or comma-separated", "每行一个，也可用逗号分隔"))
                    if thinking != nil {
                        Toggle(isOn: Binding(get: { thinking == true }, set: { thinking = $0; choseThinking = true })) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(L("Adjustable thinking", "可调思考程度"))
                                Text(L("Turn off if the endpoint rejects thinking settings", "接口不接受思考参数时请关闭")).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .toggleStyle(.switch).controlSize(.small)
                    }
                    if choosesDefault { HStack {
                        Text(L("New sessions", "新会话默认模型"))
                        Spacer()
                        Picker(L("New sessions", "新会话默认模型"), selection: $selection) {
                            if currentModel == nil || models.isEmpty {
                                Text(L("Keep current default", "保持原设置")).tag("")
                            }
                            ForEach(models, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 280, alignment: .trailing)
                        .disabled(models.isEmpty)
                    } }
                }
            }
            .task(id: "\(node.api.rawValue) \(catalog)") { await suggestThinking() }
            .onChange(of: catalog) {
                if !models.contains(selection) {
                    selection = currentModel == nil ? "" : models.first ?? ""
                }
            }
            if let problem { GatewayNotice(tint: AppSignal.fast, icon: "exclamationmark.triangle.fill", text: problem) {} }
            HStack {
                Label(keyNote, systemImage: "lock")
                    .foregroundStyle(.secondary).font(.caption)
                Spacer()
                Button(L("Cancel", "取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Save", "保存")) {
                    node.models = models
                    node.name = node.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    node.baseURL = node.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    node.prices = models.reduce(into: [:]) { prices, model in
                        guard let price = fetched.publicPrice(for: model) else { return }
                        prices[model] = .init(input: price.inputPerMillionUSD, output: price.outputPerMillionUSD, cacheRead: price.cacheReadPerMillionUSD, cacheWrite: price.cacheCreatePerMillionUSD)
                    }
                    do {
                        try save(node, key.nilIfBlank, choosesDefault ? selection.nilIfBlank : nil, thinking)
                        dismiss()
                    } catch { problem = describe(error) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(node.name.nilIfBlank == nil || node.baseURL.nilIfBlank == nil || models.isEmpty
                          || (needsKey && key.nilIfBlank == nil))
            }
        }
        .padding(22)
        .frame(width: 520)
    }

    /// Anthropic 的地址只到根路径，模型列表在 /v1/models。
    private var listAddress: String {
        node.api == .messages && !node.endpoint.isEmpty ? node.endpoint + "/v1" : node.baseURL
    }

    private func append(_ names: [String]) {
        let added = names.filter { !models.contains($0) }
        guard !added.isEmpty else { return }
        catalog = (models + added).joined(separator: "\n")
    }

    /// 新节点按协议和模型给出合适的默认值；用户动过之后不再改。同时把模型的公开参数查好，保存时要用。
    private func suggestThinking() async {
        try? await Task.sleep(for: .milliseconds(500))
        guard !Task.isCancelled else { return }
        let names = models
        await ModelFacts.shared.prepare(names)
        guard !Task.isCancelled, thinking != nil, !choseThinking else { return }
        thinking = names.contains { name in
            ModelFacts.shared.filled(.init(id: name), api: node.api, baseURL: node.baseURL, client: icon == AgentClient.pi.icon ? .pi : .openClaw).thinking == true
        }
    }

    private func fill(_ source: APIProvider) {
        node.name = source.displayName
        node.baseURL = source.baseURL
        node.api = source.format.harnessAPI
        node.baseURL = node.endpoint
        filledAddress = node.baseURL
        key = source.apiKey
        catalog = source.models.map(\.name).joined(separator: "\n")
        selection = currentModel == nil ? "" : source.effectiveDefaultModel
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
        selection = currentModel == nil ? "" : models.first ?? ""
        problem = nil
    }
}
