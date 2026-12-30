import AgentTools
import Combine
import Foundation

// MARK: - Agent Link Store
// 「API 提供商 → Pi / OpenClaw / Hermes」分发。节点写在各客户端自己的配置里；它们的 id 会出现在客户端的模型列表中，
// 所以取自名称而不是提供商的 UUID，两边的对应关系另存在 ~/.config/aiusage/agent-links.json。
// 用户在客户端里删掉节点后，链接随之失效。

@MainActor
final class AgentLinkStore: ObservableObject {
    static let shared = AgentLinkStore()

    /// 客户端 → 提供商 id → 节点 id。
    private typealias Links = [String: [String: String]]
    @Published private var links: Links = [:]
    /// 各客户端配置里实际存在的节点。
    @Published private var present: [AgentClient: Set<String>] = [:]
    private let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/aiusage/agent-links.json")

    private init() {
        links = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Links.self, from: $0) } ?? [:]
        refresh()
    }

    func refresh() {
        var found: [AgentClient: Set<String>] = [:]
        for client in AgentClient.allCases where AgentPresence.has(client) {
            // 配置暂时读不出时保留上次的结果，不当成节点没了。
            found[client] = (try? AgentProfile(client)).map { Set($0.nodes.map(\.id)) } ?? present[client]
        }
        if found != present { present = found }
    }

    func nodeID(for providerID: String, in client: AgentClient) -> String? {
        links[client.rawValue]?[providerID].flatMap { present[client]?.contains($0) == true ? $0 : nil }
    }

    /// 节点来自哪个提供商；不传客户端时三家都找。
    func providerID(node: String, in client: AgentClient? = nil) -> String? {
        (client.map { [$0] } ?? AgentClient.allCases).lazy.compactMap { self.links[$0.rawValue]?.first { $0.value == node }?.key }.first
    }

    func isLinked(_ providerID: String, in client: AgentClient) -> Bool { nodeID(for: providerID, in: client) != nil }

    /// 本地无鉴权上游没有密钥，但三家都要求填一个。
    private func key(_ provider: APIProvider) -> String { provider.apiKey.nilIfBlank ?? "none" }

    private func node(_ provider: APIProvider, id: String, in client: AgentClient) -> AgentNode {
        // 默认模型排在最前，切换节点时先用它。
        let names = provider.models.sorted { $0.name == provider.effectiveDefaultModel && $1.name != provider.effectiveDefaultModel }
        return AgentNode(id: id, name: provider.displayName, api: provider.format.harnessAPI, baseURL: provider.baseURL, models: names.map { model in
            let price = model.pricing
            let hasPrice = price.inputPerMillion > 0 || price.outputPerMillion > 0
            // 客户端按美元记账，人民币价格要先折算。
            let own = AgentNode.Model(id: model.name, contextWindow: provider.contextLimit, maxTokens: provider.outputLimit,
                                      price: hasPrice ? .init(input: price.inputPerMillionUSD, output: price.outputPerMillionUSD,
                                                              cacheRead: price.cacheReadPerMillionUSD, cacheWrite: price.cacheCreatePerMillionUSD) : nil)
            return ModelFacts.shared.filled(own, api: provider.format.harnessAPI, baseURL: provider.baseURL, client: client)
        })
    }

    func isCurrent(_ provider: APIProvider, in client: AgentClient) -> Bool {
        guard let id = nodeID(for: provider.id, in: client), let profile = try? AgentProfile(client) else { return false }
        return profile.isCurrent(node(provider, id: id, in: client), key: key(provider))
    }

    /// 写入或更新节点。客户端自己的默认模型保持不变，只有原来用的模型已经下架时才换成提供商的默认模型。
    func upsert(_ provider: APIProvider, in client: AgentClient) throws {
        defer { refresh(); AgentNodeCatalog.shared.refresh(client.track) }
        let profile = try AgentProfile(client), known = nodeID(for: provider.id, in: client)
        let node = node(provider, id: known ?? "", in: client)
        let lostDefault = known != nil && profile.defaultProvider == known && !node.models.contains { $0.id == profile.defaultModel }
        let id = try profile.save(node, key: key(provider), select: lostDefault ? node.models.first?.id : nil)
        guard id != known else { return }
        links[client.rawValue, default: [:]][provider.id] = id
        save()
    }

    func remove(_ providerID: String, in client: AgentClient) throws {
        defer { refresh(); AgentNodeCatalog.shared.refresh(client.track) }
        if let id = nodeID(for: providerID, in: client) {
            let profile = try AgentProfile(client)
            if let node = profile.nodes.first(where: { $0.id == id }) { try profile.remove(node) }
        }
        detach(providerID, from: client)
    }

    /// 只忘掉对应关系，节点留在客户端里。
    func detach(_ providerID: String, from client: AgentClient) {
        guard links[client.rawValue]?.removeValue(forKey: providerID) != nil else { return }
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(links) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

func agentMessage(_ error: Error, _ client: AgentClient) -> String {
    let name = client.displayName
    switch error as? AgentProfile.Problem {
    case .conflict: return L("\(name)'s configuration changed in the meantime. Reload and try again.", "\(name) 的配置刚被改动过，请重新读取后再试。")
    case .invalid: return L("Check the address, key and model IDs.", "请检查地址、密钥和模型 ID。")
    case .unreadable: return L("\(name)'s configuration has a format error, so nothing was changed.", "\(name) 的配置文件有格式错误，没有做任何改动。")
    case .storage, nil: return L("\(name)'s configuration can't be read or written.", "无法读写 \(name) 的配置文件。")
    }
}
