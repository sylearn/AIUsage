import AgentTools
import Foundation
import QuotaBackend

// MARK: - Harness / Pi / OpenClaw / Hermes 的全局代理
// 客户端只认一个固定入口（端口 + 模型名），真正用哪个节点、哪个模型在代理里决定，已经打开的会话也跟着换。
// 客户端按哪种协议访问入口，决定能切换到哪些节点：
//   • OpenAI 兼容、OpenAI Responses：原样转发，只能在同协议的节点之间切换；
//   • Anthropic：全部节点都能切换，OpenAI 协议的节点由代理转换（与 Claude Code 网关同一套转换）。

extension GlobalProxyConfig {
    /// 用户没有指定时按节点推断：都是同一种协议就用它，原样转发；混着用时选 Anthropic，全部都能切换。
    @MainActor func agentInterface(_ track: GlobalProxyTrack) -> OpenCodeProtocol {
        if let openCodeInterface { return openCodeInterface }
        let apis = Set(AgentNodeCatalog.shared.nodes(track).filter(\.canBeRouted).compactMap { $0.api?.probeProtocol })
        return apis.count == 1 ? apis.first! : apis.isEmpty ? .openAICompatible : .anthropic
    }
}

@MainActor
struct AgentGlobalProxyAdapter: GlobalProxyTrackAdapter {
    let track: GlobalProxyTrack
    var runtime: GlobalProxyRuntime { .instance(for: track) }

    private func node(_ id: String) -> AgentRouteNode? { AgentNodeCatalog.shared.node(id, in: track) }

    func availableNodes(config: GlobalProxyConfig) -> [GlobalProxyNodeRef] {
        let interface = config.agentInterface(track)
        return AgentNodeCatalog.shared.nodes(track)
            .filter { $0.canBeRouted && (interface == .anthropic || $0.api?.probeProtocol == interface) }
            .map { GlobalProxyNodeRef(id: $0.id, name: $0.name) }
    }

    func availableModels(config _: GlobalProxyConfig, nodeId: String) -> [String] { node(nodeId)?.models.map(\.id) ?? [] }

    func routedModel(config: GlobalProxyConfig, nodeId: String) -> String? {
        let models = availableModels(config: config, nodeId: nodeId)
        return config.routedModelOverride(for: nodeId).flatMap { models.contains($0) ? $0 : nil } ?? models.first
    }

    func startEnv(config: GlobalProxyConfig, nodeId: String) -> [String: String]? {
        guard let node = node(nodeId), let key = node.key, let model = routedModel(config: config, nodeId: nodeId) else { return nil }
        let client = config.effectiveClientKey
        switch config.agentInterface(track) {
        case .openAICompatible:
            return ["PROXY_TARGET": "opencode", "OPENCODE_CLIENT_KEY": client, "OPENCODE_PUBLIC_MODEL": config.virtualModel,
                    "OPENCODE_FORCED_MODEL": model, "OPENAI_API_KEY": key, "OPENAI_BASE_URL": node.baseURL]
        case .openAIResponses:
            return ["PROXY_TARGET": "codex", "OPENAI_API_MODE": "responses", "CODEX_CLIENT_KEY": client, "CODEX_PUBLIC_MODEL": config.virtualModel,
                    "CODEX_UPSTREAM_MODEL": model, "OPENAI_API_KEY": key, "OPENAI_BASE_URL": node.baseURL]
        case .anthropic:
            if node.api == .messages {
                return ["PROXY_MODE": "passthrough", "ANTHROPIC_API_KEY": client, "ANTHROPIC_UPSTREAM_URL": root(node),
                        "ANTHROPIC_UPSTREAM_KEY": key, "ANTHROPIC_FORCED_MODEL": model]
            }
            return ["PROXY_MODE": "openai", "ANTHROPIC_API_KEY": client, "OPENAI_API_KEY": key, "OPENAI_BASE_URL": node.baseURL,
                    "OPENAI_API_MODE": mode(node), "ANTHROPIC_FORCED_MODEL": model]
        }
    }

