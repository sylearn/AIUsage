import XCTest
@testable import QuotaBackend

final class AntigravityProviderTests: XCTestCase {
    private let provider = AntigravityProvider()

    // MARK: - retrieveUserQuotaSummary parsing

    func testParsesGroupedFiveHourAndWeeklyWindows() throws {
        let models = try XCTUnwrap(provider.parseQuotaSummary(Self.json(Self.fullSummary)))

        XCTAssertEqual(models.map(\.label), [
            "Gemini · Weekly", "Gemini · 5h", "Claude + GPT · Weekly", "Claude + GPT · 5h"
        ])
        XCTAssertEqual(models.map(\.id), ["gemini-weekly", "gemini-5h", "3p-weekly", "3p-5h"])
        XCTAssertEqual(models[0].remainingPercent, 27.25, accuracy: 0.001)
        XCTAssertEqual(models[3].remainingPercent, 100, accuracy: 0.001)
        XCTAssertEqual(models[0].resetAt, "2026-10-25T00:00:00Z")
    }

    /// proto3 JSON 省略零值：用尽的桶只剩 resetTime，必须算 0%，不能被丢掉。
    func testBucketWithoutFractionButWithResetIsExhausted() throws {
        let models = try XCTUnwrap(provider.parseQuotaSummary(Self.json("""
        {"groups":[{"displayName":"Claude and GPT models","buckets":[
          {"bucketId":"3p-weekly","window":"weekly","remainingFraction":0.81,"resetTime":"2026-10-25T00:00:00Z"},
          {"bucketId":"3p-5h","window":"5h","resetTime":"2026-10-20T15:00:00Z"}
        ]}]}
        """)))

        XCTAssertEqual(models.map(\.label), ["Claude + GPT · Weekly", "Claude + GPT · 5h"])
        XCTAssertEqual(models[1].remainingPercent, 0)
    }

    /// 禁用的桶既不能显示成 100%，也不能显示成 0% 把整个账号拉成用尽。
    func testDisabledBucketsAreLeftOut() throws {
        let models = try XCTUnwrap(provider.parseQuotaSummary(Self.json("""
        {"groups":[
          {"displayName":"Claude and GPT models","buckets":[
            {"bucketId":"3p-weekly","window":"weekly","resetTime":"2026-10-25T00:00:00Z"},
            {"bucketId":"3p-5h","window":"5h","remainingFraction":1,"disabled":true}
          ]},
          {"displayName":"Gemini 4 Argon","buckets":[
            {"bucketId":"gemini-argon-wtu-weekly","window":"weekly","remainingFraction":0.9,"resetTime":"2026-10-25T00:00:00Z"}
          ]}
        ]}
        """)))

        XCTAssertEqual(models.map(\.label), ["Claude + GPT · Weekly", "Gemini 4 Argon · Weekly"])
        XCTAssertEqual(models.map(\.remainingPercent), [0, 90])
    }

    func testGemini4ArgonAuxiliaryBucketDoesNotDragDownHeadlineRemainingPercent() async throws {
        let summaryWithExhaustedArgon = """
        {"groups":[
          {"displayName":"Gemini Models","buckets":[
            {"bucketId":"gemini-weekly","displayName":"Weekly Limit Remaining","window":"weekly","remainingFraction":0.9923,"resetTime":"2026-10-25T00:00:00Z"},
            {"bucketId":"gemini-5h","displayName":"Five Hour Limit Remaining","window":"5h","remainingFraction":1.0,"resetTime":"2026-10-20T15:00:00Z"}
          ]},
          {"displayName":"Claude and GPT models","buckets":[
            {"bucketId":"3p-weekly","displayName":"Weekly Limit Remaining","window":"weekly","remainingFraction":0.9531,"resetTime":"2026-10-25T00:00:00Z"},
            {"bucketId":"3p-5h","displayName":"Five Hour Limit Remaining","window":"5h","remainingFraction":1.0,"resetTime":"2026-10-20T15:00:00Z"}
          ]},
          {"displayName":"Gemini 4 Argon","buckets":[
            {"bucketId":"gemini-argon-wtu-weekly","displayName":"Gemini 4 Argon Weekly Limit","window":"weekly","remainingFraction":0.0008,"resetTime":"2026-10-19T13:17:17Z"}
          ]}
        ]}
        """
        StubURLProtocol.respond(Self.dailySummary, status: 200, body: summaryWithExhaustedArgon)

        let usage = try await provider.fetchUsage(with: makeCredential())
        let normalized = UsageNormalizer.normalize(provider: provider, usage: usage)

        XCTAssertEqual(normalized.windows.count, 5)
        XCTAssertEqual(normalized.windows.last?.label, "Gemini 4 Argon · Weekly")
        XCTAssertEqual(normalized.windows.last?.remainingPercent ?? -1, 0.08, accuracy: 0.001)
        // Headline remainingPercent reflects tightest core pool (Claude + GPT · Weekly = 95.31%), not Argon (0.08%)
        XCTAssertEqual(normalized.remainingPercent ?? -1, 95.31, accuracy: 0.01)
        XCTAssertEqual(normalized.status, "healthy")
        XCTAssertTrue(normalized.nextResetAt?.hasPrefix("2026-10-20T15:00:00") == true)
    }


