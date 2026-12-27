import XCTest
@testable import QuotaBackend

final class APIKeyBalanceTests: XCTestCase {
    override func setUp() {
        super.setUp()
        StubURLProtocol.install(hosts: ["balance.invalid", "api.deepseek.com", "platform.deepseek.com", "openrouter.ai"])
    }
    override func tearDown() {
        StubURLProtocol.uninstall()
        super.tearDown()
    }
    private func target(_ url: String = "https://balance.invalid/team/v1", key: String = "fixture-key") -> APIKeyBalanceTarget {
        APIKeyBalanceTarget(baseURL: url, apiKey: key)!
    }

    func testTargetPreservesPrefixAndIsolatesKeysWithoutExposingThem() {
        let a = target()
        XCTAssertEqual(a.rootURL.absoluteString, "https://balance.invalid/team")
        XCTAssertEqual(a.cacheKey, target("https://balance.invalid/team/v1/").cacheKey)
        XCTAssertNotEqual(a.cacheKey, target(key: "other-key").cacheKey)
        XCTAssertNotEqual(a.cacheKey, target("https://balance.invalid/other/v1").cacheKey)
        XCTAssertFalse(a.cacheKey.contains("fixture"))
        for url in ["https://user:pass@balance.invalid", "https://balance.invalid?k=secret", "file:///tmp", "https://balance.invalid/#secret"] {
            XCTAssertNil(APIKeyBalanceTarget(baseURL: url, apiKey: "fixture"))
        }
        XCTAssertNil(APIKeyBalanceTarget(baseURL: "https://balance.invalid", apiKey: "fixture\nkey"))
        XCTAssertNil(APIKeyBalanceTarget(baseURL: "https://balance.invalid", apiKey: " "))
    }

