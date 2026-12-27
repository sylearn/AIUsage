import Foundation
import Security
import XCTest
@testable import QuotaBackend

/// 用真实的 /usr/bin/security 和临时钥匙串文件；HOME 指向临时目录，不碰登录钥匙串。
final class SealedStoreTests: XCTestCase {
    private var root: URL!
    private var tool: SystemKeychainTool!
    private var vault: URL { root.appendingPathComponent("Vault") }

    /// 假的旧钥匙串条目，记录读、删次数。
    private final class OldItem: @unchecked Sendable {
        var value: Data?
        var denial: OSStatus?
        private(set) var reads = 0, deletes = 0
        init(_ value: Data?) { self.value = value }

        var item: LegacyKeychainItem {
            LegacyKeychainItem(
                read: { [self] in
                    reads += 1
                    if let denial { throw SealedStoreError.keychain(denial) }
                    return value
                },
                exists: { [self] in value != nil },
                delete: { [self] in deletes += 1; value = nil }
            )
        }
    }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("sealed-\(UUID().uuidString)")
        let keychains = root.appendingPathComponent("Library/Keychains")
        try FileManager.default.createDirectory(at: keychains, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("Library/Preferences"), withIntermediateDirectories: true)
        let path = keychains.appendingPathComponent("test.keychain-db").path
        try security("create-keychain", "-p", "test", path)
        try security("unlock-keychain", "-p", "test", path)
        tool = SystemKeychainTool(keychainPath: path, home: root.path)
    }

    override func tearDownWithError() throws {
        try? security("delete-keychain", tool.keychainPath ?? "")
        try? FileManager.default.removeItem(at: root)
    }

    private func security(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(["HOME": root.path]) { $1 }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
    }

    /// 每次都是全新实例，相当于重启一次 App。
    private func launch() -> SealedStore {
        SealedStore(directory: vault, keyService: "test.vaultKey", tool: tool)
    }

    private func permissions(_ url: URL) -> Int? {
        try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    func testRoundTripAcrossLaunchesIsEncryptedAndPrivate() throws {
        let secret = Data(String(repeating: "refresh-token-", count: 20_000).utf8)
        XCTAssertNil(try launch().load("accounts"))
        try launch().save(secret, name: "accounts")
        XCTAssertEqual(try launch().load("accounts"), secret)

        let file = vault.appendingPathComponent("accounts.sealed")
        XCTAssertNil(try Data(contentsOf: file).range(of: Data("refresh-token".utf8)))
        XCTAssertEqual(permissions(file), 0o600)
        XCTAssertEqual(permissions(vault), 0o700)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: vault.path), ["accounts.sealed"])
    }

    func testOldKeychainItemMovesOnceAndIsRemovedOnlyAfterTheNextLaunchReadsTheFile() throws {
        let old = OldItem(Data("old".utf8))
        let first = launch()
        XCTAssertEqual(try first.load("accounts", legacy: old.item), Data("old".utf8))
        XCTAssertEqual(try first.load("accounts", legacy: old.item), Data("old".utf8))
        XCTAssertEqual(old.reads, 1, "搬迁只能弹一次授权")
        XCTAssertEqual(old.deletes, 0, "当次不删旧条目")
        try first.save(Data("newer".utf8), name: "accounts", legacy: old.item)

        let second = launch()
        XCTAssertEqual(try second.load("accounts", legacy: old.item), Data("newer".utf8))
        XCTAssertEqual(old.deletes, 1)
        XCTAssertEqual(try launch().load("accounts", legacy: old.item), Data("newer".utf8))
        XCTAssertEqual(old.reads, 1)
        XCTAssertEqual(old.deletes, 1)
    }

    func testDeniedAccessIsAnErrorNotEmptyAndRecovers() throws {
        let old = OldItem(Data("old".utf8))
        old.denial = errSecUserCanceled
        let store = launch()
        XCTAssertThrowsError(try store.load("accounts", legacy: old.item)) {
            XCTAssertEqual(($0 as? SealedStoreError)?.isDenied, true)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.path))
        old.denial = nil
        XCTAssertEqual(try store.load("accounts", legacy: old.item), Data("old".utf8))
    }

    func testFailedMoveKeepsTheOldItemAndStillReturnsItsData() throws {
        let old = OldItem(Data("old".utf8))
        // 不要用不存在的钥匙串来模拟失败：系统会弹框询问。
        let broken = SystemKeychainTool(executable: "/usr/bin/false")
        let store = SealedStore(directory: vault, keyService: "test.vaultKey", tool: broken)
        XCTAssertEqual(try store.load("accounts", legacy: old.item), Data("old".utf8))
        XCTAssertThrowsError(try store.save(Data("new".utf8), name: "accounts", legacy: old.item))
        XCTAssertNotNil(old.value)

        XCTAssertEqual(try launch().load("accounts", legacy: old.item), Data("old".utf8))
        XCTAssertEqual(try launch().load("accounts", legacy: old.item), Data("old".utf8))
        XCTAssertNil(old.value)
    }

    func testRemovingAValueAlsoRemovesTheOldItem() throws {
        let old = OldItem(Data("token".utf8))
        let store = launch()
        XCTAssertNotNil(try store.load("share", legacy: old.item))
        try store.save(nil, name: "share", legacy: old.item)
        XCTAssertNil(try launch().load("share", legacy: old.item), "删掉的令牌不能在重启后回来")
        XCTAssertNoThrow(try launch().save(nil, name: "share", legacy: old.item))
    }

    func testLostMasterKeyStartsOverAndSetsTheOldFileAside() throws {
        try launch().save(Data("before".utf8), name: "accounts")
        let sealed = try Data(contentsOf: vault.appendingPathComponent("accounts.sealed"))
        tool.delete(service: "test.vaultKey", account: "master-key")

        let store = launch()
        XCTAssertNil(try store.load("accounts"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.appendingPathComponent("accounts.sealed").path),
                      "只读时不动原文件")
        try store.save(Data("after".utf8), name: "accounts")
        XCTAssertEqual(try Data(contentsOf: vault.appendingPathComponent("accounts.unreadable")), sealed)
        XCTAssertEqual(try launch().load("accounts"), Data("after".utf8))
    }

    func testFilesCannotBeSwappedBetweenNames() throws {
        try launch().save(Data("a".utf8), name: "accounts")
        try FileManager.default.copyItem(at: vault.appendingPathComponent("accounts.sealed"),
                                         to: vault.appendingPathComponent("share.sealed"))
        XCTAssertNil(try launch().load("share"))
    }

    func testStoresCreatingTheKeyAtTheSameTimeAgreeOnOne() throws {
        let stores = (0..<4).map { _ in launch() }
        DispatchQueue.concurrentPerform(iterations: stores.count) { index in
            try? stores[index].save(Data([UInt8(index)]), name: "item\(index)")
        }
        for index in stores.indices {
            XCTAssertEqual(try launch().load("item\(index)"), Data([UInt8(index)]))
        }
    }

    func testAnythingButTheAppKeepsSecretsInMemoryOnly() throws {
        XCTAssertFalse(SealedStore.shared.isPersistent, "测试、脚本和 QuotaServer 不能碰真实账号库")
        XCTAssertFalse(SealedStore.isApp(nil))
        XCTAssertFalse(SealedStore.isApp("com.aiusage.desktop.other"))
        XCTAssertTrue(SealedStore.isApp("com.aiusage.desktop"))
        XCTAssertTrue(SealedStore.isApp("com.aiusage.desktop.debug"))
    }
}
