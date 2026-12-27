import AppKit
import SwiftUI

// MARK: - App Controls
// 全应用共用的控件，每种只留一个。样式取值见 AppDesign。

// MARK: - Page Header

/// 页头：标题、一行结论、右侧操作。
struct AppPageHeader<Actions: View>: View {
    let title: String
    let status: String
    var tone: Color?
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(alignment: .center, spacing: AppSpace.l) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(AppFont.title).lineLimit(1).accessibilityAddTraits(.isHeader)
                HStack(spacing: 7) {
                    if let tone { Circle().fill(tone).frame(width: 7, height: 7).accessibilityHidden(true) }
                    Text(status).font(AppFont.body).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(status)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
            HStack(spacing: AppSpace.s) { actions() }.fixedSize()
        }
    }
}

// MARK: - Buttons

struct AppButtonStyle: ButtonStyle {
    enum Kind { case plain, primary, tinted, quiet }
    var kind = Kind.plain
    var isCompact = false

    func makeBody(configuration: Configuration) -> some View { Surface(configuration: configuration, kind: kind, isCompact: isCompact) }

    private struct Surface: View {
        let configuration: Configuration
        let kind: Kind
        let isCompact: Bool
        @Environment(\.colorScheme) private var scheme
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
            let height: CGFloat = isCompact ? 26 : 30
            configuration.label
                .font(.system(size: isCompact ? 12 : 13, weight: kind == .primary ? .semibold : .medium))
                .foregroundStyle(foreground)
                .lineLimit(1)
                .padding(.horizontal, isCompact ? 10 : 12)
                .frame(minWidth: height, minHeight: height)
                .background(fill, in: shape)
                .overlay(shape.fill(Color.primary.opacity(configuration.isPressed ? 0.12 : (hovered ? 0.06 : 0))))
                .overlay { if kind == .plain { shape.strokeBorder(AppStroke.card(scheme)) } }
                .contentShape(shape)
                .opacity(isEnabled ? 1 : 0.45)
                .onHover { hovered = $0 }
        }

        private var foreground: Color {
            switch kind {
            case .primary: .white
            case .tinted: AppAccent.control(scheme)
            case .plain: AppContent.primary(scheme)
            case .quiet: AppContent.secondary(scheme)
            }
        }

        private var fill: Color {
            switch kind {
            case .primary: AppAccent.control(scheme)
            case .tinted: AppAccent.control(scheme).opacity(scheme == .dark ? 0.24 : 0.13)
            case .plain: AppSurface.card(scheme)
            case .quiet: .clear
            }
        }
    }
}

/// 页头和行内的「更多」菜单按钮。
struct AppMoreMenu<Items: View>: View {
    var isCompact = false
    var label = L("More actions", "更多操作")
    @ViewBuilder let items: () -> Items

    var body: some View {
        Menu { items() } label: { Image(systemName: "ellipsis") }
            .menuStyle(.button).menuIndicator(.hidden)
            .buttonStyle(AppButtonStyle(kind: isCompact ? .quiet : .plain, isCompact: isCompact))
            .fixedSize()
            .help(label).accessibilityLabel(label)
    }
}

// MARK: - Segmented

struct AppSegment<Value: Hashable>: Identifiable {
    let value: Value
    var title: String
    var systemImage: String?
    /// 客户端或服务商图标。
    var providerIcon: String?
    var count: Int?
    var countTint: Color?
    /// 始终只显示图标，标题留给悬停提示和旁白。
    var iconOnly = false
    var id: Value { value }
}

