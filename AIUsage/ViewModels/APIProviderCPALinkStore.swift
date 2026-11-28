import Foundation
import Combine
import os.log

// MARK: - API Provider ↔ CPA Link Store
// 记录「API 提供商」分发到 CPA 时写入的是哪个原生上游列表、以及如何找回该条目。
// openai-compatibility 以 name 标识；codex-api-key / claude-api-key 在 CPA 中没有 name，
// 只能按 API Key 摘要 + base-url 定位（本地不保存 Key 明文）。
// 路径: ~/.config/aiusage/api-provider-cpa-links.json

private let apiProviderCPALinkLog = Logger(subsystem: "com.aiusage.desktop", category: "APIProviderCPALinkStore")

struct APIProviderCPALink: Codable, Equatable {
    var kind: CLIProxyUpstreamKind
    /// openai-compatibility entry name; a display label for keyed kinds.
    var name: String
    /// Keyed kinds only.
    var identity: CLIProxyKeyedUpstreamIdentity?
}

@MainActor
final class APIProviderCPALinkStore: ObservableObject {
    static let shared = APIProviderCPALinkStore()

    /// providerId → CPA upstream entry
    @Published private(set) var links: [String: APIProviderCPALink] = [:]

    private let fileManager = FileManager.default

    private struct StoreFile: Codable {
        var version: Int
        var links: [String: APIProviderCPALink]
    }

    /// v1 only knew openai-compatibility and stored providerId → name.
    private struct LegacyStoreFile: Codable {
        var version: Int
        var links: [String: String]
    }

    private static let storeVersion = 2

    static var storePath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return (home as NSString).appendingPathComponent(".config/aiusage/api-provider-cpa-links.json")
    }

    init() {
        load()
    }

    func link(for providerId: String) -> APIProviderCPALink? {
        links[providerId]
    }

    func hasLink(for providerId: String) -> Bool {
        links[providerId] != nil
    }

    func setLink(providerId: String, link: APIProviderCPALink) {
        var normalized = link
        normalized.name = link.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !providerId.isEmpty, !normalized.name.isEmpty else { return }
        guard links[providerId] != normalized else { return }
        links[providerId] = normalized
        save()
    }

    func removeLink(providerId: String) {
        guard links.removeValue(forKey: providerId) != nil else { return }
        save()
    }

    // MARK: - Persistence

    private func load() {
        guard let data = fileManager.contents(atPath: Self.storePath) else { return }
        let decoder = JSONDecoder()
        if let file = try? decoder.decode(StoreFile.self, from: data) {
            links = file.links
            return
        }
        do {
            let legacy = try decoder.decode(LegacyStoreFile.self, from: data)
            links = legacy.links.mapValues { APIProviderCPALink(kind: .openAICompatibility, name: $0, identity: nil) }
            save()
        } catch {
            apiProviderCPALinkLog.error("Failed to load CPA links: \(String(describing: error), privacy: .public)")
        }
    }

    private func save() {
        let file = StoreFile(version: Self.storeVersion, links: links)
        do {
            let dir = (Self.storePath as NSString).deletingLastPathComponent
            try fileManager.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(file)
            try data.write(to: URL(fileURLWithPath: Self.storePath), options: .atomic)
            try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.storePath)
        } catch {
            apiProviderCPALinkLog.error("Failed to save CPA links: \(String(describing: error), privacy: .public)")
        }
    }
}
