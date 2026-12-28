import AppKit
import QuotaBackend
import ServiceManagement
import SwiftUI

// MARK: - 通用

struct GeneralSettings: View {
    @ObservedObject private var settings = AppSettings.shared
    @AppStorage(DefaultsKey.hideDockIcon) private var hidesDock = false
    @AppStorage(DefaultsKey.launchHidden) private var startsHidden = false
    @AppStorage(DefaultsKey.closeToTray) private var closesToTray = false
    @AppStorage(DefaultsKey.keepRunningInBackground) private var keepsRunning = true
    @State private var login = SMAppService.mainApp.status
    @State private var loginProblem: String?

    /// 关闭窗口后怎样。以前是两个会互相影响的开关，其实只有三种结果。
    private enum Closing: Hashable { case dock, menuBar, quit }

    private var closing: Binding<Closing> {
        Binding(get: { hidesDock || closesToTray ? .menuBar : keepsRunning ? .dock : .quit }, set: { choice in
            closesToTray = choice == .menuBar
            keepsRunning = choice != .quit
        })
    }

    var body: some View {
        SettingsGroup(L("Basics", "基本")) {
            SettingsRow(L("Language", "语言")) {
                AppSegmented(segments: [.init(value: "zh", title: "中文"), .init(value: "en", title: "English")], selection: Binding(get: { settings.language }, set: { language in
                    settings.language = language
                    ProviderRefreshCoordinator.shared.refreshAllProviders()
                }))
            }
            SettingsToggle(L("Privacy mode", "隐私模式"), note: L("Hides account names. Toggle it anywhere with ⇧⌘P.", "隐藏账号名称。随时按 ⇧⌘P 切换。"), isOn: $settings.privacyMode)
        }
        SettingsGroup(L("Starting and closing", "启动和关闭")) {
            SettingsToggle(L("Open at login", "登录时打开"), note: login == .requiresApproval ? L("macOS needs your approval first.", "需要先在系统设置里允许。") : loginProblem, noteTint: AppSignal.fast,
                           isOn: Binding(get: { login == .enabled || login == .requiresApproval }, set: setLogin))
            if login == .requiresApproval {
                SettingsBlock { Button(L("Open Login Items…", "打开登录项设置…")) { SMAppService.openSystemSettingsLoginItems() }.buttonStyle(AppButtonStyle(isCompact: true)) }
            }
            SettingsToggle(L("Start without a window", "启动时不显示窗口"), note: L("AIUsage waits in the menu bar.", "只留在菜单栏里。"), isOn: $startsHidden)
            SettingsToggle(L("Show in the Dock", "在程序坞显示"), isOn: Binding(get: { !hidesDock }, set: { shown in
                hidesDock = !shown
                NSApp.setActivationPolicy(shown ? .regular : .accessory)
            }))
            SettingsRow(L("When the window closes", "关闭窗口后"), note: hidesDock ? L("Without a Dock icon, AIUsage always stays in the menu bar.", "不在程序坞显示时，总是留在菜单栏。") : nil) {
                SettingsMenu(title: L("When the window closes", "关闭窗口后"), selection: closing, options: [
                    (.dock, L("Keep running", "继续运行")), (.menuBar, L("Keep running, leave the Dock", "只留在菜单栏")), (.quit, L("Quit", "退出 AIUsage"))
                ]).disabled(hidesDock)
            }
        }
        .task { login = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in login = SMAppService.mainApp.status }
    }

    private func setLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginProblem = nil
        } catch {
            loginProblem = L("macOS didn't allow the change: \(error.localizedDescription)", "系统没有改成功：\(error.localizedDescription)")
        }
        login = SMAppService.mainApp.status
    }
}

// MARK: - 外观

