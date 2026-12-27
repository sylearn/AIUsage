import AgentTools
import SwiftUI

// MARK: - 工具库共用的零件

extension ToolKind {
    var librarySymbol: String { self == .skill ? "book.closed" : "point.3.connected.trianglepath.dotted" }
    var libraryTitle: String { self == .skill ? L("Skill", "技能") : "MCP" }
}

extension ToolAgent {
    var libraryAsset: String {
        switch self { case .codex: "codex"; case .claude: "claude"; case .openCode: "opencode"; case .harness: "dsh"
        case .pi: "pi"; case .openClaw: "openclaw"; case .hermes: "hermes" }
    }
}

/// 按 App 语言（而非系统区域）连接客户端名称：中文「A、B 和 C」，英文「A, B and C」。
func toolAgentList(_ agents: [ToolAgent]) -> String {
    let names = agents.map(\.rawValue)
    guard let last = names.last, names.count > 1 else { return names.first ?? "" }
    let head = names.dropLast()
    return AppSettings.shared.language == "zh" ? head.joined(separator: "、") + " 和 " + last : head.joined(separator: ", ") + " and " + last
}

/// 把用户目录缩写成 ~，路径在界面上统一这样显示；完整路径放在悬停提示里。
func toolDisplayPath(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

func toolIssueText(_ issue: LibraryIssue) -> String { L(issue.en, issue.zh) }

func toolErrorText(_ error: Error) -> String { (error as? LibraryIssue).map(toolIssueText) ?? error.localizedDescription }

/// 中文「万」、英文 K/M 的紧凑数量，用于在线目录的安装量。
func toolCompactCount(_ value: Int) -> String {
    if AppSettings.shared.language == "zh" {
        return value >= 10_000 ? String(format: value >= 100_000 ? "%.0f 万" : "%.1f 万", Double(value) / 10_000) : "\(value)"
    }
    if value >= 1_000_000 { return String(format: "%.1fM", Double(value) / 1_000_000) }
    return value >= 1_000 ? String(format: "%.0fK", Double(value) / 1_000) : "\(value)"
}

/// 同名的 MCP 或技能合成一个工具；它可能装在好几个客户端里。
struct ToolGroup: Identifiable, Equatable {
    let kind: ToolKind
    let name: String
    /// 每个物理位置一项。
    let installs: [ToolInstall]
    var id: String { "\(kind.rawValue)/\(name)" }

    static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.installs.map(\.id) == b.installs.map(\.id) && a.installs.map(\.state) == b.installs.map(\.state)
    }

    /// 用户级的位置；项目级的只在详情里列出。
    var shared: [ToolInstall] { installs.filter { $0.scope == nil } }
    var projects: [ToolInstall] { installs.filter { $0.scope != nil } }
    var readers: Set<ToolAgent> { Set(installs.flatMap(\.readers)) }
    /// 复制到别处或显示说明时取用的那一份：优先能照抄的。
    var primary: ToolInstall { shared.min { $0.copyCost < $1.copyCost } ?? installs[0] }
    var usageKey: ToolUsageIndex.Key { ToolUsageIndex.Key(primary) }

    func install(for agent: ToolAgent) -> ToolInstall? { shared.first { $0.agent == agent } ?? shared.first { $0.readers.contains(agent) } }

    static func build(_ inventory: ToolInventory) -> [ToolGroup] {
        var groups: [String: [ToolInstall]] = [:]
        for item in inventory.locations { groups["\(item.kind.rawValue)/\(item.name)", default: []].append(item) }
        return groups.values.map { ToolGroup(kind: $0[0].kind, name: $0[0].name, installs: $0) }
    }
}

private extension ToolInstall {
    var copyCost: Int { summary.environment + summary.headers }
}

/// 装有这个工具的客户端图标。每个客户端占固定的位置，上下行能对齐比较。
struct ToolClientIcons: View {
    let readers: Set<ToolAgent>
    let columns: [ToolAgent]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(columns) { agent in
                if readers.contains(agent) { ProviderIconView(agent.libraryAsset, size: 14) } else { Color.clear.frame(width: 14, height: 14) }
            }
        }
        .help(toolAgentList(columns.filter(readers.contains)))
        .accessibilityElement(children: .ignore).accessibilityLabel(toolAgentList(columns.filter(readers.contains)))
    }
}

/// 操作进行中、完成或出错时浮在底部的一行。
struct ToolToast: View {
    enum Tone { case working, done, failed }
    let message: String
    let tone: Tone
    var action: (title: String, run: () -> Void)?
    var close: (() -> Void)?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous)
        HStack(spacing: 10) {
            switch tone {
            case .working: ProgressView().controlSize(.small)
            case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(AppSignal.good)
            case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(AppSignal.fast)
            }
            Text(message).font(AppFont.body).lineLimit(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let action { Button(action.title, action: action.run).buttonStyle(AppButtonStyle(kind: .tinted, isCompact: true)) }
            if let close {
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).help(L("Dismiss", "关闭")).accessibilityLabel(L("Dismiss", "关闭"))
            }
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8).frame(minHeight: 44)
        .background(AppSurface.floatingPanel(scheme), in: shape)
        .overlay(shape.strokeBorder(AppStroke.card(scheme)).allowsHitTesting(false))
        .shadow(color: AppShadow.floatingPanel(scheme), radius: 14, y: 5)
        .frame(maxWidth: 560)
        .accessibilityElement(children: .contain)
    }
}
