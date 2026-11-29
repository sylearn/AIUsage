import SwiftUI
import AgentTools

/// 工具库复用全局页面色阶；大面积色彩只用于标识正在查看的工具。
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

struct ToolSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        content.background(AppSurface.card(scheme), in: shape)
            .overlay { shape.strokeBorder(AppStroke.subtle(scheme), lineWidth: 0.7).allowsHitTesting(false) }
    }
}

struct ToolBadge: View {
    let title: String, symbol: String, color: Color
    var body: some View {
        Label(title, systemImage: symbol)
            .font(.caption.weight(.semibold)).fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(color).background(color.opacity(0.12), in: Capsule())
    }
}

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
            // 图案底层：只有插画区域有点阵，不覆盖正文。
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
                    context.fill(Path(ellipseIn: .init(x: point.x-3, y: point.y-2, width: 6, height: 4)), with: .color(.white))
                }
            } else {
                for y: CGFloat in [54, 45, 36] { deck(y, surface, tint) }
                for n: CGFloat in [0, 7, 14] {
                    line([pt(45 + n, 59 + n/2), pt(74 + n, 45 + n/2)], .white.opacity(0.85), 2)
                }
                line([pt(75, 76), pt(87, 70)], tint, 2)
            }
        }.accessibilityHidden(true).allowsHitTesting(false)
    }
}

struct ToolSpotlight: View {
    let tool: LibraryTool
    var body: some View {
        let kind = tool.kind, pale = kind.ink(.dark)
        let base = kind == .mcp ? Color(red: 0.065, green: 0.22, blue: 0.25) : Color(red: 0.20, green: 0.16, blue: 0.30)
        let lift = kind == .mcp ? Color(red: 0.12, green: 0.33, blue: 0.35) : Color(red: 0.32, green: 0.25, blue: 0.45)
        GeometryReader { proxy in
            let art = min(147, proxy.size.width * 0.29)
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Label(kind.rawValue, systemImage: kind.librarySymbol)
                        .font(.caption.weight(.bold)).foregroundStyle(pale)
                    Text(tool.title).font(.system(size: 26, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.white).textSelection(.enabled).help(tool.title)
                    Text(tool.source).font(.caption).foregroundStyle(.white.opacity(0.84)).lineLimit(1)
                        .truncationMode(.middle).help(tool.source).textSelection(.enabled)
                    if !tool.summary.isEmpty && tool.summary != tool.source {
                        Text(L(tool.summary, tool.summaryZh ?? tool.summary))
                            .font(.callout).foregroundStyle(.white.opacity(0.94)).lineLimit(2)
                            .help(L(tool.summary, tool.summaryZh ?? tool.summary))
                    }
                }.padding(.leading, 17).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                ToolEmblem(kind: kind).frame(width: art).padding(.trailing, 6)
            }
        }
        .background(LinearGradient(colors: [base, lift], startPoint: .bottomLeading, endPoint: .topTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct ToolInventoryTile: View {
    let inventory: ToolInventory, loaded: Bool
    @Environment(\.colorScheme) private var scheme
    private var known: Set<ToolAgent> { Set(inventory.entries.map(\.agent)) }
    private var uncertain: Set<ToolAgent> { Set(inventory.notices.map(\.agent)).subtracting(known) }
    var body: some View {
        let agents = ToolAgent.allCases
        let value = !loaded ? "…" : (!uncertain.isEmpty ? "\(known.count)+" : "\(known.count)/\(agents.count)")
        let label = L("Configured clients", "已配置客户端", key: "tool_library.configured_clients")
        let hint = L("Counts clients with at least one visible MCP or skill.", "统计至少有一个可见 MCP 或 Skill 的客户端。")
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(L("On this Mac", "此 Mac 上", key: "tool_library.on_mac")).font(.headline)
                Spacer()
                Image(systemName: "desktopcomputer").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            HStack(spacing: 11) {
                ZStack {
                    ForEach(Array(agents.enumerated()), id: \.element) { index, agent in
                        let selected = known.contains(agent)
                        let unknown = !loaded || uncertain.contains(agent)
                        Circle().trim(from: CGFloat(index)/3 + 0.022, to: CGFloat(index+1)/3 - 0.022)
                            .stroke(selected ? ToolKind.mcp.ink(scheme) : AppStroke.strong(scheme),
                                    style: .init(lineWidth: 4, lineCap: .round, dash: unknown ? [1, 4] : []))
                            .rotationEffect(.degrees(-90))
                    }
                    Text(value).font(.system(size: 14, weight: .bold, design: .rounded)).monospacedDigit()
                }.frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text(label).font(.callout.weight(.medium))
                    Text(loaded ? L("\(inventory.entries.count) entries", "\(inventory.entries.count) 条工具记录") : L("Reading…", "读取中…"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }.padding(15).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).modifier(ToolSurface())
            .help(hint).accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(label)).accessibilityValue(Text(value)).accessibilityHint(Text(hint))
    }
}

struct ToolOperationIsland: View {
    enum Tone { case working, success, warning }
    let message: String, tone: Tone, actionLabel: String?, action: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var solid
    @State private var showDetails = false
    private let ink = Color(red: 0.11, green: 0.14, blue: 0.17)

    var body: some View {
        HStack(spacing: 9) {
            switch tone {
            case .working: ProgressView().controlSize(.small).tint(.white)
            case .success: Image(systemName: "checkmark.circle.fill").foregroundStyle(.mint)
            case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            }
            Text(message).font(.callout.weight(.medium)).foregroundStyle(.white)
                .lineLimit(tone == .warning ? 2 : nil).fixedSize(horizontal: false, vertical: true)
            if tone == .warning {
                Button { showDetails = true } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.plain).foregroundStyle(.white).accessibilityLabel(L("Details", "详情"))
                    .popover(isPresented: $showDetails) {
                        ScrollView { Text(message).textSelection(.enabled).padding(16) }
                            .frame(idealWidth: 320, maxWidth: 380, maxHeight: 240)
                    }
            }
            if let actionLabel {
                Button(action: action) {
                    Text(actionLabel).font(.caption.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 9).padding(.vertical, 4).background(.white.opacity(0.14), in: Capsule())
                }.buttonStyle(.plain)
            }
        }
        .padding(.vertical, 8).padding(.leading, 14).padding(.trailing, 8)
        .background {
            let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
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
        .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.14), lineWidth: 0.6).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.20), radius: 7, y: 3)
        .accessibilityElement(children: .contain)
    }
}