struct AppearanceSettings: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var rate = ""

    var body: some View {
        SettingsGroup(L("Look", "显示")) {
            SettingsRow(L("Theme", "主题")) {
                AppSegmented(segments: [.init(value: "system", title: L("Automatic", "跟随系统")), .init(value: "light", title: L("Light", "浅色")), .init(value: "dark", title: L("Dark", "深色"))], selection: $settings.themeMode)
            }
            SettingsRow(L("Quota bars show", "余量条显示"), note: L("The line marks time. Yellow and red mean it may not last, or little is left.", "竖线是时间。可能撑不到恢复，或剩得不多时，会变黄、变红。")) {
                AppSegmented(segments: [.init(value: CardQuotaIndicatorMetric.remaining, title: L("What's left", "剩余")), .init(value: .used, title: L("What's used", "已用"))], selection: $settings.quotaIndicatorMetric)
            }
            SettingsBlock { MeterSamples(showsUsed: settings.quotaIndicatorMetric == .used) }
        }
        SettingsGroup(L("Money", "费用")) {
            SettingsRow(L("Currency", "货币")) {
                AppSegmented(segments: [.init(value: "USD", title: L("US dollar $", "美元 $")), .init(value: "CNY", title: L("Chinese yuan ¥", "人民币 ¥"))], selection: $settings.displayCurrency)
            }
            SettingsRow(L("Exchange rate", "汇率"), note: L("Used to convert between the two. Not a billing rate.", "在两种货币之间换算用，不是实际结算汇率。")) {
                HStack(spacing: 6) {
                    Text("$1 = ¥").font(AppFont.body).foregroundStyle(.secondary)
                    AppField(prompt: "7", text: $rate, width: 72, alignment: .trailing, onCommit: saveRate)
                }
            }
        }
        .onAppear { rate = Self.text(settings.cnyExchangeRate) }
        sidebar
    }

    private static func text(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...4)).grouping(.never).locale(Locale(identifier: "en_US"))) }

    /// 只接受大于零的数，否则换回原来的。
    private func saveRate() {
        if let value = Double(rate.replacingOccurrences(of: "，", with: ".").replacingOccurrences(of: ",", with: ".")), value > 0, value < 10_000 { settings.cnyExchangeRate = value }
        rate = Self.text(settings.cnyExchangeRate)
    }

    private var sidebar: some View {
        SettingsGroup(title: L("Sidebar", "侧边栏"), note: nil) {
            SettingsBlock {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("Pages in the sidebar", "侧边栏里的页面")).font(AppFont.body)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 172), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(SidebarNavigation.hideable) { item in SidebarChip(item: item, isShown: !settings.hiddenSidebarSections.contains(item.section.rawValue)) { toggle(item) } }
                    }
                }
            }
            .modifier(SettingsAnchor(title: L("Pages in the sidebar", "侧边栏里的页面")))
            SettingsToggle(L("Leave hidden clients out of statistics", "隐藏的客户端不计入统计"), note: L("Affects usage stats and call analytics.", "影响用量统计和调用分析。"), isOn: $settings.statsFollowSidebar)
        } accessory: {
            if !settings.hiddenSidebarSections.isEmpty {
                Button(L("Show All", "全部显示")) { settings.hiddenSidebarSections = [] }.buttonStyle(AppButtonStyle(isCompact: true))
            }
        }
    }

    private func toggle(_ item: SidebarNavItem) {
        if settings.hiddenSidebarSections.remove(item.section.rawValue) == nil { settings.hiddenSidebarSections.insert(item.section.rawValue) }
    }

    /// 点一下显示或隐藏。
    private struct SidebarChip: View {
        let item: SidebarNavItem
        let isShown: Bool
        let action: () -> Void
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
            Button(action: action) {
                HStack(spacing: AppSpace.s) {
                    Group {
                        switch item.icon {
                        case .system(let name): Image(systemName: name).font(.system(size: 12)).foregroundStyle(isShown ? item.tint : .secondary)
                        case .providerAsset(let asset): ProviderIconView(asset, size: 15)
                        }
                    }
                    .frame(width: 18)
                    Text(item.title).font(AppFont.body).lineLimit(1).minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    Image(systemName: isShown ? "checkmark" : "eye.slash").font(.system(size: 11, weight: .semibold)).foregroundStyle(isShown ? AppAccent.control(scheme) : .secondary)
                }
                .padding(.horizontal, 8).frame(height: 32)
                .background(isShown ? AppAccent.control(scheme).opacity(scheme == .dark ? 0.16 : 0.08) : AppSurface.chip(scheme), in: shape)
                .opacity(isShown ? 1 : 0.6).contentShape(shape)
            }
            .buttonStyle(.plain)
            .help(isShown ? L("Hide \(item.title)", "隐藏\(item.title)") : L("Show \(item.title)", "显示\(item.title)"))
            .accessibilityLabel(item.title).accessibilityAddTraits(isShown ? .isSelected : [])
        }
    }
}

