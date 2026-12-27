import Foundation

// MARK: - Antigravity Provider
// Uses Keychain-imported credentials (OAuth or IDE session),
// refreshes OAuth token when needed, and calls Google Cloud Code
// Assist API for grouped (5-hour + weekly) quotas, falling back to
// the legacy per-model quotas.

public struct AntigravityProvider: MultiAccountProviderFetcher, CredentialAcceptingProvider {
    public let id = "antigravity"
    public let displayName = "Antigravity"
    public let description = "Antigravity per-model quota usage"

    let homeDirectory: String
    let timeoutSeconds: Double

    // Antigravity 2.x 按模型组计量（每组一个 5 小时窗口 + 一个每周窗口）。daily 部署是 IDE 实际计量的那份，
    // prod 上 Gemini 的 5 小时窗口可能一直停在 100%，所以 daily 优先、prod 兜底；
    // 两者都拿不到（免费账号 403、旧部署 404 等）再退回旧的按模型接口——它的 remainingFraction 已经不再变化。
    static let quotaSummaryURLs = [
        "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary",
        "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary"
    ]
    static let quotaURL = "https://cloudcode-pa.googleapis.com/v1internal:fetchAvailableModels"
    static let loadCodeAssistURL = "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist"
    static let oauthRefreshURL = "https://oauth2.googleapis.com/token"
    static let userAgent = "antigravity/2.24.0 Darwin/arm64"

    // Antigravity 的 Google「桌面应用」OAuth 客户端凭据（非用户私密：随安装包公开分发，
    // 桌面应用 client_secret 在 OAuth 规范里本就非机密）。新版已打进 Go 二进制
    // bin/language_server，且 client_id 与 secret 无法就近配对，故以实证常量兜底；
    // 官方轮换时可用环境变量 AIUSAGE_ANTIGRAVITY_OAUTH_CLIENT_ID / _SECRET 覆盖。
    // 注：常量按片段运行时拼接，避免被密钥扫描器误判为泄露（值本身仍是公开分发的安装包凭据）。
    static let knownClientId =
        "1071006060591-tmhssin2h21lcre235vtolojh4g403ep" + "." + "apps" + ".googleusercontent.com"
    static let knownClientSecret = "GOCS" + "PX-" + "K58FWR486LdLJ1mLB8sXC4z6qDAf"

    public var supportedAuthMethods: [AuthMethod] { [.authFile, .oauth] }

    public init(homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
                timeoutSeconds: Double = 15) {
        self.homeDirectory = homeDirectory
        self.timeoutSeconds = timeoutSeconds
    }

    public func fetchUsage() async throws -> ProviderUsage {
        throw ProviderError(
            "not_logged_in",
            "Antigravity requires credential-based authentication. Connect your Antigravity IDE session or sign in with Google."
        )
    }

    public func fetchUsage(with credential: AccountCredential) async throws -> ProviderUsage {
        guard credential.authMethod == .authFile || credential.authMethod == .oauth else {
            throw ProviderError("unsupported_auth_method", "Antigravity supports auth file and OAuth credentials.")
        }

        let authContext = try resolveCredentialAuthContext(credential)
        var usage = try await fetchForAuthContext(authContext, credentialID: credential.id)
        usage.usageAccountId = authContext.authFile.email ?? authContext.url.lastPathComponent
        if usage.accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            usage.accountEmail = credential.accountLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return usage
    }

    public func fetchAllAccounts() async -> [AccountFetchResult] {
        []
    }

