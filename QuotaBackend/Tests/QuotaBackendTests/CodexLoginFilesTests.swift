import Foundation
import XCTest
@testable import QuotaBackend

/// 切换账号要靠文件本身认人：谁的登录、哪份最新、代理接管时登录挪去了哪里。
/// 只用虚拟 JWT、临时目录和 StubURLProtocol，不触碰真实账号。
final class CodexLoginFilesTests: XCTestCase {
    private static let usageURL = "https://chatgpt.com/backend-api/wham/usage"
    private static let oauthURL = "https://auth.openai.com/oauth/token"
    private let day: TimeInterval = 86_400
    private var home: URL!
    private var live: URL { home.appendingPathComponent(".codex/auth.json") }
    private var stash: URL { home.appendingPathComponent(".codex/auth.json.aiusage.bak") }
    private let memberA = CodexAccountIdentity(accountId: "business-1", userId: "member-a")

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("codex-logins-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        CodexLinkedCredentialCopies.resetForTesting()
        StubURLProtocol.install(hosts: ["chatgpt.com", "auth.openai.com"])
        StubURLProtocol.respond(Self.usageURL, body: #"{"plan_type":"team"}"#)
    }

    override func tearDown() {
        StubURLProtocol.uninstall()
        try? FileManager.default.removeItem(at: home)
    }

    // MARK: Fixtures

    private func jwt(_ payload: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        return "e30.\(data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")).test"
    }

    private func tokens(_ name: String, daysAgo: Double, user: String) throws -> [String: Any] {
        let iat = (Date().timeIntervalSince1970 - daysAgo * day).rounded()
        let claims = ["chatgpt_account_id": "business-1", "chatgpt_user_id": user]
        return ["access_token": try jwt(["jti": name, "iat": iat, "exp": iat + 10 * day, "https://api.openai.com/auth": claims]),
                "refresh_token": "R-\(name)", "account_id": "business-1",
                "id_token": try jwt(["email": "\(user)@example.invalid", "https://api.openai.com/auth": claims])]
    }

    @discardableResult
    private func write(_ object: [String: Any], to url: URL) throws -> URL {
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        return url
    }

    @discardableResult
    private func login(_ name: String, daysAgo: Double = 1, user: String = "member-a", at url: URL) throws -> URL {
        try write(["auth_mode": "chatgpt", "OPENAI_API_KEY": NSNull(), "tokens": tokens(name, daysAgo: daysAgo, user: user),
                   "last_refresh": SharedFormatters.iso8601String(from: Date().addingTimeInterval(-daysAgo * day))], to: url)
    }

    private func refreshToken(at url: URL) throws -> String? {
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        return (json["tokens"] as? [String: Any])?["refresh_token"] as? String
    }

    private func credential(_ url: URL) -> AccountCredential {
        AccountCredential(id: "CRED", providerId: "codex", authMethod: .authFile, credential: url.path,
                          metadata: ["accountId": "business-1", "workspaceUserId": "member-a"])
    }

    private var bearers: [String] {
        StubURLProtocol.requests.filter { $0.url == Self.usageURL }.compactMap { $0.headers["Authorization"] }
    }

    // MARK: Which file belongs to whom

    func testNewestCopyOfTheSameAccountWins() throws {
        let old = try login("old", daysAgo: 6, at: home.appendingPathComponent("old.json"))
        try login("rotated", daysAgo: 1, at: live)
        let other = try login("newest-but-other", daysAgo: 0, user: "member-b", at: home.appendingPathComponent("other.json"))
        let found = CodexLoginFiles.newest(for: memberA, in: [old.path, other.path, "/nope/missing.json", live.path])
        XCTAssertEqual(found?.path, live.path)
        XCTAssertNil(CodexLoginFiles.newest(for: CodexAccountIdentity(accountId: "business-2", userId: "member-a"), in: [old.path, live.path]))
    }

    func testEquallyNewCopiesKeepTheCallersOrder() throws {
        let own = try login("same", at: home.appendingPathComponent("own.json"))
        try FileManager.default.copyItem(at: own, to: live)
        XCTAssertEqual(CodexLoginFiles.newest(for: memberA, in: [own.path, live.path])?.path, own.path)
    }

    func testAPIKeysAreNotLogins() throws {
        try write(["auth_mode": "apikey", "OPENAI_API_KEY": "sk-local"], to: live)
        XCTAssertNil(CodexLoginFiles.read(live.path))
        try write(["OPENAI_API_KEY": "sk-user"], to: live)
        XCTAssertNil(CodexLoginFiles.read(live.path))
        // 旧版 Codex 登录后会同时留下一把 Key：这仍然是登录。
        try write(["OPENAI_API_KEY": "sk-exchanged", "tokens": tokens("t", daysAgo: 1, user: "member-a")], to: live)
        XCTAssertEqual(CodexLoginFiles.read(live.path)?.identity.userId, "member-a")
        XCTAssertFalse(try CodexProvider(homeDirectory: home.path).loadCredentials(from: live.path).isApiKeyMode)
    }

    /// CPA 导出的文件只更新顶层令牌；写给 Codex 时必须用新的那组，否则 Codex 拿到的是已作废的令牌。
    func testCPAFileBecomesNativeWithItsNewestTokens() throws {
        var file = try tokens("flat-new", daysAgo: 1, user: "member-a")
        file["tokens"] = try tokens("nested-old", daysAgo: 7, user: "member-a")
        file["type"] = "codex"
        file["aiusage_credential_id"] = "CRED"
        let url = try write(file, to: home.appendingPathComponent("cpa.json"))
        let native = try XCTUnwrap(CodexLoginFiles.read(url.path)).nativeData()
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: native) as? [String: Any])
        XCTAssertEqual((json["tokens"] as? [String: Any])?["refresh_token"] as? String, "R-flat-new")
        XCTAssertEqual((json["tokens"] as? [String: Any])?["account_id"] as? String, "business-1")
        XCTAssertEqual(json["auth_mode"] as? String, "chatgpt")
        XCTAssertTrue(json["OPENAI_API_KEY"] is NSNull)
        XCTAssertNil(json["aiusage_credential_id"])
        XCTAssertEqual(CodexLoginFile(path: "x", data: native)?.identity.nativeKey, memberA.nativeKey)
    }

    func testNativeFileIsPassedThroughUnchanged() throws {
        try login("native", at: live)
        XCTAssertEqual(try CodexLoginFiles.read(live.path)?.nativeData(), try Data(contentsOf: live))
    }

    // MARK: Refresh

    /// 切换后 Codex CLI 自己轮换了 auth.json 里的令牌，托管副本要跟上，不能再拿旧的去刷新。
    func testManagedCopyFollowsTokensCodexRotated() async throws {
        let own = try login("before", daysAgo: 9, at: home.appendingPathComponent("own.json"))
        try login("rotated-by-codex", daysAgo: 0.1, at: live)
        _ = try await CodexProvider(homeDirectory: home.path).fetchUsage(with: credential(own))
        XCTAssertTrue(StubURLProtocol.requests.allSatisfy { $0.url != Self.oauthURL }, "不需要再刷新一次")
        XCTAssertEqual(try refreshToken(at: own), "R-rotated-by-codex")
    }

    /// 反过来，AIUsage 刷新后 Codex 用的那份也要更新，否则 CLI 下次启动会提示重新登录。
    func testRefreshAlsoUpdatesTheFileCodexReads() async throws {
        let own = try login("same", daysAgo: 9, at: home.appendingPathComponent("own.json"))
        try FileManager.default.copyItem(at: own, to: live)
        try login("same", daysAgo: 9, at: stash)
        let fresh = try tokens("fresh", daysAgo: 0, user: "member-a")
        StubURLProtocol.respond(Self.oauthURL, body: String(decoding: try JSONSerialization.data(withJSONObject: fresh), as: UTF8.self))
        _ = try await CodexProvider(homeDirectory: home.path).fetchUsage(with: credential(own))
        for url in [own, live, stash] { XCTAssertEqual(try refreshToken(at: url), "R-fresh", url.lastPathComponent) }
    }

    func testRefreshNeverTouchesAnotherAccountsLogin() async throws {
        let own = try login("mine", daysAgo: 9, at: home.appendingPathComponent("own.json"))
        try login("theirs", daysAgo: 9, user: "member-b", at: live)
        let before = try Data(contentsOf: live)
        let fresh = try tokens("fresh", daysAgo: 0, user: "member-a")
        StubURLProtocol.respond(Self.oauthURL, body: String(decoding: try JSONSerialization.data(withJSONObject: fresh), as: UTF8.self))
        _ = try await CodexProvider(homeDirectory: home.path).fetchUsage(with: credential(own))
        XCTAssertEqual(try refreshToken(at: own), "R-fresh")
        XCTAssertEqual(try Data(contentsOf: live), before)
    }

    /// 刷新请求期间用户切换到了这个账号：新写进去的那份也要换成新令牌。
    func testCopyThatAppearsDuringTheRequestIsUpdatedToo() throws {
        let own = try login("before", daysAgo: 9, at: home.appendingPathComponent("own.json"))
        let provider = CodexProvider(homeDirectory: home.path)
        let original = try provider.loadCredentials(from: own.path)
        let newer = try login("fresh", daysAgo: 0, at: home.appendingPathComponent("fresh.json"))
        let refreshed = try provider.loadCredentials(from: newer.path)
        try login("before", daysAgo: 9, at: live)
        provider.persistRefreshedCredentials(refreshed, replacing: original, to: live.path)
        XCTAssertEqual(try refreshToken(at: live), "R-fresh")
        // 比刷新结果更新的登录不能被盖掉。
        try login("signed-in-again", daysAgo: -0.01, at: live)
        provider.persistRefreshedCredentials(refreshed, replacing: original, to: live.path)
        XCTAssertEqual(try refreshToken(at: live), "R-signed-in-again")
    }

    // MARK: Automatic discovery

    /// 代理接管时 auth.json 里是本地代理的 Key：不能拿它去查额度，用户的登录在暂存文件里。
    func testStashedLoginStaysVisibleWhileAProxyIsActive() async throws {
        try write(["auth_mode": "apikey", "OPENAI_API_KEY": "aiusage-local-proxy"], to: live)
        try login("stashed", at: stash)
        let results = await CodexProvider(homeDirectory: home.path).fetchAllAccounts()
        XCTAssertEqual(results.map(\.workspaceUserId), ["member-a"])
        XCTAssertNoThrow(try results[0].result.get())
        XCTAssertFalse(bearers.contains { $0.contains("aiusage-local-proxy") })
    }

    func testAPIKeyAloneAsksForALoginInsteadOfQueryingQuota() async throws {
        try write(["OPENAI_API_KEY": "sk-user"], to: live)
        let provider = CodexProvider(homeDirectory: home.path)
        let results = await provider.fetchAllAccounts()
        XCTAssertEqual(results.count, 1)
        XCTAssertThrowsError(try results[0].result.get()) { XCTAssertEqual(($0 as? ProviderError)?.code, "not_logged_in") }
        do { _ = try await provider.fetchUsage(); XCTFail("没有登录") } catch { XCTAssertEqual((error as? ProviderError)?.code, "not_logged_in") }
        XCTAssertTrue(bearers.isEmpty, "用户的 API Key 不该发到额度接口")
    }

    // MARK: Gemini

    private func gemini(_ email: String, refresh: String, at url: URL) throws {
        try write(["access_token": "old", "refresh_token": refresh, "id_token": jwt(["email": email]), "expiry_date": 1], to: url)
    }

    func testGeminiCopyIsOnlyRebuiltFromTheSameAccount() async throws {
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".gemini"), withIntermediateDirectories: true)
        let shared = home.appendingPathComponent(".gemini/oauth_creds.json")
        let managed = home.appendingPathComponent("managed/gemini.json")
        try gemini("b@example.invalid", refresh: "RB", at: shared)
        let credential = AccountCredential(providerId: "gemini", accountLabel: "a@example.invalid", authMethod: .authFile,
                                           credential: managed.path, metadata: ["accountEmail": "A@example.invalid"])
        do {
            _ = try await GeminiProvider(homeDirectory: home.path, timeoutSeconds: 1).fetchUsage(with: credential)
            XCTFail("不能把 B 的登录当成 A")
        } catch { XCTAssertEqual((error as? ProviderError)?.code, "not_logged_in") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: managed.path))
    }

    func testGeminiRefreshDoesNotOverwriteASwitchedAccount() throws {
        let url = home.appendingPathComponent("oauth_creds.json")
        let provider = GeminiProvider(homeDirectory: home.path)
        try gemini("a@example.invalid", refresh: "RA", at: url)
        provider.persistRefreshedCredentials(accessToken: "new", idToken: nil, expiresIn: 3600, refreshToken: "RA", to: url.path)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])?["access_token"] as? String, "new")
        try gemini("b@example.invalid", refresh: "RB", at: url)
        let before = try Data(contentsOf: url)
        provider.persistRefreshedCredentials(accessToken: "new", idToken: nil, expiresIn: 3600, refreshToken: "RA", to: url.path)
        XCTAssertEqual(try Data(contentsOf: url), before)
        try FileManager.default.removeItem(at: url)
        provider.persistRefreshedCredentials(accessToken: "new", idToken: nil, expiresIn: 3600, refreshToken: "RA", to: url.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    /// 登录文件只有自己能读，写回时不能放宽。
    func testRewritingKeepsFilePrivate() throws {
        let own = try login("before", daysAgo: 9, at: home.appendingPathComponent("own.json"))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: own.path)
        let provider = CodexProvider(homeDirectory: home.path)
        let original = try provider.loadCredentials(from: own.path)
        let refreshed = try provider.loadCredentials(from: login("fresh", daysAgo: 0, at: home.appendingPathComponent("fresh.json")).path)
        provider.persistRefreshedCredentials(refreshed, replacing: original, to: own.path)
        XCTAssertEqual(try refreshToken(at: own), "R-fresh")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: own.path)[.posixPermissions] as? Int, 0o600)
    }
}
