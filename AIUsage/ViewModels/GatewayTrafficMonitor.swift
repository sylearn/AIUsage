import AppKit
import Combine
import Foundation

/// 整个进程只有一个队列消费者。退出即清空，不将路由历史写进用量账本。
@MainActor
final class GatewayTrafficMonitor: ObservableObject {
    static let shared = GatewayTrafficMonitor()
    @Published private(set) var records: [ProxyTraffic] = []
    @Published private(set) var unavailable = false
    /// 只记录，不通知界面：每 3 秒读一次队列，没有新请求时页面不该重画。
    private(set) var lastRead: Date?
    @Published var enabled = UserDefaults.standard.bool(forKey: "cpaTrafficMonitorEnabled") {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "cpaTrafficMonitorEnabled")
            reconcile()
        }
    }
    private var running = false
    private var loop: Task<Void, Never>?
    private var generation = 0
    private var clearRevision = 0
    private let session = URLSession(configuration: .ephemeral)

    func runtimeChanged(running: Bool) {
        guard self.running != running else { return }
        self.running = running
        reconcile()
    }

    func clear() {
        clearRevision += 1
        records.removeAll()
        lastRead = nil
    }

    private func reconcile() {
        generation += 1
        loop?.cancel()
        loop = nil
        unavailable = false
        guard enabled, running else { return }
        let ticket = generation
        loop = Task {
            while !Task.isCancelled && ticket == generation {
                let revision = clearRevision
                var delay: UInt64 = NSApp.isActive ? 3 : 15
                do {
                    let manager = CLIProxyGatewayManager.shared
                    guard var client = manager.managementClient() else { throw URLError(.userAuthenticationRequired) }
                    client.session = session
                    let batch = try await client.takeTraffic(channels: channels(manager))
                    guard !Task.isCancelled, ticket == generation else { return }
                    if revision == clearRevision {
                        if !batch.isEmpty {
                            var seen = Set<String>()
                            records = Array((Array(batch.reversed()) + records).filter { seen.insert($0.id).inserted }
                                .sorted { $0.date > $1.date }.prefix(500))
                        }
                        lastRead = Date()
                        if batch.count == 100 { delay = 1 }
                    }
                    if unavailable { unavailable = false }
                } catch {
                    guard !Task.isCancelled, ticket == generation else { return }
                    unavailable = true
                    delay = 30
                }
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            }
        }
    }

    private func channels(_ manager: CLIProxyGatewayManager) -> [GatewayTrafficDecoder.Channel] {
        var result: [GatewayTrafficDecoder.Channel] = []
        for provider in manager.openAICompatibleProviders {
            for entry in provider.apiKeyEntries {
                result.append(.init(index: entry.authIndex, title: provider.name, key: entry.apiKey))
            }
        }
        for (kind, entries) in manager.keyedUpstreams {
            for entry in entries {
                let name = URL(string: entry.baseURL)?.host ?? kind.rawValue
                result.append(.init(index: entry.authIndex, title: name, key: entry.apiKey))
            }
        }
        let indices = Set(result.compactMap(\.index))
        for file in manager.authFiles {
            guard let index = file.authIndex, !indices.contains(index), !file.isAPIConfigRuntime else { continue }
            let display = GatewayAccountNote.visible(file.note) ?? file.gatewayAccountDisplayLabel
            result.append(.init(index: index, title: "\(file.gatewayProviderID) · \(display)", key: nil))
        }
        // 同邮箱在多个工作区登录时，保留可区分的短标识。
        let counts = Dictionary(grouping: result, by: \.title)
        return result.map { channel in
            guard channel.key == nil, let index = channel.index, (counts[channel.title]?.count ?? 0) > 1 else { return channel }
            return .init(index: index, title: channel.title + " #" + String(ProxyTraffic.digest(index).prefix(6)), key: nil)
        }
    }
}
