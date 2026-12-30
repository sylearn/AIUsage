import Foundation
import QuotaBackend

// MARK: - 在客户端里登录的账号
// Pi、OpenClaw、Hermes 都能自己登录 ChatGPT、Claude 等账号，或保存官方的 API Key。这里只读出有哪些，供页面选用；
// 登录、续期和退出由客户端完成，密钥不经过界面。登录的列在「账号」里，密钥归到节点，见 AgentKeySources。
//   • Pi：~/.pi/agent/auth.json，一个提供商一份
//   • OpenClaw：openclaw.json 的 auth.profiles，一个提供商可以有多份；先后见 OpenClawAuthOrder
//   • Hermes：~/.hermes/auth.json 的 credential_pool，一个提供商可以有多份，priority 小的先用

public struct AgentAccount: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable { case login, key }

    /// 客户端里的提供商名，也是默认模型里写的那个。
    public let provider: String
    /// 同一提供商下区分不同的登录。
    public let key: String
    public let kind: Kind
    /// 邮箱，或用户自己起的名字。
    public let label: String?
    /// 同一提供商有几份登录时，先用的那份。
    public var isPreferred = true
    /// 客户端记着这份登录已经不能用了，要重新登录。
    public var isBroken = false
    public var id: String { provider + "/" + key }

    public init(provider: String, key: String, kind: Kind, label: String?, isPreferred: Bool = true, isBroken: Bool = false) {
        self.provider = provider; self.key = key; self.kind = kind; self.label = label; self.isPreferred = isPreferred; self.isBroken = isBroken
    }
}

extension AgentProfile {
    public func accounts(_ environment: SessionEnvironment = SessionEnvironment()) -> [AgentAccount] {
        let home = client.home(environment)
        switch client {
        case .pi: return Self.piAccounts(Self.object(home.appendingPathComponent("auth.json")))
        case .hermes: return Self.hermesAccounts(Self.object(home.appendingPathComponent("auth.json")))
        case .openClaw: return openClawAccounts(environment)
        }
    }

    /// Hermes 替每个提供商缓存的模型列表；没有缓存时为空。
    public static func hermesModels(_ provider: String, _ environment: SessionEnvironment = SessionEnvironment()) -> [String] {
        let cache = object(AgentClient.hermes.home(environment).appendingPathComponent("provider_models_cache.json"))
        let models = (cache[provider] as? [String: Any])?["models"] as? [Any] ?? []
        return models.compactMap { $0 as? String ?? ($0 as? [String: Any])?["id"] as? String }
    }

    private static func object(_ url: URL) -> [String: Any] {
        (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    static func piAccounts(_ file: [String: Any]) -> [AgentAccount] {
        file.sorted { $0.key < $1.key }.compactMap { provider, value in
            guard let value = value as? [String: Any], let type = value["type"] as? String, !AgentNode.isOurs(provider) else { return nil }
            let isLogin = type != "api_key"
            guard isLogin ? value["access"] is String || value["refresh"] is String : value["key"] is String || value["env"] is [String: Any] else { return nil }
            return AgentAccount(provider: provider, key: "default", kind: isLogin ? .login : .key, label: isLogin ? email(value["access"] as? String) : nil)
        }
    }

    static func hermesAccounts(_ file: [String: Any]) -> [AgentAccount] {
        let pool = file["credential_pool"] as? [String: Any] ?? [:]
        return pool.sorted { $0.key < $1.key }.flatMap { provider, value -> [AgentAccount] in
            // custom:<名字> 是自定义接口的密钥，对应的接口已经列在节点里。
            guard let rows = value as? [[String: Any]], !provider.hasPrefix("custom"), !AgentNode.isOurs(provider) else { return [] }
            let ordered = rows.sorted { ($0["priority"] as? Int ?? 0) < ($1["priority"] as? Int ?? 0) }
            let accounts = ordered.enumerated().compactMap { index, row -> AgentAccount? in
                guard let id = row["id"] as? String else { return nil }
                // Copilot 用的是 GitHub 账号的令牌，虽然存成了 api_key 的样子。
                let isKey = (row["auth_type"] as? String ?? "api_key") == "api_key" && !provider.hasPrefix("copilot")
                let label = (row["label"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                return AgentAccount(provider: provider, key: id, kind: isKey ? .key : .login, label: email(row["access_token"] as? String) ?? label,
                                    isPreferred: index == 0, isBroken: row["last_status"] as? String == "dead")
            }
            return accounts
        }
    }

    private func openClawAccounts(_ environment: SessionEnvironment) -> [AgentAccount] {
        let auth = (try? settingsObject())?["auth"] as? [String: Any] ?? [:], profiles = auth["profiles"] as? [String: Any] ?? [:]
        let order = (auth["order"] as? [String: [String]] ?? [:]).merging(OpenClawAuthOrder.stored(environment)) { $1 }
        let rows = profiles.compactMap { id, value -> (id: String, provider: String, mode: String, email: String?)? in
            guard let value = value as? [String: Any], let provider = value["provider"] as? String, !AgentNode.isOurs(provider) else { return nil }
            return (id, provider, value["mode"] as? String ?? "api_key", value["email"] as? String)
        }
        return Dictionary(grouping: rows, by: \.provider).sorted { $0.key < $1.key }.flatMap { provider, rows -> [AgentAccount] in
            let wanted = order[provider] ?? []
            func rank(_ id: String) -> Int { wanted.firstIndex(of: id) ?? wanted.count }
            return rows.sorted { (rank($0.id), $0.id) < (rank($1.id), $1.id) }.enumerated().map { index, row in
                AgentAccount(provider: provider, key: row.id, kind: row.mode == "oauth" || row.mode == "token" ? .login : .key,
                             label: row.email ?? row.id.split(separator: ":", maxSplits: 1).last.map(String.init).flatMap { $0 == "default" ? nil : $0 },
                             isPreferred: index == 0)
            }
        }
    }

    /// ChatGPT 等的访问令牌里带着邮箱。只解出来显示，不校验。
    static func email(_ token: String?) -> String? {
        guard let parts = token?.split(separator: "."), parts.count == 3 else { return nil }
        var text = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        guard let data = Data(base64Encoded: text), let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return claims["email"] as? String ?? (claims["https://api.openai.com/profile"] as? [String: Any])?["email"] as? String
    }
}
