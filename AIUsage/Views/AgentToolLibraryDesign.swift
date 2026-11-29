import SwiftUI
import AgentTools

/// 工具库沿用 App 的页面色阶与控件语汇（会话页的分段行、图标按钮、8pt 搜索框）；
/// 大面积色彩只留给标识当前工具的身份卡。
extension ToolKind {
    var librarySymbol: String { self == .skill ? "text.book.closed.fill" : "point.3.connected.trianglepath.dotted" }
    func ink(_ scheme: ColorScheme) -> Color {
        if self == .mcp { return scheme == .dark ? Color(red: 0.49, green: 0.87, blue: 0.84) : Color(red: 0.08, green: 0.39, blue: 0.42) }
        return scheme == .dark ? Color(red: 0.81, green: 0.72, blue: 1) : Color(red: 0.40, green: 0.28, blue: 0.66)
    }
}

extension ToolAgent {
    var libraryAsset: String {
        switch self { case .codex: "codex"; case .claude: "claude"; case .openCode: "opencode" }
    }
}

/// 按 App 语言（而非系统区域）连接客户端名称：中文「A、B 和 C」，英文「A, B and C」。
func toolAgentList(_ agents: [ToolAgent]) -> String {
    let names = agents.map(\.rawValue)
    guard let last = names.last, names.count > 1 else { return names.first ?? "" }
    let head = names.dropLast()
    return AppSettings.shared.language == "zh"
        ? head.joined(separator: "、") + " 和 " + last
        : head.joined(separator: ", ") + " and " + last
}

/// 把用户目录缩写成 ~，路径在界面上统一这样显示；完整路径放在悬停提示里。
func toolDisplayPath(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

func toolIssueText(_ issue: LibraryIssue) -> String { L(issue.en, issue.zh) }

struct ToolSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        content.background(AppSurface.card(scheme), in: shape)
            .overlay { shape.strokeBorder(AppStroke.subtle(scheme), lineWidth: 0.7).allowsHitTesting(false) }
    }
}

// MARK: - 分段行

/// 与会话页筛选同一套样式：9pt 轨道，7pt 选中块带轻微投影。
struct ToolSegmentTrack<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        SessionSegmentRow(spacing: 2) { content }
            .padding(3)
            .background(AppSurface.chip(scheme), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

struct ToolSegmentButton<Label: View>: View {
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let label: Label
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) { label }
                .lineLimit(1)
                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? AppContent.primary(scheme) : AppContent.secondary(scheme))
                .padding(.horizontal, 9)
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(AppSurface.elevated(scheme))
                            .shadow(color: AppShadow.card(scheme), radius: 2, y: 1)
                    } else if hovering {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(AppSurface.row(scheme).opacity(0.7))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

// MARK: - 状态

/// 列表与详情共用的状态胶囊。颜色只表达真实状态：托管（品牌青）、需留意（橙）、其余为中性。
struct ToolStatusChip: View {
    enum Tone { case managed, neutral, warning }
    let title: String, symbol: String, tone: Tone
    @Environment(\.colorScheme) private var scheme
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let color = prominence == .increased ? .white : toneColor
        Label(title, systemImage: symbol)
            .labelStyle(ToolChipLabelStyle())
            .font(.system(size: 10.5, weight: .semibold))
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 7).padding(.vertical, 2.5)
            .foregroundStyle(color)
            .background(color.opacity(prominence == .increased ? 0.22 : 0.12), in: Capsule())
    }
}

extension ToolStatusChip {
    fileprivate var toneColor: Color {
        switch tone {
        case .managed: ToolKind.mcp.ink(scheme)
        case .warning: .orange
        case .neutral: AppContent.secondary(scheme)
        }
    }
}

private struct ToolChipLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) { configuration.icon.imageScale(.small); configuration.title }
    }
}

extension ToolInstall {
    /// 状态胶囊：只读原因优先，其次是托管状态。文案与颜色均来自 AgentTools 给出的字段。
    var statusChip: ToolStatusChip {
        if scope != nil { return .init(title: L("Project", "项目级"), symbol: "folder", tone: .neutral) }
        if blocker != nil { return .init(title: L("Read-only", "只读"), symbol: "lock.fill", tone: .neutral) }
        switch state {
        case .managed: return .init(title: L("Managed", "已托管"), symbol: "checkmark.circle.fill", tone: .managed)
        case .external: return .init(title: L("Not managed", "未托管"), symbol: "circle.dashed", tone: .neutral)
        case .modified: return .init(title: L("Modified", "已修改"), symbol: "exclamationmark.triangle.fill", tone: .warning)
        }
    }

