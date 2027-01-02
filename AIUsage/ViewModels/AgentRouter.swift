import AgentTools
import Foundation
import QuotaBackend

// MARK: - 选用节点和模型
// Harness、Pi、OpenClaw、Hermes 都有两种用法：直接写进客户端的默认设置（新会话生效），或经过全局代理（立即生效）。
// 页面和菜单栏只说「用这个节点的这个模型」，走哪一种由这里决定。

@MainActor
enum AgentRouter {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func manager(_ track: GlobalProxyTrack) -> GlobalProxyManager { .agent(track) }
    static func isGlobal(_ track: GlobalProxyTrack) -> Bool { manager(track).isEnabled }

    /// 这个节点打开时用哪个模型：用户给它选过的，没选过就是第一个。
    static func preferredModel(of node: AgentRouteNode, in track: GlobalProxyTrack) -> String? {
        let chosen = manager(track).config.routedModelOverride(for: node.id)
        return node.models.contains { $0.id == chosen } ? chosen : node.models.first?.id
    }

    /// 现在用谁。全局代理开着时是代理里的节点，否则是客户端配置里写着的。
    static func current(_ track: GlobalProxyTrack) -> (node: AgentRouteNode?, name: String?, model: String?) {
        let catalog = AgentNodeCatalog.shared, manager = manager(track)
        if manager.isEnabled {
            let node = catalog.node(manager.activeNodeId, in: track)
            return (node, node?.name ?? L("Global proxy", "全局代理"), manager.routedModel(for: manager.activeNodeId))
        }
        let state = catalog.state(track), node = catalog.node(state.nodeID, in: track)
        if track == .harness, state.provider == HarnessAccount.provider { return (nil, L("DeepSeek account", "DeepSeek 账号"), state.model) }
        return (node, node?.name ?? state.provider.map(AgentProviderName.title), state.model)
    }

    /// 用这个节点；model 为 nil 时用它上次选的模型。profile 是 Harness 的配置档。
    static func use(_ node: AgentRouteNode, model: String? = nil, in track: GlobalProxyTrack, profile: String? = nil) async throws {
        guard let model = model ?? preferredModel(of: node, in: track) else { return }
        let manager = manager(track)
        guard manager.isEnabled else {
            // 记住给这个节点选的模型，关掉再打开还是它。
            manager.rememberModel(model, for: node.id)
            defer { AgentNodeCatalog.shared.refresh(track) }
            if let client = track.agentClient {
                do {
                    if node.isKeyOnly {
                        // 同一个提供商既有登录又有密钥时，先让客户端改用密钥。
                        let accounts = AgentNodeCatalog.shared.state(track).accounts
                        if let key = accounts.first(where: { $0.provider == node.id && $0.kind == .key }) { try await prefer(key, among: accounts, in: track) }
                        return try AgentProfile(client).select(provider: node.id, model: model)
                    }
                    let profile = try AgentProfile(client)
                    guard let own = profile.nodes.first(where: { $0.id == node.id }) else { throw AgentProfile.Problem.conflict }
                    try profile.select(own, model: model)
                } catch let error as ClientCommand.Failure { throw Failure(errorDescription: error.message) } catch { throw Failure(errorDescription: agentMessage(error, client)) }
            } else {
                do {
                    let profile = try HarnessProfile(name: profile ?? HarnessLinkStore.primaryProfile)
                    if node.isKeyOnly { return try profile.select(provider: node.id, model: model) }
                    guard let own = profile.nodes.first(where: { $0.id == node.id }) else { throw HarnessProfile.Problem.conflict }
                    try profile.select(own, model: model)
                } catch { throw Failure(errorDescription: harnessMessage(error)) }
            }
            return
        }
        guard manager.node(for: node.id) != nil else { throw Failure(errorDescription: reason(node, in: track)) }
        manager.operationError = nil
        guard await manager.switchRoutedModel(to: model, for: node.id) else { throw Failure(errorDescription: manager.operationError ?? L("Couldn't switch the model.", "没有切换成功。")) }
        if manager.activeNodeId != node.id, await !manager.switchActiveNode(to: node.id) {
            throw Failure(errorDescription: manager.operationError ?? L("Couldn't switch the node.", "没有切换成功。"))
        }
    }

