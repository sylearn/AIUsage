import CryptoKit
import Foundation
import Security
import os

// MARK: - Sealed Store
// 账号凭据、共享令牌和 CPA 自定义密钥的唯一落盘处：每份数据一个 AES-GCM 加密文件，
// 主密钥只有一把，由系统自带的 /usr/bin/security 存进登录钥匙串。
//
// 为什么不直接用 SecItem*：没有 Apple Team ID 的 App，钥匙串按「这一版的 cdhash」记授权
// （条目的 partition list），签名证书不变也没用——每次更新、每个条目都要再输一次登录密码。
// 由系统工具创建的条目归它所有，不随 AIUsage 的版本变化，读取时不再弹框。
// 代价：同一用户下的其他程序也能经同一工具读到主密钥，与 gh 等命令行工具的做法相同。

private let sealedLog = Logger(subsystem: "com.aiusage.desktop", category: "SealedStore")

public enum SealedStoreError: LocalizedError, Equatable {
    /// 钥匙串拒绝、被取消或锁定。不能当成「没有数据」。
    case keychain(OSStatus)
    case file(String)

    public var errorDescription: String? {
        switch self {
        case .keychain(let status):
            let detail = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            return "Keychain: \(detail)"
        case .file(let detail):
            return "Encrypted store: \(detail)"
        }
    }

    /// 用户拒绝或钥匙串锁定：稍后可能恢复，短时间内不应反复弹框。
    var isDenied: Bool {
        guard case .keychain(let status) = self else { return false }
        return [errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed].contains(status)
    }
}

/// 0.21.0 之前由 App 自己创建的钥匙串条目。读取它可能弹最后一次授权框。
public struct LegacyKeychainItem: Sendable {
    var read: @Sendable () throws -> Data?
    var exists: @Sendable () -> Bool
    var delete: @Sendable () -> Void

    init(
        read: @escaping @Sendable () throws -> Data?,
        exists: @escaping @Sendable () -> Bool,
        delete: @escaping @Sendable () -> Void
    ) {
        self.read = read
        self.exists = exists
        self.delete = delete
    }

    public init(service: String, account: String) {
        let query: @Sendable (CFString) -> [String: Any] = { wanted in
            [kSecClass as String: kSecClassGenericPassword,
             kSecAttrService as String: service,
             kSecAttrAccount as String: account,
             wanted as String: true,
             kSecMatchLimit as String: kSecMatchLimitOne]
        }
        self.init(
            read: {
                var result: CFTypeRef?
                let status = SecItemCopyMatching(query(kSecReturnData) as CFDictionary, &result)
                if status == errSecItemNotFound { return nil }
                guard status == errSecSuccess, let data = result as? Data else {
                    throw SealedStoreError.keychain(status == errSecSuccess ? errSecDecode : status)
                }
                return data
            },
            // 只取属性不会弹框。
            exists: {
                SecItemCopyMatching(query(kSecReturnAttributes) as CFDictionary, nil) == errSecSuccess
            },
            // 新版本自己删旧版本的条目可能被拒（errSecInvalidOwnerEdit），系统工具可以，也不弹框。
            delete: { SystemKeychainTool().delete(service: service, account: account) }
        )
    }
}

