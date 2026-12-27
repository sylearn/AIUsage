import AppKit
import QuotaBackend

// MARK: - Harness Launcher
// 打开 DeepSeek Harness：优先桌面版，其次本机已在运行的网页版，都没有时在终端启动网页版。
// Harness 没有直达某个会话或登录页的链接，所以只负责打开，后续由界面文案说明该点哪里。

@MainActor
enum HarnessLauncher {
    enum Destination {
        case desktop
        case browser
        case terminal(SessionTerminal)

        var message: String {
            switch self {
            case .desktop, .browser: L("Harness opened", "已打开 Harness")
            case .terminal(let terminal): L("Starting Harness in \(terminal.displayName)", "正在 \(terminal.displayName) 中启动 Harness")
            }
        }
    }

    private static let desktopLink = URL(string: "dsh://open")!
    /// 网页版的默认地址；改过端口的由终端里的 dsh 自己打开。
    private static let webURL = URL(string: "http://127.0.0.1:3080/")!

    static func open() async throws -> Destination {
        if let app = NSWorkspace.shared.urlForApplication(toOpen: desktopLink), !app.path.contains("/.Trash/") {
            _ = try await NSWorkspace.shared.open([desktopLink], withApplicationAt: app, configuration: .init())
            return .desktop
        }
        if await isWebRunning() {
            NSWorkspace.shared.open(webURL)
            return .browser
        }
        let terminal = SessionCenterStore.shared.terminal
        try await TerminalLauncher.launch(.openHarness(), in: terminal)
        return .terminal(terminal)
    }

    /// 3080 端口也可能是别的程序：看页面里有没有 Harness 自己的样式变量。
    private static func isWebRunning() async -> Bool {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 1.5
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        guard let (data, _) = try? await session.data(from: webURL) else { return false }
        return String(decoding: data.prefix(64 * 1024), as: UTF8.self).contains("--dsw-")
    }
}
