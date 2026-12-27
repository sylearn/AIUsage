import SwiftUI

// MARK: - 设置
// 按要做的事分页，每页一屏左右；记不住在哪就搜索，点结果会跳过去并标出那一行。

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, appearance, menuBar, refresh, proxies, devices, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: L("General", "通用")
        case .appearance: L("Appearance", "外观")
        case .menuBar: L("Menu Bar", "菜单栏")
        case .refresh: L("Refresh & Alerts", "刷新与提醒")
        case .proxies: L("Proxies", "代理", key: "nav.group.proxies")
        case .devices: L("Other Macs", "多台 Mac")
        case .about: L("About", "关于")
        }
    }

    /// 搜索时整页都能匹配的说法，两种语言都能搜。
    var words: String {
        switch self {
        case .general, .about: ""
        case .appearance: "appearance 外观"
        case .menuBar: "menu bar 菜单栏 状态栏"
        case .refresh: "refresh 刷新"
        case .proxies: "proxy 代理 节点 node"
        case .devices: "sync 同步 另一台 设备 device"
        }
    }
}

extension EnvironmentValues {
    /// 从搜索跳过来时要标出的那一行。
    @Entry var settingsHighlight: String?
}

struct SettingsView: View {
    static let maxWidth: CGFloat = 780
    @ObservedObject private var settings = AppSettings.shared
    @AppStorage("settings.tab") private var tab = SettingsTab.general
    @State private var query = ""
    @State private var highlight: String?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                AppPageHeader(title: L("Settings", "设置", key: "nav.settings"), status: L("Changes apply right away", "改动立即生效")) {
                    AppSearchField(prompt: L("Search settings", "搜索设置"), text: $query).frame(width: 220)
                }
                AppSegmented(segments: SettingsTab.allCases.map { .init(value: $0, title: $0.title) },
                             selection: Binding(get: { tab }, set: { tab = $0; query = ""; highlight = nil }))
            }
            .frame(maxWidth: Self.maxWidth)
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 14)
            .frame(maxWidth: .infinity)
            if let text = query.trimmingCharacters(in: .whitespaces).nilIfBlank {
                SettingsResults(query: text) { entry in
                    query = ""
                    tab = entry.tab
                    highlight = entry.title
                }
            } else {
                page
            }
        }
        .appPageBackground(scheme)
        // 语言、货币改变时整页重建，标题才会一起换。
        .id(settings.language)
    }

    private var page: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    switch tab {
                    case .general: GeneralSettings()
                    case .appearance: AppearanceSettings()
                    case .menuBar: MenuBarSettings()
                    case .refresh: RefreshSettings()
                    case .proxies: ProxySettingsPage()
                    case .devices: DeviceSettings()
                    case .about: AboutSettings()
                    }
                }
                .environment(\.settingsHighlight, highlight)
                .frame(maxWidth: Self.maxWidth)
                .padding(.horizontal, 20).padding(.bottom, 28)
                .frame(maxWidth: .infinity)
            }
            .id(tab)
            .task(id: highlight) {
                guard let target = highlight else { return }
                try? await Task.sleep(for: .milliseconds(80))
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(target, anchor: .center) }
                try? await Task.sleep(for: .seconds(1.8))
                withAnimation(.easeOut(duration: 0.4)) { highlight = nil }
            }
        }
    }
}

// MARK: - Search

/// 可以搜到的设置。标题要和页面里那一行的标题一致，跳过去才找得到。
struct SettingsEntry: Identifiable {
    let tab: SettingsTab
    let title: String
    /// 用户可能会搜的其他说法。
    var words = ""
    var id: String { title }

