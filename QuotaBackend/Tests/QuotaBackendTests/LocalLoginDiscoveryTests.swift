import SQLite3
import XCTest
@testable import QuotaBackend

/// 连接弹窗「先识别本机登录」依赖的本地发现逻辑：Cursor 桌面应用会话与 Kimi Code CLI 配置。
final class LocalLoginDiscoveryTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("aiusage-local-login-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    // MARK: - Cursor

    func testCursorSessionCookieUsesUserIdAfterProviderPrefix() {
        let token = Self.jwt(claims: ["sub": "auth0|user_01ABC", "exp": 4_102_444_800])
        XCTAssertEqual(
            CursorProvider.sessionCookieHeader(fromAccessToken: token),
            "WorkosCursorSessionToken=user_01ABC%3A%3A\(token)"
        )
    }

    func testCursorSessionCookieKeepsSubjectWithoutPrefix() {
        let token = Self.jwt(claims: ["sub": "user_02XYZ"])
        XCTAssertEqual(
            CursorProvider.sessionCookieHeader(fromAccessToken: token),
            "WorkosCursorSessionToken=user_02XYZ%3A%3A\(token)"
        )
    }

    func testCursorSessionCookieRejectsTokensWithoutSubject() {
        XCTAssertNil(CursorProvider.sessionCookieHeader(fromAccessToken: "not-a-jwt"))
        XCTAssertNil(CursorProvider.sessionCookieHeader(fromAccessToken: Self.jwt(claims: ["email": "a@b.c"])))
    }

    func testCursorDesktopSessionReadsSignedInAccount() throws {
        let token = Self.jwt(claims: ["sub": "google-oauth2|user_03DEF"])
        try writeCursorState([
            "cursorAuth/accessToken": token,
            "cursorAuth/cachedEmail": "dev@example.com",
            "cursorAuth/stripeMembershipType": "pro_plus",
            "unrelated/key": "ignored"
        ])

        let session = try XCTUnwrap(CursorProvider.discoverDesktopAppSession(homeDirectory: home.path))
        XCTAssertEqual(session.email, "dev@example.com")
        XCTAssertEqual(session.plan, "Pro Plus")
        XCTAssertEqual(session.cookieHeader, "WorkosCursorSessionToken=user_03DEF%3A%3A\(token)")
    }

    func testGrokBuildPrefersNewProfileAndFallsBackToCursor() throws {
        let token = Self.jwt(claims: ["sub": "user_03"])
        try writeCursorState(["cursorAuth/accessToken": token, "cursorAuth/cachedEmail": "legacy@example.com"])
        try writeCursorState(["cursorAuth/accessToken": token, "cursorAuth/cachedEmail": "new@example.com"], app: "Grok Build")
        XCTAssertEqual(CursorProvider.discoverDesktopAppSession(homeDirectory: home.path)?.email, "new@example.com")
        try FileManager.default.removeItem(atPath: CursorProvider.desktopStatePath(home: home.path, app: "Grok Build"))
        XCTAssertEqual(CursorProvider.discoverDesktopAppSession(homeDirectory: home.path)?.email, "legacy@example.com")
    }

    /// 应用换新令牌后，已保存的旧会话要能跟上；应用里换成别的账号时不能串号。
    func testRenewedDesktopSessionOnlyFollowsTheSameAccount() throws {
        let old = Self.jwt(claims: ["sub": "auth0|user_03", "exp": 1])
        let new = Self.jwt(claims: ["sub": "auth0|user_03", "exp": 2])
        let other = Self.jwt(claims: ["sub": "auth0|user_99", "exp": 3])
        let saved = try XCTUnwrap(CursorProvider.sessionCookieHeader(fromAccessToken: old))
        func renewed() -> [String] { CursorProvider.renewedDesktopSessions(for: saved, homeDirectory: home.path) }

        XCTAssertEqual(renewed(), [], "应用没有登录")
        try writeCursorState(["cursorAuth/accessToken": old])
        XCTAssertEqual(renewed(), [], "令牌没有换过")
        try writeCursorState(["cursorAuth/accessToken": new], app: "Grok Build")
        XCTAssertEqual(renewed(), [try XCTUnwrap(CursorProvider.sessionCookieHeader(fromAccessToken: new))])
        try FileManager.default.removeItem(atPath: CursorProvider.desktopStatePath(home: home.path, app: "Grok Build"))
        try writeCursorState(["cursorAuth/accessToken": other], app: "Grok Build")
        XCTAssertEqual(renewed(), [], "别的账号")
        XCTAssertEqual(CursorProvider.renewedDesktopSessions(for: "wos-session=opaque", homeDirectory: home.path), [])
    }

    func testRenewedSessionMustBeFreshAndTheSameAccount() throws {
        func cookie(_ user: String, _ expiry: Int) throws -> String {
            try XCTUnwrap(CursorProvider.sessionCookieHeader(fromAccessToken: Self.jwt(claims: ["sub": "auth0|\(user)", "exp": expiry])))
        }
        let now = Date(timeIntervalSince1970: 10_000), old = try cookie("user_03", 9_000)
        XCTAssertTrue(CursorProvider.isRenewedSession(try cookie("user_03", 13_600), from: old, now: now))
        XCTAssertFalse(CursorProvider.isRenewedSession(old, from: old, now: now), "还是同一个令牌")
        XCTAssertFalse(CursorProvider.isRenewedSession(try cookie("user_03", 10_010), from: old, now: now), "马上过期")
        XCTAssertFalse(CursorProvider.isRenewedSession(try cookie("user_99", 13_600), from: old, now: now), "别的账号")
        XCTAssertFalse(CursorProvider.isRenewedSession(try cookie("user_03", 13_600), from: "wos-session=opaque", now: now), "认不出原来的账号")
    }

    /// 从引擎走一遍：旧令牌 401 → 续期 → 用新令牌重试并存下来；换来别的账号或没有续期手段时仍报登录失效。
    func testExpiredWebSessionIsRenewedOnceAndSaved() async throws {
        StubURLProtocol.install(hosts: ["cursor.com", "cursor.sh"])
        defer { StubURLProtocol.uninstall(); WebSessionRenewal.install(nil) }
        func cookie(_ user: String, _ id: String) throws -> String {
            try XCTUnwrap(CursorProvider.sessionCookieHeader(fromAccessToken: Self.jwt(claims: ["sub": "auth0|\(user)", "jti": id])))
        }
        let old = try cookie("user_03", "old"), new = try cookie("user_03", "new"), other = try cookie("user_99", "x")
        StubURLProtocol.respond("https://cursor.com/api/usage-summary") { request in
            request.headers["Cookie"] == new
                ? (200, #"{"membershipType":"pro","individualUsage":{"plan":{"totalPercentUsed":25}}}"#)
                : (401, #"{"error":"not_authenticated"}"#)
        }
        let store = AccountCredentialStore.shared
        defer { store.deleteCredentials(for: "cursor") }
        func fetch(_ renewed: String?, hasStore: Bool = true) async throws -> ProviderResult {
            let credential = AccountCredential(id: "web-1", providerId: "cursor", accountLabel: "dev", authMethod: .webSession, credential: old,
                                               metadata: hasStore ? [WebSessionRenewal.storeKey: UUID().uuidString] : [:])
            try store.saveCredential(credential)
            WebSessionRenewal.install { _ in renewed }
            let result = await ProviderEngine().fetchForCredential(providerId: "cursor", credentialId: "web-1")
            return try XCTUnwrap(result)
        }

        let renewed = try await fetch(new)
        XCTAssertTrue(renewed.ok)
        XCTAssertEqual(store.loadCredential(providerId: "cursor", credentialId: "web-1")?.credential, new)
        for (label, cookie, hasStore) in [("别的账号", other, true), ("续不上", nil, true), ("旧版本接入的账号", new, false)] {
            let failed = try await fetch(cookie, hasStore: hasStore)
            XCTAssertFalse(failed.ok, label)
            XCTAssertEqual(failed.error?.contains("log in again"), true, label)
            XCTAssertEqual(store.loadCredential(providerId: "cursor", credentialId: "web-1")?.credential, old, label)
        }
    }

    func testBlockedRequestIsNotReportedAsAnExpiredSignIn() async throws {
        StubURLProtocol.install(hosts: ["cursor.com", "cursor.sh"])
        defer { StubURLProtocol.uninstall() }
        StubURLProtocol.respond("https://cursor.com/api/usage-summary", status: 403, body: "{}")
        let credential = AccountCredential(providerId: "cursor", authMethod: .webSession, credential: "WorkosCursorSessionToken=a%3A%3Ab")
        do {
            _ = try await CursorProvider().fetchUsage(with: credential)
            XCTFail("应当报错")
        } catch let error as ProviderError {
            XCTAssertEqual(error.code, "api_error")
        }
    }

    func testReplacingCredentialValueKeepsTheAccount() {
        var credential = AccountCredential(id: "c1", providerId: "cursor", accountLabel: "dev@example.com", authMethod: .webSession,
                                           credential: "old", metadata: ["sessionFingerprint": "abc", "accountEmail": "dev@example.com"])
        credential.lastUsedAt = "2026-12-01T00:00:00Z"
        let renewed = credential.replacingValue("new")
        XCTAssertEqual(renewed.id, "c1")
        XCTAssertEqual(renewed.credential, "new")
        XCTAssertEqual(renewed.accountLabel, "dev@example.com")
        XCTAssertEqual(renewed.authMethod, .webSession)
        XCTAssertEqual(renewed.lastUsedAt, credential.lastUsedAt)
        XCTAssertEqual(renewed.metadata, ["accountEmail": "dev@example.com"])
    }

    func testCursorDesktopSessionIsNilWhenSignedOut() throws {
        try writeCursorState(["cursorAuth/cachedEmail": "dev@example.com"])
        XCTAssertNil(CursorProvider.discoverDesktopAppSession(homeDirectory: home.path))
        XCTAssertNil(CursorProvider.discoverDesktopAppSession(homeDirectory: home.appendingPathComponent("missing").path))
    }

    // MARK: - Kimi

    func testKimiDiscoversKeysFromBothCLIConfigLocations() throws {
        try writeFile(".kimi-code/config.toml", """
        [providers."managed:kimi-code"]
        type = "kimi"
        api_key = "sk-kimi-new"
        base_url = "https://api.kimi.com/coding/v1"
        """)
        try writeFile(".kimi/config.toml", """
        [providers.kimi]
        type = "kimi"
        api_key = "sk-kimi-old"
        """)

        let credentials = KimiProvider.discoverLocalCredentials(homeDirectory: home.path)
        XCTAssertEqual(credentials.map(\.apiKey), ["sk-kimi-new", "sk-kimi-old"])
        XCTAssertEqual(credentials.first?.sourcePath, home.appendingPathComponent(".kimi-code/config.toml").path)
    }

    func testKimiIgnoresOAuthLoginWithEmptyKey() throws {
        try writeFile(".kimi-code/config.toml", """
        [providers."managed:kimi-code"]
        type = "kimi"
        api_key = ""
        base_url = "https://api.kimi.com/coding/v1"

        [providers."managed:kimi-code".oauth]
        storage = "file"
        key = "oauth/kimi-code"
        """)

        XCTAssertTrue(KimiProvider.discoverLocalCredentials(homeDirectory: home.path).isEmpty)
    }

    // MARK: - Helpers

    private func writeFile(_ relativePath: String, _ contents: String) throws {
        let url = home.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
    }

    private func writeCursorState(_ values: [String: String], app: String = "Cursor") throws {
        let path = CursorProvider.desktopStatePath(home: home.path, app: app)
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: path).deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE ItemTable (key TEXT UNIQUE ON CONFLICT REPLACE, value BLOB)", nil, nil, nil), SQLITE_OK)
        for (key, value) in values {
            var statement: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, "INSERT INTO ItemTable (key, value) VALUES (?, ?)", -1, &statement, nil), SQLITE_OK)
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(statement, 1, key, -1, transient)
            sqlite3_bind_text(statement, 2, value, -1, transient)
            XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE)
            sqlite3_finalize(statement)
        }
    }

    private static func jwt(claims: [String: Any]) -> String {
        func segment(_ object: [String: Any]) -> String {
            let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            return data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        return "\(segment(["alg": "HS256", "typ": "JWT"])).\(segment(claims)).signature"
    }
}