public final class SealedStore: @unchecked Sendable {
    /// 正式版与 Debug 各用一套文件和主密钥。QuotaServer、测试和脚本不是 App 本体，只用内存：
    /// 它们的接口可能不鉴权，静默读到账号库等于把账号开放给本机所有程序。
    public static let shared: SealedStore = {
        guard let bundleID = Bundle.main.bundleIdentifier, isApp(bundleID),
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return SealedStore() }
        let folder = bundleID == ManagedAuthImportBoundary.productionBundleIdentifier
            ? "AIUsage/Vault" : "AIUsage/Vault-\(bundleID)"
        return SealedStore(
            directory: support.appendingPathComponent(folder, isDirectory: true),
            keyService: "\(bundleID).vaultKey"
        )
    }()

    static func isApp(_ bundleID: String?) -> Bool {
        let production = ManagedAuthImportBoundary.productionBundleIdentifier
        return bundleID == production || bundleID == production + ".debug"
    }

    var isPersistent: Bool { directory != nil }

    private static let keyAccount = "master-key"
    private static let header = Data("AIUV1".utf8)

    private let directory: URL?
    private let keyService: String
    private let tool: SystemKeychainTool
    private let lock = NSLock()
    private var memory: [String: Data] = [:]
    private var cachedKey: SymmetricKey?
    /// 本进程内确认能用当前主密钥打开的文件，覆盖前不必再验。
    private var openable: Set<String> = []
    /// 旧条目已处理（刚搬完，或已清理）的名字。
    private var settledLegacy: Set<String> = []

    init(directory: URL, keyService: String, tool: SystemKeychainTool = SystemKeychainTool()) {
        self.directory = directory
        self.keyService = keyService
        self.tool = tool
    }

    /// 只在内存里，进程结束即消失。
    init() {
        directory = nil
        keyService = ""
        tool = SystemKeychainTool()
    }

    // MARK: - Public API

    /// 返回 nil 表示确实没有数据；读不到（拒绝授权、钥匙串锁定、磁盘错误）一律抛错。
    public func load(_ name: String, legacy: LegacyKeychainItem? = nil) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard let directory else { return memory[name] }

        let url = fileURL(name, in: directory)
        if let sealed = try readFile(url) {
            if let key = try masterKey(), let data = open(sealed, name: name, key: key) {
                openable.insert(name)
                // 旧条目留到「下一次启动也能读到新文件」才删，搬迁当次不删。
                if settledLegacy.insert(name).inserted, let legacy, legacy.exists() {
                    legacy.delete()
                    sealedLog.notice("Removed the old keychain item for \(name, privacy: .public)")
                }
                return data
            }
            // 主密钥丢失或文件来自另一台 Mac：打不开就按没有数据处理。原文件在下次写入时另存，不会被覆盖。
            sealedLog.error("Cannot open \(name, privacy: .public); it will be set aside on the next write")
        }

        guard let legacy, let data = try legacy.read() else { return nil }
        settledLegacy.insert(name)
        do {
            try write(data, name: name, to: directory)
            // 重新向系统要一次主密钥再解密，确认下次启动真能读到。
            cachedKey = nil
            guard let key = try masterKey(), let sealed = try readFile(url),
                  open(sealed, name: name, key: key) == data else {
                throw SealedStoreError.file("verification failed")
            }
            sealedLog.notice("Moved \(name, privacy: .public) out of the keychain")
        } catch {
            // 旧条目还在，下次启动重来；这次先用读到的数据。
            sealedLog.error("Could not move \(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        return data
    }

    /// 传 nil 删除。旧条目一并删除，否则下次启动会被重新搬回来。
    public func save(_ data: Data?, name: String, legacy: LegacyKeychainItem? = nil) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let directory else { memory[name] = data; return }

        if let data { return try write(data, name: name, to: directory) }
        if unlink(fileURL(name, in: directory).path) != 0, errno != ENOENT {
            throw SealedStoreError.file(String(cString: strerror(errno)))
        }
        if let legacy, legacy.exists() { legacy.delete() }
        settledLegacy.insert(name)
    }

    // MARK: - Files

    private func fileURL(_ name: String, in directory: URL) -> URL {
        directory.appendingPathComponent("\(name).sealed")
    }

    private func readFile(_ url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            throw SealedStoreError.file(error.localizedDescription)
        }
    }

    private func write(_ data: Data, name: String, to directory: URL) throws {
        let key = try masterKey() ?? createMasterKey()
        let url = fileURL(name, in: directory)
        do {
            let box = try AES.GCM.seal(data, using: key, authenticating: Data(name.utf8))
            guard let combined = box.combined else { throw SealedStoreError.file("encryption failed") }

            let fm = FileManager.default
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)

            if !openable.contains(name), let existing = try readFile(url), open(existing, name: name, key: key) == nil {
                let aside = directory.appendingPathComponent("\(name).unreadable")
                guard rename(url.path, aside.path) == 0 else {
                    throw SealedStoreError.file(String(cString: strerror(errno)))
                }
            }
            try replaceFile(url, with: Self.header + combined)
            openable.insert(name)
        } catch let error as SealedStoreError {
            throw error
        } catch {
            throw SealedStoreError.file(error.localizedDescription)
        }
    }

    /// 同目录临时文件写完并落盘后再改名，断电也只会留下旧文件或新文件。
    private func replaceFile(_ url: URL, with data: Data) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw SealedStoreError.file(String(cString: strerror(errno))) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            guard rename(temporary.path, url.path) == 0 else {
                throw SealedStoreError.file(String(cString: strerror(errno)))
            }
        } catch {
            unlink(temporary.path)
            throw error
        }
    }

    private func open(_ sealed: Data, name: String, key: SymmetricKey) -> Data? {
        guard sealed.starts(with: Self.header),
              let box = try? AES.GCM.SealedBox(combined: sealed.dropFirst(Self.header.count)) else { return nil }
        return try? AES.GCM.open(box, using: key, authenticating: Data(name.utf8))
    }

    // MARK: - Master key

    private func masterKey() throws -> SymmetricKey? {
        if let cachedKey { return cachedKey }
        guard let text = try tool.read(service: keyService, account: Self.keyAccount) else { return nil }
        guard let data = Data(hexKey: text) else { throw SealedStoreError.keychain(errSecDecode) }
        let key = SymmetricKey(data: data)
        cachedKey = key
        return key
    }

    private func createMasterKey() throws -> SymmetricKey {
        let fresh = SymmetricKey(size: .bits256).withUnsafeBytes { bytes in
            bytes.map { String(format: "%02x", $0) }.joined()
        }
        // 另一个实例可能刚创建过：add 不覆盖已有值，一律以读回来的为准。
        try tool.add(service: keyService, account: Self.keyAccount, value: fresh)
        guard let key = try masterKey() else { throw SealedStoreError.keychain(errSecItemNotFound) }
        return key
    }
}

