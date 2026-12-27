import XCTest
@testable import QuotaBackend

final class ProviderRegistryTests: XCTestCase {
    func testRegistryContainsExpectedProvidersInStableOrder() {
        let ids = ProviderRegistry.allProviders().map(\.id)

        XCTAssertEqual(
            ids,
            [
                "antigravity-cost",
                "antigravity",
                "claude",
                "claude-subscription",
                "codex-cost",
                "codex",
                "copilot",
                "cursor",
                "droid",
                "gemini",
                "harness-cost",
                "hermes-cost",
                "kimi",
                "kiro",
                "minimax",
                "openclaw-cost",
                "opencode",
                "pi-cost",
                "warp"
            ]
        )
    }

    func testLookupReturnsRequestedProviderOnly() {
        let provider = ProviderRegistry.provider(for: "gemini")

        XCTAssertNotNil(provider)
        XCTAssertEqual(provider?.id, "gemini")
        XCTAssertEqual(ProviderRegistry.providers(for: ["gemini"]).map(\.id), ["gemini"])
    }
}
