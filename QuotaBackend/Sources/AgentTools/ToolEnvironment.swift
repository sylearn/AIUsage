import Foundation

/// 从访达或登录项启动的 App 拿不到 shell 里 export 的变量（launchd 只给最小环境），
/// 而 CLI 是在终端里按这些变量找配置的。这里只读一次登录 shell 的环境，取与配置位置相关的几项。
enum LoginShellEnvironment {
    /// 用户的登录 shell（`chsh` 设置的那个），不可执行时返回 nil。
    static var userShell: URL? {
        guard let entry = getpwuid(getuid()), let raw = entry.pointee.pw_shell else { return nil }
        let path = String(cString: raw)
        return FileManager.default.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
    }

    /// 以登录 + 交互方式启动 shell（多数人在 .zshrc 里 export），标准输入接 /dev/null，超时即放弃。
    /// 输出前缀可能混有提示符插件的内容，因此以标记定位，`env -0` 以 NUL 分隔避免值里的换行。
    static func read(_ keys: Set<String>, shell: URL, timeout: TimeInterval = 4) -> [String: String] {
        let marker = "__AIUSAGE_ENV_BEGIN__"
        let process = Process()
        process.executableURL = shell
        process.arguments = ["-l", "-i", "-c", "printf '\(marker)'; /usr/bin/env -0"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let collected = Collected()
        let finished = DispatchSemaphore(value: 0)
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; finished.signal() } else { collected.append(chunk) }
        }
        do { try process.run() } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return [:]
        }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            pipe.fileHandleForReading.readabilityHandler = nil
            if process.isRunning { process.terminate() }
            return [:]
        }
        guard let text = String(data: collected.data, encoding: .utf8),
              let start = text.range(of: marker, options: .backwards) else { return [:] }
        var result: [String: String] = [:]
        for pair in text[start.upperBound...].split(separator: "\0") {
            guard let equals = pair.firstIndex(of: "=") else { continue }
            let key = String(pair[..<equals])
            if keys.contains(key) { result[key] = String(pair[pair.index(after: equals)...]) }
        }
        return result
    }

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data()
        func append(_ chunk: Data) { lock.lock(); buffer.append(chunk); lock.unlock() }
        var data: Data { lock.lock(); defer { lock.unlock() }; return buffer }
    }
}
