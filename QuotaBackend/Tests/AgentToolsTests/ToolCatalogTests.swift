import XCTest
import CryptoKit
@testable import AgentTools

final class ToolCatalogTests: XCTestCase {
    private let commit = String(repeating: "a", count: 40)
    private let marker = Data("---\nname: example\ndescription: test\n---\nRead the supporting file.".utf8)
    private func node(_ path: String, _ data: Data, mode: String = "100644") -> [String: Any] {
        var bytes = Data("blob \(data.count)\0".utf8); bytes.append(data)
        return ["path": path, "mode": mode, "type": "blob", "size": data.count,
                "sha": Insecure.SHA1.hash(data: bytes).map { String(format: "%02x", $0) }.joined()]
    }

    func testGitHubUsesPinnedRevisionAndKeepsSupportingFiles() async throws {
        let script = Data("fixture executable".utf8)
        let tree = try JSONSerialization.data(withJSONObject: ["truncated": false, "tree": [
            node("skills/example/SKILL.md", marker), node("skills/example/scripts/test", script, mode: "100755"), node("other/private", Data())]])
        let result = try await ToolCatalog.download(repo: "publisher/catalog", skill: "example") { [commit, marker] url, _ in
            switch url.path {
            case "/repos/publisher/catalog/commits/HEAD": return Data("{\"sha\":\"\(commit)\"}".utf8)
            case "/repos/publisher/catalog/git/trees/\(commit)": return tree
            case "/publisher/catalog/\(commit)/skills/example/SKILL.md": return marker
            case "/publisher/catalog/\(commit)/skills/example/scripts/test": return script
            default: XCTFail("Unexpected URL \(url)"); throw LibraryIssue.invalid
            }
        }
        XCTAssertEqual(result.files.map(\.path), ["SKILL.md", "scripts/test"])
        XCTAssertTrue(result.files[1].executable)
        XCTAssertEqual(result.revision, "publisher/catalog@\(commit)")
    }

    func testRegistryOnlyOffersPinnedStandaloneNpmPackages() async throws {
        let package: [String: Any] = ["registryType": "npm", "identifier": "@example/tool", "version": "1.0.3",
                                       "transport": ["type": "stdio"]]
        let variants: [[String: Any]] = [[:], ["version": "latest"], ["identifier": "file:/tmp/demo"],
            ["packageArguments": [["value": "--requires-setup"]]], ["registryBaseUrl": "https://other.example"],
            ["environmentVariables": [["isRequired": true]]]]
        let rows = variants.enumerated().map { n, fields in
            ["server": ["name": "demo/tool-\(n)", "packages": [package.merging(fields) { _, new in new }]]]
        }
        let data = try JSONSerialization.data(withJSONObject: ["servers": rows])
        let tools = try await ToolCatalog.search("package", kind: .mcp) { _, _ in data }
        XCTAssertEqual(tools.first?.payload, .stdio("npx", ["--yes", "--registry=https://registry.npmjs.org", "@example/tool@1.0.3"]))
        XCTAssertEqual(tools.dropFirst().map(\.payload), Array(repeating: .unavailable("manual"), count: 5))
    }

    func testRejectsAmbiguousTruncatedUnsafeAndChangedPackages() async throws {
        let good = node("skills/example/SKILL.md", marker)
        for pair: (Bool, [[String: Any]]) in [
            (true, [good]), (false, [good, node("else/example/SKILL.md", marker)]),
            (false, [good, node("skills/example/../outside", Data())]), (false, [good, node("skills/example/link", Data(), mode: "120000")]),
            (false, [good]) // 返回的内容与 Git 对象指纹不符。
        ] {
            let tree = try JSONSerialization.data(withJSONObject: ["truncated": pair.0, "tree": pair.1])
            do {
                _ = try await ToolCatalog.download(repo: "publisher/catalog", skill: "example") { [commit] url, _ in
                    if url.path.hasSuffix("/HEAD") { return Data("{\"sha\":\"\(commit)\"}".utf8) }
                    if url.host == "api.github.com" { return tree }
                    return Data("changed after preview".utf8)
                }
                XCTFail("Should not accept invalid package")
            } catch {}
        }
    }
}

