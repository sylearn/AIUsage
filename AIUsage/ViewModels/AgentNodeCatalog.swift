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
    let models: [AgentNode.Model]
    let isManaged: Bool

    /// 全局代理能不能转发：要有密钥，协议也要支持。
    var canBeRouted: Bool { key != nil && !models.isEmpty && (api == .chat || api == .responses || api == .messages) }
}

struct AgentRouteState: Equatable {
    var nodes: [AgentRouteNode] = []
    /// 客户端配置里现在写着的默认来源和模型。
    var provider: String?
    var model: String?
    var usesGlobal = false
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

    private static func load(_ track: GlobalProxyTrack) -> AgentRouteState? {
        if let client = track.agentClient {
            guard client.isInstalled() else { return .init() }
            guard let profile = try? AgentProfile(client) else { return nil }
            let nodes = profile.nodes.map { AgentRouteNode(id: $0.id, name: $0.name, api: $0.api, baseURL: $0.baseURL, key: profile.key(for: $0), models: $0.models, isManaged: $0.isManaged) }
            return .init(nodes: AgentNodeOrder.sorted(nodes, track), provider: profile.defaultProvider, model: profile.defaultModel, usesGlobal: profile.usesGlobal)
        }
        guard track == .harness, FileManager.default.fileExists(atPath: HarnessProfile.defaultHome.path) else { return .init() }
        guard let profile = try? HarnessProfile(name: HarnessLinkStore.primaryProfile) else { return nil }
        return .init(nodes: harnessNodes(profile), provider: profile.defaultProvider, model: profile.defaultModel, usesGlobal: profile.usesGlobal)
    }

    static func harnessNodes(_ profile: HarnessProfile) -> [AgentRouteNode] {
        AgentNodeOrder.sorted(profile.nodes.map { node in
            AgentRouteNode(id: node.id, name: node.name, api: node.api, baseURL: node.baseURL, key: profile.key(for: node),
                           models: node.models.map { node.details[$0] ?? .init(id: $0) }, isManaged: node.isManaged)
        }, .harness)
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
