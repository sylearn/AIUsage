import Foundation

/// OpenCode 已配置的 MCP 服务名。它的日志把服务名和工具名连成一个词，只有知道服务名才能拆开。
/// 装了哪些工具由 AgentTools 的 ToolLibrary 负责，这里不再另做一份清单。
struct CallAnalyticsInventory {
    let homeDirectory: String
    var environment: [String: String] = ProcessInfo.processInfo.environment

    func openCodeServerNames() -> Set<String> {
        OpenCodeConfigResolver(homeDirectory: homeDirectory, environment: environment).readEffectiveObject().map(Self.serverNames) ?? []
    }

    /// v2 是 `mcp.servers.{name}`，v1 是 `mcp.{name}`。
    static func serverNames(in object: [String: Any]) -> Set<String> {
        guard let mcp = object["mcp"] as? [String: Any] else { return [] }
        let names = (mcp["servers"] as? [String: Any] ?? mcp).keys
        return Set(names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
    }
}