    /// 能不能选配置里还没写的模型。跟着 API 提供商走的节点不行：模型由提供商决定，补进去会被下次同步覆盖。
    static func canPickMore(_ node: AgentRouteNode, in track: GlobalProxyTrack) -> Bool {
        // 官方接口的模型本来由客户端给出；没读到时也让人能选，不至于卡住。
        guard node.acceptsNewModels || node.isKeyOnly && node.models.isEmpty, !node.baseURL.isEmpty else { return false }
        if let client = track.agentClient { return AgentLinkStore.shared.providerID(node: node.id, in: client) == nil }
        return HarnessLinkStore.nodeID(for: CLIProxyGatewayManager.managedProviderID) != node.id && !APIProviderStore.shared.providers.contains { HarnessLinkStore.nodeID(for: $0.id) == node.id }
    }

    /// 这个节点可以选的全部模型：配置里写着的，加上接口报出来的。
    static func choices(_ node: AgentRouteNode, in track: GlobalProxyTrack) -> [String] {
        let own = node.models.map(\.id)
        return canPickMore(node, in: track) ? own + ClientModelLists.shared.offered(track, node).filter { !own.contains($0) } : own
    }

    /// 选了接口提供、但客户端配置里还没写的模型：补进配置，客户端才认得。返回补好之后的节点。
    static func add(_ model: String, to node: AgentRouteNode, in track: GlobalProxyTrack, profile: String? = nil) async throws -> AgentRouteNode {
        var node = node
        guard !node.models.contains(where: { $0.id == model }) else { return node }
        await ModelFacts.shared.prepare([model])
        let entry = ModelFacts.shared.filled(.init(id: model), api: node.api, baseURL: node.baseURL, client: track.agentClient)
        if track.agentClient == .hermes && node.id == AgentNode.inlineID || !node.acceptsNewModels {
            ClientModelLists.shared.remember(model, track, node.id)
        } else if let client = track.agentClient {
            do { try AgentProfile(client).add(entry, to: AgentNode(id: node.id, name: node.name, api: node.api, baseURL: node.baseURL, models: node.models)) }
            catch { throw Failure(errorDescription: agentMessage(error, client)) }
        } else {
            do {
                let profile = try HarnessProfile(name: profile ?? HarnessLinkStore.primaryProfile)
                guard let own = profile.nodes.first(where: { $0.id == node.id }) else { throw HarnessProfile.Problem.conflict }
                try profile.add(entry, to: own)
            } catch { throw Failure(errorDescription: harnessMessage(error)) }
        }
        AgentNodeCatalog.shared.refresh(track)
        node.models.append(entry)
        return node
    }

    /// 让这份登录或密钥排在同一提供商的最前。直接改凭据文件会和正在运行的客户端抢着写，所以用它自己的命令。
    static func prefer(_ account: AgentAccount, among accounts: [AgentAccount], in track: GlobalProxyTrack) async throws {
        let rest = accounts.filter { $0.provider == account.provider && $0.key != account.key }
        // OpenClaw 没排过顺序时，读不出它会先用哪一份，有几份就都排一次。
        guard !rest.isEmpty, !account.isPreferred || track == .openclaw else { return }
        let client = RestartClient(rawValue: track.rawValue)
        if let client { ClientConfigHistory.shared.begin(client) }
        defer { if let client { ClientConfigHistory.shared.end(client) } }
        _ = try await ClientCommand.run(track == .hermes ? ["hermes", "auth", "priority", account.provider, account.key, "0"]
            : ["openclaw", "models", "auth", "order", "set", "--provider", account.provider, account.key] + rest.map(\.key))
    }

