import Foundation
import CoreFoundation
import CryptoKit

/// 查询目标始终是配置的真实上游，不使用本地代理的展示地址。
public struct APIKeyBalanceTarget: Sendable {
    public let rootURL: URL
    let apiKey: String
    public let cacheKey: String
    /// 用账号登录的授权查询，而不是 API Key。
    public let isAccount: Bool

    public init?(baseURL: String, apiKey: String) {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !key.contains("\n"), !key.contains("\r"),
              var parts = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["https", "http"].contains(parts.scheme?.lowercased() ?? ""),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = host.lowercased()
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/v1") { path = String(path.dropLast(3)) }
        parts.path = path
        guard let root = parts.url else { return nil }
        self.rootURL = root
        self.apiKey = key
        // 不把 Key 写入日志、UI 标识或持久缓存；同上游同 Key 跨产品共享查询。
        self.cacheKey = Self.digest(root.absoluteString + "\n" + key)
        self.isAccount = false
    }

    /// 官方平台签发 DeepSeek 账号授权的来源，也是唯一会收到该令牌的地址。
    static let deepSeekPlatform = URL(string: "https://platform.deepseek.com")!

    /// DeepSeek 账号登录后的授权。由其他来源签发的授权不发往官方平台。
    public init?(deepSeekAccountToken token: String, issuer: String) {
        guard !token.isEmpty, token.utf8.allSatisfy({ (0x21...0x7e).contains($0) }),
              issuer == Self.deepSeekPlatform.absoluteString else { return nil }
        rootURL = Self.deepSeekPlatform
        apiKey = token
        cacheKey = Self.digest("deepseek-account\n" + token)
        isAccount = true
    }

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public var supportsLookup: Bool {
        !["api.openai.com", "api.anthropic.com"].contains(rootURL.host?.lowercased() ?? "")
    }
}

public struct APIKeyBalanceAmount: Sendable, Equatable {
    public enum Scope: String, Sendable, Equatable { case account, keyLimit, reportedLimit }
    public let scope: Scope
    public let remaining: Double?
    /// nil 表示原始额度单位；不得默认套用站点的人民币或美元倍率。
    public let currency: String?
    public let uncapped: Bool
    /// `remaining` 里属于赠金的部分；没有赠金时为 nil。
    public let granted: Double?

    public init(scope: Scope, remaining: Double?, currency: String?, uncapped: Bool = false, granted: Double? = nil) {
        self.scope = scope; self.remaining = remaining; self.currency = currency; self.uncapped = uncapped
        self.granted = granted
    }
}

public struct APIKeyBalanceSnapshot: Sendable, Equatable {
    public enum Status: Sendable, Equatable { case available, unsupported, unauthorized, rateLimited, unreachable, failed }
    public let status: Status
    public let amounts: [APIKeyBalanceAmount]
    public let checkedAt: Date
    public init(status: Status, amounts: [APIKeyBalanceAmount] = [], checkedAt: Date = Date()) {
        self.status = status; self.amounts = amounts; self.checkedAt = checkedAt
    }
}

