import Darwin
import Foundation

/// 正在运行的一个客户端。
public struct ClientProcess: Equatable, Sendable {
    public let client: RestartClient
    public let pid: pid_t
    public let started: Date
    /// 开在终端里。
    public let hasTerminal: Bool
    /// 从父进程往上，用来找它开在哪个应用里。
    public let ancestors: [pid_t]
    /// OpenCode 2 自己会重新读配置，1 不会。
    public var reloads = false

    public init(client: RestartClient, pid: pid_t, started: Date, hasTerminal: Bool, ancestors: [pid_t], reloads: Bool = false) {
        self.client = client; self.pid = pid; self.started = started; self.hasTerminal = hasTerminal; self.ancestors = ancestors; self.reloads = reloads
    }
}

public enum ClientProcesses {
    struct Row { var pid: pid_t, parent: pid_t, user: uid_t, started: Date, hasTerminal: Bool }
    struct Launch { var path: String, arguments: [String], environment: [String: String] }

    /// 当前用户开着的客户端。客户端自己拉起的子进程、AIUsage 运行的命令、用单独配置启动的都不算。
    public static func running(home: String = NSHomeDirectory(), own: pid_t = getpid()) -> [ClientProcess] {
        list(rows(), home: home, own: own, user: getuid(), isReloading: OpenCodeGeneration.shared.reloads) { pid in
            guard let path = path(of: pid), isCandidate(path) else { return nil }
            let (arguments, environment) = launch(of: pid)
            return Launch(path: path, arguments: arguments, environment: environment)
        }
    }

    static func list(_ rows: [Row], home: String, own: pid_t, user: uid_t, isReloading: (String) -> Bool = { _ in false }, launch: (pid_t) -> Launch?) -> [ClientProcess] {
        let parents = Dictionary(rows.map { ($0.pid, $0.parent) }) { first, _ in first }
        func ancestors(of pid: pid_t) -> [pid_t] {
            var chain: [pid_t] = [], next = parents[pid]
            while let pid = next, pid > 1, chain.count < 40, !chain.contains(pid) { chain.append(pid); next = parents[pid] }
            return chain
        }
        var found: [pid_t: (RestartClient, Launch)] = [:]
        for row in rows where row.user == user && row.pid != own {
            if let launch = launch(row.pid), let client = client(of: launch) { found[row.pid] = (client, launch) }
        }
        return rows.compactMap { row in
            guard let (client, launch) = found[row.pid], !hasOwnConfig(client, launch, home: home) else { return nil }
            let chain = ancestors(of: row.pid)
            guard !chain.contains(own), !chain.contains(where: { found[$0]?.0 == client }) else { return nil }
            return ClientProcess(client: client, pid: row.pid, started: row.started, hasTerminal: row.hasTerminal, ancestors: chain,
                                 reloads: client == .opencode && isReloading(launch.path))
        }
    }

    // MARK: 认人

    /// npm 装的 Claude Code 和 OpenCode，在 Mac 上的程序名也带 .exe。
    private static func name(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        return name.hasSuffix(".exe") ? String(name.dropLast(4)) : name
    }
    private static func isRuntime(_ name: String) -> Bool { name == "node" || name == "bun" || name.lowercased().hasPrefix("python") }

    /// 先看程序名，省得去读每个进程的参数。
    private static func isCandidate(_ path: String) -> Bool {
        let name = name(path)
        return ["claude", "opencode", ".opencode", "opencode-cli", "hermes"].contains(name) || name.hasPrefix("codex") || isRuntime(name) || path.contains("/claude/versions/")
    }

    static func client(of launch: Launch) -> RestartClient? {
        let name = name(launch.path), arguments = launch.arguments
        if name == "codex" || name.hasPrefix("codex-") && name.contains("apple-darwin") { return .codex }
        if name == "claude" || launch.path.contains("/claude/versions/") { return .claude }
        if ["opencode", ".opencode", "opencode-cli"].contains(name) { return .opencode }
        // 网关和桌面版的后台每轮都重新读配置。
        if name == "hermes" || name.lowercased().hasPrefix("python") {
            let isHermes = name == "hermes" || arguments.dropFirst().prefix(6).contains { Self.name($0) == "hermes" || $0.hasPrefix("hermes_cli") }
            return isHermes && !arguments.contains { ["gateway", "serve", "dashboard", "acp"].contains($0) } ? .hermes : nil
        }
        guard isRuntime(name) else { return nil }
        // 有的会把进程标题改成自己的名字，第一个参数就成了 pi、claude。
        let title = arguments.first.map(Self.name), script = arguments.dropFirst().first { !$0.hasPrefix("-") } ?? ""
        if title == "pi" || script.contains("pi-coding-agent") || Self.name(script) == "pi" { return .pi }
        if title == "claude" || script.contains("claude-code") || Self.name(script) == "claude" { return .claude }
        if title == "gemini" || script.contains("gemini-cli") || Self.name(script) == "gemini" { return .gemini }
        if title == "dsh" || script.contains("@deepseek-ai/dsh") || Self.name(script) == "dsh" { return .harness }
        if title?.hasPrefix("openclaw") == true || script.contains("/openclaw/") || Self.name(script) == "openclaw" { return .openclaw }
        return nil
    }

