import AppKit
import Combine
import QuotaBackend

// MARK: - 改完配置，告诉用户还差哪一步
// 哪些改动要重启、谁还在用旧配置，由 ClientConfigHistory 与 ClientProcesses 判断；这里负责提醒和重启。
// 要重启的一直提醒到重启为止；不用重启的也说一声（马上生效、开新对话、下次打开），过一会儿自己消失。
// 只重启客户端自己的桌面应用，而且是请它正常退出，不强制结束。终端里的会话可能正在干活，只说明怎么做，不替用户关。

@MainActor
final class ClientRestartCenter: ObservableObject {
    static let shared = ClientRestartCenter()

    struct App: Hashable { let pid: pid_t, name: String }

    struct Notice: Identifiable, Equatable {
        let client: RestartClient
        /// 客户端自己的桌面应用，可以一键重启。
        var apps: [App] = []
        /// 开在终端里的会话，以及它们在哪些终端应用里。
        var sessions = 0
        var terminals: [App] = []
        /// 以插件形式开在这些编辑器里。
        var editors: [App] = []
        var id: RestartClient { client }
        var isEmpty: Bool { apps.isEmpty && sessions == 0 && editors.isEmpty }
    }

    /// 不用重启时的说明。
    struct Hint: Identifiable, Equatable {
        enum Effect: Equatable {
            /// 开着的对话马上就用新的。
            case live
            /// 新开的对话才用新的。
            case newSession
            /// 现在没开着。
            case nextLaunch
            /// 在全局代理里换了节点或模型。hasOlder：开着的程序里可能还有没经过代理的对话。
            case routed(String, hasOlder: Bool = false)
        }
        let client: RestartClient, effect: Effect
        var id: RestartClient { client }
    }

    @Published private(set) var notices: [Notice] = []
    @Published private(set) var hints: [Hint] = []
    @Published private(set) var restarting: Set<RestartClient> = []
    @Published private(set) var failures: [RestartClient: String] = [:]

    private let history: ClientConfigHistory
    private let defaults: UserDefaults
    private var observers: [NSObjectProtocol] = []
    private var watch: Task<Void, Never>?
    private var explaining: [RestartClient: Task<Void, Never>] = [:]
    /// 正在说明的那次换节点。
    private var routing: [RestartClient: String] = [:]
    private var started = Date.distantPast
    private static let dismissedKey = "clientRestartDismissed"

    init(history: ClientConfigHistory = .shared, defaults: UserDefaults = .standard) {
        self.history = history
        self.defaults = defaults
    }

