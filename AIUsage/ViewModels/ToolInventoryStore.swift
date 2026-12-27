import AgentTools
import Foundation
import Observation
import QuotaBackend

/// 本机装了哪些 MCP 与技能。工具库和调用分析读同一份，数量才对得上。
@MainActor
@Observable
final class ToolInventoryStore {
    static let shared = ToolInventoryStore()

    private(set) var inventory = ToolInventory()
    private(set) var hasLoaded = false
    private(set) var isRefreshing = false
    /// 每次重新读取后加一，供依赖清单的计算判断要不要重来。
    private(set) var version = 0
    /// 从别的页面跳到工具库时要选中的位置。
    var reveal: String?

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        inventory = await ToolLibrary.shared.inventory()
        version += 1
        hasLoaded = true
        isRefreshing = false
    }
}

extension CallSourceKind {
    /// 与用量统计共用颜色、图标和名称。
    nonisolated var family: StatsDataAdapter.SourceFamily {
        switch self {
        case .claude: .claude
        case .codex: .codex
        case .opencode: .opencode
        case .harness: .harness
        case .pi: .pi
        case .openclaw: .openclaw
        case .hermes: .hermes
        }
    }
}
