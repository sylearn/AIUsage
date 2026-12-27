import Foundation

// MARK: - Codex Login Files
// 同一个账号的登录在本机可能有好几份：AIUsage 的托管副本、Codex 正在读的 auth.json、
// 代理接管期间挪走的那份。切换账号和刷新令牌都要先弄清「哪份是谁的、哪份最新」，规则只写在这里。

/// 一份 ChatGPT 登录：属于谁，什么时候签发的。API Key 不算，它没有账号，也没有订阅额度。
public struct CodexLoginFile: Sendable {
    public let path: String
    public let data: Data
    public let identity: CodexAccountIdentity
    /// access token 的签发时间；读不出来时是 0。
    public let issuedAt: Double

    public init?(path: String, data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              CodexProxyAuthIdentityPolicy.apiKey(in: json) == nil,
              let tokens = CodexLoginTokens(json) else { return nil }
        self.path = path
        self.data = data
        identity = CodexAccountIdentity(authJSON: json)
        issuedAt = tokens.issuedAt
    }

    /// 写进 `~/.codex/auth.json` 的内容。本来就是 Codex 自己的格式时原样返回；
    /// CPA 导出的文件把令牌放在顶层，嵌套的那组可能是旧的，要按最新的一组重新组装。
    public func nativeData() throws -> Data {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = CodexLoginTokens(json) else { return data }
        let nested = json["tokens"] as? [String: Any]
        if nested != nil, json["auth_mode"] != nil, json["access_token"] == nil { return data }

        let accountId = (nested?["account_id"] ?? json["account_id"]) as? String ?? identity.accountId ?? ""
        var native: [String: Any] = [
            "auth_mode": "chatgpt",
            "OPENAI_API_KEY": NSNull(),
            "tokens": ["access_token": tokens.access, "refresh_token": tokens.refresh ?? "",
                       "id_token": tokens.id ?? "", "account_id": accountId],
            "last_refresh": json["last_refresh"] as? String
                ?? SharedFormatters.iso8601String(from: issuedAt > 0 ? Date(timeIntervalSince1970: issuedAt) : Date()),
        ]
        if let email = identity.email { native["email"] = email }
        return try JSONSerialization.data(withJSONObject: native, options: [.prettyPrinted, .sortedKeys])
    }
}

/// 文件里最新的一组令牌。CPA 刷新时只改写顶层字段，嵌套的 tokens 会留着旧值。
struct CodexLoginTokens {
    let access: String
    let refresh: String?
    let id: String?
    /// 签发时间（iat，缺失时用 exp），用来比较同一账号哪份更新；读不出来时是 0。
    let issuedAt: Double

    init?(_ json: [String: Any]) {
        func text(_ fields: [String: Any], _ keys: String...) -> String? {
            keys.lazy.compactMap { (fields[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        }
        func issued(_ fields: [String: Any]) -> Double {
            let claims = CodexAccountIdentity.jwtPayload(text(fields, "access_token", "accessToken"))
            return (claims?["iat"] as? Double) ?? (claims?["exp"] as? Double) ?? 0
        }
        let nested = json["tokens"] as? [String: Any] ?? [:]
        let ordered = issued(json) > issued(nested) ? [json, nested] : [nested, json]
        func newest(_ snake: String, _ camel: String) -> String? { ordered.lazy.compactMap { text($0, snake, camel) }.first }
        guard let access = newest("access_token", "accessToken") else { return nil }
        self.access = access
        refresh = newest("refresh_token", "refreshToken")
        id = newest("id_token", "idToken")
        issuedAt = ordered.map(issued).max() ?? 0
    }
}

public enum CodexLoginFiles {
    /// Codex 正在读的登录文件。
    public static func livePath(home: String = NSHomeDirectory()) -> String { "\(home)/.codex/auth.json" }
    /// 代理接管 `auth.json` 期间，原来的登录放在这里，停用后搬回去。
    public static func stashPath(home: String = NSHomeDirectory()) -> String { livePath(home: home) + ".aiusage.bak" }
    /// 切换账号时，没有托管副本的上一份登录留在这里。
    public static func backupPath(home: String = NSHomeDirectory()) -> String { livePath(home: home) + ".bak" }
    /// Codex CLI 会自己轮换这两份里的令牌。
    static func sharedPaths(home: String) -> [String] { [livePath(home: home), stashPath(home: home)] }

    /// 本机 Codex 当前登录的账号。代理接管期间 auth.json 里是本地代理的 Key，用户的登录在暂存文件里。
    public static func current(home: String = NSHomeDirectory()) -> CodexLoginFile? {
        sharedPaths(home: home).lazy.compactMap(read).first
    }

    public static func read(_ path: String) -> CodexLoginFile? {
        let path = NSString(string: path).expandingTildeInPath
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return CodexLoginFile(path: path, data: data)
    }

    /// 属于这个账号的文件里最新的一份；一样新时取靠前的。`accept` 用来放行认不出身份的旧文件。
    public static func newest(
        for identity: CodexAccountIdentity,
        in paths: [String],
        accept: (CodexLoginFile) -> Bool = { _ in false }
    ) -> CodexLoginFile? {
        var seen = Set<String>()
        return paths.reduce(nil) { best, path in
            guard seen.insert(AccountCredentialStore.normalizedAuthFilePath(path)).inserted,
                  let file = read(path), identity.matches(file.identity) || accept(file) else { return best }
            guard let best else { return file }
            return file.issuedAt > best.issuedAt ? file : best
        }
    }
}