private extension Data {
    init?(hexKey text: String) {
        let digits = Array(text.utf8)
        guard digits.count == 64 else { return nil }
        var bytes: [UInt8] = []
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let byte = UInt8(String(decoding: digits[index..<index + 2], as: UTF8.self), radix: 16) else { return nil }
            bytes.append(byte)
        }
        self.init(bytes)
    }
}

// MARK: - System keychain tool

struct SystemKeychainTool: Sendable {
    var executable = "/usr/bin/security"
    /// 仅测试用：指定钥匙串文件和 HOME，避免碰登录钥匙串。
    var keychainPath: String?
    var home: String?

    private static let itemNotFound: Int32 = 44
    private static let duplicateItem: Int32 = 45

    func read(service: String, account: String) throws -> String? {
        let result = try run(["find-generic-password", "-s", service, "-a", account, "-w"] + keychainArgument)
        if result.status == Self.itemNotFound { return nil }
        guard result.status == 0 else { throw Self.error(result.status) }
        return String(decoding: result.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 值经标准输入传入，不出现在进程参数里。已存在时保留原值。
    func add(service: String, account: String, value: String) throws {
        var line = ["add-generic-password", "-s", service, "-a", account, "-w", value]
        if let keychainPath { line.append("\"\(keychainPath)\"") }
        let result = try run(["-i"], input: Data((line.joined(separator: " ") + "\n").utf8))
        guard result.status == 0 || result.status == Self.duplicateItem else { throw Self.error(result.status) }
    }

    func delete(service: String, account: String) {
        _ = try? run(["delete-generic-password", "-s", service, "-a", account] + keychainArgument)
    }

    private var keychainArgument: [String] { keychainPath.map { [$0] } ?? [] }

    /// `security` 的退出码是 OSStatus 的低 8 位。
    private static func error(_ exit: Int32) -> SealedStoreError {
        let known = [errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed, errSecNoDefaultKeychain]
        return .keychain(known.first { $0 & 0xFF == exit } ?? errSecInternalComponent)
    }

    private func run(_ arguments: [String], input: Data? = nil) throws -> (status: Int32, output: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let home {
            process.environment = ProcessInfo.processInfo.environment.merging(["HOME": home]) { $1 }
        }
        let output = Pipe(), stdin = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin
        // 不用 waitUntilExit：它在主线程上会转 RunLoop，持锁时可能重入。
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
            if let input {
                try stdin.fileHandleForWriting.write(contentsOf: input)
                try stdin.fileHandleForWriting.close()
            }
        } catch {
            throw SealedStoreError.file("security: \(error.localizedDescription)")
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        finished.wait()
        return (process.terminationStatus, data)
    }
}
