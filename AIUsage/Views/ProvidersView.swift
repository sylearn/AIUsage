import QuotaBackend
import SwiftUI

/// API 提供商页的外壳：搜索、新增和列表。订阅账号在 SubscriptionsView。
struct ProvidersView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var searchText = ""
    /// 「新增」按钮在这里，编辑器在 APIProviderListView。
    @State private var requestNew = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ProviderSearchControl(placeholder: L("Search API providers...", "搜索 API 提供商..."), text: $searchText)
                    .frame(maxWidth: .infinity)
                Button { requestNew = true } label: {
                    ProviderActionLabel(title: L("New API Provider", "新增 API 提供商"), systemImage: "plus", style: .primary, minWidth: 120)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("n", modifiers: .command)
            }
            .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 12)
            .background(AppSurface.toolbar(colorScheme))
            Divider()
            APIProviderListView(searchText: searchText, requestNew: $requestNew, onClearSearch: { searchText = "" })
        }
        .background(AppSurface.page(colorScheme))
    }
}

struct ProviderEditorTarget: Identifiable {
    let providerId: String
    var id: String { providerId }
}

struct ProviderSearchControl: View {
    let placeholder: String
    @Binding var text: String
    var height: CGFloat = 34

    @Environment(\.colorScheme) private var colorScheme

    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Button { focused = true } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel(placeholder)

            TextField(placeholder, text: $text)
                .focused($focused)
                .textFieldStyle(.plain)
                .lineLimit(1)

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(L("Clear Search", "清空搜索"))
            }
        }
        .padding(.horizontal, 11)
        .frame(height: height)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AppSurface.elevated(colorScheme).opacity(colorScheme == .dark ? 0.82 : 1))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color(nsColor: .separatorColor).opacity(colorScheme == .dark ? 0.38 : 0.55), lineWidth: 0.5)
        )
    }
}

struct ProviderActionLabel: View {
    enum Style {
        case primary
        case secondary
    }

    let title: String
    let systemImage: String
    var style: Style = .secondary
    var minWidth: CGFloat?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 14)

            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(foregroundColor)
        .padding(.horizontal, 11)
        .frame(minWidth: minWidth, minHeight: 32)
        .background(backgroundShape)
        .overlay(borderShape)
        .opacity(isEnabled ? 1 : 0.56)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { isHovered = $0 }
        .help(title)
    }

    private var foregroundColor: Color {
        switch style {
        case .primary:
            return .white
        case .secondary:
            return .primary
        }
    }

    private var backgroundShape: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(backgroundColor)
    }

    private var borderShape: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .stroke(borderColor, lineWidth: 0.5)
    }

    private var backgroundColor: Color {
        switch style {
        case .primary:
            return isEnabled
                ? Color.accentColor.opacity(isHovered ? 0.92 : 1.0)
                : Color.accentColor.opacity(0.46)
        case .secondary:
            if colorScheme == .dark {
                return Color.white.opacity(isHovered ? 0.105 : 0.075)
            }
            return Color.primary.opacity(isHovered ? 0.070 : 0.045)
        }
    }

    private var borderColor: Color {
        switch style {
        case .primary:
            return Color.white.opacity(colorScheme == .dark ? 0.18 : 0.12)
        case .secondary:
            return Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08)
        }
    }
}
