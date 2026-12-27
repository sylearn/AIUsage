import Foundation
import Security
import XCTest
@testable import QuotaServerCore

/// 本地 HTTPS 身份只留在内存：能完成真实握手，且登录钥匙串里不多出任何东西。
final class LocalHTTPSTests: XCTestCase {
    private var folder: URL!
    private var subject = ""

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("https-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        subject = "AIUsage Test \(UUID().uuidString)"
        // 与 TLSCertificateManager 相同的文件名和步骤。
        try openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "ca-key.pem", "-out", "ca-cert.pem",
                    "-days", "2", "-subj", "/CN=\(subject) CA")
        try openssl("req", "-newkey", "rsa:2048", "-nodes", "-keyout", "server-key.pem", "-out", "server.csr",
                    "-subj", "/CN=\(subject)")
        try "subjectAltName = DNS:localhost,IP:127.0.0.1\nbasicConstraints = CA:FALSE\nextendedKeyUsage = serverAuth\n"
            .write(to: folder.appendingPathComponent("ext.cnf"), atomically: true, encoding: .utf8)
        try openssl("x509", "-req", "-in", "server.csr", "-CA", "ca-cert.pem", "-CAkey", "ca-key.pem", "-CAcreateserial",
                    "-out", "server-cert.pem", "-days", "2", "-extfile", "ext.cnf")
        try openssl("pkcs12", "-export", "-out", "identity.p12", "-inkey", "server-key.pem", "-in", "server-cert.pem",
                    "-certfile", "ca-cert.pem", "-passout", "pass:aiusage-proxy-tls")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func openssl(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, arguments.joined(separator: " "))
    }

    private var savedInKeychain: Bool {
        let query: [String: Any] = [kSecClass as String: kSecClassCertificate, kSecAttrLabel as String: subject]
        return SecItemCopyMatching(query as CFDictionary, nil) != errSecItemNotFound
    }

    func testServesHTTPSWithoutTouchingTheKeychain() async throws {
        let port = Int.random(in: 41_000..<49_000)
        let server = QuotaHTTPServer(
            host: "127.0.0.1", port: port,
            httpsConfig: HTTPSConfig(port: port + 1, identityPath: folder.appendingPathComponent("identity.p12").path))
        let running = Task { try await server.start() }
        defer { running.cancel() }

        let session = URLSession(configuration: .ephemeral, delegate: TrustOneCA(folder.appendingPathComponent("ca-cert.pem")),
                                 delegateQueue: nil)
        var status = 0
        for _ in 0..<40 where status == 0 {
            try await Task.sleep(for: .milliseconds(100))
            let reply = try? await session.data(from: XCTUnwrap(URL(string: "https://localhost:\(port + 1)/health")))
            status = (reply?.1 as? HTTPURLResponse)?.statusCode ?? 0
        }
        XCTAssertEqual(status, 200)
        XCTAssertFalse(savedInKeychain)
    }

    func testIdentityFromPEMWorksWhereMemoryOnlyImportIsMissing() throws {
        let path = folder.appendingPathComponent("identity.p12").path
        let (identity, chain) = try XCTUnwrap(QuotaHTTPServer.identityFromPEM(besides: path))
        XCTAssertEqual(chain.count, 2)

        // 私钥可用，且与证书配对。
        var key: SecKey?, certificate: SecCertificate?
        XCTAssertEqual(SecIdentityCopyPrivateKey(identity, &key), errSecSuccess)
        XCTAssertEqual(SecIdentityCopyCertificate(identity, &certificate), errSecSuccess)
        let message = Data("hello".utf8) as CFData
        let signature = try XCTUnwrap(SecKeyCreateSignature(XCTUnwrap(key), .rsaSignatureMessagePSSSHA256, message, nil))
        let publicKey = try XCTUnwrap(SecCertificateCopyKey(XCTUnwrap(certificate)))
        XCTAssertTrue(SecKeyVerifySignature(publicKey, .rsaSignatureMessagePSSSHA256, message, signature, nil))
        XCTAssertNotNil(sec_identity_create_with_certificates(identity, chain as CFArray))
        XCTAssertFalse(savedInKeychain)

        try FileManager.default.removeItem(at: folder.appendingPathComponent("server-key.pem"))
        XCTAssertNil(QuotaHTTPServer.identityFromPEM(besides: path))
    }
}

private final class TrustOneCA: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let certificateFile: URL
    init(_ certificateFile: URL) { self.certificateFile = certificateFile }

    func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard let trust = challenge.protectionSpace.serverTrust,
              let pem = try? String(contentsOf: certificateFile, encoding: .utf8),
              let der = Data(base64Encoded: pem.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()),
              let root = SecCertificateCreateWithData(nil, der as CFData) else { return (.cancelAuthenticationChallenge, nil) }
        SecTrustSetAnchorCertificates(trust, [root] as CFArray)
        return SecTrustEvaluateWithError(trust, nil) ? (.useCredential, URLCredential(trust: trust)) : (.cancelAuthenticationChallenge, nil)
    }
}
