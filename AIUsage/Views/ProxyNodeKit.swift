import AppKit
import SwiftUI

// MARK: - Proxy Node Kit
// 各客户端的代理页与 API 提供商页共用的界面部件。
// 页面顺序统一为：页头 → 告警 → 路由 → 概览 → 节点 → 低频设置。
// 各页只描述数据与动作；颜色、间距和状态语义都在这里定义。

/// 品牌色在浅色模式下单独取值，保证文字对比度。
enum ProxyTint {
    static let codex = dynamic(light: (0.27, 0.38, 0.80), dark: (0.50, 0.61, 1.00))
    static let anthropic = dynamic(light: (0.70, 0.31, 0.18), dark: (0.91, 0.55, 0.42))
    static let openAI = dynamic(light: (0.05, 0.45, 0.32), dark: (0.36, 0.80, 0.62))
    static let openCode = dynamic(light: (0.02, 0.47, 0.43), dark: (0.25, 0.85, 0.77))
    static let antigravity = dynamic(light: (0.06, 0.48, 0.70), dark: (0.36, 0.76, 0.96))
    static let gemini = dynamic(light: (0.50, 0.22, 0.68), dark: (0.84, 0.61, 1.00))
    static let speed = dynamic(light: (0.00, 0.44, 0.48), dark: (0.28, 0.82, 0.86))
    static let harness = dynamic(light: (0.20, 0.36, 0.86), dark: (0.46, 0.60, 1.00))
    static let pi = dynamic(light: (0.35, 0.41, 0.06), dark: (0.74, 0.80, 0.36))
    static let openClaw = dynamic(light: (0.70, 0.12, 0.17), dark: (0.97, 0.48, 0.50))
    static let hermes = dynamic(light: (0.52, 0.38, 0.02), dark: (0.89, 0.75, 0.33))

    fileprivate static func dynamic(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
}

/// 图表里区分客户端的颜色。与界面强调色分开：堆叠图里相邻两色必须拉得开，色觉障碍下也分得清；
/// 顺序与 `SourceFamily.ledgerFamilies` 一致。
enum ChartTint {
    static let codex = ProxyTint.dynamic(light: (0.478, 0.310, 0.788), dark: (0.604, 0.482, 0.918))
    static let claude = ProxyTint.dynamic(light: (0.761, 0.329, 0.184), dark: (0.851, 0.439, 0.306))
    static let openCode = ProxyTint.dynamic(light: (0.043, 0.541, 0.478), dark: (0.122, 0.659, 0.596))
    static let harness = ProxyTint.dynamic(light: (0.184, 0.420, 0.922), dark: (0.298, 0.525, 0.961))
    static let pi = ProxyTint.dynamic(light: (0.490, 0.541, 0.118), dark: (0.596, 0.639, 0.173))
    static let openClaw = ProxyTint.dynamic(light: (0.639, 0.078, 0.184), dark: (0.788, 0.188, 0.310))
    static let hermes = ProxyTint.dynamic(light: (0.671, 0.514, 0.063), dark: (0.741, 0.604, 0.141))
    static let antigravity = ProxyTint.dynamic(light: (0.722, 0.278, 0.561), dark: (0.824, 0.404, 0.659))

    /// 当文字用时加深（浅色）或提亮（深色），八种颜色在卡片上的对比度都不低于 4.5。
    static func text(_ color: Color) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            var result = NSColor(color)
            appearance.performAsCurrentDrawingAppearance {
                let base = NSColor(color).usingColorSpace(.sRGB) ?? result
                result = base.blended(withFraction: isDark ? 0.3 : 0.2, of: isDark ? .white : .black) ?? base
            }
            return result
        })
    }
}

// MARK: - Page Scaffold

/// 四个代理页的滚动容器：统一内容宽度、间距与键盘快捷键。
struct ProxyPageScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(spacing: 14) { content() }
                .frame(maxWidth: 1080)
                .padding(20)
                .frame(maxWidth: .infinity)
        }
    }
}

struct ProxyRouteStatus: Equatable {
    enum Phase { case live, pending, idle, failed }
    let phase: Phase
    let text: String

    var color: Color {
        switch phase {
        case .live: .green
        case .pending: .orange
        case .idle: .secondary
        case .failed: .red
        }
    }
}

/// 页头回答一个问题：这个客户端现在连到哪里。
struct ProxyPageHeader<Actions: View>: View {
    var icon: String?
    let title: String
    let status: ProxyRouteStatus
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 12) {
            if let icon {
                ProviderIconView(icon, size: 34).frame(width: 38, height: 38).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                HStack(spacing: 6) {
                    Circle().fill(status.color).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text(status.text).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(status.text)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 12)
            HStack(spacing: 8) { actions() }.fixedSize()
        }
        .padding(.horizontal, 2)
        .padding(.bottom, 2)
    }
}

/// 页头按钮统一外观，不随系统版本在圆角矩形与胶囊之间变化。
struct ProxyToolbarButtonStyle: ButtonStyle {
    var isPrimary = false

    func makeBody(configuration: Configuration) -> some View { Surface(configuration: configuration, isPrimary: isPrimary) }