/// 全应用唯一的分段控件。`isCompact` 时没选中的只留图标，用于窄栏。
struct AppSegmented<Value: Hashable>: View {
    let segments: [AppSegment<Value>]
    @Binding var selection: Value
    var isCompact = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 2) { ForEach(segments) { button($0) } }
            .padding(2)
            .background(AppSurface.chip(scheme), in: RoundedRectangle(cornerRadius: AppRadius.control + 1, style: .continuous))
            // 动画只作用于选中块，不带动整页内容。
            .animation(.easeOut(duration: 0.14), value: selection)
            .fixedSize()
    }

    private func button(_ item: AppSegment<Value>) -> some View {
        let selected = item.value == selection
        let hasIcon = item.systemImage != nil || item.providerIcon != nil
        let showsTitle = !item.iconOnly && (!isCompact || selected || !hasIcon)
        return Button { selection = item.value } label: {
            HStack(spacing: 6) {
                if let icon = item.providerIcon { ProviderIconView(icon, size: 13) }
                if let icon = item.systemImage { Image(systemName: icon).font(.system(size: 12, weight: .medium)) }
                if showsTitle { Text(item.title).lineLimit(1) }
                if let count = item.count, showsTitle {
                    Text("\(count)").font(AppFont.number(12, weight: item.countTint == nil ? .medium : .semibold))
                        .foregroundStyle(item.countTint ?? AppContent.tertiary(scheme))
                }
            }
            .font(.system(size: 12, weight: selected ? .semibold : .medium))
            .foregroundStyle(selected ? AppContent.primary(scheme) : AppContent.secondary(scheme))
            .padding(.horizontal, 10).frame(minWidth: 28, minHeight: 26)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: AppRadius.control - 1, style: .continuous)
                        .fill(scheme == .dark ? Color.white.opacity(0.13) : AppSurface.elevated(scheme))
                        .shadow(color: AppShadow.card(scheme), radius: 1.5, y: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.title)
        .accessibilityLabel(item.count.map { "\(item.title) \($0)" } ?? item.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Search

/// 全应用唯一的搜索框，⌘F 聚焦，Esc 清空。
struct AppSearchField: View {
    let prompt: String
    @Binding var text: String
    /// 嵌在列表里的次要搜索框不占用 ⌘F。
    var hasShortcut = true
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
        HStack(spacing: AppSpace.s) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(AppContent.tertiary(scheme))
            TextField(prompt, text: $text).textFieldStyle(.plain).font(AppFont.body).focused($focused).lineLimit(1)
                .onExitCommand { if text.isEmpty { focused = false } else { text = "" } }
            if text.isEmpty {
                if hasShortcut { Text("⌘F").font(AppFont.tick).foregroundStyle(AppContent.tertiary(scheme)).accessibilityHidden(true) }
            } else {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(AppContent.tertiary(scheme)) }
                    .buttonStyle(.plain).help(L("Clear search", "清除搜索")).accessibilityLabel(L("Clear search", "清除搜索"))
            }
        }
        .padding(.horizontal, 9).frame(height: 30)
        .background(AppSurface.card(scheme), in: shape)
        .overlay(shape.strokeBorder(focused ? AppAccent.control(scheme).opacity(0.7) : AppStroke.card(scheme)).allowsHitTesting(false))
        .contentShape(shape)
        .onTapGesture { focused = true }
        .background {
            if hasShortcut { Button("") { focused = true }.keyboardShortcut("f", modifiers: .command).opacity(0).accessibilityHidden(true) }
        }
    }
}

// MARK: - Tag

/// 套餐、类型等静态标注。只有状态需要注意时才给颜色。
struct AppTag: View {
    let text: String
    var tint: Color?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(text).font(.system(size: 11, weight: .medium)).lineLimit(1)
            .foregroundStyle(tint ?? AppContent.secondary(scheme))
            .padding(.horizontal, 6).frame(height: 18)
            .background(tint.map { $0.opacity(scheme == .dark ? 0.2 : 0.12) } ?? AppSurface.chip(scheme),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .fixedSize()
    }
}

// MARK: - Figures

/// 一个指标：标题在上，数字在下。
struct StatFigure: View {
    let title: String
    let value: String
    var isHero = false
    var tint: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(AppFont.note).foregroundStyle(.secondary)
            Text(value).font(isHero ? AppFont.figure : AppFont.number(17)).foregroundStyle(tint ?? .primary)
        }
        .lineLimit(1).fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// 占比条，fraction 在 0 到 1 之间。
struct ShareBar: View {
    let fraction: Double
    let tint: Color
    var height: CGFloat = 5

    var body: some View {
        Canvas { context, size in
            let y = (size.height - height) / 2
            context.fill(Path(roundedRect: CGRect(x: 0, y: y, width: size.width, height: height), cornerRadius: height / 2), with: .color(AppSignal.track))
            guard fraction > 0 else { return }
            let width = max(height, size.width * min(1, fraction))
            context.fill(Path(roundedRect: CGRect(x: 0, y: y, width: width, height: height), cornerRadius: height / 2), with: .color(tint))
        }
        .frame(height: 12).accessibilityHidden(true)
    }
}

/// 页内的空状态：说明为什么是空的，以及怎么会有内容。
struct PanelPlaceholder: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 24, weight: .light)).foregroundStyle(.tertiary).padding(.bottom, 4)
            Text(title).font(AppFont.bodyStrong)
            Text(message).font(AppFont.note).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity, minHeight: 180).padding(.vertical, AppSpace.l)
    }
}