    func testOfficialInferenceKeysAreNotTreatedAsBillingCredentials() async {
        let service = APIKeyBalanceService()
        for host in ["api.openai.com", "api.anthropic.com"] {
            let result = await service.fetch(target("https://\(host)/v1"))
            XCTAssertEqual(result.status, .unsupported)
        }
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    func testNewAPIMetadataAndAccountQuotaAreSeparateFromKeyCap() async {
        StubURLProtocol.respond("https://balance.invalid/team/api/usage/token/", body: #"{"code":true,"data":{"object":"token_usage","total_available":250000,"unlimited_quota":false,"user_quota":{"total_available":1000000}}}"#)
        StubURLProtocol.respond("https://balance.invalid/team/api/status", body: #"{"success":true,"data":{"quota_per_unit":500000,"quota_display_type":"CNY","usd_exchange_rate":7}}"#)
        let result = await APIKeyBalanceService().fetch(target())
        XCTAssertEqual(result.status, .available)
        XCTAssertEqual(result.amounts, [.init(scope: .account, remaining: 14, currency: "CNY"), .init(scope: .keyLimit, remaining: 3.5, currency: "CNY")])
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
        let usage = StubURLProtocol.lastRequest(to: "https://balance.invalid/team/api/usage/token/")!
        XCTAssertEqual(usage.headers.first { $0.key.lowercased() == "authorization" }?.value, "Bearer fixture-key")
        let metadata = StubURLProtocol.lastRequest(to: "https://balance.invalid/team/api/status")!
        XCTAssertNil(metadata.headers.first { $0.key.lowercased() == "authorization" })
        XCTAssertTrue(StubURLProtocol.requests.allSatisfy { $0.method == "GET" && !$0.url.contains("fixture-key") })
    }

    func testUnknownMetadataDoesNotInventCurrencyAndNegativeBalanceIsPreserved() {
        let json: [String: Any] = ["data": ["object": "token_usage", "total_available": "-15", "unlimited_quota": false]]
        let metadata: [[String: Any]?] = [nil, ["success": true, "data": ["quota_per_unit": 500000]], ["success": false, "data": ["quota_per_unit": 500000, "quota_display_type": "USD"]]]
        for meta in metadata {
            let values = APIKeyBalanceService.parseNewAPI(json, metadata: meta)
            XCTAssertEqual(values, [.init(scope: .keyLimit, remaining: -15, currency: nil)])
        }
        let uncapped = APIKeyBalanceService.parseNewAPI(["data": ["object": "token_usage", "total_available": 0, "unlimited_quota": true]], metadata: nil)
        XCTAssertEqual(uncapped, [.init(scope: .keyLimit, remaining: nil, currency: nil, uncapped: true)])
    }

    func testMalformedResponsesNeverBecomeZeroOrUnlimited() {
        for raw: Any in [true, "NaN", "Infinity", NSNull()] { XCTAssertNil(APIKeyBalanceService.number(raw)) }
        XCTAssertNil(APIKeyBalanceService.parseNewAPI(["data": ["total_available": 0]], metadata: nil))
        XCTAssertNil(APIKeyBalanceService.parseNewAPI(["code": false, "data": ["object": "token_usage", "total_available": 0]], metadata: nil))
        XCTAssertNil(APIKeyBalanceService.parseOpenRouter(["data": [:]]))
        XCTAssertNil(APIKeyBalanceService.parseOpenRouter(["data": ["limit": NSNull()]]))
        XCTAssertNil(APIKeyBalanceService.parseDeepSeek(["balance_infos": [["currency": "USD", "total_balance": 0]]]))
    }

    func testOpenRouterZeroAndUncappedAreDifferent() async {
        let url = "https://openrouter.ai/api/v1/key"
        StubURLProtocol.respond(url, body: #"{"data":{"limit":10,"limit_remaining":0}}"#)
        let service = APIKeyBalanceService()
        let key = target("https://openrouter.ai/api/v1")
        let zero = await service.fetch(key)
        XCTAssertEqual(zero.amounts, [.init(scope: .keyLimit, remaining: 0, currency: "USD")])
        StubURLProtocol.respond(url, body: #"{"data":{"limit":null,"limit_remaining":null}}"#)
        let uncapped = await service.fetch(key, force: true)
        XCTAssertEqual(uncapped.amounts, [.init(scope: .keyLimit, remaining: nil, currency: "USD", uncapped: true)])
    }

    func testOpenRouterHonorsLowerEffectiveBudget() {
        let amounts = APIKeyBalanceService.parseOpenRouter(["data": ["limit_remaining": 10, "effective_budget": ["remaining_usd": 2.5]]])
        XCTAssertEqual(amounts, [.init(scope: .keyLimit, remaining: 2.5, currency: "USD")])
        let uncappedWithBudget = APIKeyBalanceService.parseOpenRouter(["data": ["limit": NSNull(), "limit_remaining": NSNull(), "effective_budget": ["remaining_usd": 0]]])
        XCTAssertEqual(uncappedWithBudget, [.init(scope: .keyLimit, remaining: 0, currency: "USD")])
    }

    func testDeepSeekKeepsReturnedCurrencyAndSignedBalance() async {
        StubURLProtocol.respond("https://api.deepseek.com/user/balance", body: #"{"is_available":false,"balance_infos":[{"currency":"CNY","total_balance":"-0.25"},{"currency":"USD","total_balance":"0"}]}"#)
        let result = await APIKeyBalanceService().fetch(target("https://api.deepseek.com/v1"))
        XCTAssertEqual(result.status, .available)
        XCTAssertEqual(result.amounts, [.init(scope: .account, remaining: -0.25, currency: "CNY"), .init(scope: .account, remaining: 0, currency: "USD")])
    }

    func testDeepSeekSeparatesGrantedCredit() {
        let amounts = APIKeyBalanceService.parseDeepSeek(["is_available": true, "balance_infos": [
            ["currency": "CNY", "total_balance": "110.00", "granted_balance": "10.00", "topped_up_balance": "100.00"],
            ["currency": "USD", "total_balance": "5.00", "granted_balance": "0.00", "topped_up_balance": "5.00"]
        ]])
        XCTAssertEqual(amounts, [.init(scope: .account, remaining: 110, currency: "CNY", granted: 10),
                                 .init(scope: .account, remaining: 5, currency: "USD")])
    }

    private let accountURL = "https://platform.deepseek.com/api/v0/users/get_user_summary"
    private func account(_ token: String = "fixture-token") -> APIKeyBalanceTarget {
        APIKeyBalanceTarget(deepSeekAccountToken: token, issuer: "https://platform.deepseek.com")!
    }

    func testDeepSeekAccountAddsGrantedWalletsAndSendsTheTokenOnlyToThePlatform() async {
        StubURLProtocol.respond(accountURL, body: #"{"code":0,"msg":"","data":{"biz_code":0,"biz_msg":"","biz_data":{"normal_wallets":[{"currency":"CNY","balance":"12.5","token_estimation":"1"},{"currency":"USD","balance":"0E-16"}],"bonus_wallets":[{"currency":"CNY","balance":"3.0000000000000000"}]}}}"#)
        let result = await APIKeyBalanceService().fetch(account())
        XCTAssertEqual(result.status, .available)
        XCTAssertEqual(result.amounts, [.init(scope: .account, remaining: 15.5, currency: "CNY", granted: 3),
                                        .init(scope: .account, remaining: 0, currency: "USD")])
        XCTAssertEqual(StubURLProtocol.requestedURLs, [accountURL])
        let headers = StubURLProtocol.requests[0].headers.reduce(into: [:]) { $0[$1.key.lowercased()] = $1.value }
        XCTAssertEqual(headers["x-dsh-auth-token"], "fixture-token")
        XCTAssertNil(headers["authorization"])
        XCTAssertEqual(StubURLProtocol.requests[0].method, "GET")
    }

    func testDeepSeekAccountRejectsForeignGrantsAndUnsafeTokens() {
        XCTAssertNil(APIKeyBalanceTarget(deepSeekAccountToken: "token", issuer: "https://platform.example"))
        XCTAssertNil(APIKeyBalanceTarget(deepSeekAccountToken: "token", issuer: "http://platform.deepseek.com"))
        for token in ["", "a b", "a\nb", "令牌"] {
            XCTAssertNil(APIKeyBalanceTarget(deepSeekAccountToken: token, issuer: "https://platform.deepseek.com"))
        }
        XCTAssertTrue(account().isAccount)
        XCTAssertFalse(target().isAccount)
        XCTAssertFalse(account().cacheKey.contains("fixture"))
        XCTAssertNotEqual(account().cacheKey, account("other").cacheKey)
        XCTAssertNotEqual(account().cacheKey, target("https://platform.deepseek.com", key: "fixture-token").cacheKey)
    }

    func testDeepSeekAccountFailuresNeverBecomeAZeroBalance() async {
        let service = APIKeyBalanceService()
        let cases: [(Int, String, APIKeyBalanceSnapshot.Status)] = [
            (401, "{}", .unauthorized),
            (200, #"{"code":40003,"msg":"secret","data":null}"#, .unauthorized),
            (403, "{}", .failed), (429, "{}", .rateLimited), (500, "{}", .failed), (302, "{}", .failed), (200, "<html>", .failed),
            (200, #"{"code":0,"data":{"biz_code":7,"biz_data":null}}"#, .failed),
            (200, #"{"code":0,"data":{"biz_code":0,"biz_data":{"normal_wallets":[],"bonus_wallets":[]}}}"#, .failed),
            (200, #"{"code":0,"data":{"biz_code":0,"biz_data":{"normal_wallets":[{"currency":"CNY","balance":"NaN"}],"bonus_wallets":[]}}}"#, .failed),
            (200, #"{"code":0,"data":{"biz_code":0,"biz_data":{"normal_wallets":[{"currency":"CNY","balance":"1"}]}}}"#, .failed)
        ]
        for (http, body, status) in cases {
            StubURLProtocol.respond(accountURL, status: http, body: body)
            let result = await service.fetch(account(), force: true)
            XCTAssertEqual(result.status, status, "HTTP \(http) \(body)")
            XCTAssertTrue(result.amounts.isEmpty)
        }
    }

    func testConnectionProblemsAreToldApartFromServerErrors() async {
        let result = await APIKeyBalanceService().fetch(target("http://127.0.0.1:1"))
        XCTAssertEqual(result.status, .unreachable)
    }

    func testUnsupportedEndpointsAreCachedButManualRefreshCanRetry() async {
        let service = APIKeyBalanceService()
        let key = target()
        let first = await service.fetch(key)
        let cached = await service.fetch(key)
        XCTAssertEqual(first.status, .unsupported)
        XCTAssertEqual(cached, first)
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
        let forced = await service.fetch(key, force: true)
        XCTAssertEqual(forced.status, .unsupported)
        XCTAssertEqual(StubURLProtocol.requests.count, 4)
    }

    func testLegacyBillingDoesNotInventCurrencyScopeOrHugeSentinelBalance() async {
        let root = "https://balance.invalid/team"
        StubURLProtocol.respond(root + "/v1/dashboard/billing/subscription", body: #"{"object":"billing_subscription","hard_limit_usd":50}"#)
        // 日期参数动态生成，使用相同 UTC 口径。
        let end = ISO8601DateFormatter().string(from: Date().addingTimeInterval(86400)).prefix(10)
        StubURLProtocol.respond(root + "/v1/dashboard/billing/usage?start_date=1970-01-01&end_date=" + end,
                                body: #"{"object":"list","total_usage":1250}"#)
        let result = await APIKeyBalanceService().fetch(target())
        XCTAssertEqual(result.amounts, [.init(scope: .reportedLimit, remaining: 37.5, currency: nil)])
        XCTAssertNil(APIKeyBalanceService.legacyAmount(limit: 100000000, used: 1234))
        XCTAssertNil(APIKeyBalanceService.legacyAmount(limit: 50, used: -1))
        XCTAssertEqual(APIKeyBalanceService.legacyAmount(limit: 10, used: 1200)?.remaining, -2)
    }

    func testConcurrentProductsDeduplicateAndFailureDoesNotReplayOldBalance() async {
        let service = APIKeyBalanceService()
        let key = target("https://api.deepseek.com")
        StubURLProtocol.respond("https://api.deepseek.com/user/balance", body: #"{"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"12"}]}"#)
        async let a = service.fetch(key)
        async let b = service.fetch(key)
        let results = await [a, b]
        XCTAssertTrue(results.allSatisfy { $0.status == .available })
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
        let failures: [(Int, APIKeyBalanceSnapshot.Status)] = [(401, .unauthorized), (429, .rateLimited), (500, .failed), (302, .failed)]
        for (http, status) in failures {
            StubURLProtocol.respond("https://api.deepseek.com/user/balance", status: http, body: #"{"secret":"never display"}"#)
            let failed = await service.fetch(key, force: true)
            XCTAssertEqual(failed.status, status)
            XCTAssertTrue(failed.amounts.isEmpty)
        }
    }
}