    /// 用单独的配置启动，改默认配置影响不到它。「复制启动命令」给出的就是这种。
    private static func hasOwnConfig(_ client: RestartClient, _ launch: Launch, home: String) -> Bool {
        func isElsewhere(_ variable: String, _ usual: String) -> Bool {
            guard let value = launch.environment[variable], !value.isEmpty else { return false }
            return URL(fileURLWithPath: value).standardizedFileURL.path != URL(fileURLWithPath: usual).standardizedFileURL.path
        }
        if isElsewhere("HOME", home) { return true }
        switch client {
        case .codex: return isElsewhere("CODEX_HOME", home + "/.codex")
        case .claude: return isElsewhere("CLAUDE_CONFIG_DIR", home + "/.claude") || launch.arguments.contains { $0 == "--settings" || $0.hasPrefix("--settings=") }
        case .opencode: return !(launch.environment["OPENCODE_CONFIG"] ?? "").isEmpty || !(launch.environment["OPENCODE_CONFIG_CONTENT"] ?? "").isEmpty
        case .pi: return isElsewhere("PI_CODING_AGENT_DIR", home + "/.pi/agent")
        case .hermes: return isElsewhere("HERMES_HOME", home + "/.hermes")
        case .harness: return isElsewhere("DSH_HOME", home + "/.dsh")
        case .openclaw: return isElsewhere("OPENCLAW_STATE_DIR", home + "/.openclaw")
        case .gemini: return false
        }
    }

    // MARK: 系统

    private static func rows() -> [Row] {
        var query: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0], size = 0
        guard sysctl(&query, 4, nil, &size, nil, 0) == 0 else { return [] }
        // 两次调用之间可能又多了几个进程，留点余量。
        var list = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 32)
        size = list.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&query, 4, &list, &size, nil, 0) == 0 else { return [] }
        return list.prefix(size / MemoryLayout<kinfo_proc>.stride).map { info in
            let start = info.kp_proc.p_un.__p_starttime
            return Row(pid: info.kp_proc.p_pid, parent: info.kp_eproc.e_ppid, user: info.kp_eproc.e_ucred.cr_uid,
                       started: Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000),
                       hasTerminal: info.kp_eproc.e_tdev != -1)
        }
    }

    private static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }

    /// 参数和环境变量。只在内存里比对，不保存也不记日志。
    private static func launch(of pid: pid_t) -> ([String], [String: String]) {
        var query: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&query, 3, nil, &size, nil, 0) == 0, size > 4 else { return ([], [:]) }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&query, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return ([], [:]) }
        let count = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        // 依次是：参数个数、程序路径、补齐用的零、各个参数、各个环境变量。
        var index = 4
        func next() -> String {
            let end = buffer[index..<size].firstIndex(of: 0) ?? size
            defer { index = min(end + 1, size) }
            return String(decoding: buffer[index..<end], as: UTF8.self)
        }
        _ = next()
        while index < size, buffer[index] == 0 { index += 1 }
        var arguments: [String] = [], environment: [String: String] = [:]
        while arguments.count < count, index < size { arguments.append(next()) }
        while index < size, buffer[index] != 0 {
            let pair = next().split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if pair.count == 2 { environment[String(pair[0])] = String(pair[1]) }
        }
        return (arguments, environment)
    }
}

/// 正在运行的 OpenCode 是不是 2.x。问程序自己的版本号，同一个文件只问一次。
private final class OpenCodeGeneration: @unchecked Sendable {
    static let shared = OpenCodeGeneration()
    private let lock = NSLock()
    private var known: [String: (file: FileFingerprint, reloads: Bool)] = [:]

    func reloads(_ path: String) -> Bool {
        guard let file = FileFingerprint(path: path) else { return false }
        if let known = lock.withLock({ known[path] }), known.file == file { return known.reloads }
        let reloads = runOpenCodeVersion(executable: path, arguments: ["--version"], deadline: .now() + 2).map(isV2) ?? false
        lock.withLock { known[path] = (file, reloads) }
        return reloads
    }
}