    func testArgonOnlySnapshotStillReportsItsActualQuota() async throws {
        StubURLProtocol.respond(Self.dailySummary, status: 200, body: """
        {"groups":[{"displayName":"Gemini 4 Argon","buckets":[
          {"bucketId":"gemini-argon-wtu-weekly","window":"weekly","remainingFraction":0,
           "resetTime":"2026-10-25T00:00:00Z"}]}]}
        """)
        let usage = try await provider.fetchUsage(with: makeCredential())
        let normalized = UsageNormalizer.normalize(provider: provider, usage: usage)
        XCTAssertEqual(normalized.remainingPercent, 0)
        XCTAssertEqual(normalized.status, "critical")
        XCTAssertEqual(normalized.windows.count, 1)
    }

    func testSummaryWithoutUsableBucketsIsRejected() {
        XCTAssertNil(provider.parseQuotaSummary([:]))
        XCTAssertNil(provider.parseQuotaSummary(Self.json(#"{"groups":[]}"#)))
        XCTAssertNil(provider.parseQuotaSummary(Self.json("""
        {"groups":[{"displayName":"Gemini Models","buckets":[
          {"bucketId":"gemini-5h","window":"5h","remainingFraction":1,"disabled":true},
          {"bucketId":"gemini-weekly","window":"weekly"}
        ]}]}
        """)))
    }

    // MARK: - Endpoint fallback

    override func setUp() {
        super.setUp()
        StubURLProtocol.install(hosts: ["googleapis.com"])
    }

    override func tearDown() {
        StubURLProtocol.uninstall()
        super.tearDown()
    }

    func testUsesDailySummaryWithAccountProject() async throws {
        StubURLProtocol.respond(Self.dailySummary, status: 200, body: Self.fullSummary)

        let usage = try await provider.fetchUsage(with: makeCredential())

        XCTAssertEqual(StubURLProtocol.requestedURLs, [Self.loadCodeAssist, Self.dailySummary])
        XCTAssertEqual(StubURLProtocol.lastRequest(to: Self.dailySummary)?.jsonBody as? [String: String], ["project": "proj-123"])
        XCTAssertEqual(usage.extra["quotaSource"]?.value as? String, "groups")
        XCTAssertEqual(usage.primary?.label, "Gemini · Weekly")
        XCTAssertEqual(usage.primary?.remainingPercent ?? -1, 27.25, accuracy: 0.001)

        let summary = UsageNormalizer.normalize(provider: provider, usage: usage)
        XCTAssertEqual(summary.windows.count, 4)
        XCTAssertNil(summary.models)
        XCTAssertEqual(summary.headline.secondary, "lowest remaining window")
    }

    func testFallsBackToProdSummaryWhenDailyIsForbidden() async throws {
        StubURLProtocol.respond(Self.dailySummary, status: 403, body: #"{"error":{"code":403}}"#)
        StubURLProtocol.respond(Self.prodSummary, status: 200, body: Self.fullSummary)

        let usage = try await provider.fetchUsage(with: makeCredential())

        XCTAssertEqual(StubURLProtocol.requestedURLs, [Self.loadCodeAssist, Self.dailySummary, Self.prodSummary])
        XCTAssertEqual(usage.extra["quotaSource"]?.value as? String, "groups")
    }

    func testFallsBackToProdSummaryWhenDailyHasNoUsableBuckets() async throws {
        StubURLProtocol.respond(Self.dailySummary, status: 200, body: #"{"groups":[]}"#)
        StubURLProtocol.respond(Self.prodSummary, status: 200, body: Self.fullSummary)

        let usage = try await provider.fetchUsage(with: makeCredential())

        XCTAssertEqual(StubURLProtocol.requestedURLs, [Self.loadCodeAssist, Self.dailySummary, Self.prodSummary])
        XCTAssertEqual(usage.extra["modelCount"]?.value as? Int, 4)
    }

    /// 免费账号拿不到分组额度时仍要显示旧的按模型配额，而不是直接报错。
    func testFallsBackToLegacyModelsWhenNoSummaryIsAvailable() async throws {
        StubURLProtocol.respond(Self.dailySummary, status: 403, body: "{}")
        StubURLProtocol.respond(Self.prodSummary, status: 404, body: "{}")
        StubURLProtocol.respond(Self.legacyModels, status: 200, body: """
        {"models":{"gemini-3-pro":{"displayName":"Gemini 3 Pro","modelProvider":"GOOGLE",
          "quotaInfo":{"remainingFraction":0.4,"resetTime":"2026-10-20T15:00:00Z"}}}}
        """)

        let usage = try await provider.fetchUsage(with: makeCredential())

        XCTAssertEqual(StubURLProtocol.requestedURLs, [Self.loadCodeAssist, Self.dailySummary, Self.prodSummary, Self.legacyModels])
        XCTAssertEqual(usage.extra["quotaSource"]?.value as? String, "models")
        XCTAssertEqual(usage.primary?.label, "Gemini 3 Pro")
        XCTAssertEqual(usage.primary?.remainingPercent ?? -1, 40, accuracy: 0.001)

        let summary = UsageNormalizer.normalize(provider: provider, usage: usage)
        XCTAssertEqual(summary.models?.count, 1)
        XCTAssertEqual(summary.headline.secondary, "lowest remaining model")
    }

    /// 旧接口同样按 proto3 省略零值：只有 resetTime 的模型是用尽（0%），不能被丢掉；两者都没有的才跳过。
    func testLegacyModelWithoutFractionButWithResetIsExhausted() async throws {
        StubURLProtocol.respond(Self.dailySummary, status: 403, body: "{}")
        StubURLProtocol.respond(Self.prodSummary, status: 404, body: "{}")
        StubURLProtocol.respond(Self.legacyModels, status: 200, body: """
        {"models":{
          "gemini-3-pro":{"displayName":"Gemini 3 Pro","quotaInfo":{"remainingFraction":0.4,"resetTime":"2026-10-20T15:00:00Z"}},
          "claude-sonnet":{"displayName":"Claude Sonnet","quotaInfo":{"resetTime":"2026-10-20T15:00:00Z"}},
          "unmetered":{"displayName":"Unmetered","quotaInfo":{}}
        }}
        """)

        let usage = try await provider.fetchUsage(with: makeCredential())

        XCTAssertEqual(usage.extra["modelCount"]?.value as? Int, 2)
        XCTAssertEqual(usage.primary?.label, "Claude Sonnet")
        XCTAssertEqual(usage.primary?.remainingPercent ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(usage.primary?.resetAt, "2026-10-20T15:00:00Z")
    }

    /// 401 必须走令牌刷新，不能被当成「这份部署不可用」吞掉后去读旧接口。
    /// 学校统一开通的账号没有个人套餐：不能显示 Unknown，按邮箱域名识别为教育版。
    func testSchoolAccountWithoutTierIsEducation() async throws {
        for tier in [#"{"allowedTiers":[{"id":"standard-tier","isDefault":true}]}"#, #"{"paidTier":{},"currentTier":{}}"#] {
            let usage = try await usage(email: "student@snu.ac.kr", loadCodeAssist: tier)
            XCTAssertEqual(usage.accountPlan, "Education")
            XCTAssertEqual(UsageNormalizer.normalize(provider: provider, usage: usage).membershipLabel, "Education")
        }
        let paid = try await usage(email: "student@snu.ac.kr", loadCodeAssist: #"{"paidTier":{"id":"g1-pro-tier","name":"Google AI Pro"},"currentTier":{"id":"free-tier"}}"#)
        XCTAssertEqual(paid.accountPlan, "Google AI Pro", "学校邮箱自己订阅的套餐优先")
        let personal = try await usage(email: "someone@gmail.com", loadCodeAssist: "{}")
        XCTAssertNil(personal.accountPlan)
        let summary = UsageNormalizer.normalize(provider: provider, usage: personal)
        XCTAssertNil(summary.membershipLabel, "识别不到套餐时不显示徽标")
        XCTAssertFalse(summary.headline.eyebrow.contains("Unknown"))
    }

    func testEducationEmailDomains() {
        for email in ["a@snu.ac.kr", "a@g.harvard.edu", "a@ox.ac.uk", "A@STUDENT.UNIMELB.EDU.AU", "a@pku.edu.cn"] {
            XCTAssertTrue(EducationEmail.matches(email), email)
        }
        for email in [nil, "", "snu.ac.kr", "a@gmail.com", "a@ac.kr", "a@edu.example.com", "a@acme.co.kr", "a@education.com"] {
            XCTAssertFalse(EducationEmail.matches(email), email ?? "nil")
        }
    }

    func testUnauthorizedSummaryIsNotSwallowedByFallback() async throws {
        StubURLProtocol.respond(Self.dailySummary, status: 401, body: "{}")
        StubURLProtocol.respond(Self.legacyModels, status: 200, body: #"{"models":{}}"#)

        do {
            _ = try await provider.fetchUsage(with: makeCredential())
            XCTFail("Expected unauthorized")
        } catch let error as ProviderError {
            XCTAssertEqual(error.code, "unauthorized")
        }
        XCTAssertFalse(StubURLProtocol.requestedURLs.contains(Self.legacyModels))
    }

    // MARK: - Fixtures

    private static let loadCodeAssist = "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist"
    private static let dailySummary = "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary"
    private static let prodSummary = "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary"
    private static let legacyModels = "https://cloudcode-pa.googleapis.com/v1internal:fetchAvailableModels"

    private static let fullSummary = """
    {"groups":[
      {"displayName":"Gemini Models","buckets":[
        {"bucketId":"gemini-weekly","displayName":"Weekly Limit Remaining","window":"weekly","remainingFraction":0.2725,"resetTime":"2026-10-25T00:00:00Z"},
        {"bucketId":"gemini-5h","displayName":"Five Hour Limit Remaining","window":"5h","remainingFraction":0.9302,"resetTime":"2026-10-20T15:00:00Z"}
      ]},
      {"displayName":"Claude and GPT models","buckets":[
        {"bucketId":"3p-weekly","displayName":"Weekly Limit Remaining","window":"weekly","remainingFraction":0.8127,"resetTime":"2026-10-25T00:00:00Z"},
        {"bucketId":"3p-5h","displayName":"Five Hour Limit Remaining","window":"5h","remainingFraction":1.0,"resetTime":"2026-10-20T15:00:00Z"}
      ]}
    ]}
    """

    private static func json(_ text: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }

    private func usage(email: String, loadCodeAssist: String) async throws -> ProviderUsage {
        let credential = try makeCredential(email: email)
        StubURLProtocol.respond(Self.loadCodeAssist, status: 200, body: loadCodeAssist)
        StubURLProtocol.respond(Self.dailySummary, status: 200, body: Self.fullSummary)
        return try await provider.fetchUsage(with: credential)
    }

    private func makeCredential(email: String = "user@example.com") throws -> AccountCredential {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }

        let authFile = directory.appendingPathComponent("antigravity-\(email).json")
        try Data(#"{"access_token":"test-token","email":"\#(email)"}"#.utf8).write(to: authFile)
        StubURLProtocol.respond(Self.loadCodeAssist, status: 200, body: #"{"currentTier":{"id":"pro","name":"Pro"},"cloudaicompanionProject":"proj-123"}"#)
        return AccountCredential(providerId: "antigravity", authMethod: .authFile, credential: authFile.path)
    }
}
