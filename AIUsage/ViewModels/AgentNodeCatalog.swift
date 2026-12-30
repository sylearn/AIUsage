import AgentTools
import Combine
import Foundation
import QuotaBackend

// MARK: - Harness / Pi / OpenClaw / Hermes 的节点目录
// 这四个客户端的节点写在各自的配置文件里，没有另外的节点库。页面、菜单栏、仪表盘和全局代理都从这里取，
// 免得各自反复解析文件。文件有改动时重新读：回到 AIUsage、保存节点、分发提供商之后都会刷新。

extension GlobalProxyTrack {
    /// 节点写在客户端自己配置里的四条轨道。
    static let agents: [GlobalProxyTrack] = [.harness, .pi, .openclaw, .hermes]
    var isAgent: Bool { Self.agents.contains(self) }

    var agentClient: AgentClient? {
        switch self {
        case .pi: .pi
        case .openclaw: .openClaw
        case .hermes: .hermes
        default: nil
        }
    }

    var sessionTool: SessionTool? {
        switch self {
        case .harness: .harness
        case .pi: .pi
        case .openclaw: .openclaw
        case .hermes: .hermes
        default: nil
        }
    }

    var agentTitle: String { self == .harness ? "Harness" : agentClient?.displayName ?? rawValue }
}

extension AgentClient {
    var track: GlobalProxyTrack {
        switch self {
        case .pi: .pi
        case .openClaw: .openclaw
        case .hermes: .hermes
        }
    }
}

extension ProxyTarget {
    var agentTrack: GlobalProxyTrack? { self == .harness ? .harness : agentClient?.track }
}

extension MenuBarClient {
    /// 节点写在客户端自己配置里的四个客户端；其余为 nil。
    var track: GlobalProxyTrack? { GlobalProxyTrack(rawValue: rawValue).flatMap { $0.isAgent ? $0 : nil } }
}

/// 一个可以选用的节点，四个客户端同一种写法。
struct AgentRouteNode: Identifiable, Equatable {
    let id: String
    let name: String
    let api: AgentNode.API?
    let baseURL: String
    /// 写成环境变量或命令的密钥取不到，为 nil；这样的节点只能直接用，不能经过全局代理。
    let key: String?
    var models: [AgentNode.Model]
    let isManaged: Bool
    /// 客户端里只存了一把密钥，地址和模型由客户端自带的目录提供。
    var isKeyOnly = false
    /// 可以选接口提供、但客户端配置里还没写的模型，选中时补进去。
    var acceptsNewModels = false

    /// 全局代理能不能转发：要有地址和密钥，协议也要支持。
    var canBeRouted: Bool { key != nil && !baseURL.isEmpty && !models.isEmpty && (api == .chat || api == .responses || api == .messages) }
}

struct AgentRouteState: Equatable {
    var nodes: [AgentRouteNode] = []
    /// 客户端配置里现在写着的默认来源和模型。
    var provider: String?
    var model: String?
    var usesGlobal = false
    var accounts: [AgentAccount] = []

    /// 在客户端里登录的订阅账号。只存了密钥的不算，那些在节点里。
    var logins: [AgentAccount] { accounts.filter { $0.kind == .login } }
    /// 正在用登录的账号。OpenClaw 里同一个提供商可以既有登录又有密钥，看排在前面的是哪种。
    var usesLogin: Bool { logins.contains { $0.provider == provider && $0.isPreferred } }
    /// 正在用的节点；用着账号时为 nil。
    var nodeID: String? { usesLogin ? nil : provider }
}

@MainActor
final class AgentNodeCatalog: ObservableObject {
    static let shared = AgentNodeCatalog()

    @Published private(set) var states: [GlobalProxyTrack: AgentRouteState] = [:]

    private init() { refresh() }

    func state(_ track: GlobalProxyTrack) -> AgentRouteState { states[track] ?? .init() }
    func nodes(_ track: GlobalProxyTrack) -> [AgentRouteNode] { state(track).nodes }
    func node(_ id: String?, in track: GlobalProxyTrack) -> AgentRouteNode? { id.flatMap { id in nodes(track).first { $0.id == id } } }

    func refresh() { GlobalProxyTrack.agents.forEach(refresh) }

    func refresh(_ track: GlobalProxyTrack) {
        // 配置暂时读不出时保留上次的结果，不当成节点没了。
        guard let state = Self.load(track) else { return }
        if states[track] != state { states[track] = state }
    }

    /// 问客户端自带的提供商各有哪些模型，问到后更新节点。
    func loadModels(_ track: GlobalProxyTrack, only provider: String? = nil) async {
        let state = state(track)
        let all = Set(state.logins.map(\.provider)).union(state.nodes.filter(\.isKeyOnly).map(\.id))
        await ClientModelLists.shared.load(track, providers: provider.map { [$0] } ?? all, force: provider != nil)
        refresh(track)
    }