    func switchPayload(config: GlobalProxyConfig, nodeId: String) -> [String: Any]? {
        guard let node = node(nodeId), let key = node.key, let model = routedModel(config: config, nodeId: nodeId) else { return nil }
        switch config.agentInterface(track) {
        case .openAICompatible, .openAIResponses:
            return ["nodeId": node.id, "baseURL": node.baseURL, "apiKey": key, "model": model]
        case .anthropic:
            let passthrough = node.api == .messages
            return [
                "nodeId": node.id, "mode": passthrough ? "passthrough" : "convert", "baseURL": passthrough ? root(node) : node.baseURL, "apiKey": key,
                "apiMode": mode(node), "bigModel": model, "middleModel": model, "smallModel": model, "enableModelAliasMapping": false, "forcedModel": model
            ]
        }
    }

    private func mode(_ node: AgentRouteNode) -> String { node.api == .responses ? "responses" : "chat_completions" }
    /// 代理会自己拼 `/v1/messages`，地址只留到根路径。
    private func root(_ node: AgentRouteNode) -> String { HarnessNode(api: .messages, baseURL: node.baseURL).endpoint }

    func adminPath(config: GlobalProxyConfig) -> String {
        switch config.agentInterface(track) {
        case .openAICompatible: "/__aiusage/admin/opencode-upstream"
        case .openAIResponses: "/__aiusage/admin/codex-upstream"
        case .anthropic: "/__aiusage/admin/claude-upstream"
        }
    }

    // MARK: 客户端配置

    func activateCLIConfig(_ config: GlobalProxyConfig) throws {
        defer { AgentNodeCatalog.shared.refresh(track) }
        let interface = config.agentInterface(track)
        let api: AgentNode.API = switch interface {
        case .openAICompatible: .chat
        case .openAIResponses: .responses
        case .anthropic: .messages
        }
        let base = interface == .anthropic ? config.rootBaseURL : config.codexBaseURL
        let model = entry(config, interface: interface)
        do {
            if let client = track.agentClient {
                try AgentProfile(client).activateGlobal(name: "AIUsage", api: api, baseURL: base, key: config.effectiveClientKey, model: model,
                                                        adaptiveThinking: interface == .anthropic)
            } else {
                for name in HarnessLinkStore.targetProfiles {
                    try HarnessProfile(name: name).activateGlobal(name: "AIUsage", api: api, baseURL: base, key: config.effectiveClientKey, model: model)
                }
            }
        } catch { throw describe(error) }
    }

    /// 入口的模型名是固定的，窗口大小和能力按现在路由到的模型写，新会话据此决定何时压缩上下文、能不能看图。
    private func entry(_ config: GlobalProxyConfig, interface: OpenCodeProtocol) -> AgentNode.Model {
        var entry = AgentNode.Model(id: config.virtualModel)
        guard let node = config.activeNodeId.flatMap(node), let id = routedModel(config: config, nodeId: node.id) else { return entry }
        let known = ModelFacts.shared.filled(node.models.first { $0.id == id } ?? .init(id: id), api: node.api, baseURL: node.baseURL, client: .pi)
        entry.contextWindow = known.contextWindow
        entry.maxTokens = known.maxTokens
        entry.images = known.images
        // Responses 原样带上思考参数；Anthropic 入口用自适应写法，转换给 Responses 节点也认，旧的 Claude 不认。
        let isAccepted = switch interface {
        case .openAIResponses: true
        case .anthropic: track == .pi && (node.api == .responses || AgentProfile.needsAdaptiveThinking(id))
        case .openAICompatible: false
        }
        if known.thinking == true, isAccepted { entry.thinking = true }
        return entry
    }

    func restoreCLIConfig() throws {
        defer { AgentNodeCatalog.shared.refresh(track) }
        do {
            if let client = track.agentClient { try AgentProfile(client).deactivateGlobal() } else {
                for name in HarnessProfile.installedNames() { try HarnessProfile(name: name).deactivateGlobal() }
            }
        } catch { throw describe(error) }
    }

    private struct Failure: LocalizedError { let errorDescription: String? }

    private func describe(_ error: Error) -> Error {
        Failure(errorDescription: track.agentClient.map { agentMessage(error, $0) } ?? harnessMessage(error))
    }

    // 启用之前用的是哪个节点由配置层记下并恢复，没有要先停掉的进程。
    func currentPerNodeActiveIds() -> [String] { [] }
    func deactivatePerNode(_ ids: [String]) async {}
    func activatePerNode(_ ids: [String]) async -> Bool { true }
}
