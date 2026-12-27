import AppKit
import SwiftUI

// MARK: - App Design
// 全应用共用的尺寸、字号和状态色。新界面只从这里取值，不再各页自定。
// 表面、描边和正文颜色仍在 AppSurfaceTokens；客户端品牌色在 ProxyTint。

enum AppRadius {
    static let control: CGFloat = 8
    static let row: CGFloat = 10
    static let panel: CGFloat = 14
}

enum AppSpace {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
    static let page: CGFloat = 28
}

enum AppFont {
    static let figure = Font.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit()
    static let title = Font.system(size: 22, weight: .bold)
    static let heading = Font.system(size: 16, weight: .bold)
    static let body = Font.system(size: 13)
    static let bodyStrong = Font.system(size: 13, weight: .semibold)
    static let note = Font.system(size: 12)
    static let tick = Font.system(size: 11)

    /// 数字统一用圆体等宽，上下行能对齐比较。
    static func number(_ size: CGFloat = 13, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded).monospacedDigit()
    }
}

/// 状态色。正常不上色，颜色只留给需要注意的地方。
enum AppSignal {
    static let fast = dynamic(light: 0x96590B, dark: 0xF0B049)
    static let short = dynamic(light: 0xBF3327, dark: 0xFF7B6E)
    static let good = dynamic(light: 0x1F7A45, dark: 0x6CCB8F)
    /// 余量条够用时的绿色。
    static let enough = dynamic(light: 0x26894F, dark: 0x4CC27A)
    /// 余量条偏快时的黄色。浅色下比文字用的 `fast` 亮，否则发棕。
    static let fastBar = dynamic(light: 0xB36E0A, dark: 0xF0B049)
    /// 不表示好坏的图形。
    static let meter = dynamic(light: 0x54627A, dark: 0xC9CDD6)
    static let track = dynamic(light: 0xDDE4ED, dark: 0x3A3B42)

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

extension View {
    /// 面板：一层卡片色加描边，不用阴影。
    func appPanel(radius: CGFloat = AppRadius.panel) -> some View { modifier(AppPanel(radius: radius)) }
}

private struct AppPanel: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(AppSurface.card(scheme), in: shape)
            .overlay(shape.strokeBorder(AppStroke.subtle(scheme)).allowsHitTesting(false))
    }
}
