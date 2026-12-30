import AgentTools
import Combine
import Foundation

// MARK: - Harness Link Store
// 「API 提供商 → DeepSeek Harness」分发。节点 id 由提供商 UUID 推出，Harness 配置文件本身就是链接关系，
// 不另存映射；这里只缓存已链接的 id，避免列表渲染时反复解析 YAML。

@MainActor
final class HarnessLinkStore: ObservableObject {
    static let shared = HarnessLinkStore()

    @Published private(set) var linkedIDs: Set<String> = []

    private init() { refresh() }

    /// 分发和全局代理写入的配置档：已安装的 Web / Desktop；都没有时先建 Web。
    static var targetProfiles: [String] {
        let names = HarnessProfile.installedNames().filter { ["web", "desktop"].contains($0) }
        return names.isEmpty ? ["web"] : names
    }

    /// 菜单栏和仪表盘只看一个配置档：桌面版和网页版默认都用 Web，只装了桌面版时看 Desktop。
    static var primaryProfile: String { targetProfiles.contains("web") ? "web" : targetProfiles[0] }

    private func profiles(_ names: [String]) throws -> [HarnessProfile] {
        try names.map { try HarnessProfile(name: $0) }
    }

    func refresh() {
        let ids = Set(HarnessProfile.installedNames()
            .compactMap { try? HarnessProfile(name: $0) }
            .flatMap { $0.nodes.map(\.id) })
        if ids != linkedIDs { linkedIDs = ids }
    }

    /// Harness 节点 id 必须是 UUID。CPA 网关的提供商 id 不是，给它一个固定的。
    static func nodeID(for providerID: String) -> String? {
        providerID == CLIProxyGatewayManager.managedProviderID
            ? "aiusage-c9a00000-0000-4000-8000-000000014420" : HarnessNode.linkedID(for: providerID)
    }

    func isLinked(_ providerID: String) -> Bool {
        Self.nodeID(for: providerID).map(linkedIDs.contains) ?? false
    }

    private func node(_ provider: APIProvider) throws -> HarnessNode {
        guard let id = Self.nodeID(for: provider.id) else { throw HarnessProfile.Problem.invalid }
        var node = HarnessNode(id: id, name: provider.displayName, api: provider.format.harnessAPI,
                               baseURL: provider.baseURL, models: provider.models.map(\.name))
        node.baseURL = node.endpoint
        node.details = Dictionary(provider.models.map { model in
            let known = ModelFacts.shared.filled(.init(id: model.name, contextWindow: provider.contextLimit, maxTokens: provider.outputLimit),
                                                 api: node.api, baseURL: provider.baseURL)
            return (model.name, known)
        }, uniquingKeysWith: { first, _ in first })
        return node
    }

    /// 本地无鉴权上游没有密钥，但 Harness 要求凭据引用必须能解析。
    private func key(_ provider: APIProvider) -> String { provider.apiKey.nilIfBlank ?? "none" }

    /// 各配置档里的节点和密钥都已经是最新的，不用再写。
    func isCurrent(_ provider: APIProvider) -> Bool {
        guard let node = try? node(provider), let profiles = try? profiles(Self.targetProfiles), !profiles.isEmpty else { return false }
        return profiles.allSatisfy { profile in
            profile.nodes.first { $0.id == node.id }.map { $0 == node && !$0.lacksDetails(of: node) } == true && profile.key(for: node) == key(provider)
        }
    }

    /// 写入或更新链接节点。各配置档自己的默认模型保持不变，只有原默认模型已下架时才换成提供商默认模型。
    func upsert(_ provider: APIProvider) throws {
        defer { refresh(); AgentNodeCatalog.shared.refresh(.harness) }
        let node = try node(provider)
        for profile in try profiles(Self.targetProfiles) {
            let lostDefault = profile.defaultProvider == node.id && !node.models.contains(profile.defaultModel ?? "")
            try profile.save(node, key: key(provider), select: lostDefault ? provider.effectiveDefaultModel : nil)
        }
    }

    func remove(_ providerID: String) throws {
        defer { refresh(); AgentNodeCatalog.shared.refresh(.harness) }
        guard let id = Self.nodeID(for: providerID) else { return }
        for profile in try profiles(HarnessProfile.installedNames()) {
            if let node = profile.nodes.first(where: { $0.id == id }) { try profile.remove(node) }
        }
    }
}

extension APIFormat {
    var harnessAPI: HarnessNode.API {
        switch self {
        case .openAIChatCompletions: .chat
        case .openAIResponses: .responses
        case .anthropic: .messages
        }
    }
}

func harnessMessage(_ error: Error) -> String {
    switch error as? HarnessProfile.Problem {
    case .conflict: L("Harness configuration changed or contains conflicting entries. Reload before editing.",
                      "Harness 配置已变更或存在冲突，请刷新后再编辑。")
    case .credentials: L("Check the Harness key. A new address requires a new key.",
                         "请检查 Harness 密钥。新增节点或更换地址时需要填写密钥。")
    case .unsafePath: L("Unsupported Harness profile path or symbolic link.", "Harness 配置路径无效或包含符号链接。")
    case .invalid: L("Check the Harness profile format, endpoint and model IDs.", "请检查 Harness 配置格式、接口地址和模型 ID。")
    default: L("Unable to access Harness configuration.", "无法读写 Harness 配置。")
    }
}