/// 三种状态各一条，改设置时当场能看到变化。
private struct MeterSamples: View {
    let showsUsed: Bool

    var body: some View {
        let now = Date()
        let samples = [(63.0, 2.3, L("Enough", "够用")), (42, 3, L("Running fast", "偏快")), (19, 2.7, L("Won't last", "会提前用完"))]
        HStack(spacing: 24) {
            ForEach(samples, id: \.2) { remaining, hours, label in
                let pace = QuotaPace(remaining: remaining, resetAt: now.addingTimeInterval(hours * 3_600), duration: 5 * 3_600, now: now)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) { PacePercent(pace: pace); Text(label).font(AppFont.note).foregroundStyle(.secondary) }
                    PaceMeter(pace: pace)
                }
            }
        }
        .padding(.vertical, 4)
        .environment(\.quotaShowsUsed, showsUsed)
    }
}

// MARK: - 刷新与提醒

struct RefreshSettings: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var alerts = QuotaAlerts.shared
    @AppStorage(DefaultsKey.showNotifications) private var watchesQuota = false
    @AppStorage(DefaultsKey.lowQuotaThreshold) private var threshold = QuotaAlerts.defaultThreshold
    @State private var limit = ""

    private var coordinator: ProviderRefreshCoordinator { .shared }

    var body: some View {
        SettingsGroup(L("Refresh", "自动刷新")) {
            SettingsRow(L("Subscription quotas", "订阅额度"), note: L("Asks each service. Very short intervals may be limited by the service.", "向各服务查询。间隔太短可能会被服务限流。")) {
                SettingsMenu(title: L("Subscription quotas", "订阅额度"), selection: Binding(get: { settings.autoRefreshInterval }, set: { value in
                    settings.autoRefreshInterval = value
                    settings.saveSettings()
                    coordinator.setupAutoRefresh()
                    coordinator.setupCallAnalyticsAutoSync()
                }), options: Self.options(AppSettings.supportedAutoRefreshIntervals))
            }
            SettingsRow(L("Usage on this Mac", "本机用量"), note: L("Reads local logs. Nothing goes over the network.", "读取本机日志，不联网。")) {
                SettingsMenu(title: L("Usage on this Mac", "本机用量"), selection: Binding(get: { settings.claudeCodeRefreshInterval }, set: { value in
                    settings.claudeCodeRefreshInterval = value
                    settings.saveSettings()
                    coordinator.setupClaudeCodeAutoRefresh()
                }), options: Self.options(AppSettings.supportedClaudeCodeRefreshIntervals))
            }
            SettingsToggle(L("Do less in the background", "后台少占资源"), note: L("Reads logs less often while you use other apps. Quotas keep their interval.", "使用其他 App 时少读几次日志，额度照常刷新。"), isOn: $settings.reduceBackgroundWork)
        }
        SettingsGroup(L("Alerts", "提醒"), note: L("You get at most one alert per account and reset period, and one a day for spending.", "同一个账号每个周期最多提醒一次，费用每天最多提醒一次。")) {
            if alerts.isBlocked, watchesQuota || settings.claudeDailyThreshold > 0 {
                SettingsBlock {
                    HStack {
                        Text(L("Notifications for AIUsage are off in System Settings.", "系统设置里关闭了 AIUsage 的通知。")).font(AppFont.body).foregroundStyle(AppSignal.fast)
                        Spacer()
                        Button(L("Open System Settings…", "打开系统设置…")) { alerts.openSystemSettings() }.buttonStyle(AppButtonStyle(isCompact: true))
                    }
                }
            }
            SettingsToggle(L("When a quota runs low", "额度不足时"), note: L("For accounts in use or pinned to the menu bar.", "只看正在使用和固定在菜单栏的账号。"), isOn: Binding(get: { watchesQuota }, set: { watchesQuota = $0; if $0 { alerts.requestPermission() } }))
            if watchesQuota {
                SettingsRow(L("Alert below", "低于多少时提醒")) {
                    SettingsMenu(title: L("Alert below", "低于多少时提醒"), selection: Binding(get: { Int(threshold) }, set: { threshold = Double($0) }), options: thresholds)
                }
            }
            SettingsRow(L("When a day's spending is high", "当天费用超出时"), note: L("Adds up all clients, in US dollars. Leave empty to turn it off.", "所有客户端合计，单位是美元。留空则不提醒。")) {
                HStack(spacing: 6) {
                    Text("$").font(AppFont.body).foregroundStyle(.secondary)
                    AppField(prompt: L("Off", "关闭"), text: $limit, width: 84, alignment: .trailing, onCommit: saveLimit)
                }
            }
        }
        .onAppear { limit = Self.text(settings.claudeDailyThreshold) }
        .task { await alerts.refreshPermission() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await alerts.refreshPermission() } }
    }

    private static func text(_ value: Double) -> String { value > 0 ? value.formatted(.number.precision(.fractionLength(0...2)).grouping(.never).locale(Locale(identifier: "en_US"))) : "" }

    private func saveLimit() {
        let value = max(0, Double(limit.trimmingCharacters(in: .whitespaces)) ?? 0)
        if value != settings.claudeDailyThreshold {
            settings.claudeDailyThreshold = value
            if value > 0 { alerts.requestPermission() }
        }
        limit = Self.text(value)
    }

    /// 以前的滑块每 5% 一档，不在常用档位里的也保留。
    private var thresholds: [(value: Int, title: String)] {
        Set([10, 20, 30, 50, Int(threshold)]).sorted().map { ($0, "\($0)%") }
    }

    static func options(_ intervals: [Int]) -> [(value: Int, title: String)] {
        intervals.map { seconds in
            switch seconds {
            case 0: (0, L("Off", "关闭"))
            case ..<60: (seconds, L("Every \(seconds) s", "每 \(seconds) 秒"))
            case 3_600: (seconds, L("Every hour", "每小时"))
            default: (seconds, L("Every \(seconds / 60) min", "每 \(seconds / 60) 分钟"))
            }
        }
    }
}

