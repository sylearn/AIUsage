import AgentTools
import Foundation

// MARK: - 模型能力
// 自己加的接口，Pi 和 OpenClaw 默认按「不能看图、不能调思考、12.8 万上下文」处理，Harness 按一百万上下文处理。
// 这里从 models.dev 查到实际情况，写节点时补上；查不到就不写，用户填过的不改。
// 存放位置：~/.config/aiusage/model-facts.json，只有模型名和公开参数。

@MainActor
final class ModelFacts {
    static let shared = ModelFacts()

    nonisolated struct Fact: Codable, Equatable, Sendable { var context: Int, images: Bool, thinking: Bool }

    private var facts: [String: Fact] = [:]
    /// 这次运行里已经查过、目录中没有的模型，不反复下载。
    private var unknown: Set<String> = []
    private let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/aiusage/model-facts.json")

    private init() {
        facts = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: Fact].self, from: $0) } ?? [:]
    }

    /// 先查好这些模型，之后 `filled` 才有东西可填。联网最多等几秒，失败就当作不知道。
    func prepare(_ models: [String]) async {
        let missing = Set(models.map(Self.key)).filter { facts[$0] == nil && !unknown.contains($0) }
        guard !missing.isEmpty else { return }
        let found: [String: Fact]? = await withTaskGroup(of: [String: Fact]?.self) { group in
            group.addTask { (try? await ModelsDevPricingService.catalog()).map { ModelsDevPricingService.facts(models: Array(missing), in: $0) } }
            group.addTask { try? await Task.sleep(for: .seconds(6)); return nil }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
        guard let found else { return }
        unknown.formUnion(missing.subtracting(found.keys))
        guard !found.isEmpty else { return }
        facts.merge(found) { $1 }
        guard let data = try? JSONEncoder().encode(facts) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// 把没填的补上。
    func filled(_ model: AgentNode.Model, api: AgentNode.API?, baseURL: String, client: AgentClient? = nil) -> AgentNode.Model {
        guard let fact = facts[Self.key(model.id)] else { return model }
        var model = model
        if model.contextWindow == 0, fact.context > 0 {
            // 中转和订阅转出来的接口，实际窗口常比官方的小。写大了客户端不会及时压缩，长会话会直接报错。
            model.contextWindow = Self.isOfficial(baseURL) ? fact.context : min(fact.context, 200_000)
        }
        if model.images == nil, fact.images { model.images = true }
        if model.thinking == nil, fact.thinking, Self.canTuneThinking(model.id, api: api, client: client) { model.thinking = true }
        return model
    }

    /// 只在确定上游认得这种写法时打开：GPT 走 Responses，Claude 走 Anthropic。其他组合由用户在编辑器里决定。
    static func canTuneThinking(_ model: String, api: AgentNode.API?, client: AgentClient?) -> Bool {
        let id = key(model)
        switch api {
        case .responses: return client != .hermes && (id.range(of: #"^(gpt-([5-9]|[1-9]\d)|o[3-9]|codex)"#, options: .regularExpression) != nil)
        // OpenClaw 没有「自适应思考」这个开关，新的 Claude 会拒绝它的旧写法。
        case .messages: return client == .pi && id.hasPrefix("claude-")
        default: return false
        }
    }

    private static func key(_ model: String) -> String { (model.split(separator: "/").last.map(String.init) ?? model).lowercased() }

    private static let official = ["openai.com", "anthropic.com", "deepseek.com", "googleapis.com", "x.ai", "moonshot.ai", "moonshot.cn", "kimi.com",
                                   "z.ai", "bigmodel.cn", "minimax.io", "minimaxi.com", "mistral.ai", "groq.com", "openrouter.ai", "aliyuncs.com"]

    static func isOfficial(_ baseURL: String) -> Bool {
        guard let host = URL(string: baseURL)?.host?.lowercased() else { return false }
        return official.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}
