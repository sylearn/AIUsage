import Foundation
import Observation
import QuotaBackend

// MARK: - Call Analytics Store
// 调用分析的数据。每次都取全部历史，时间段和客户端由页面在后台筛选，切换时不必重新扫描日志；
// 工具库用同一份数据显示每个工具最近用了多少次。读缓存、扫描、整理都不在主线程。

@MainActor
@Observable
final class CallAnalyticsStore {
    static let shared = CallAnalyticsStore()

    private(set) var snapshot = CallAnalyticsSnapshot.empty
    private(set) var toolUsage = ToolUsageIndex()
    /// 数据内容变了才加一。
    private(set) var version = 0
    private(set) var hasLoaded = false
    private(set) var isRefreshing = false
    /// 从工具库跳过来时要筛选的工具。
    var reveal: ToolUsageIndex.Key?

    @ObservationIgnored private var fingerprint = 0

    /// 先用上次的结果顶上，再扫描新增的调用。
    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        if !hasLoaded, let cached = await Task.detached(priority: .userInitiated, operation: { Self.loadCache() }).value { await apply(cached) }
        let fresh = await CallAnalyticsEngine.shared.computeSnapshot(rangeKey: "all", cutoff: nil)
        if await apply(fresh) { Task.detached(priority: .utility) { Self.saveCache(fresh) } }
    }

    @discardableResult
    private func apply(_ next: CallAnalyticsSnapshot) async -> Bool {
        let (hash, usage) = await Task.detached(priority: .userInitiated) { (Self.hash(next), ToolUsageIndex(next, now: Date())) }.value
        let changed = !hasLoaded || hash != fingerprint
        hasLoaded = true
        // 内容没变也要更新「刚刚更新」的时间，但不触发页面重新整理。
        snapshot = next
        guard changed else { return false }
        fingerprint = hash
        toolUsage = usage
        version += 1
        return true
    }

    /// 引擎每次给出的顺序不同，按与顺序无关的方式比较；日期变了也算变化，「今天」要跟着走。
    nonisolated private static func hash(_ snapshot: CallAnalyticsSnapshot) -> Int {
        var result = Int(Calendar.current.startOfDay(for: snapshot.generatedAt).timeIntervalSinceReferenceDate)
        for entry in snapshot.entries { result &+= entry.hashValue }
        for invocation in snapshot.agentInvocations { result &+= invocation.hashValue }
        for source in snapshot.sources { result &+= [source.source.rawValue, source.errorCode ?? "", "\(source.available)"].hashValue }
        return result
    }

    // MARK: - Cache

    nonisolated private static var cacheURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/aiusage/cache/call-analytics-v\(CallAnalyticsSnapshot.currentSchemaVersion).json")
    }

    nonisolated private static func loadCache() -> CallAnalyticsSnapshot? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: cacheURL), let snapshot = try? decoder.decode(CallAnalyticsSnapshot.self, from: data),
              snapshot.schemaVersion == CallAnalyticsSnapshot.currentSchemaVersion, snapshot.rangeKey == "all" else { return nil }
        return snapshot
    }

    nonisolated private static func saveCache(_ snapshot: CallAnalyticsSnapshot) {
        let directory = cacheURL.deletingLastPathComponent(), encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? encoder.encode(snapshot) { try? data.write(to: cacheURL, options: .atomic) }
        // 清掉旧版本留下的缓存。
        for item in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        where item.pathExtension == "json" && item.lastPathComponent.hasPrefix("call-analytics-v") && item.lastPathComponent != cacheURL.lastPathComponent {
            try? FileManager.default.removeItem(at: item)
        }
    }
}
