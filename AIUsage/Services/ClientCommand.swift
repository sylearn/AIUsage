import Foundation

// MARK: - 运行客户端自己的命令
// 有些事只能问客户端：Pi、OpenClaw 登录的账号能用哪些模型，Hermes 几份登录先用哪一份。
// 从访达启动的 App 拿不到终端里的 PATH，先向用户的登录 shell 要一次，之后直接运行，不再经过 shell。

nonisolated enum ClientCommand {
    enum Failure: Error {
        case notFound(String), timedOut(String), failed(String)

        @MainActor var message: String {
            switch self {
            case .notFound(let name): L("Can't find the \(name) command.", "找不到 \(name) 命令。")
            case .timedOut(let name): L("\(name) took too long to answer.", "\(name) 太久没有响应。")
            case .failed(let reason): reason
            }
        }
    }

    private actor SearchPath {
        private var cached: String?

        func value() async -> String {
            if let cached { return cached }
            let home = NSHomeDirectory(), marker = "__aiusage_path__"
            let shell = getpwuid(getuid()).flatMap { $0.pointee.pw_shell.map { String(cString: $0) } } ?? "/bin/zsh"
            let output = try? await ClientCommand.launch(URL(fileURLWithPath: shell), ["-ilc", "printf '%s%s%s' \(marker) \"$PATH\" \(marker)"],
                                                         environment: ["HOME": home, "USER": NSUserName(), "TERM": "dumb", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"], timeout: 8)
            let found = output?.components(separatedBy: marker)
            let path = (found?.count == 3 ? found?[1] : nil) ?? ""
            let usual = [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", home + "/.bun/bin", home + "/.npm-global/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
            let result = (path.split(separator: ":").map(String.init) + usual).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ":")
            // 没问到时下次再问。
            if !path.isEmpty { cached = result }
            return result
        }
    }

    private static let searchPath = SearchPath()

    /// 返回标准输出。第一个参数是命令名；参数原样传给程序，不经过 shell。
    static func run(_ arguments: [String], timeout: TimeInterval = 25) async throws -> String {
        let name = arguments[0], path = await searchPath.value()
        guard let executable = path.split(separator: ":").map({ URL(fileURLWithPath: String($0)).appendingPathComponent(name) })
            .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else { throw Failure.notFound(name) }
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = path
        environment["TERM"] = "dumb"
        environment["NO_COLOR"] = "1"
        return try await launch(executable, Array(arguments.dropFirst()), environment: environment, timeout: timeout)
    }

    fileprivate static func launch(_ executable: URL, _ arguments: [String], environment: [String: String], timeout: TimeInterval) async throws -> String {
        try await Task.detached(priority: .userInitiated) { try wait(for: executable, arguments, environment: environment, timeout: timeout) }.value
    }

    /// 会一直占着线程等程序结束，只在后台任务里调用。
    private static func wait(for executable: URL, _ arguments: [String], environment: [String: String], timeout: TimeInterval) throws -> String {
        let process = Process(), output = Pipe(), errors = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        do { try process.run() } catch { throw Failure.failed(error.localizedDescription) }

        // 两个管道各由一个线程读，免得其中一个写满后互相等待。
        let collected = Collected(), readers = DispatchGroup()
        for (pipe, isError) in [(output, false), (errors, true)] {
            readers.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                collected.set(pipe.fileHandleForReading.readDataToEndOfFile(), isError: isError)
                readers.leave()
            }
        }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { usleep(20_000) }
        if process.isRunning {
            process.terminate()
            usleep(300_000)
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            throw Failure.timedOut(executable.lastPathComponent)
        }
        // 它可能留下仍占着管道的后台进程，不无限等。
        _ = readers.wait(timeout: .now() + 2)
        let (text, failure) = collected.text
        guard process.terminationStatus == 0 else {
            let reason = (failure.isEmpty ? text : failure).split(separator: "\n").suffix(3).joined(separator: "\n")
            throw Failure.failed(reason.isEmpty ? "exit \(process.terminationStatus)" : String(reason.prefix(400)))
        }
        return text
    }

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var output = Data(), errors = Data()
        func set(_ data: Data, isError: Bool) { lock.withLock { if isError { errors = data } else { output = data } } }
        var text: (String, String) { lock.withLock { (String(decoding: output, as: UTF8.self), String(decoding: errors, as: UTF8.self)) } }
    }
}