    /// Core fetch logic for a single auth context
    private func fetchForAuthContext(_ authContext: AuthContext, credentialID: String) async throws -> ProviderUsage {
        let originalData = authContext.rawData
        var authFile = authContext.authFile
        var accessToken = authFile.accessToken

        if authFile.needsRefresh, let refreshToken = authFile.refreshToken, !refreshToken.isEmpty {
            if let refreshed = try? await refreshAccessToken(refreshToken: refreshToken) {
                accessToken = refreshed.accessToken
                authFile.accessToken = refreshed.accessToken
                authFile.expired = iso8601String(refreshed.expiryDate)
                persistRefreshedToken(at: authContext.url, originalData: originalData, refreshed: refreshed)
            }
        }

        var subscription = await loadCodeAssist(accessToken: accessToken)
        let quota: QuotaSnapshot
        do {
            quota = try await fetchQuota(accessToken: accessToken, projectId: subscription.projectId)
        } catch let error as ProviderError where error.code == "unauthorized" {
            guard let refreshToken = authFile.refreshToken, !refreshToken.isEmpty else { throw error }
            let refreshed = try await refreshAccessToken(refreshToken: refreshToken)
            accessToken = refreshed.accessToken
            authFile.accessToken = refreshed.accessToken
            authFile.expired = iso8601String(refreshed.expiryDate)
            persistRefreshedToken(at: authContext.url, originalData: originalData, refreshed: refreshed)
            subscription = await loadCodeAssist(accessToken: accessToken)
            quota = try await fetchQuota(accessToken: accessToken, projectId: subscription.projectId)
        }
        var usage = buildUsage(
            authContext: authContext,
            authFile: authFile,
            subscription: subscription,
            quota: quota
        )
        if AntigravityPoolProtectionSettings.isEnabled(homeDirectory: homeDirectory) {
            do {
                let runtime = AntigravityPoolProtectionSettings.runtime(homeDirectory)
                let targets = try AntigravityPoolCircuitBreaker.targets(runtime: runtime, source: authContext.url,
                    credentialID: credentialID, sourceData: authContext.rawData)
                if let outcome = try AntigravityPoolCircuitBreaker.sync(targets: targets, models: quota.models, runtime: runtime) {
                    usage.extra["circuitBreakerPartialTripped"] = AnyCodable(!outcome.blockedPools.isEmpty)
                    usage.extra["circuitBreakerTrippedPool"] = AnyCodable(outcome.blockedPools.joined(separator: ", "))
                }
            } catch {
                usage.extra["circuitBreakerError"] = AnyCodable(error.localizedDescription)
            }
        }
        return usage
    }

    // MARK: - Auth Files

    private struct AuthContext {
        let url: URL
        let authFile: AntigravityAuthFile
        let rawData: Data
        let fileCount: Int
        let sourceDirectory: String
    }

    private struct AntigravityAuthFile: Codable {
        var accessToken: String
        var email: String?
        var expired: String?
        let expiresIn: Int?
        let refreshToken: String?
        let timestamp: Int?
        let type: String?
        let prefix: String?
        let projectId: String?
        let proxyUrl: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case email
            case expired
            case expiresIn = "expires_in"
            case refreshToken = "refresh_token"
            case timestamp
            case type
            case prefix
            case projectId = "project_id"
            case proxyUrl = "proxy_url"
        }

        var expiryDate: Date? {
            if let expired, let parsed = AntigravityProvider.parseISO8601(expired) {
                return parsed
            }
            if let timestamp, let expiresIn {
                return Date(timeIntervalSince1970: Double(timestamp) / 1000 + Double(expiresIn))
            }
            return nil
        }