    func start() {
        guard observers.isEmpty else { return }
        history.start(defaults: defaults)
        started = Date()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.check() } })
        observers.append(center.addObserver(forName: ClientConfigHistory.didChange, object: nil, queue: .main) { [weak self] note in
            let client = (note.userInfo?["client"] as? String).flatMap(RestartClient.init)
            MainActor.assumeIsolated {
                self?.check()
                if let client { self?.explain(client) }
            }
        })
        check()
    }

    /// 先不重启。下次再改配置时重新提醒。
    func dismiss(_ client: RestartClient) {
        var dismissed = defaults.dictionary(forKey: Self.dismissedKey) ?? [:]
        dismissed[client.rawValue] = history.lastChange(client)
        defaults.set(dismissed, forKey: Self.dismissedKey)
        failures[client] = nil
        notices.removeAll { $0.client == client }
    }

    func dismissHint(_ client: RestartClient) {
        explaining[client]?.cancel()
        routing[client] = nil
        hints.removeAll { $0.client == client }
    }

    // MARK: 不用重启时的说明

    /// 全局代理里换了节点或模型：客户端连的还是同一个入口，马上生效。
    /// 打开代理之前就开着的例外，它们还连着原来的地址。
    func didRoute(_ client: RestartClient, to name: String) { explain(client, route: name) }

    private func explain(_ client: RestartClient, route: String? = nil) {
        // 打开 AIUsage 时会恢复上次的代理，那不是用户刚做的改动。
        guard route != nil || Date().timeIntervalSince(started) > 8 else { return }
        // 换节点顺带写了配置时两条都会来，以换节点为准。
        let route = route ?? routing[client]
        routing[client] = route
        explaining[client]?.cancel()
        explaining[client] = Task { [weak self, history] in
            // 一次操作可能分几次写，等它写完。
            try? await Task.sleep(for: .milliseconds(250))
            let running = await Task.detached(priority: .userInitiated) { ClientProcesses.running().filter { $0.client == client } }.value
            guard !Task.isCancelled, let self else { return }
            self.routing[client] = nil
            guard let effect = Self.effect(of: client, standings: running.map(history.standing), route: route) else { return self.dismissHint(client) }
            self.show(.init(client: client, effect: effect))
        }
    }

    /// 有要重启的就返回 nil，由提醒来说。
    static func effect(of client: RestartClient, standings: [ConfigStanding], route: String? = nil) -> Hint.Effect? {
        let worst = standings.max()
        if let route, worst != .restart { return .routed(route, hasOlder: worst == .newSession) }
        return switch worst {
        case .restart: nil
        case .newSession: .newSession
        case .current: .live
        case nil: .nextLaunch
        }
    }

    private func show(_ hint: Hint) {
        explaining[hint.client]?.cancel()
        hints.removeAll { $0.client == hint.client }
        hints.append(hint)
        // 要用户自己动手的多留一会儿。
        explaining[hint.client] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(hint.effect == .newSession ? 30 : 8))
            guard !Task.isCancelled, let self else { return }
            self.hints.removeAll { $0 == hint }
        }
    }

    // MARK: 检查

    /// 有提醒时每三秒看一次，客户端重启或退出后提醒自己消失；没有提醒就不再检查。
    private func check() {
        watch?.cancel()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, await self.refresh() else { return }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    /// AIUsage 改过、用户还没点「稍后」的。
    private func pending() -> Set<RestartClient> {
        let dismissed = defaults.dictionary(forKey: Self.dismissedKey) ?? [:]
        return Set(RestartClient.allCases.filter { client in
            history.lastChange(client).map { $0 > (dismissed[client.rawValue] as? Date ?? .distantPast) } ?? false
        })
    }

    private func refresh() async -> Bool {
        let changed = pending()
        var found: [Notice] = []
        if !changed.isEmpty {
            let processes = await Task.detached(priority: .utility) { ClientProcesses.running() }.value
            guard !Task.isCancelled else { return false }
            let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }.map {
                RunningApp(pid: $0.processIdentifier, name: $0.localizedName ?? "", bundle: $0.bundleIdentifier ?? "", started: $0.launchDate)
            }
            // 查进程要一点时间，期间用户可能刚点了「稍后」。
            found = Self.notices(for: changed.intersection(pending()), processes: processes, apps: apps) { [history] in history.standing($0, startedAt: $1, reloads: $2) == .restart }
        }
        if found != notices { notices = found }
        for client in failures.keys where !found.contains(where: { $0.client == client }) { failures[client] = nil }
        return !found.isEmpty
    }

    struct RunningApp { let pid: pid_t, name: String, bundle: String, started: Date? }

    /// 客户端自己的桌面应用。ChatGPT 里带着 Codex。
    private static let desktopApps: [RestartClient: [String]] = [.codex: ["com.openai.codex"], .opencode: ["ai.opencode.desktop"]]
    private static let editorApps = ["com.microsoft.VSCode", "com.vscodium", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "com.google.antigravity",
                                     "com.trae.app", "dev.zed.Zed", "com.jetbrains", "com.google.android.studio", "com.apple.dt.Xcode"]

    static func notices(for clients: Set<RestartClient>, processes: [ClientProcess], apps: [RunningApp],
                        needsRestart: (_ client: RestartClient, _ started: Date, _ reloads: Bool) -> Bool) -> [Notice] {
        func matches(_ app: RunningApp, _ bundles: [String]) -> Bool { bundles.contains { app.bundle == $0 || app.bundle.hasPrefix($0 + ".") || app.bundle.hasPrefix($0 + "-") } }
        let byPID = Dictionary(apps.map { ($0.pid, $0) }) { first, _ in first }
        return RestartClient.allCases.filter(clients.contains).compactMap { client in
            let own = apps.filter { matches($0, desktopApps[client] ?? []) }
            var notice = Notice(client: client), hosted: [pid_t: [ClientProcess]] = [:]
            for process in processes where process.client == client {
                let host = process.ancestors.lazy.compactMap { byPID[$0] }.first
                if let host, own.contains(where: { $0.pid == host.pid }) { hosted[host.pid, default: []].append(process); continue }
                guard needsRestart(client, process.started, process.reloads) else { continue }
                let app = host.map { App(pid: $0.pid, name: $0.name) }
                if process.hasTerminal {
                    notice.sessions += 1
                    if let app, !notice.terminals.contains(app) { notice.terminals.append(app) }
                } else if let app, let host, matches(host, editorApps), !notice.editors.contains(app) {
                    notice.editors.append(app)
                }
                // 剩下的是别的程序在后台调用的，不归用户管。
            }
            // 应用可能中途换过后台进程，以后台的启动时间为准。
            notice.apps = own.filter { app in
                guard let inside = hosted[app.pid] else { return app.started.map { needsRestart(client, $0, false) } ?? false }
                return inside.contains { needsRestart(client, $0.started, $0.reloads) }
            }.map { App(pid: $0.pid, name: $0.name) }
            return notice.isEmpty ? nil : notice
        }
    }

    // MARK: 重启

    func restart(_ client: RestartClient) {
        guard let notice = notices.first(where: { $0.client == client }), !notice.apps.isEmpty, restarting.insert(client).inserted else { return }
        failures[client] = nil
        Task {
            for app in notice.apps where failures[client] == nil { failures[client] = await Self.restart(app) }
            restarting.remove(client)
            check()
        }
    }

    /// 返回失败的原因。
    static func restart(_ app: App, patience: TimeInterval = 60) async -> String? {
        // 提醒出来之后它可能已经自己退出了。
        guard let running = NSRunningApplication(processIdentifier: app.pid), !running.isTerminated, let url = running.bundleURL else { return nil }
        let refused = L("\(app.name) didn't quit. It may be waiting for your answer. Quit it, then open it again.", "\(app.name) 没有退出，可能在等你确认。请手动退出后再打开。")
        guard running.terminate() else { return refused }
        let deadline = Date().addingTimeInterval(patience)
        while !running.isTerminated {
            guard Date() < deadline else { return refused }
            try? await Task.sleep(for: .milliseconds(200))
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        var reason = ""
        // 刚退出时系统可能还没收拾完，打不开就稍等再试。
        for _ in 0..<4 {
            do {
                _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
                return nil
            } catch { reason = error.localizedDescription }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return L("\(app.name) has quit but couldn't be reopened: \(reason)", "\(app.name) 已退出，但没能重新打开：\(reason)")
    }

    func show(_ app: App) { NSRunningApplication(processIdentifier: app.pid)?.activate() }
}

// MARK: - 文案

extension RestartClient {
    var title: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .opencode: "OpenCode"
        case .pi: "Pi"
        case .hermes: "Hermes"
        case .gemini: "Gemini CLI"
        case .harness: "Harness"
        case .openclaw: "OpenClaw"
        }
    }

    var icon: String { self == .harness ? "dsh" : rawValue }

    /// 接着上一次的对话。
    var resumeCommand: String {
        switch self {
        case .codex: "codex resume --last"
        case .gemini: "gemini --resume"
        default: "\(rawValue) --continue"
        }
    }
}

