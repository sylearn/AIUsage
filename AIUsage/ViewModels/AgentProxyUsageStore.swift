import AgentTools
import Combine
import Foundation
import QuotaBackend

// MARK: - Harness / Pi / OpenClaw / Hermes 每个节点用了多少
// 两个来源，互不重复：
//   • 直接使用：客户端自己的会话账本，按节点合计；
//   • 经过全局代理：代理日志，带着真实节点、真实模型、成败和耗时。同时写进永久归档，供用量统计使用。
// 存放位置：~/.config/aiusage/agent-proxy-usage.json。

@MainActor
final class AgentProxyUsageStore: ObservableObject {
    static let shared = AgentProxyUsageStore()

    struct NodeUsage: Equatable {
        var requests = 0, input = 0, output = 0, cacheRead = 0, cacheWrite = 0, cost = 0.0
        /// 知道成败的请求。
        var succeeded = 0, failed = 0
        var lastUsed: Date?

        var tokens: Int { input + output + cacheRead + cacheWrite }
        /// 百分比；没有知道成败的请求时为 nil。
        var successRate: Double? { succeeded + failed > 0 ? Double(succeeded) * 100 / Double(succeeded + failed) : nil }
        /// 输入里有多少来自缓存，百分比。
        var cacheRate: Double? {
            let all = input + cacheRead + cacheWrite
            return all > 0 ? Double(cacheRead) * 100 / Double(all) : nil
        }

        mutating func add(_ usage: AgentNodeUsage) {
            requests += usage.requests; input += usage.input; output += usage.output; cacheRead += usage.cacheRead; cacheWrite += usage.cacheWrite
            cost += usage.cost; succeeded += usage.succeeded; failed += usage.failed
            lastUsed = [lastUsed, usage.lastDay.flatMap(AgentProxyUsageStore.day)].compactMap { $0 }.max()
        }

        mutating func add(_ usage: OpenCodeGlobalNodeUsage) {
            requests += usage.requestCount; input += usage.inputTokens; output += usage.outputTokens; cacheRead += usage.cacheReadTokens; cacheWrite += usage.cacheCreateTokens
            cost += usage.costUsd; succeeded += usage.successCount; failed += usage.failureCount
            lastUsed = [lastUsed, usage.lastRequestAt].compactMap { $0 }.max()
        }
    }

    /// 最近的请求，新的在前。
    @Published private(set) var logs: [GlobalProxyTrack: [ProxyRequestLog]] = [:]
    @Published private(set) var direct: [GlobalProxyTrack: [String: AgentNodeUsage]] = [:]
    @Published private var routed: [GlobalProxyTrack: [String: OpenCodeGlobalNodeUsage]] = [:]

    private static let maxLogs = 300
    private var pendingSave: Task<Void, Never>?
    private let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/aiusage/agent-proxy-usage.json")

    private struct File: Codable {
        var logs: [String: [ProxyRequestLog]] = [:]
        var routed: [String: [String: OpenCodeGlobalNodeUsage]] = [:]
    }

    private init() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url), let file = try? decoder.decode(File.self, from: data) else { return }
        for track in GlobalProxyTrack.agents {
            logs[track] = file.logs[track.rawValue]
            routed[track] = file.routed[track.rawValue]
        }
    }

    func usage(of node: AgentRouteNode, in track: GlobalProxyTrack) -> NodeUsage {
        var sum = usage(ofAccount: node.id, in: track)
        // Hermes 对自定义接口只记地址，不记节点名。
        if track == .hermes, !node.baseURL.isEmpty, let source = direct[track]?.first(where: { $0.key != node.id && Self.sameEndpoint($0.key, node.baseURL) })?.value { sum.add(source) }
        return sum
    }

    /// 按来源名查：登录的账号和客户端自带的提供商。
    func usage(ofAccount provider: String, in track: GlobalProxyTrack) -> NodeUsage {
        var sum = NodeUsage()
        if let source = direct[track]?[provider] { sum.add(source) }
        if let proxied = routed[track]?[provider] { sum.add(proxied) }
        return sum
    }

    /// 这个客户端的全部用量，包括已经移除的节点和账号，和「今天」「本月」对得上。
    func total(of track: GlobalProxyTrack) -> NodeUsage {
        var sum = NodeUsage()
        for usage in (direct[track] ?? [:]).values { sum.add(usage) }
        for usage in (routed[track] ?? [:]).values { sum.add(usage) }
        return sum
    }

    func logs(of nodeID: String, in track: GlobalProxyTrack) -> [ProxyRequestLog] { (logs[track] ?? []).filter { $0.configId == nodeID } }

    /// 重新读客户端的会话账本。
    func refresh(_ track: GlobalProxyTrack) async {
        guard let tool = track.sessionTool else { return }
        let usage = await Task.detached(priority: .utility) { AgentNodeUsage.load(tool) }.value
        if direct[track] != usage { direct[track] = usage }
    }

    private static func sameEndpoint(_ a: String, _ b: String) -> Bool {
        func trimmed(_ value: String) -> String { value.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")).lowercased() }
        return trimmed(a) == trimmed(b)
    }

    fileprivate static func day(_ key: String) -> Date? { (try? Date(key, strategy: .iso8601.year().month().day())) }

    // MARK: 代理日志

    func ingest(_ line: String, track: GlobalProxyTrack) {
        guard let json = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any], json["type"] as? String == "proxy_request_log",
              let nodeID = (json["node_id"] as? String)?.nilIfBlank else { return }
        func count(_ key: String) -> Int? { json[key] as? Int }
        let model = json["upstream_model"] as? String ?? "unknown"
        let input = count("input_tokens") ?? 0, output = count("output_tokens") ?? 0
        let read = count("cache_read_tokens") ?? count("cache_tokens") ?? 0, write = count("cache_creation_tokens") ?? 0
        // 节点没有配价格时留空，由用量统计按公开价格估算。
        let price = AgentNodeCatalog.shared.node(nodeID, in: track)?.models.first { $0.id == model }?.price
        let cost = price.map { (Double(input) * $0.input + Double(output) * $0.output + Double(read) * $0.cacheRead + Double(write) * $0.cacheWrite) / 1_000_000 }
        let log = ProxyRequestLog(
            configId: nodeID, method: "POST", path: "", claudeModel: json["claude_model"] as? String ?? model, upstreamModel: model,
            success: json["success"] as? Bool ?? false, responseTimeMs: Double(count("response_time_ms") ?? 0), firstTokenMs: count("first_token_ms").map(Double.init),
            tokensInput: input, tokensOutput: output, tokensCacheRead: read, tokensCacheCreation: write,
            estimatedCostUSD: cost ?? 0, pricingResolved: cost != nil, errorMessage: json["error"] as? String, errorType: json["error_type"] as? String,
            statusCode: count("status_code"), isGlobalProxy: true)
        logs[track] = Array(([log] + (logs[track] ?? [])).prefix(Self.maxLogs))
        routed[track, default: [:]][nodeID, default: .init()].add(log)
        saveSoon()
        if let family = ProxyUsageFamily(rawValue: track.rawValue) {
            ProxyUsageArchiveStore.shared.accumulate(family, dayKey: ProxyPersistence.dayKey(for: log.timestamp), model: model, log: log)
        }
    }

    private func saveSoon() {
        pendingSave?.cancel()
        pendingSave = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let file = File(logs: Dictionary(uniqueKeysWithValues: logs.map { ($0.key.rawValue, $0.value) }),
                            routed: Dictionary(uniqueKeysWithValues: routed.map { ($0.key.rawValue, $0.value) }))
            guard let data = try? encoder.encode(file) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }
}
