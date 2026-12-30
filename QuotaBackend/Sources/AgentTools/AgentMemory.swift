import Foundation

/// AIUsage 替客户端记下的几件事：切换之前用的是什么、替它往白名单里补过什么。关闭或移除节点时据此恢复。
/// 存放位置：~/.config/aiusage/agent-defaults.json。里面可能带着密钥，只有自己可读。
struct AgentMemory: Sendable {
    let url: URL

    init(homeDirectory: String) { url = URL(fileURLWithPath: homeDirectory).appendingPathComponent(".config/aiusage/agent-defaults.json") }

    private var all: [String: Any] {
        (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    func value(_ key: String) -> Any? { all[key] }

    func set(_ value: Any?, _ key: String) throws {
        var all = all
        guard value != nil || all[key] != nil else { return }
        all[key] = value
        guard JSONSerialization.isValidJSONObject(all),
              let data = try? JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys]) else { throw AgentProfile.Problem.storage }
        try AgentProfile.write(String(decoding: data, as: UTF8.self), to: url)
    }
}