// MARK: - 代理

struct ProxySettingsPage: View {
    @ObservedObject private var settings = AppSettings.shared
    @AppStorage(DefaultsKey.proxyLogRetentionDays) private var retention = 30
    @State private var folder = UserDefaults.standard.string(forKey: DefaultsKey.ccSwitchConfigDirOverride) ?? ""
    @State private var database = CCSwitchLocator.databasePath()

    var body: some View {
        SettingsGroup(L("Nodes", "节点")) {
            SettingsToggle(L("Bring proxies back at launch", "启动时恢复代理"), note: L("Turns on the nodes that were on when you quit.", "重新打开退出前启用的节点。"), isOn: $settings.proxyAutoRestoreOnLaunch)
            SettingsToggle(L("Keep models and prices up to date", "自动更新模型和价格"),
                           note: L("Every 6 hours, adds new models and fills in missing prices from models.dev. Your own prices and removed models stay as they are.", "每 6 小时加入新上架的模型，并用 models.dev 补上缺少的价格。你填的价格和删掉的模型不会变。"),
                           isOn: $settings.modelAutoSyncEnabled)
            ModelSyncRow()
        }
        SettingsGroup(L("Records", "记录")) {
            SettingsRow(L("Keep request records for", "请求记录保留"), note: L("Usage stats aren't affected.", "不影响用量统计。")) {
                SettingsMenu(title: L("Keep request records for", "请求记录保留"), selection: $retention, options: [7, 14, 30, 90, 180, 365].map { ($0, L("\($0) days", "\($0) 天")) })
            }
        }
        SettingsGroup(L("Importing", "导入")) {
            let isFound = FileManager.default.fileExists(atPath: database)
            SettingsRow(L("cc-switch folder", "cc-switch 目录"), note: isFound ? L("Using \(shortPath(database))", "正在使用 \(shortPath(database))") : L("Nothing at \(shortPath(database))", "\(shortPath(database)) 不存在"),
                        noteTint: isFound ? nil : AppSignal.fast) {
                HStack(spacing: 6) {
                    if folder.nilIfBlank != nil { Button(L("Reset", "恢复默认")) { save("") }.buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)) }
                    Button(L("Choose…", "选择…"), action: choose).buttonStyle(AppButtonStyle(isCompact: true))
                }
            }
        }
    }

    private func shortPath(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    private func save(_ path: String) {
        folder = path
        if path.isEmpty { UserDefaults.standard.removeObject(forKey: DefaultsKey.ccSwitchConfigDirOverride) } else { UserDefaults.standard.set(path, forKey: DefaultsKey.ccSwitchConfigDirOverride) }
        database = CCSwitchLocator.databasePath()
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.prompt = L("Choose", "选择")
        if panel.runModal() == .OK, let url = panel.url { save(shortPath(url.path)) }
    }
}

