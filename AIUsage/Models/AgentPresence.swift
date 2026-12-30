import AgentTools
import AppKit
import Combine
import Foundation

/// 本机装了 Pi、OpenClaw、Hermes 里的哪几个。没装的不占侧边栏，也不出现在分发目标里；装好后自动出现。
/// 用户自己点过显示或隐藏的，以用户的选择为准。
@MainActor
final class AgentPresence: ObservableObject {
    static let shared = AgentPresence()

    @Published private(set) var installed: Set<AgentClient> = []
    private var observer: NSObjectProtocol?

    private init() {
        installed = Self.detect()
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AgentPresence.shared.refresh() }
        }
    }

    nonisolated static func detect() -> Set<AgentClient> { Set(AgentClient.allCases.filter(has)) }

    /// 用过，或者程序已经装在常见的位置。刚装好、还没运行过也算，这样装完就能在这里配置。
    nonisolated static func has(_ client: AgentClient) -> Bool {
        if client.isInstalled() { return true }
        // pi 这个名字太短，别的程序也可能用，认它真正指向的包。
        let home = NSHomeDirectory(), package = client == .pi ? "pi-coding-agent" : client.command
        return [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", home + "/.bun/bin", home + "/.npm-global/bin", home + "/.volta/bin"].contains { folder in
            let file = URL(fileURLWithPath: folder).appendingPathComponent(client.command)
            return FileManager.default.isExecutableFile(atPath: file.path) && file.resolvingSymlinksInPath().path.contains(package)
        }
    }

    func refresh() {
        let found = Self.detect()
        if found != installed { installed = found }
        let settings = AppSettings.shared
        let hidden = Self.visibility(hidden: settings.hiddenSidebarSections, installed: found, defaults: .standard)
        if hidden != settings.hiddenSidebarSections { settings.hiddenSidebarSections = hidden }
    }

    /// 由我们自动隐藏的入口记在这里；用户改过之后就不再插手。
    nonisolated private static let key = "autoHiddenAgentSections"

    /// 调用方要把结果存回去，否则下次会当成用户自己打开的。
    nonisolated static func visibility(hidden: Set<String>, installed: Set<AgentClient>, defaults: UserDefaults) -> Set<String> {
        let known = defaults.stringArray(forKey: key)
        var automatic = Set(known ?? AgentClient.allCases.map(\.section.rawValue)), hidden = hidden
        // 第一次运行：三个都先当作「由我们决定」。
        if known == nil { hidden.formUnion(automatic) }
        // 用户把自动隐藏的打开了，之后就听用户的。
        automatic.formIntersection(hidden)
        for client in installed where automatic.remove(client.section.rawValue) != nil { hidden.remove(client.section.rawValue) }
        if known.map(Set.init) != automatic { defaults.set(automatic.sorted(), forKey: key) }
        return hidden
    }
}

nonisolated extension AgentClient {
    var section: AppSection {
        switch self {
        case .pi: .piManagement
        case .openClaw: .openClawManagement
        case .hermes: .hermesManagement
        }
    }

    var target: ProxyTarget {
        switch self {
        case .pi: .pi
        case .openClaw: .openClaw
        case .hermes: .hermes
        }
    }

    var kind: AgentKind {
        switch self {
        case .pi: .pi
        case .openClaw: .openclaw
        case .hermes: .hermes
        }
    }

    /// 数据里的标识同时是图标名。
    var icon: String { rawValue }
}