    private struct Surface: View {
        let configuration: Configuration
        let isPrimary: Bool
        @Environment(\.colorScheme) private var scheme
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
            configuration.label
                .font(.system(size: 13, weight: isPrimary ? .semibold : .medium))
                .foregroundStyle(isPrimary ? Color.white : AppContent.primary(scheme))
                .padding(.horizontal, 12).frame(minWidth: 32, minHeight: 32)
                .background(isPrimary ? AppAccent.control(scheme) : AppSurface.card(scheme), in: shape)
                .overlay(shape.fill(Color.primary.opacity(configuration.isPressed ? 0.12 : (hovered ? 0.05 : 0))))
                .overlay(shape.strokeBorder(isPrimary ? Color.white.opacity(0.12) : AppStroke.card(scheme)))
                .contentShape(shape)
                .opacity(isEnabled ? 1 : 0.45)
                .onHover { hovered = $0 }
        }
    }
}

/// 页头主按钮，四页统一响应 ⌘N。
struct ProxyNewNodeButton: View {
    var title = L("New Node", "新建节点")
    var isDisabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) { Label(title, systemImage: "plus") }
            .buttonStyle(ProxyToolbarButtonStyle(isPrimary: true))
            .keyboardShortcut("n", modifiers: .command)
            .disabled(isDisabled)
            .help(title + "  ⌘N")
    }
}

/// 导入、导出、配置文件等低频操作统一收进这里。
struct ProxyMoreMenu<Items: View>: View {
    var isBusy = false
    @ViewBuilder let items: () -> Items

    var body: some View {
        Menu { items() } label: {
            if isBusy { ProgressView().controlSize(.small) }
            else { Image(systemName: "ellipsis") }
        }
        .menuStyle(.button).menuIndicator(.hidden)
        .buttonStyle(ProxyToolbarButtonStyle())
        .fixedSize()
        .help(L("Import, export and more", "导入、导出与更多操作"))
        .accessibilityLabel(L("More actions", "更多操作"))
    }
}

enum ProxySectionHeaderMetrics {
    static let searchThreshold = 6
}

/// 列表标题。条目较多时才出现搜索框，⌘F 聚焦。
struct ProxySectionHeader<Trailing: View>: View {
    let title: String
    var count: Int?
    var search: Binding<String>?
    @ViewBuilder var trailing: () -> Trailing
    @FocusState private var focused: Bool

    private var showsSearch: Bool {
        guard let search else { return false }
        return (count ?? 0) >= ProxySectionHeaderMetrics.searchThreshold || !search.wrappedValue.isEmpty
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            if let count {
                Text("\(count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            trailing()
            if showsSearch, let search { searchField(search) }
        }
        .frame(minHeight: 28)
        .padding(.horizontal, 4)
        .padding(.top, 6)
    }

    private func searchField(_ text: Binding<String>) -> some View {
        HStack(spacing: 6) {
            Button { focused = true } label: { Image(systemName: "magnifyingglass").foregroundStyle(.secondary) }
                .buttonStyle(.plain).keyboardShortcut("f", modifiers: .command)
                .accessibilityLabel(L("Search nodes", "搜索节点"))
            TextField(L("Name, address or model", "名称、地址或模型"), text: text)
                .textFieldStyle(.plain).focused($focused)
                .onExitCommand { text.wrappedValue = ""; focused = false }
            if !text.wrappedValue.isEmpty {
                Button { text.wrappedValue = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel(L("Clear search", "清除搜索"))
            }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .frame(width: 220, height: 28)
        .background(Color.primary.opacity(0.05), in: Capsule())
        .overlay(Capsule().strokeBorder(focused ? Color.accentColor.opacity(0.6) : .clear))
    }
}

extension ProxySectionHeader where Trailing == EmptyView {
    init(title: String, count: Int? = nil, search: Binding<String>? = nil) {
        self.init(title: title, count: count, search: search, trailing: { EmptyView() })
    }
}

struct ProxyNoMatches: View {
    let clear: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Text(L("No matching nodes", "没有匹配的节点")).foregroundStyle(.secondary)
            Button(L("Clear search", "清除搜索"), action: clear).buttonStyle(.link)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, minHeight: 72)
    }
}

// MARK: - Notice

/// 需要用户处理的异常。常态信息不使用横幅。
struct ProxyNotice<Trailing: View>: View {
    let icon: String
    let tint: Color
    let title: String
    let message: String
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon).font(.system(size: 16)).foregroundStyle(tint).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.semibold))
                Text(message).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) { trailing() }.controlSize(.small).fixedSize()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(scheme == .dark ? 0.12 : 0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint.opacity(0.24)))
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Common Config

/// 三套客户端的「通用配置」入口共用一行，放在节点列表之后。
struct ProxyCommonConfigRow: View {
    let summary: String
    let isOn: Binding<Bool>
    let edit: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.badge.gearshape")
                .font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary).frame(width: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(L("Common Config", "通用配置")).font(.system(size: 13, weight: .semibold))
                Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            Button(L("Edit…", "编辑…"), action: edit).controlSize(.small)
            Toggle(L("Merge common config", "合并通用配置"), isOn: isOn)
                .labelsHidden()
                .toggleStyle(ProxyActivationToggleStyle(brandColor: .accentColor, isBusy: false))
                .help(L("Merge into every node when applied", "接入节点时合并到客户端配置"))
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(AppSurface.card(scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(AppStroke.card(scheme)))
    }
}

// MARK: - Empty State

struct ProxyEmptyState<Actions: View>: View {
    let icon: String
    let title: String
    let message: String
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(spacing: 12) {
            ProviderIconView(icon, size: 44).accessibilityHidden(true)
            Text(title).font(.title3.weight(.semibold))
            Text(message).font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 440)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) { actions() }.buttonStyle(ProxyToolbarButtonStyle()).padding(.top, 6)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