    private static func load(_ track: GlobalProxyTrack) -> AgentRouteState? {
        if let client = track.agentClient {
            guard AgentPresence.has(client) else { return .init() }
            guard let profile = try? AgentProfile(client) else { return nil }
            let accounts = profile.accounts()
            var nodes = profile.nodes.map { node in
                let isInline = node.id == AgentNode.inlineID
                return AgentRouteNode(id: node.id, name: node.name == node.id ? AgentProviderName.title(node.id) : node.name, api: node.api, baseURL: node.baseURL, key: profile.key(for: node),
                                      models: isInline ? merged(node.models, ClientModelLists.shared.models(track, node.id)) : node.models,
                                      isManaged: node.isManaged, acceptsNewModels: isInline || profile.canAddModels(to: node))
            }
            nodes += profile.keyNodes(accounts).map { node in
                let current = profile.defaultProvider == node.id ? [profile.defaultModel].compactMap { $0 } : []
                return AgentRouteNode(id: node.id, name: node.name.nilIfBlank ?? AgentProviderName.title(node.id), api: node.api, baseURL: node.baseURL, key: profile.key(for: node),
                                      // 客户端目录里的排前面，自己补的跟在后面；自己写过的窗口、价格等保留。
                                      models: merged([], ClientModelLists.shared.models(track, node.id) + node.models.map(\.id) + current)
                                          .map { model in node.models.first { $0.id == model.id } ?? model },
                                      isManaged: false, isKeyOnly: true, acceptsNewModels: profile.canAddModels(to: node))
            }
            return .init(nodes: AgentNodeOrder.sorted(nodes, track), provider: profile.defaultProvider, model: profile.defaultModel, usesGlobal: profile.usesGlobal, accounts: accounts)
        }
        guard track == .harness, FileManager.default.fileExists(atPath: HarnessProfile.defaultHome.path) else { return .init() }
        guard let profile = try? HarnessProfile(name: HarnessLinkStore.primaryProfile) else { return nil }
        return .init(nodes: harnessNodes(profile), provider: profile.defaultProvider, model: profile.defaultModel, usesGlobal: profile.usesGlobal)
    }

    private static func merged(_ own: [AgentNode.Model], _ others: [String]) -> [AgentNode.Model] {
        others.reduce(into: own) { models, id in if !models.contains(where: { $0.id == id }) { models.append(.init(id: id)) } }
    }

    static func harnessNodes(_ profile: HarnessProfile) -> [AgentRouteNode] {
        let own = profile.nodes.map { node in
            AgentRouteNode(id: node.id, name: node.name, api: node.api, baseURL: node.baseURL, key: profile.key(for: node),
                           models: node.models.map { node.details[$0] ?? .init(id: $0) }, isManaged: node.isManaged, acceptsNewModels: true)
        }
        // 用户在 Harness 里启用的 OpenAI、Anthropic 等，模型由 Harness 自带目录提供。
        let builtIn = profile.builtInProviders.map { id in
            let official = OfficialAPI.endpoint(id), current = profile.defaultProvider == id ? [profile.defaultModel].compactMap { $0 } : []
            return AgentRouteNode(id: id, name: AgentProviderName.title(id), api: official?.api, baseURL: official?.baseURL ?? "", key: profile.key(forBuiltIn: id),
                                  models: merged([], ClientModelLists.shared.models(.harness, id) + current), isManaged: false, isKeyOnly: true)
        }
        return AgentNodeOrder.sorted(own + builtIn, .harness)
    }
}

enum HarnessHome {
    static var path: String { HarnessProfile.defaultHome.path }
}

/// 节点的显示顺序。客户端的配置里没有先后，所以存在 AIUsage 这边。
@MainActor
enum AgentNodeOrder {
    private static func key(_ track: GlobalProxyTrack) -> String { "agentNodeOrder.\(track.rawValue)" }

    /// 没排过的（新加的）保持原来的相对顺序，跟在后面。
    static func sorted<Node: Identifiable>(_ nodes: [Node], _ track: GlobalProxyTrack) -> [Node] where Node.ID == String {
        let order = UserDefaults.standard.stringArray(forKey: key(track)) ?? []
        guard !order.isEmpty else { return nodes }
        let rank = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        return nodes.enumerated().sorted { (rank[$0.element.id] ?? .max, $0.offset) < (rank[$1.element.id] ?? .max, $1.offset) }.map(\.element)
    }

    static func save(_ ids: [String], _ track: GlobalProxyTrack) {
        UserDefaults.standard.set(ids, forKey: key(track))
        AgentNodeCatalog.shared.refresh(track)
    }
}