    /// 全局代理开着时，这个节点为什么不能用。
    static func reason(_ node: AgentRouteNode, in track: GlobalProxyTrack) -> String {
        if node.models.isEmpty { return L("Choose a model first.", "请先选一个模型。") }
        if node.isKeyOnly, node.baseURL.isEmpty { return L("Only \(track.agentTitle) knows its address, so the global proxy can't use it.", "它的地址只有 \(track.agentTitle) 知道，不能经过全局代理。") }
        if node.key == nil { return L("Its key is kept by \(track.agentTitle) or comes from an environment variable, so the global proxy can't use it.", "它的密钥由 \(track.agentTitle) 另外保管，或来自环境变量，全局代理取不到。") }
        if node.api == .gemini || node.api == nil { return L("The global proxy can't forward this protocol.", "全局代理不能转发这种协议。") }
        let name = manager(track).config.agentInterface(track).displayName
        return L("The global proxy speaks \(name). Turn it off and choose the Anthropic interface to use nodes of every protocol.",
                 "全局代理现在用的是「\(name)」接口。先停用它，把接口改成 Anthropic，就能切换到任何协议的节点。")
    }

    /// 内容变了（密钥、地址、模型），正在用它的全局代理要跟着换。
    static func nodeDidChange(_ id: String, in track: GlobalProxyTrack) async {
        AgentNodeCatalog.shared.refresh(track)
        let manager = manager(track)
        if manager.isEnabled, manager.activeNodeId == id { await manager.reapplyActiveUpstream() }
    }

    /// 全局代理正在用的节点不能直接删，否则已经打开的会话会断。
    static func removalBlock(_ id: String, in track: GlobalProxyTrack) -> String? {
        let manager = manager(track)
        guard manager.isEnabled, manager.activeNodeId == id else { return nil }
        return L("The \(track.agentTitle) global proxy is using this node. Switch to another node or turn the proxy off first.",
                 "\(track.agentTitle) 的全局代理正在用这个节点。请先换到别的节点，或停用全局代理。")
    }
}

/// 客户端自带提供商的名字。
@MainActor
enum AgentProviderName {
    private static let names = [
        "anthropic": "Anthropic", "openai": "OpenAI", "openai-codex": "ChatGPT (Codex)", "openai-api": "OpenAI", "github-copilot": "GitHub Copilot", "copilot": "GitHub Copilot",
        "copilot-acp": "GitHub Copilot", "google": "Google Gemini", "gemini": "Google Gemini", "google-gemini-cli": "Gemini CLI", "google-antigravity": "Antigravity",
        "google-ai-ultra": "Google AI Ultra", "google-vertex": "Google Vertex AI", "openrouter": "OpenRouter", "deepseek": "DeepSeek", "xai": "xAI", "xai-oauth": "xAI",
        "moonshot": "Moonshot", "moonshotai": "Moonshot", "moonshotai-cn": "Moonshot", "kimi-coding": "Kimi For Coding", "zai": "Z.ai", "zai-coding-cn": "智谱", "minimax": "MiniMax",
        "minimax-cn": "MiniMax", "minimax-oauth": "MiniMax", "mistral": "Mistral", "groq": "Groq", "nous": "Nous Portal", "opencode": "OpenCode Zen", "opencode-go": "OpenCode Go",
        "qwen-oauth": "Qwen", "huggingface": "Hugging Face", "vercel-ai-gateway": "Vercel AI Gateway", "ai-gateway": "Vercel AI Gateway", "amazon-bedrock": "Amazon Bedrock", "bedrock": "Amazon Bedrock",
        "radius": "Radius", "cerebras": "Cerebras", "xiaomi": "Xiaomi MiMo", "azure": "Azure OpenAI", "nvidia": "NVIDIA NIM", "fireworks": "Fireworks", "together": "Together AI"
    ]

    static func title(_ id: String) -> String { names[id] ?? id }
}