    /// 不含任何值的配置摘要，例如「HTTP · api.example.com · 1 个请求头（值已隐藏）」。
    var summaryText: String? {
        if kind == .skill { return summary.description }
        var parts: [String] = []
        if let transport = summary.transport { parts.append(transport.rawValue) }
        if let endpoint = summary.endpoint { parts.append(endpoint) }
        if summary.arguments > 0 { parts.append(L("\(summary.arguments) arguments", "\(summary.arguments) 个参数")) }
        if summary.environment > 0 { parts.append(L("\(summary.environment) environment variables", "\(summary.environment) 个环境变量")) }
        if summary.headers > 0 { parts.append(L("\(summary.headers) headers", "\(summary.headers) 个请求头")) }
        guard !parts.isEmpty else { return nil }
        let hidden = summary.environment + summary.headers > 0 ? L(" (values hidden)", "（值已隐藏）") : ""
        return parts.joined(separator: " · ") + hidden
    }
}

// MARK: - 列表行

struct ToolListRow: View {
    let kind: ToolKind, title: String, subtitle: String
    var chip: ToolStatusChip? = nil
    var tag: String? = nil
    @Environment(\.colorScheme) private var scheme
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let selected = prominence == .increased
        let tint = selected ? Color.white : kind.ink(scheme)
        HStack(spacing: 9) {
            Image(systemName: kind.librarySymbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 26)
                .foregroundStyle(tint)
                .background(tint.opacity(selected ? 0.18 : 0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if let chip { chip }
            if let tag {
                Text(tag).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text([title, kind.rawValue, subtitle, chip?.title, tag].compactMap { $0 }.joined(separator: ", ")))
    }
}

// MARK: - 身份卡

/// 矢量图案以等距视图表现 MCP 接口和 Skill 文稿；不代表实时连接状态。
private struct ToolEmblem: View {
    let kind: ToolKind
    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / 148, size.height / 130)
            context.translateBy(x: (size.width - 148 * scale) / 2, y: (size.height - 130 * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            let tint = kind.ink(.dark)
            func line(_ points: [CGPoint], _ color: Color, _ width: CGFloat = 1) {
                guard let first = points.first else { return }
                var p = Path(); p.move(to: first)
                for point in points.dropFirst() { p.addLine(to: point) }
                context.stroke(p, with: .color(color), style: .init(lineWidth: width, lineCap: .round, lineJoin: .round))
            }
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { .init(x: x, y: y) }
            func deck(_ y: CGFloat, _ fill: Color, _ edge: Color) {
                let points = [pt(18, y + 23), pt(72, y - 4), pt(128, y + 22), pt(74, y + 50)]
                var p = Path(); p.addLines(points); p.closeSubpath()
                context.fill(p, with: .color(fill)); context.stroke(p, with: .color(edge), style: .init(lineWidth: 1.4, lineJoin: .round))
            }
            for x in stride(from: 6, to: 148, by: 10) {
                for y in stride(from: 3, to: 130, by: 10) {
                    context.fill(Path(ellipseIn: CGRect(x: CGFloat(x), y: CGFloat(y), width: 1.4, height: 1.4)), with: .color(tint.opacity(0.36)))
                }
            }
            let surface = kind == .mcp ? Color(red: 0.10, green: 0.32, blue: 0.35) : Color(red: 0.29, green: 0.24, blue: 0.41)
            if kind == .mcp {
                for i in 0..<4 {
                    let x = CGFloat(i) * 12
                    line([pt(22 + x, 72 + x / 2), pt(9 + x, 79 + x / 2), pt(9 + x, 85 + x / 2)], tint.opacity(0.8), 2)
                    line([pt(84 + x, 95 - x / 2), pt(94 + x, 100 - x / 2), pt(101 + x, 97 - x / 2)], tint.opacity(0.8), 2)
                }
                deck(48, surface, tint.opacity(0.75)); deck(37, surface, tint)
                line([pt(44, 61), pt(57, 55), pt(69, 61), pt(85, 53), pt(99, 60)], .white.opacity(0.95), 2.3)
                for point in [pt(43, 61), pt(70, 61), pt(99, 60)] {
                    context.fill(Path(ellipseIn: .init(x: point.x - 3, y: point.y - 2, width: 6, height: 4)), with: .color(.white))
                }
            } else {
                for y: CGFloat in [54, 45, 36] { deck(y, surface, tint) }
                for n: CGFloat in [0, 7, 14] {
                    line([pt(45 + n, 59 + n / 2), pt(74 + n, 45 + n / 2)], .white.opacity(0.85), 2)
                }
                line([pt(75, 76), pt(87, 70)], tint, 2)
            }
        }
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}

/// 详情栏顶部的紧凑身份卡：类型、名称、来源与一句说明。
struct ToolIdentityCard: View {
    let kind: ToolKind, title: String, caption: String
    var summary: String? = nil
    var trailing: String? = nil

    var body: some View {
        let pale = kind.ink(.dark)
        let base = kind == .mcp ? Color(red: 0.065, green: 0.22, blue: 0.25) : Color(red: 0.20, green: 0.16, blue: 0.30)
        let lift = kind == .mcp ? Color(red: 0.12, green: 0.33, blue: 0.35) : Color(red: 0.32, green: 0.25, blue: 0.45)
        HStack(alignment: .center, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Label(kind.rawValue, systemImage: kind.librarySymbol)
                        .font(.system(size: 11, weight: .bold)).foregroundStyle(pale)
                    if let trailing {
                        Text(trailing).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.78))
                    }
                }
                Text(title).font(.system(size: 21, weight: .semibold)).foregroundStyle(.white)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(title)
                Text(caption).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.82))
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(caption)
                if let summary, !summary.isEmpty {
                    Text(summary).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.94))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true).help(summary)
                        .padding(.top, 2)
                }
            }
            .padding(.leading, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            ToolEmblem(kind: kind).frame(width: 104, height: 84).padding(.trailing, 8)
        }
        .frame(minHeight: 96)
        .fixedSize(horizontal: false, vertical: true)
        .background(LinearGradient(colors: [base, lift], startPoint: .bottomLeading, endPoint: .topTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 操作浮层

struct ToolOperationIsland: View {
    enum Tone { case working, success, warning }
    let message: String, tone: Tone, actionLabel: String?, action: () -> Void
    var secondaryLabel: String? = nil
    var secondaryAction: () -> Void = {}
    @Environment(\.accessibilityReduceTransparency) private var solid
    @State private var showDetails = false
    private let ink = Color(red: 0.11, green: 0.14, blue: 0.17)

    var body: some View {
        HStack(spacing: 9) {
            switch tone {
            case .working: ProgressView().controlSize(.small).tint(.white)
            case .success: Image(systemName: "checkmark.circle.fill").foregroundStyle(.mint).accessibilityHidden(true)
            case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow).accessibilityHidden(true)
            }
            Text(message).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white)
                .lineLimit(tone == .warning ? 2 : 3).fixedSize(horizontal: false, vertical: true)
            if tone == .warning {
                Button { showDetails = true } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.plain).foregroundStyle(.white).accessibilityLabel(L("Details", "详情"))
                    .popover(isPresented: $showDetails) {
                        ScrollView { Text(message).textSelection(.enabled).padding(16) }
                            .frame(idealWidth: 320, maxWidth: 380, maxHeight: 240)
                    }
            }
            if let secondaryLabel { capsule(secondaryLabel, action: secondaryAction) }
            if let actionLabel { capsule(actionLabel, action: action) }
        }
        .padding(.vertical, 8).padding(.leading, 14).padding(.trailing, 8)
        .background {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            if solid { shape.fill(ink) }
            else if #available(macOS 26, *) {
                // 深色衬底在材质之上：窗口失焦或离屏渲染时，白字仍保持对比度。
                ZStack {
                    Color.clear.glassEffect(.regular, in: shape)
                    shape.fill(ink.opacity(0.93)).padding(0.5)
                }
            } else {
                shape.fill(.regularMaterial).overlay { shape.fill(ink.opacity(0.94)) }
            }
        }
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 0.6).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.20), radius: 7, y: 3)
        .accessibilityElement(children: .contain)
    }

    private func capsule(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 9).padding(.vertical, 4).background(.white.opacity(0.14), in: Capsule())
        }.buttonStyle(.plain)
    }
}

/// 中文「万」、英文 K/M 的紧凑数量，用于在线目录的安装量。
func toolCompactCount(_ value: Int) -> String {
    if AppSettings.shared.language == "zh" {
        if value >= 10_000 { return String(format: value >= 100_000 ? "%.0f万" : "%.1f万", Double(value) / 10_000) }
        return "\(value)"
    }
    if value >= 1_000_000 { return String(format: "%.1fM", Double(value) / 1_000_000) }
    if value >= 1_000 { return String(format: "%.0fK", Double(value) / 1_000) }
    return "\(value)"
}
