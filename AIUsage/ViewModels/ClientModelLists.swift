import AgentTools
import Combine
import Foundation

/// 客户端自带的提供商能用哪些模型：登录的账号，和只存了一把密钥的官方接口。
/// 向客户端自己要；它没装在常见位置时，用公开目录代替。读到的结果留着，下次打开先显示上次的，再在后台更新。
@MainActor
final class ClientModelLists: ObservableObject {
    static let shared = ClientModelLists()

    @Published private var lists: [String: [String: [String]]]
    @Published private var loading: Set<GlobalProxyTrack> = []
    /// 这次运行里已经读过的，不反复去问。
    private var fresh: [GlobalProxyTrack: Set<String>] = [:]
    private static let key = "clientModelLists"
    /// 接口自己报出来的全部模型，按节点和地址记。
    @Published private var offers: [String: [String]]
    private static let offersKey = "agentNodeModelOffers"

    private init() {
        lists = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: [String: [String]]] ?? [:]
        offers = UserDefaults.standard.dictionary(forKey: Self.offersKey) as? [String: [String]] ?? [:]
    }

    private struct Unavailable: LocalizedError { let errorDescription: String? }
    private static func offerKey(_ track: GlobalProxyTrack, _ node: AgentRouteNode) -> String { "\(track.rawValue)/\(node.id)@\(node.baseURL)" }

    /// 上次从接口读到的模型；还没读过时为空。
    func offered(_ track: GlobalProxyTrack, _ node: AgentRouteNode) -> [String] { offers[Self.offerKey(track, node)] ?? [] }

    func readOffers(_ track: GlobalProxyTrack, _ node: AgentRouteNode) async throws {
        guard let key = node.key else {
            throw Unavailable(errorDescription: L("AIUsage can't read this node's key, so it can't ask for the list. You can still enter a model name above.", "取不到这个节点的密钥，读不了列表。可以在上面直接输入模型名。"))
        }
        let models = try await UpstreamModelListClient.fetchModelIDs(baseURL: node.baseURL, apiKey: key, style: node.api == .messages ? .anthropic : .openAICompatible)
        offers[Self.offerKey(track, node)] = models
        UserDefaults.standard.set(offers, forKey: Self.offersKey)
    }

    func models(_ track: GlobalProxyTrack, _ provider: String) -> [String] { lists[track.rawValue]?[provider] ?? [] }
    func isLoading(_ track: GlobalProxyTrack) -> Bool { loading.contains(track) }

    /// 没有模型表可写的接口（Hermes 直接写在 model 一节里的），用户选过的模型记在这里。
    func remember(_ model: String, _ track: GlobalProxyTrack, _ provider: String) {
        guard !models(track, provider).contains(model) else { return }
        lists[track.rawValue, default: [:]][provider, default: []].append(model)
        save()
    }

    func load(_ track: GlobalProxyTrack, providers: Set<String>, force: Bool = false) async {
        let wanted = force ? providers : providers.subtracting(fresh[track] ?? [])
        guard !wanted.isEmpty, loading.insert(track).inserted else { return }
        defer { loading.remove(track) }
        var found: [String: [String]] = [:]
        switch track {
        case .pi:
            if let text = try? await ClientCommand.run(["pi", "--list-models"]) { found = Self.parsePi(text) }
        case .openclaw:
            for provider in wanted {
                if let text = try? await ClientCommand.run(["openclaw", "models", "list", "--provider", provider, "--all", "--json"]) { found[provider] = Self.parseOpenClaw(text, provider) }
            }
        case .hermes:
            for provider in wanted { found[provider] = AgentProfile.hermesModels(provider) }
        default:
            break
        }
        // 已经有上次的结果时不拿公开目录顶替：那里会列出客户端不认识的模型。
        let missing = wanted.filter { found[$0]?.isEmpty != false && models(track, $0).isEmpty }
        if !missing.isEmpty, let catalog = try? await ModelsDevPricingService.catalog() {
            for provider in missing { found[provider] = ModelsDevPricingService.models(of: Self.publicNames[provider] ?? provider, in: catalog) }
        }
        for provider in wanted { if let models = found[provider], !models.isEmpty { lists[track.rawValue, default: [:]][provider] = models } }
        fresh[track, default: []].formUnion(wanted)
        save()
    }

    private func save() { UserDefaults.standard.set(lists, forKey: Self.key) }

    /// 客户端与公开目录叫法不同的几家。
    private static let publicNames = ["openai-codex": "openai", "openai-api": "openai", "copilot": "github-copilot", "copilot-acp": "github-copilot", "gemini": "google",
                                      "google-gemini-cli": "google", "kimi-coding": "moonshotai", "ai-gateway": "vercel", "vercel-ai-gateway": "vercel", "xai-oauth": "xai", "bedrock": "amazon-bedrock"]

    /// `pi --list-models` 每行一个模型，前两列是提供商和模型名。
    nonisolated static func parsePi(_ text: String) -> [String: [String]] {
        text.split(separator: "\n").dropFirst().reduce(into: [:]) { result, line in
            let columns = line.split(separator: " ", omittingEmptySubsequences: true)
            guard columns.count >= 4 else { return }
            result[String(columns[0]), default: []].append(String(columns[1]))
        }
    }

    nonisolated static func parseOpenClaw(_ text: String, _ provider: String) -> [String] {
        // 启动时的提示可能混在前面。
        guard let start = text.firstIndex(of: "{"), let root = try? JSONSerialization.jsonObject(with: Data(text[start...].utf8)) as? [String: Any] else { return [] }
        return (root["models"] as? [[String: Any]] ?? []).compactMap { $0["key"] as? String }.filter { $0.hasPrefix(provider + "/") }.map { String($0.dropFirst(provider.count + 1)) }
    }
}