extension ClientRestartCenter.Hint {
    var title: String {
        if case .routed(let name, _) = effect { return L("\(client.title) now uses \(name)", "\(client.title) 已切到 \(name)") }
        if effect == .newSession { return L("Only new \(client.title) sessions use the new configuration", "\(client.title) 新开的会话才会用新配置") }
        return L("\(client.title) has the new configuration", "\(client.title) 已换到新配置")
    }

    var note: String {
        switch effect {
        case .routed(_, hasOlder: true):
            return L("Conversations started after you turned on the global proxy use it from the next message. Older ones keep their node.",
                     "打开全局代理之后开始的对话，从下一条消息起就会用上；更早的还在用原来的节点。")
        case .live, .routed: return L("Open conversations use it from the next message. No restart needed.", "开着的对话从下一条消息起就会用上，不用重启。")
        case .nextLaunch:
            return client == .hermes ? L("New sessions use it. The messaging gateway picks it up by itself.", "新打开的会话就会用上；消息网关会自己读到，不用重启。")
                : L("It takes effect the next time you open \(client.title).", "下次打开 \(client.title) 就会用上。")
        case .newSession:
            switch client {
            case .harness:
                return L("Conversations already started keep their model, even after a restart. To switch one, pick the model inside it.",
                         "已经开始的对话不变，重启也不会换。要换，请在那个对话里改模型。")
            case .pi: return L("Type /new in Pi to start one. No restart needed.", "在 Pi 里输入 /new 就能开新会话，不用重启。")
            default: return L("In an open session, type /new or pick the model again. No restart needed.", "在开着的会话里输入 /new，或重新选一次模型。不用重启。")
            }
        }
    }
}

extension ClientRestartCenter.Notice {
    private func names(_ apps: [ClientRestartCenter.App]) -> String { apps.map(\.name).joined(separator: L(" and ", "、")) }

    var title: String {
        if !apps.isEmpty { return L("Restart \(names(apps)) to use the new \(client.title) configuration", "重启 \(names(apps)) 后，新的 \(client.title) 配置才会生效") }
        if sessions > 0 {
            let place = terminals.count == 1 ? L(terminals[0].name, "\(terminals[0].name) ") : L("the terminal", "终端")
            return sessions == 1 ? L("A \(client.title) session in \(place) still uses the old configuration", "\(place)里的 \(client.title) 会话还在用旧配置")
                : L("\(sessions) \(client.title) sessions in \(place) still use the old configuration", "\(place)里的 \(sessions) 个 \(client.title) 会话还在用旧配置")
        }
        return L("\(client.title) in \(names(editors)) still uses the old configuration", "\(names(editors)) 里的 \(client.title) 还在用旧配置")
    }

    var note: String {
        var parts: [String] = []
        // 命令不从中间断行。
        let command = client.resumeCommand.replacingOccurrences(of: "-", with: "\u{2011}").replacingOccurrences(of: " ", with: "\u{00A0}")
        if !apps.isEmpty { parts.append(L("Restarting stops tasks that are running.", "重启会中断正在运行的任务。")) }
        if sessions > 0 {
            if !apps.isEmpty { parts.append(sessions == 1 ? L("One terminal session also needs reopening.", "终端里还有 1 个会话，也要重新打开。") : L("\(sessions) terminal sessions also need reopening.", "终端里还有 \(sessions) 个会话，也要重新打开。")) }
            parts.append(L("Exit, then run \(command) to pick up where you left off.", "退出后运行 \(command)，可以接着上次的对话。"))
        }
        if !editors.isEmpty { parts.append(L("Reload the window in \(names(editors)).", "在 \(names(editors)) 里重新加载窗口。")) }
        return parts.joined(separator: L(" ", ""))
    }
}