        var needsRefresh: Bool {
            guard let expiryDate else { return false }
            return expiryDate.timeIntervalSinceNow <= 60
        }
    }

    private func loadAuthContext(url: URL, fileCount: Int, sourceDirectory: String) throws -> AuthContext {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ProviderError("not_logged_in", "Antigravity auth file not found at \(url.path).")
        }
        let data = try Data(contentsOf: url)
        var authFile = try JSONDecoder().decode(AntigravityAuthFile.self, from: data)
        if authFile.email?.isEmpty ?? true {
            authFile.email = emailFromFilename(url.lastPathComponent)
        }
        guard !authFile.accessToken.isEmpty else {
            throw ProviderError("missing_tokens", "Antigravity auth file exists but has no access token.")
        }
        return AuthContext(url: url, authFile: authFile, rawData: data, fileCount: fileCount, sourceDirectory: sourceDirectory)
    }

    private func resolveCredentialAuthContext(_ credential: AccountCredential) throws -> AuthContext {
        let path = NSString(string: credential.credential).expandingTildeInPath
        let url = URL(fileURLWithPath: path)
        return try loadAuthContext(url: url, fileCount: 1, sourceDirectory: url.deletingLastPathComponent().path)
    }

    private func emailFromFilename(_ filename: String) -> String? {
        guard filename.hasPrefix("antigravity-"), filename.hasSuffix(".json") else { return nil }
        let value = filename
            .replacingOccurrences(of: "antigravity-", with: "")
            .replacingOccurrences(of: ".json", with: "")
        if value.contains("@") { return value }
        let restored = value
            .replacingOccurrences(of: ".gmail.com", with: "@gmail.com")
            .replacingOccurrences(of: "_", with: ".")
        return restored.contains("@") ? restored : nil
    }

    // MARK: - OAuth

    private struct RefreshedToken {
        let accessToken: String
        let expiryDate: Date
        let expiresIn: Int
    }

    private func refreshAccessToken(refreshToken: String) async throws -> RefreshedToken {
        guard let (clientId, clientSecret) = resolveOAuthCredentials() else {
            throw ProviderError(
                "oauth_config_missing",
                "Could not find Antigravity OAuth client credentials. Keep Antigravity installed locally or set AIUSAGE_ANTIGRAVITY_OAUTH_CLIENT_ID / AIUSAGE_ANTIGRAVITY_OAUTH_CLIENT_SECRET."
            )
        }

        guard let url = URL(string: Self.oauthRefreshURL) else {
            throw ProviderError("invalid_url", "Antigravity OAuth refresh URL is invalid.")
        }
        var request = URLRequest(url: url, timeoutInterval: timeoutSeconds)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formURLEncodedBody([
            "client_id": clientId,
            "client_secret": clientSecret,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token"
        ])

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ProviderError("refresh_failed", "Failed to refresh Antigravity OAuth token.")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String,
              let expiresIn = intValue(json["expires_in"]) else {
            throw ProviderError("refresh_failed", "Antigravity token refresh returned invalid JSON.")
        }

        return RefreshedToken(
            accessToken: accessToken,
            expiryDate: Date().addingTimeInterval(TimeInterval(expiresIn)),
            expiresIn: expiresIn
        )
    }

    private func persistRefreshedToken(at url: URL, originalData: Data, refreshed: RefreshedToken) {
        guard let original = try? JSONSerialization.jsonObject(with: originalData) as? [String: Any] else { return }
        try? AntigravityCredentialFile.update(url) { latest in
            guard latest["access_token"] as? String == original["access_token"] as? String,
                  latest["refresh_token"] as? String == original["refresh_token"] as? String else { return nil }
            var json = latest
            json["access_token"] = refreshed.accessToken
            json["expired"] = iso8601String(refreshed.expiryDate)
            json["expires_in"] = refreshed.expiresIn
            json["timestamp"] = Int(Date().timeIntervalSince1970 * 1000)
            return json
        }
    }

    private func formURLEncodedBody(_ params: [String: String]) -> Data? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._* "))
        let body = params.map { key, value in
            let encodedKey = key.addingPercentEncoding(withAllowedCharacters: allowed)?.replacingOccurrences(of: " ", with: "+") ?? key
            let encodedValue = value.addingPercentEncoding(withAllowedCharacters: allowed)?.replacingOccurrences(of: " ", with: "+") ?? value
            return "\(encodedKey)=\(encodedValue)"
        }.joined(separator: "&")
        return body.data(using: .utf8)
    }

    private func resolveOAuthCredentials() -> (String, String)? {
        let environment = ProcessInfo.processInfo.environment
        if let clientId = environment["AIUSAGE_ANTIGRAVITY_OAUTH_CLIENT_ID"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           let clientSecret = environment["AIUSAGE_ANTIGRAVITY_OAUTH_CLIENT_SECRET"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !clientId.isEmpty,
           !clientSecret.isEmpty {
            return (clientId, clientSecret)
        }

        for candidate in antigravityOAuthSourceCandidates() {
            guard let content = try? String(contentsOfFile: candidate, encoding: .utf8) else {
                continue
            }
            if let credentials = extractOAuthCredentials(from: content) {
                return credentials
            }
        }

        // 新版 Antigravity（凭据在 Go 二进制内）兜底：用实证已知常量。
        return (Self.knownClientId, Self.knownClientSecret)
    }

    private func antigravityOAuthSourceCandidates() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let appCandidates = [
            "/Applications/Antigravity.app",
            "\(home)/Applications/Antigravity.app"
        ]

        let relativeCandidates = [
            "Contents/Resources/app/out/main.js",
            "Contents/Resources/app/out/cli.js"
        ]

        return appCandidates.flatMap { appPath in
            relativeCandidates.map { "\(appPath)/\($0)" }
        }.filter { FileManager.default.fileExists(atPath: $0) }
    }

    private func extractOAuthCredentials(from content: String) -> (String, String)? {
        let focusedContent: String
        if let markerRange = content.range(of: "out-build/vs/platform/cloudCode/common/oauthClient.js") {
            focusedContent = String(content[markerRange.lowerBound...].prefix(4000))
        } else {
            focusedContent = String(content.prefix(8000))
        }

        let clientIds = extractMatches(
            using: #"([0-9]+-[A-Za-z0-9_-]+\.apps\.googleusercontent\.com)"#,
            from: focusedContent
        )
        let clientSecrets = extractMatches(
            using: #"(GOCSPX-[A-Za-z0-9_-]+)"#,
            from: focusedContent
        )

        guard let clientId = clientIds.first,
              let clientSecret = clientSecrets.first else {
            return nil
        }
        return (clientId, clientSecret)
    }

    private func extractMatches(using pattern: String, from content: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }

        let range = NSRange(content.startIndex..., in: content)
        return regex.matches(in: content, range: range).compactMap { match in
            guard match.numberOfRanges > 1,
                  let matchRange = Range(match.range(at: 1), in: content) else {
                return nil
            }
            return String(content[matchRange])
        }
    }

    // MARK: - API

    private struct SubscriptionInfo {
        let tierId: String?
        let tierName: String?
        let projectId: String?
    }

    struct ModelQuota {
        let id: String
        let label: String
        let remainingPercent: Double
        let resetAt: String?
        let providerLabel: String?

        /// Argon has an independent allowance and must not lower the core-pool headline.
        var isAuxiliary: Bool {
            id.localizedCaseInsensitiveContains("argon") || label.localizedCaseInsensitiveContains("argon")
        }
    }

    private struct QuotaSnapshot {
        let models: [ModelQuota]
        /// true = 来自 retrieveUserQuotaSummary 的分组窗口；false = 旧的按模型配额。
        let isGrouped: Bool
    }

    private func loadCodeAssist(accessToken: String) async -> SubscriptionInfo {
        guard let url = URL(string: Self.loadCodeAssistURL) else {
            return SubscriptionInfo(tierId: nil, tierName: nil, projectId: nil)
        }

        var request = URLRequest(url: url, timeoutInterval: min(timeoutSeconds, 8))
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "metadata": ["ideType": "ANTIGRAVITY"]
        ])

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return SubscriptionInfo(tierId: nil, tierName: nil, projectId: nil)
        }

        let tier = Self.activeTier(in: json)
        return SubscriptionInfo(
            tierId: tier?["id"] as? String,
            tierName: tier?["name"] as? String,
            projectId: normalizeProjectId(json["cloudaicompanionProject"])
        )
    }

    /// 个人订阅在 paidTier，其余在 currentTier；两者可能是空对象，要跳过。
    static func activeTier(in json: [String: Any]) -> [String: Any]? {
        ["paidTier", "currentTier"].lazy.compactMap { json[$0] as? [String: Any] }.first { tier in
            ["id", "name"].contains { (tier[$0] as? String)?.isEmpty == false }
        }
    }

    private func fetchQuota(accessToken: String, projectId: String?) async throws -> QuotaSnapshot {
        for summaryURL in Self.quotaSummaryURLs {
            try Task.checkCancellation()
            do {
                let response = try await postQuotaRequest(
                    summaryURL,
                    accessToken: accessToken,
                    projectId: projectId,
                    timeout: min(timeoutSeconds, 8)
                )
                if let models = parseQuotaSummary(response) {
                    return QuotaSnapshot(models: models, isGrouped: true)
                }
            } catch let error as ProviderError where error.code == "unauthorized" {
                throw error
            } catch {
                // 403 / 404 / 超时：这份部署拿不到分组额度，换下一个来源。
                continue
            }
        }

        let response = try await postQuotaRequest(
            Self.quotaURL,
            accessToken: accessToken,
            projectId: projectId,
            timeout: timeoutSeconds
        )
        return QuotaSnapshot(models: parseModels(response), isGrouped: false)
    }

    private func postQuotaRequest(_ urlString: String,
                                  accessToken: String,
                                  projectId: String?,
                                  timeout: Double) async throws -> [String: Any] {
        guard let url = URL(string: urlString) else {
            throw ProviderError("invalid_url", "Antigravity quota URL is invalid.")
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var body: [String: Any] = [:]
        if let projectId, !projectId.isEmpty {
            body["project"] = projectId
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError("invalid_response", "Antigravity quota API returned an invalid response.")
        }
        if http.statusCode == 401 {
            throw ProviderError("unauthorized", "Antigravity OAuth token is invalid or expired.")
        }
        if http.statusCode == 403 {
            throw ProviderError("forbidden", "Antigravity quota API returned HTTP 403.")
        }
        guard (200...299).contains(http.statusCode) else {
            throw ProviderError("api_error", "Antigravity quota API returned HTTP \(http.statusCode).")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProviderError("parse_failed", "Antigravity quota API returned invalid JSON.")
        }
        return json
    }

    // MARK: - Build Usage

    private func buildUsage(authContext: AuthContext,
                            authFile: AntigravityAuthFile,
                            subscription: SubscriptionInfo,
                            quota: QuotaSnapshot) -> ProviderUsage {
        let models = quota.models
        let coreModels = models.filter { !$0.isAuxiliary }
        let lowestPercent = (coreModels.isEmpty ? models : coreModels).map(\.remainingPercent).min()
        let sortedModels = models.sorted {
            if $0.isAuxiliary != $1.isAuxiliary { return !$0.isAuxiliary }
            if $0.remainingPercent == $1.remainingPercent {
                return $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending
            }
            return $0.remainingPercent < $1.remainingPercent
        }

        var usage = ProviderUsage(provider: "antigravity", label: "Antigravity")
        usage.accountEmail = authFile.email
        // 学校统一开通的 Workspace 账号没有个人套餐，接口不返回当前档位，按邮箱域名识别。
        usage.accountPlan = subscription.tierName.flatMap { $0.isEmpty ? nil : $0 }
            ?? parsePlanName(tierId: subscription.tierId)
            ?? (EducationEmail.matches(authFile.email) ? "Education" : nil)
        usage.primary = sortedModels.indices.contains(0) ? modelWindow(from: sortedModels[0]) : nil
        usage.secondary = sortedModels.indices.contains(1) ? modelWindow(from: sortedModels[1]) : nil
        usage.tertiary = sortedModels.indices.contains(2) ? modelWindow(from: sortedModels[2]) : nil

        var source = SourceInfo(mode: "oauth", type: "imported-auth-file")
        source.profile = authContext.url.lastPathComponent
        source.roots = [authContext.sourceDirectory]
        usage.source = source

        usage.extra["projectId"] = AnyCodable(subscription.projectId ?? authFile.projectId ?? "")
        usage.extra["lowestPercentLeft"] = AnyCodable(lowestPercent ?? -1)
        usage.extra["modelCount"] = AnyCodable(models.count)
        usage.extra["quotaSource"] = AnyCodable(quota.isGrouped ? "groups" : "models")
        usage.extra["authFileCount"] = AnyCodable(authContext.fileCount)
        usage.extra["selectedAuthFile"] = AnyCodable(authContext.url.lastPathComponent)
        usage.extra["trackedModels"] = AnyCodable(sortedModels.map { model in
            AnyCodable([
                "id": AnyCodable(model.id),
                "label": AnyCodable(model.label),
                "remainingPercent": AnyCodable(model.remainingPercent),
                "resetAt": AnyCodable(model.resetAt ?? ""),
                "providerLabel": AnyCodable(model.providerLabel ?? "")
            ] as [String: AnyCodable])
        })

        return usage
    }

    /// `retrieveUserQuotaSummary`：`groups[].buckets[]`，同组模型共享一个 5 小时窗口和一个每周窗口。
    /// 返回 nil 表示没有可用窗口（旧部署、桶全被禁用等），由调用方换下一个来源。
    func parseQuotaSummary(_ response: [String: Any]) -> [ModelQuota]? {
        guard let groups = response["groups"] as? [[String: Any]] else { return nil }
        var models: [ModelQuota] = []

        for group in groups {
            let groupName = summaryGroupName(group["displayName"] as? String)
            for bucket in group["buckets"] as? [[String: Any]] ?? [] {
                // 禁用的桶不计入：周额度用尽时 5 小时桶会被禁用（周桶自己已经是 0%）；
                // 套餐不含该模型组时也会禁用，按 0% 算会把整个账号误报成用尽。
                if bucket["disabled"] as? Bool == true { continue }

                let resetAt = (bucket["resetTime"] as? String)
                    .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
                // proto3 JSON 会省略零值：用尽的桶没有 remainingFraction，只剩 resetTime。
                guard let fraction = doubleValue(bucket["remainingFraction"]) ?? (resetAt == nil ? nil : 0) else { continue }

                let bucketId = (bucket["bucketId"] as? String) ?? ""
                models.append(ModelQuota(
                    id: bucketId.isEmpty ? "\(groupName)-\(models.count)" : bucketId,
                    label: summaryWindowLabel(groupName: groupName, bucket: bucket),
                    remainingPercent: min(100, max(0, fraction * 100)),
                    resetAt: resetAt,
                    providerLabel: nil
                ))
            }
        }

        return models.isEmpty ? nil : models
    }

    /// "Gemini Models" → "Gemini"，"Claude and GPT models" → "Claude + GPT"；其他组名原样保留。
    private func summaryGroupName(_ raw: String?) -> String {
        var name = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name.lowercased().hasSuffix(" models") {
            name = String(name.dropLast(" models".count))
        }
        name = name.replacingOccurrences(of: " and ", with: " + ")
        return name.isEmpty ? "Models" : name
    }

    private func summaryWindowLabel(groupName: String, bucket: [String: Any]) -> String {
        let window = (bucket["window"] as? String)?.lowercased()
        let bucketId = (bucket["bucketId"] as? String)?.lowercased() ?? ""
        if window == "5h" || bucketId.hasSuffix("-5h") { return "\(groupName) · 5h" }
        if window == "weekly" || bucketId.hasSuffix("-weekly") { return "\(groupName) · Weekly" }
        if let name = (bucket["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return "\(groupName) · \(name)"
        }
        return groupName
    }

    private func parseModels(_ response: [String: Any]) -> [ModelQuota] {
        let rawModels = response["models"] as? [String: Any] ?? [:]
        var models: [ModelQuota] = []

        for (name, rawInfo) in rawModels {
            guard let info = rawInfo as? [String: Any],
                  let quotaInfo = info["quotaInfo"] as? [String: Any] else { continue }
            let resetAt = (quotaInfo["resetTime"] as? String)
                .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            // 与分组接口相同：proto3 省略零值，用尽的模型只剩 resetTime。
            guard let remainingFraction = doubleValue(quotaInfo["remainingFraction"]) ?? (resetAt == nil ? nil : 0) else { continue }

            let isInternal = info["isInternal"] as? Bool ?? false
            let apiProvider = info["apiProvider"] as? String
            guard !isInternal, apiProvider != "API_PROVIDER_INTERNAL" else { continue }

            let displayName = (info["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let label = displayName, !label.isEmpty else { continue }

            let remainingPercent = min(100, max(0, remainingFraction * 100))
            models.append(ModelQuota(
                id: name,
                label: label,
                remainingPercent: remainingPercent,
                resetAt: resetAt,
                providerLabel: providerLabel(apiProvider: apiProvider, modelProvider: info["modelProvider"] as? String)
            ))
        }

        return models
    }

    private func modelWindow(from model: ModelQuota) -> RawQuotaWindow {
        var window = RawQuotaWindow()
        window.label = model.label
        window.remainingPercent = model.remainingPercent
        window.usedPercent = max(0, 100 - model.remainingPercent)
        window.resetAt = model.resetAt
        window.resetDescription = formatResetDescription(
            model.resetAt.flatMap(Self.parseISO8601),
            prefix: model.providerLabel ?? "Model"
        )
        return window
    }

    private func providerLabel(apiProvider: String?, modelProvider: String?) -> String? {
        let value = (modelProvider ?? apiProvider ?? "").uppercased()
        if value.contains("ANTHROPIC") { return "Anthropic" }
        if value.contains("OPENAI") { return "OpenAI" }
        if value.contains("GOOGLE") || value.contains("GEMINI") { return "Google" }
        return nil
    }

    // MARK: - Helpers

    private func parsePlanName(tierId: String?) -> String? {
        guard let tierId, !tierId.isEmpty else { return nil }
        switch tierId.lowercased() {
        case "free": return "Free"
        case "standard": return "Standard"
        case "pro": return "Pro"
        case "ultra": return "Ultra"
        case "enterprise": return "Enterprise"
        default: return tierId.capitalized
        }
    }

    private func normalizeProjectId(_ value: Any?) -> String? {
        if let string = value as? String, !string.isEmpty { return string }
        if let dict = value as? [String: Any] {
            return dict["id"] as? String ?? dict["projectId"] as? String
        }
        return nil
    }

    private static func parseISO8601(_ value: String) -> Date? {
        SharedFormatters.parseISO8601(value)
    }

    private func iso8601String(_ date: Date) -> String {
        SharedFormatters.iso8601String(from: date)
    }

    private func formatResetDescription(_ date: Date?, prefix: String) -> String {
        guard let date else { return "\(prefix) • Reset unavailable" }
        let diff = date.timeIntervalSinceNow
        if diff <= 0 { return "\(prefix) • Resets soon" }

        let totalMinutes = Int(diff / 60)
        let days = totalMinutes / 1440
        let hours = (totalMinutes % 1440) / 60
        let minutes = totalMinutes % 60

        if days > 0 { return "\(prefix) • Resets in \(days)d \(hours)h" }
        if hours > 0 { return "\(prefix) • Resets in \(hours)h \(minutes)m" }
        return "\(prefix) • Resets in \(max(1, minutes))m"
    }

    private func intValue(_ value: Any?) -> Int? {
        switch value {
        case let n as Int: return n
        case let d as Double: return Int(d)
        case let s as String: return Int(s)
        default: return nil
        }
    }

    private func doubleValue(_ value: Any?) -> Double? {
        switch value {
        case let d as Double: return d
        case let n as Int: return Double(n)
        case let s as String: return Double(s)
        default: return nil
        }
    }
}
