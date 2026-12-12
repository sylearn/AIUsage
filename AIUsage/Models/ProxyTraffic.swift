import CryptoKit
import Foundation

/// 只合并具有同一计时口径的成功样本。按总生成时长加权，短响应不会放大平均速率。
nonisolated struct OutputRate: Equatable, Sendable {
    private(set) var tokens: Double = 0
    private(set) var milliseconds: Double = 0
    private(set) var samples = 0

    init() {}

    init(output: Int, total: Double, first: Double?, success: Bool) {
        guard success, output > 0, let first, first.isFinite, first >= 0,
              total.isFinite, total - first >= 1 else { return }
        tokens = Double(output)
        milliseconds = total - first
        samples = 1
    }

    mutating func add(_ other: Self) {
        tokens += other.tokens
        milliseconds += other.milliseconds
        samples += other.samples
    }

    var value: Double? { milliseconds > 0 ? tokens * 1000 / milliseconds : nil }
    var text: String { value.map { $0 < 0.05 ? "<0.1" : String(format: "%.1f", $0) } ?? "—" }
}

/// 不保存原始请求、响应头、消息正文、Key 或完整会话 ID。
nonisolated struct ProxyTraffic: Identifiable, Sendable {
    let id: String
    let date: Date
    let model: String
    let alias: String
    let route: String
    let client: String
    let session: String?
    let success: Bool
    let status: Int?
    let duration: Double
    let first: Double?
    let input: Int
    let output: Int
    let read: Int
    let write: Int
    var cost: Double?
    var diagnostic: String?
    var rate: OutputRate { .init(output: output, total: duration, first: first, success: success) }

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func keyLabel(_ key: String) -> String {
        key.count > 8 ? "••••\(key.suffix(4))" : "••••"
    }

    static func sessionKey(_ id: String?) -> String? {
        guard let id, !id.isEmpty else { return nil }
        return digest(id)
    }
}

/// CPA 的 usage-queue 是一次性队列。先在非 UI 执行器投影为安全字段；任何原始密钥只参与匹配。
nonisolated enum GatewayTrafficDecoder {
    struct Channel: Sendable {
        let index: String?
        let title: String
        let key: String?
    }

    static func decode(_ data: Data, channels: [Channel], managedKey: String) throws -> [ProxyTraffic] {
        guard let payload = try JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw CocoaError(.coderReadCorrupt)
        }
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standard = ISO8601DateFormatter()
        return payload.compactMap { item -> ProxyTraffic? in
            guard let row = item as? [String: Any], let time = row["timestamp"] as? String,
                  let started = precise.date(from: time) ?? standard.date(from: time),
                  let failed = row["failed"] as? Bool, row["generate"] as? Bool != false || failed else { return nil }
            let usage = row["tokens"] as? [String: Any] ?? [:]
            let index = row["auth_index"] as? String ?? ""
            let source = row["source"] as? String ?? ""
            let caller = row["api_key"] as? String ?? ""
            let isKey = ["apikey", "api_key", "api-key"].contains((row["auth_type"] as? String ?? "").lowercased())
            let indexed = channels.filter { !index.isEmpty && $0.index == index }
            let matches = indexed.isEmpty && isKey && !source.isEmpty
                ? channels.filter { $0.key == source } : indexed
            let known = matches.count == 1 ? matches.first : nil
            func safe(_ raw: String) -> String {
                var text = raw
                for secret in [isKey ? source : "", caller, managedKey, known?.key ?? ""] where !secret.isEmpty {
                    text = text.replacingOccurrences(of: secret, with: "••••")
                }
                return String(text.prefix(120)).replacingOccurrences(of: #"(?i)(sk-|bearer\s+)[a-z0-9_./+-]{6,}"#, with: "••••", options: .regularExpression)
            }
            let provider = safe(row["provider"] as? String ?? "CPA")
            let route: String
            if let known, let key = known.key {
                route = "\(safe(known.title)) · \(ProxyTraffic.keyLabel(key))"
            } else if let known, !isKey {
                route = safe(known.title)
            } else {
                // 未知索引只显示渠道指纹，不用当前激活或优先账号猜测。
                let suffix = index.isEmpty ? "" : " #\(ProxyTraffic.digest(index).prefix(6))"
                route = provider + (isKey ? " · API Key" : "") + suffix
            }
            let latency = max(0, (row["latency_ms"] as? NSNumber)?.doubleValue ?? 0)
            let ttft = (row["ttft_ms"] as? NSNumber)?.doubleValue ?? 0
            let stream = row["stream"] as? Bool == true
            let model = safe(row["model"] as? String ?? "—")
            let requested = safe(row["alias"] as? String ?? model)
            let execution = (row["execution_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let client = caller.isEmpty ? "—" : (caller == managedKey ? "AIUsage" : "Key " + ProxyTraffic.keyLabel(caller))
            return ProxyTraffic(
                id: ProxyTraffic.digest(execution ?? UUID().uuidString), date: started.addingTimeInterval(latency / 1000),
                model: model, alias: requested, route: route, client: client,
                session: ProxyTraffic.sessionKey(row["session_id"] as? String),
                success: !failed, status: (row["fail"] as? [String: Any])?["status_code"] as? Int,
                duration: latency, first: stream && ttft > 0 && ttft <= latency ? ttft : nil,
                input: usage["input_tokens"] as? Int ?? 0, output: usage["output_tokens"] as? Int ?? 0,
                read: usage["cache_read_tokens"] as? Int ?? usage["cached_tokens"] as? Int ?? 0,
                write: usage["cache_creation_tokens"] as? Int ?? 0
            )
        }
    }
}