/// 单独成 View，只有它跟着同步进度刷新。
private struct ModelSyncRow: View {
    @ObservedObject private var sync = ModelAutoSyncCoordinator.shared

    var body: some View {
        SettingsRow(L("Update now", "立即更新"), note: sync.flash?.message ?? last, noteTint: sync.flash?.kind == .error ? AppSignal.short : nil) {
            Button { Task { await sync.syncAll(interactive: true) } } label: {
                if sync.isSyncingAll { ProgressView().controlSize(.small) } else { Text(L("Update All", "全部更新")) }
            }
            .buttonStyle(AppButtonStyle(isCompact: true)).disabled(sync.isSyncingAll)
        }
    }

    private var last: String {
        guard let date = sync.lastRunAt else { return L("Not updated yet", "还没有更新过") }
        return L("Last updated ", "上次更新：") + formatRelativeRefreshTime(date, language: AppSettings.shared.language).midSentence
    }
}

// MARK: - 关于

struct AboutSettings: View {
    @EnvironmentObject private var sparkle: SparkleController
    @ObservedObject private var settings = AppSettings.shared

    private static let repository = (Bundle.main.infoDictionary?["ProjectRepositoryURL"] as? String).flatMap(URL.init(string:)) ?? URL(string: "https://github.com/sylearn/AIUsage")!
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""

    var body: some View {
        SettingsGroup("AIUsage") {
            SettingsBlock {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("AIUsage \(Self.version)").font(AppFont.heading).textSelection(.enabled)
                        Text(sparkle.availableUpdateVersion.map { L("\($0) is available", "有新版本 \($0)") } ?? L("Free and open source, Apache 2.0", "免费开源，Apache 2.0 许可")).font(AppFont.note)
                            .foregroundStyle(sparkle.availableUpdateVersion == nil ? .secondary : AppSignal.good)
                    }
                    Spacer()
                    Button(sparkle.availableUpdateVersion == nil ? L("Check for Updates", "检查更新") : L("Update…", "更新…")) { sparkle.checkForUpdates() }
                        .buttonStyle(AppButtonStyle(kind: sparkle.availableUpdateVersion == nil ? .plain : .primary)).disabled(!sparkle.canCheckForUpdates)
                }
                .padding(.vertical, 4)
            }
            SettingsToggle(L("Check for updates automatically", "自动检查更新"), isOn: Binding(get: { sparkle.automaticallyChecksForUpdates }, set: { sparkle.setAutoCheckEnabled($0) }))
            SettingsToggle(L("Show the partner card", "显示合作伙伴卡片"), note: L("A small card at the bottom of the sidebar. Signing up through it supports AIUsage at no extra cost.", "侧边栏底部的小卡片。通过它注册可以支持 AIUsage，价格不变。"), isOn: $settings.showSponsorSpot)
        }
        SettingsGroup(L("Links", "链接")) {
            link(L("What's new", "更新说明"), Self.repository.appendingPathComponent("releases"))
            link(L("Source code", "源代码"), Self.repository)
            link(L("Report a problem", "反馈问题"), Self.repository.appendingPathComponent("issues"))
        }
    }

    private func link(_ title: String, _ url: URL) -> some View {
        Link(destination: url) {
            SettingsRow(title) { Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary) }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
