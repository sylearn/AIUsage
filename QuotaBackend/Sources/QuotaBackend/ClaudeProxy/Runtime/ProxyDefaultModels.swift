import Foundation

/// 新建节点和后台启动参数的默认模型，App 与 QuotaServer 共用这一处。
/// 更换前先查停用日期：
/// https://developers.openai.com/api/docs/deprecations
/// https://platform.claude.com/docs/en/about-claude/model-deprecations
public enum ProxyDefaultModels {
    /// 槽位依次对应 Claude Code 的 Opus、Sonnet、Haiku。
    public enum OpenAI {
        /// 带工具时只能走 Responses（不允许关闭思考），见 `OpenAIEndpoint.preferredAPI`。
        public static let big = "gpt-6.3-astra"
        public static let middle = "gpt-6.2-sol"
        public static let small = "gpt-6-luna"
    }

    public enum Anthropic {
        public static let big = "claude-opus-5-6"
        public static let middle = "claude-sonnet-5-6"
        public static let small = "claude-haiku-5-5"
    }
}

public enum OpenAIEndpoint {
    /// 新建节点用哪种接口。从 GPT-5.4 起，官方 Chat Completions 带工具就不能思考，
    /// Sol 和 Astra 又不许关闭思考，所以官方一律走 Responses；第三方中转多数只有 Chat。
    /// https://developers.openai.com/api/docs/guides/migrate-to-responses
    public static func preferredAPI(for baseURL: String) -> OpenAIUpstreamAPI {
        isOfficial(baseURL) ? .responses : .chatCompletions
    }

    /// OpenAI 自己的接口。它已弃用 `max_tokens`，新模型会直接拒绝；第三方中转多数仍只认旧字段。
    public static func isOfficial(_ baseURL: String) -> Bool {
        URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased() == "api.openai.com"
    }
}