    static var all: [SettingsEntry] {
        [
            .init(tab: .general, title: L("Language", "语言"), words: "english 中文 chinese"),
            .init(tab: .general, title: L("Privacy mode", "隐私模式"), words: "匿名 hide anonymous"),
            .init(tab: .general, title: L("Open at login", "登录时打开"), words: "开机启动 launch startup 自启"),
            .init(tab: .general, title: L("Start without a window", "启动时不显示窗口"), words: "静默 隐藏 hidden silent"),
            .init(tab: .general, title: L("Show in the Dock", "在程序坞显示"), words: "dock 图标 icon"),
            .init(tab: .general, title: L("When the window closes", "关闭窗口后"), words: "托盘 后台 退出 tray background quit"),
            .init(tab: .appearance, title: L("Theme", "主题"), words: "深色 浅色 dark light 外观"),
            .init(tab: .appearance, title: L("Quota bars show", "余量条显示"), words: "剩余 已用 remaining used 卡片"),
            .init(tab: .appearance, title: L("Currency", "货币"), words: "美元 人民币 usd cny 费用"),
            .init(tab: .appearance, title: L("Exchange rate", "汇率"), words: "usd cny"),
            .init(tab: .appearance, title: L("Pages in the sidebar", "侧边栏里的页面"), words: "隐藏 显示 sidebar hide"),
            .init(tab: .appearance, title: L("Leave hidden clients out of statistics", "隐藏的客户端不计入统计"), words: "用量 调用 usage"),
            .init(tab: .menuBar, title: L("Show", "显示什么"), words: "额度 费用 指标 quota cost"),
            .init(tab: .menuBar, title: L("Style", "样式"), words: "图标 数值 icon value"),
            .init(tab: .menuBar, title: L("Output speed", "输出速度"), words: "tok/s 速率"),
            .init(tab: .menuBar, title: L("Which accounts", "哪些账号"), words: "固定 pin 正在用 最低"),
            .init(tab: .menuBar, title: L("Which spending", "哪些费用"), words: "费用来源 cost tokens 今日 本月"),
            .init(tab: .refresh, title: L("Subscription quotas", "订阅额度"), words: "刷新 间隔 interval"),
            .init(tab: .refresh, title: L("Usage on this Mac", "本机用量"), words: "刷新 间隔 token 统计"),
            .init(tab: .refresh, title: L("Do less in the background", "后台少占资源"), words: "cpu 省电 battery"),
            .init(tab: .refresh, title: L("When a quota runs low", "额度不足时"), words: "通知 提醒 notification alert 低额度"),
            .init(tab: .refresh, title: L("When a day's spending is high", "当天费用超出时"), words: "通知 提醒 消费 预算 budget"),
            .init(tab: .proxies, title: L("Bring proxies back at launch", "启动时恢复代理"), words: "自动 restore 节点"),
            .init(tab: .proxies, title: L("Keep models and prices up to date", "自动更新模型和价格"), words: "同步 sync models.dev"),
            .init(tab: .proxies, title: L("Keep request records for", "请求记录保留"), words: "日志 log 天"),
            .init(tab: .proxies, title: L("cc-switch folder", "cc-switch 目录"), words: "导入 import database"),
            .init(tab: .devices, title: L("Quotas come from", "额度来自"), words: "远程 本地 后端 remote local backend tailscale"),
            .init(tab: .devices, title: L("Share this Mac's quotas", "共享这台 Mac 的额度"), words: "其他设备 tailscale 局域网 令牌 token port 端口"),
            .init(tab: .about, title: L("Check for updates automatically", "自动检查更新"), words: "版本 version sparkle"),
            .init(tab: .about, title: L("Show the partner card", "显示合作伙伴卡片"), words: "赞助 sponsor")
        ]
    }

    static func search(_ query: String) -> [SettingsEntry] {
        let terms = query.lowercased().split(separator: " ")
        return all.filter { entry in
            let text = "\(entry.title) \(entry.words) \(entry.tab.title) \(entry.tab.words)".lowercased()
            return terms.allSatisfy { text.contains($0) }
        }
    }
}

private struct SettingsResults: View {
    let query: String
    let open: (SettingsEntry) -> Void

    var body: some View {
        let results = SettingsEntry.search(query)
        ScrollView {
            Group {
                if results.isEmpty {
                    PanelPlaceholder(icon: "magnifyingglass", title: L("No setting matches", "没有找到相关设置"),
                                     message: L("Settings for a single client are on that client's page.", "单个客户端的设置在它自己的页面里。"))
                } else {
                    VStack(spacing: 0) { ForEach(results) { entry in Row(entry: entry) { open(entry) } } }
                        .padding(.bottom, -1).clipShape(RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous)).appPanel()
                }
            }
            .frame(maxWidth: SettingsView.maxWidth).padding(.horizontal, 20).padding(.bottom, 28).frame(maxWidth: .infinity)
        }
    }

    private struct Row: View {
        let entry: SettingsEntry
        let action: () -> Void
        @State private var hovered = false

        var body: some View {
            Button(action: action) {
                SettingsRow(entry.title) {
                    HStack(spacing: AppSpace.s) {
                        Text(entry.tab.title).font(AppFont.note).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                    }
                }
                .background(Color.primary.opacity(hovered ? 0.035 : 0)).contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { hovered = $0 }
        }
    }
}
