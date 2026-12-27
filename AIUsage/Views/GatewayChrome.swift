import SwiftUI

/// 代理和重置卡界面里的小标签。新界面用 AppTag。
struct GatewayQuietBadge: View {
    let text: String
    var tint: Color = .secondary
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint == .secondary ? AppContent.secondary(colorScheme) : tint)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                (tint == .secondary ? AppSurface.chip(colorScheme) : tint.opacity(colorScheme == .dark ? 0.18 : 0.12)),
                in: Capsule()
            )
            .accessibilityLabel(text)
    }
}
