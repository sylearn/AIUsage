import Foundation
import XCTest
@testable import AgentTools

final class DeepSeekHarnessTests: XCTestCase {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var vault: URL { home.appendingPathComponent(".credentials.yaml") }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: home.path) { try FileManager.default.removeItem(at: home) }
    }

    func testProfileRoundTripAndIsolation() throws {
        func profile() throws -> HarnessProfile { try HarnessProfile(home: home, name: "web") }
        let file = try profile().patch
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        - id: unrelated
          disabled: true
        - id: llm-pi-ai
          config:
            providers:
              other:
                apiKeyEnv: OTHER_KEY
        """.write(to: file, atomically: true, encoding: .utf8)
        try "version: 1\nrefs:\n  OTHER_KEY: original\n".write(to: vault, atomically: true, encoding: .utf8)
        let start = try profile()
        var node = HarnessNode(name: "Test", api: .responses, baseURL: "https://example.com/v1", models: ["one", "two"])
        try start.save(node, key: "private: example #1", select: "one")
        let saved = try profile()
        XCTAssertEqual(saved.nodes, [node])
        XCTAssertEqual(saved.defaultModel, "one")
        XCTAssertFalse(try String(contentsOf: file).contains("private: example"))
        XCTAssertTrue(try String(contentsOf: vault).contains("private: example"))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: vault.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertThrowsError(try start.save(node, key: "stale", select: "two"))
        try saved.save(node, key: nil, select: "two")
        XCTAssertEqual(try profile().defaultModel, "two")
        XCTAssertTrue(try HarnessProfile(home: home, name: "desktop").nodes.isEmpty)
        node.baseURL = "https://new.example/v1"
        XCTAssertThrowsError(try profile().save(node, key: nil, select: "one"))
        let current = try profile()
        try current.remove(XCTUnwrap(current.nodes.first))
        XCTAssertTrue(try profile().nodes.isEmpty)
        XCTAssertNil(try profile().defaultProvider)
        XCTAssertTrue(try String(contentsOf: file).contains("OTHER_KEY"))
        XCTAssertTrue(try String(contentsOf: file).contains("unrelated"))
        XCTAssertTrue(try String(contentsOf: vault).contains("original"))
        XCTAssertFalse(try String(contentsOf: vault).contains("private: example"))
    }

    func testAnthropicEndpointDropsVersionSuffix() throws {
        XCTAssertEqual(HarnessNode(api: .messages, baseURL: "https://example.com/v1/").endpoint, "https://example.com")
        XCTAssertEqual(HarnessNode(api: .messages, baseURL: "https://example.com/api").endpoint, "https://example.com/api")
        XCTAssertEqual(HarnessNode(api: .chat, baseURL: "https://example.com/v1").endpoint, "https://example.com/v1")
        func profile() throws -> HarnessProfile { try HarnessProfile(home: home, name: "web") }
        let node = HarnessNode(name: "Test", api: .messages, baseURL: "https://example.com/v1", models: ["one"])
        try profile().save(node, key: "secret", select: nil)
        XCTAssertEqual(try profile().nodes.first?.baseURL, "https://example.com")
        // 仅规范化后缀不算更换地址，不应要求重新填写密钥。
        try profile().save(node, key: nil, select: "one")
        XCTAssertEqual(try profile().key(for: node), "secret")
    }

    func testLinkedNodeSharesKeyAcrossProfiles() throws {
        let provider = UUID().uuidString
        let id = try XCTUnwrap(HarnessNode.linkedID(for: provider))
        XCTAssertNil(HarnessNode.linkedID(for: "not-a-uuid"))
        func profile(_ name: String) throws -> HarnessProfile { try HarnessProfile(home: home, name: name) }
        let node = HarnessNode(id: id, name: "Linked", baseURL: "https://example.com/v1", models: ["one", "two"])
        try profile("web").save(node, key: "first", select: "one")
        try profile("desktop").save(node, key: "second", select: nil)
        XCTAssertEqual(HarnessProfile.installedNames(home: home), ["desktop", "web"])
        XCTAssertEqual(try profile("web").key(for: node), "second")
        try profile("web").remove(node)
        XCTAssertEqual(try profile("desktop").key(for: node), "second")
        try profile("desktop").remove(node)
        XCTAssertNil(try profile("desktop").key(for: node))
    }

    func testClearSelectionKeepsNodesAndOriginalComments() throws {
        func profile() throws -> HarnessProfile { try HarnessProfile(home: home, name: "web") }
        let file = try profile().patch
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = "# keep me\n- id: unrelated\n  disabled: true\n"
        try text.write(to: file, atomically: true, encoding: .utf8)
        let node = HarnessNode(name: "Test", baseURL: "https://example.com/v1", models: ["one"])
        try profile().save(node, key: "secret", select: "one")
        try profile().clearSelection()
        XCTAssertNil(try profile().defaultModel)
        XCTAssertEqual(try profile().nodes, [node])
        XCTAssertEqual(try String(contentsOf: file.appendingPathExtension("aiusage-original")), text)
    }

    func testAccountSignInIsDetectedAndSelectable() throws {
        func profile() throws -> HarnessProfile { try HarnessProfile(home: home, name: "web") }
        XCTAssertFalse(try profile().isSignedIn())
        let node = HarnessNode(name: "Test", baseURL: "https://example.com/v1", models: ["one"])
        try profile().save(node, key: "secret", select: "one")
        XCTAssertFalse(try profile().isSignedIn(), "只有 API Key 不算登录")
        XCTAssertFalse(try profile().usesAccount)

        // Harness 登录后写入的记录；设备标识是另一条，单独存在时不算登录。
        let refs = try String(contentsOf: vault, encoding: .utf8)
        let device = refs + """
        records:
          deepseek-account-platform/device:
            kind: grant
            payload:
              id: 11111111-2222-4333-8444-555555555555

        """
        try device.write(to: vault, atomically: true, encoding: .utf8)
        XCTAssertFalse(try profile().isSignedIn())
        XCTAssertNil(try profile().accountBalance())
        let signedIn = device + """
          deepseek-account-platform/default:
            kind: grant
            payload:
              version: 1
              token: "0123456789"
              issuer: https://platform.deepseek.com

        """
        try signedIn.write(to: vault, atomically: true, encoding: .utf8)
        XCTAssertTrue(try profile().isSignedIn())
        XCTAssertEqual(try profile().accountBalance()?.isAccount, true)
        XCTAssertEqual(try profile().accountBalance()?.rootURL.absoluteString, "https://platform.deepseek.com")

        // 开发环境签发的授权不能发往官方平台。
        try signedIn.replacingOccurrences(of: "issuer: https://platform.deepseek.com", with: "issuer: http://127.0.0.1:39500")
            .write(to: vault, atomically: true, encoding: .utf8)
        XCTAssertNil(try profile().accountBalance())
        try signedIn.write(to: vault, atomically: true, encoding: .utf8)

        try profile().selectAccount(model: "deepseek-flash")
        XCTAssertTrue(try profile().usesAccount)
        XCTAssertEqual(try profile().defaultModel, "deepseek-flash")
        XCTAssertEqual(try profile().nodes, [node], "切到账号不影响已有节点")
        XCTAssertEqual(try String(contentsOf: vault, encoding: .utf8), signedIn, "不改动凭据文件")
        XCTAssertThrowsError(try profile().selectAccount(model: ""))

        // 之后再改节点，登录记录必须原样保留。
        try profile().save(node, key: "changed", select: "one")
        XCTAssertTrue(try profile().isSignedIn())
        XCTAssertTrue(try String(contentsOf: vault, encoding: .utf8).contains("\"0123456789\""), "纯数字的令牌仍是字符串")
        XCTAssertFalse(try profile().usesAccount)
        try profile().selectAccount(model: "deepseek-v4-pro")
        try profile().clearSelection()
        XCTAssertNil(try profile().defaultProvider)
    }

    func testRejectsBrokenConfigAndSymlink() throws {
        let node = HarnessNode(name: "Test", baseURL: "http://127.0.0.1:14420/v1", models: ["model"])
        let profile = try HarnessProfile(home: home, name: "web")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try "wrong: format".write(to: vault, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try profile.save(node, key: "x", select: nil))
        XCTAssertFalse(FileManager.default.fileExists(atPath: profile.patch.path))
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("profiles"), withDestinationURL: home)
        XCTAssertThrowsError(try HarnessProfile(home: home, name: "web"))
        XCTAssertThrowsError(try HarnessProfile(home: home, name: "../escaped"))
    }
}
