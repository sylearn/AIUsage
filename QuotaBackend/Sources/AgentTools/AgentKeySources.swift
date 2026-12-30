import Foundation

// MARK: - 只存了密钥的来源
// 除了写成线路的接口，客户端里还可以只存一把密钥：在 Pi 里 /login 填一个 OpenAI 的 API Key，地址和模型都由客户端自带的目录提供。
// 也有人把接口写在配置文件里，密钥另存在凭据文件里。对用户来说这些都是「用 API Key 的节点」，和登录的订阅账号是两回事，
// 所以一律归到节点，一个来源只出现一次。

/// 官方接口的地址和协议。只收录核对过的；没收录的照样能选用，只是不能经过全局代理，也不能测试连通性。
public enum OfficialAPI {
    public typealias Endpoint = (api: AgentNode.API, baseURL: String)

    private static let table: [String: Endpoint] = [
        "openai": (.responses, "https://api.openai.com/v1"), "openai-api": (.responses, "https://api.openai.com/v1"),
        "anthropic": (.messages, "https://api.anthropic.com"),
        "google": (.gemini, "https://generativelanguage.googleapis.com/v1beta"), "gemini": (.gemini, "https://generativelanguage.googleapis.com/v1beta"),
        "deepseek": (.chat, "https://api.deepseek.com"), "openrouter": (.chat, "https://openrouter.ai/api/v1"), "xai": (.responses, "https://api.x.ai/v1"),
        "groq": (.chat, "https://api.groq.com/openai/v1"), "cerebras": (.chat, "https://api.cerebras.ai/v1"),
        "moonshotai": (.chat, "https://api.moonshot.ai/v1"), "moonshotai-cn": (.chat, "https://api.moonshot.cn/v1"),
        "zai": (.chat, "https://api.z.ai/api/coding/paas/v4"), "zai-coding-cn": (.chat, "https://open.bigmodel.cn/api/coding/paas/v4"),
        "minimax": (.messages, "https://api.minimax.io/anthropic"), "minimax-cn": (.messages, "https://api.minimaxi.com/anthropic"),
        "nvidia": (.chat, "https://integrate.api.nvidia.com/v1"), "huggingface": (.chat, "https://router.huggingface.co/v1"),
        "together": (.chat, "https://api.together.ai/v1"), "fireworks": (.chat, "https://api.fireworks.ai/inference/v1"), "xiaomi": (.chat, "https://api.xiaomimimo.com/v1")
    ]

    public static func endpoint(_ provider: String) -> Endpoint? { table[provider] }
}

/// 客户端自己的凭据文件，只在需要密钥的那一刻读。
struct AgentCredentials: Sendable {
    let client: AgentClient
    let home: URL

    private var file: [String: Any] {
        (try? Data(contentsOf: home.appendingPathComponent("auth.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    /// Pi 的 auth.json 里这个提供商存着的内容，原样返回。
    func piEntry(_ provider: String) -> [String: Any]? { file[provider] as? [String: Any] }

    /// Hermes 会先用的那一份。
    func hermesRow(_ provider: String) -> [String: Any]? {
        ((file["credential_pool"] as? [String: Any])?[provider] as? [[String: Any]])?.min { ($0["priority"] as? Int ?? 0) < ($1["priority"] as? Int ?? 0) }
    }

    func hermesKey(_ provider: String) -> String? {
        guard let row = hermesRow(provider), (row["auth_type"] as? String ?? "api_key") == "api_key" else { return nil }
        if let token = row["access_token"] as? String, !token.isEmpty { return token }
        guard let source = row["source"] as? String, source.hasPrefix("env:") else { return nil }
        return hermesVariable(String(source.dropFirst(4)))
    }

    /// Hermes 自己的 .env。终端里另外设的环境变量取不到。
    func hermesVariable(_ name: String) -> String? {
        guard !name.isEmpty, let text = try? String(contentsOf: home.appendingPathComponent(".env"), encoding: .utf8) else { return nil }
        var found: String?
        for line in text.split(whereSeparator: \.isNewline) {
            var line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("export ") { line = line.dropFirst(7).trimmingCharacters(in: .whitespaces) }
            guard let equals = line.firstIndex(of: "="), line[..<equals].trimmingCharacters(in: .whitespaces) == name else { continue }
            var value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if let quote = value.first, quote == "\"" || quote == "'", let end = value.dropFirst().firstIndex(of: quote) {
                value = String(value[value.index(after: value.startIndex)..<end])
            } else if let comment = value.range(of: " #") {
                value = value[..<comment.lowerBound].trimmingCharacters(in: .whitespaces)
            }
            found = value.isEmpty || value.contains("${") ? nil : value
        }
        return found
    }
}
