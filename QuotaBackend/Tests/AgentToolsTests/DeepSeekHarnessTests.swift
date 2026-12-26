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
