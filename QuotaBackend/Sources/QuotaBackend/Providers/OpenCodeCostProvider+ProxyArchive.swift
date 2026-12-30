import Foundation

// MARK: - OpenCode Cost Provider: Global Proxy Usage Archive Source
// OpenCode「全局统一代理」轨的用量来自代理日志的永久归档（proxy-usage-opencode-v<v>.json，
// App 侧 OpenCodeProxyRuntime 按激活节点定价就地算成本后增量写出，成本逐条冻结）。
//
// 模型键口径：App 侧已按 `aiusage-<slug>/<model>` 写出（与 opencode.db 直连/路线 B 完全一致），
// 故同节点同模型跨「全局代理」与「直连」两条路径在此按日合并为同一行（不加任何来源后缀）。
// db 侧已排除裸全局 provider `aiusage`，两源是互斥的事件集合，相加不双计。
// 只合并到内存结果，不回写 db 冻结归档——代理归档自身是代理用量的永久真相源。

extension OpenCodeCostProvider {
    func mergeProxyDays(into dbDays: [String: CodexAggregateBucket]) -> [String: CodexAggregateBucket] {
        ProxyArchiveReader.merge(ProxyArchiveReader.days(family: "opencode", homeDirectory: homeDirectory), into: dbDays)
    }
}