/// 只发送免费 GET；不发送模型请求，不读控制台 cookie，不跟随重定向。
/// 成功缓存 5 分钟、不支持缓存 6 小时；失败短暂退避，手动刷新可重新探测。
public actor APIKeyBalanceService {
    private var cache: [String: APIKeyBalanceSnapshot] = [:]
    private var pending: [String: Task<APIKeyBalanceSnapshot, Never>] = [:]
    public init() {}

    public func fetch(_ target: APIKeyBalanceTarget, force: Bool = false) async -> APIKeyBalanceSnapshot {
        if let task = pending[target.cacheKey] { return await task.value }
        if !force, let old = cache[target.cacheKey] {
            let ttl: TimeInterval = old.status == .unsupported ? 21_600 : old.status == .available ? 300 : 60
            if Date().timeIntervalSince(old.checkedAt) < ttl { return old }
        }
        let task = Task { await Self.lookup(target) }
        pending[target.cacheKey] = task
        let result = await task.value
        pending[target.cacheKey] = nil
        if cache.count >= 256, let oldest = cache.min(by: { $0.value.checkedAt < $1.value.checkedAt })?.key {
            cache.removeValue(forKey: oldest)
        }
        cache[target.cacheKey] = result
        return result
    }

    private static func lookup(_ target: APIKeyBalanceTarget) async -> APIKeyBalanceSnapshot {
        if target.isAccount { return await lookupAccount(target) }
        guard target.supportsLookup else { return .init(status: .unsupported) }
        let host = target.rootURL.host?.lowercased() ?? ""
        let kind: String
        let endpoint: URL
        if host == "api.deepseek.com" {
            kind = "deepseek"
            endpoint = URL(string: "https://api.deepseek.com/user/balance")!
        } else if host == "openrouter.ai" {
            kind = "openrouter"
            // 官方通常配置 /api/v1；也兼容用户填写站点根地址。
            endpoint = target.rootURL.path.isEmpty
                ? target.rootURL.appendingPathComponent("api/v1/key")
                : target.rootURL.appendingPathComponent("v1/key")
        } else {
            kind = "newapi"
            endpoint = target.rootURL.appendingPathComponent("api/usage/token/")
        }
        do {
            let (json, status) = try await get(endpoint, key: target.apiKey)
            if [404, 405, 501].contains(status) {
                return kind == "newapi" ? await lookupLegacy(target) : .init(status: .unsupported)
            }
            if [401, 403].contains(status) { return .init(status: .unauthorized) }
            if status == 429 { return .init(status: .rateLimited) }
            guard (200..<300).contains(status) else { return .init(status: .failed) }
            guard let json else {
                return kind == "newapi" ? await lookupLegacy(target) : .init(status: .failed)
            }
            let amounts: [APIKeyBalanceAmount]?
            switch kind {
            case "deepseek": amounts = parseDeepSeek(json)
            case "openrouter": amounts = parseOpenRouter(json)
            default:
                guard parseNewAPI(json, metadata: nil) != nil else {
                    let explicitFailure = json["error"] != nil || json["success"] as? Bool == false || json["code"] as? Bool == false
                    return explicitFailure ? .init(status: .failed) : await lookupLegacy(target)
                }
                // 元信息为公开 GET，不附带 Key。读取失败时仍可展示原始额度单位。
                let metadata = try? await get(target.rootURL.appendingPathComponent("api/status"), key: nil)
                amounts = parseNewAPI(json, metadata: metadata.flatMap { (200..<300).contains($0.1) ? $0.0 : nil })
            }
            guard let amounts, !amounts.isEmpty else { return .init(status: .failed) }
            return .init(status: .available, amounts: amounts)
        } catch {
            // 只有传输失败会抛到这里。不回显底层错误或包含配置/凭据的地址。
            return .init(status: .unreachable)
        }
    }

    /// 与 Harness 账号设置页同一个接口。只有 401 和响应码 40003 表示授权失效，其他拒绝不能当成需要重新登录。
    private static func lookupAccount(_ target: APIKeyBalanceTarget) async -> APIKeyBalanceSnapshot {
        do {
            let (json, status) = try await get(target.rootURL.appendingPathComponent("api/v0/users/get_user_summary"),
                                               headers: ["x-dsh-auth-token": target.apiKey])
            if status == 401 || number(json?["code"]) == 40003 { return .init(status: .unauthorized) }
            if status == 429 { return .init(status: .rateLimited) }
            guard (200..<300).contains(status), let json, let amounts = parseDeepSeekAccount(json),
                  !amounts.isEmpty else { return .init(status: .failed) }
            return .init(status: .available, amounts: amounts)
        } catch { return .init(status: .unreachable) }
    }

    /// 旧 One API 兼容接口不声明数据是账号余额还是 Key 限额，单独标成上游报告额度。
    /// 不把 *_usd 字段名当成站点币种保证；100000000 是上游的未设限占位值，不是资金。
    private static func lookupLegacy(_ target: APIKeyBalanceTarget) async -> APIKeyBalanceSnapshot {
        do {
            let (subscription, status) = try await get(target.rootURL.appendingPathComponent("v1/dashboard/billing/subscription"), key: target.apiKey)
            if [401, 403].contains(status) { return .init(status: .unauthorized) }
            if status == 429 { return .init(status: .rateLimited) }
            guard (200..<300).contains(status), let subscription,
                  subscription["object"] as? String == "billing_subscription",
                  let limit = number(subscription["hard_limit_usd"]), limit >= 0, limit < 100_000_000 else {
                return .init(status: .unsupported)
            }
            var parts = URLComponents(url: target.rootURL.appendingPathComponent("v1/dashboard/billing/usage"), resolvingAgainstBaseURL: false)!
            // One API 接口返回累计用量；传入覆盖完整历史的区间，兼容按日期查询的实现。
            let end = ISO8601DateFormatter().string(from: Date().addingTimeInterval(86_400)).prefix(10)
            parts.queryItems = [URLQueryItem(name: "start_date", value: "1970-01-01"), URLQueryItem(name: "end_date", value: String(end))]
            let (usage, usageStatus) = try await get(parts.url!, key: target.apiKey)
            guard (200..<300).contains(usageStatus), let usage, usage["object"] as? String == "list",
                  usage["error"] == nil, let cents = number(usage["total_usage"]), cents >= 0,
                  let amount = legacyAmount(limit: limit, used: cents) else { return .init(status: .failed) }
            return .init(status: .available, amounts: [amount])
        } catch { return .init(status: .unreachable) }
    }

    static func legacyAmount(limit: Double, used: Double) -> APIKeyBalanceAmount? {
        guard limit.isFinite, used.isFinite, limit >= 0, limit < 100_000_000, used >= 0 else { return nil }
        return .init(scope: .reportedLimit, remaining: limit - used / 100, currency: nil)
    }

    private static func get(_ url: URL, key: String?) async throws -> ([String: Any]?, Int) {
        try await get(url, headers: key.map { ["Authorization": "Bearer \($0)"] } ?? [:])
    }

    private static func get(_ url: URL, headers: [String: String]) async throws -> ([String: Any]?, Int) {
        var request = QuotaHTTP.request(url: url, timeout: 12)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await QuotaHTTP.data(for: request, allowRedirects: false)
        guard let http = response as? HTTPURLResponse else { return (nil, 0) }
        guard data.count <= 1_048_576 else { return (nil, http.statusCode) }
        return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any], http.statusCode)
    }

    static func number(_ value: Any?) -> Double? {
        let result: Double?
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { result = n.doubleValue }
        else if let s = value as? String { result = Double(s) }
        else { result = nil }
        guard let result, result.isFinite else { return nil }
        return result
    }

    static func parseDeepSeek(_ json: [String: Any]) -> [APIKeyBalanceAmount]? {
        guard json["is_available"] is Bool, let infos = json["balance_infos"] as? [[String: Any]], !infos.isEmpty else { return nil }
        var result: [APIKeyBalanceAmount] = []
        for info in infos {
            guard let currency = info["currency"] as? String, ["USD", "CNY"].contains(currency),
                  let balance = number(info["total_balance"]) else { return nil }
            result.append(.init(scope: .account, remaining: balance, currency: currency,
                                granted: number(info["granted_balance"]).flatMap { $0 > 0 ? $0 : nil }))
        }
        return result
    }

    /// 平台把充值和赠金分成两组钱包；合计后与 API Key 接口的 `total_balance` 口径一致。
    static func parseDeepSeekAccount(_ json: [String: Any]) -> [APIKeyBalanceAmount]? {
        guard number(json["code"]) == 0, let data = json["data"] as? [String: Any], number(data["biz_code"]) == 0,
              let summary = data["biz_data"] as? [String: Any],
              let paid = wallets(summary["normal_wallets"]), let granted = wallets(summary["bonus_wallets"]) else { return nil }
        return ["CNY", "USD"].compactMap { currency in
            guard paid[currency] != nil || granted[currency] != nil else { return nil }
            let bonus = granted[currency] ?? 0
            return .init(scope: .account, remaining: (paid[currency] ?? 0) + bonus, currency: currency,
                         granted: bonus > 0 ? bonus : nil)
        }
    }

    private static func wallets(_ value: Any?) -> [String: Double]? {
        guard let items = value as? [[String: Any]] else { return nil }
        var totals: [String: Double] = [:]
        for item in items {
            guard let currency = item["currency"] as? String, ["USD", "CNY"].contains(currency),
                  let balance = number(item["balance"]) else { return nil }
            totals[currency, default: 0] += balance
        }
        return totals
    }

    static func parseOpenRouter(_ json: [String: Any]) -> [APIKeyBalanceAmount]? {
        guard json["error"] == nil, let data = json["data"] as? [String: Any] else { return nil }
        let cap = number(data["limit_remaining"])
        let budget = (data["effective_budget"] as? [String: Any]).flatMap { number($0["remaining_usd"]) }
        if let remaining = [cap, budget].compactMap({ $0 }).min() {
            return [.init(scope: .keyLimit, remaining: remaining, currency: "USD")]
        }
        // 明确的 null 才表示 Key 未设限；没有字段不是无限余额。
        if data["limit"] is NSNull, data["limit_remaining"] is NSNull {
            return [.init(scope: .keyLimit, remaining: nil, currency: "USD", uncapped: true)]
        }
        return nil
    }

    static func parseNewAPI(_ json: [String: Any], metadata: [String: Any]?) -> [APIKeyBalanceAmount]? {
        guard json["error"] == nil, json["success"] as? Bool != false, json["code"] as? Bool != false,
              let data = json["data"] as? [String: Any], data["object"] as? String == "token_usage",
              let remaining = number(data["total_available"]) else { return nil }
        var divisor = 1.0
        var multiplier = 1.0
        var currency: String?
        if metadata?["success"] as? Bool == true, let info = metadata?["data"] as? [String: Any],
           let scale = number(info["quota_per_unit"]), scale > 0 {
            switch info["quota_display_type"] as? String {
            case "USD": divisor = scale; currency = "USD"
            case "CNY":
                if let fx = number(info["usd_exchange_rate"]), fx > 0 {
                    divisor = scale; multiplier = fx; currency = "CNY"
                }
            default: break // TOKENS / 自定义币种 / 老站点：不猜币种或倍率。
            }
        }
        func amount(_ raw: Double, scope: APIKeyBalanceAmount.Scope) -> APIKeyBalanceAmount? {
            let value = raw / divisor * multiplier
            return value.isFinite ? .init(scope: scope, remaining: value, currency: currency) : nil
        }
        var result: [APIKeyBalanceAmount] = []
        if let user = data["user_quota"] as? [String: Any], let value = number(user["total_available"]),
           let account = amount(value, scope: .account) { result.append(account) }
        if data["unlimited_quota"] as? Bool == true {
            result.append(.init(scope: .keyLimit, remaining: nil, currency: currency, uncapped: true))
        } else if let key = amount(remaining, scope: .keyLimit) { result.append(key) }
        return result
    }
}
