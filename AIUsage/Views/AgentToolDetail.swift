import AgentTools
import AppKit
import SwiftUI

// MARK: - 已安装工具的详情

struct InstalledToolDetail: View {
    let group: ToolGroup
    let clients: [ToolAgent]
    let inventory: ToolInventory
    let version: Int
    let usage: ToolUsageIndex.Usage?
    let hasUsage: Bool
    let isWorking: Bool
    let install: (LibraryTool, ToolAgent) -> Void
    let remove: (ToolInstall) -> Void
    @State private var tool: LibraryTool?
    @State private var targets: [ToolTarget] = []
    /// 不能照抄到别的客户端的原因。
    @State private var copyIssue: LibraryIssue?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ToolDetailPage(kind: group.kind, title: group.name, summary: group.kind == .skill ? group.primary.summary.description : nil) {
            AppMoreMenu {
                ForEach(group.installs, id: \.location) { item in
                    Button(L("Show in Finder: \(toolDisplayPath(item.path))", "在访达中显示：\(toolDisplayPath(item.path))"), systemImage: "folder") { reveal(item.path) }
                }
                Button(L("Copy Name", "拷贝名称"), systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(group.name, forType: .string)
                }
            }
        } content: {
            ToolClientSection(title: L("Where it's on", "在哪些客户端启用"), rows: rows, sharing: sharing, isWorking: isWorking, style: .toggle)
            activity
            if !group.projects.isEmpty { projects }
            source
        }
        .task(id: version) { await load() }
    }

    private func load() async {
        let next: LibraryTool, issue: LibraryIssue?
        do { next = try await ToolLibrary.shared.template(for: group.primary); issue = nil } catch {
            next = LibraryTool(group.name, title: group.name, summary: "", source: group.primary.path, kind: group.kind, payload: .unavailable(""))
            issue = error as? LibraryIssue
        }
        let result = await ToolLibrary.shared.targets(for: next, in: inventory)
        guard !Task.isCancelled else { return }
        tool = next; copyIssue = issue; targets = result
    }

    private var rows: [ToolClientRow] {
        clients.map { agent in
            let target = targets.first { $0.agent == agent }, count = usage?.clients[agent.callSourceKind] ?? 0
            let note = hasUsage && count > 0 ? L("\(formatNumber(count)) calls in 30 days", "近 30 天 \(formatNumber(count)) 次") : nil
            if let item = group.install(for: agent) {
                return .init(agent: agent, path: item.path, note: note, isOn: true, blocker: item.blocker.map(toolIssueText)) { remove(item) }
            }
            let blocker: String? = switch target?.action {
            case .unavailable(let reason): toolIssueText(copyIssue ?? reason)
            case nil: ""
            default: nil
            }
            return .init(agent: agent, path: target?.path ?? "", note: nil, isOn: false, blocker: blocker) { if let tool { install(tool, agent) } }
        }
    }

    /// 几个客户端读同一个目录时，开关会一起变，先说清楚。
    private var sharing: String? {
        guard let item = group.shared.first(where: { $0.readers.filter(clients.contains).count > 1 }) else { return nil }
        return L("\(toolAgentList(item.readers.filter(clients.contains))) share one folder", "\(toolAgentList(item.readers.filter(clients.contains))) 共用一个目录")
    }

    @ViewBuilder
    private var activity: some View {
        if hasUsage {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(L("Last 30 days", "近 30 天")).font(AppFont.bodyStrong).accessibilityAddTraits(.isHeader)
                    if let usage, usage.recent > 0 { Text(L("\(formatNumber(usage.recent)) calls", "\(formatNumber(usage.recent)) 次调用")).font(AppFont.number(13, weight: .medium)).foregroundStyle(.secondary) }
                    Spacer(minLength: 0)
                    if usage != nil {
                        Button(L("View in Call Analytics", "在调用分析中查看")) {
                            CallAnalyticsStore.shared.reveal = group.usageKey
                            AppState.shared.selectedSection = .callAnalytics
                        }
                        .buttonStyle(.link).font(AppFont.note)
                    }
                }
                if let usage, usage.recent > 0 {
                    TrendBars(values: usage.daily.map(Double.init), tint: AppAccent.control(scheme)).frame(height: 56)
                } else {
                    Text(usage.map { L("No calls. Last used \(Self.date($0.lastUsed)).", "没有调用，上次使用是 \(Self.date($0.lastUsed))。") } ?? L("No calls on record.", "没有调用记录。"))
                        .font(AppFont.body).foregroundStyle(.secondary)
                }
            }
        }
    }

    private static func date(_ date: Date) -> String { date.formatted(.dateTime.year().month().day().locale(UsageChart.locale)) }

    private var projects: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Only in these projects", "只在这些项目中")).font(AppFont.bodyStrong).accessibilityAddTraits(.isHeader)
            ForEach(group.projects, id: \.location) { item in
                HStack(spacing: 8) {
                    ProviderIconView(item.agent.libraryAsset, size: 15)
                    Text(toolDisplayPath(item.scope ?? "")).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                }
                .help(item.blocker.map(toolIssueText) ?? "")
            }
        }
    }

    private var source: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Source", "来源", key: "tool_library.source")).font(AppFont.bodyStrong).accessibilityAddTraits(.isHeader)
            HStack(spacing: 16) {
                if let connection = connection { Text(connection) }
                Text(origin).textSelection(.enabled)
                Button(L("Show in Finder", "在访达中显示", key: "tool_library.reveal")) { reveal(group.primary.path) }.buttonStyle(.link).foregroundStyle(.link)
            }
            .font(AppFont.note).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
    }

    private var origin: String {
        let item = group.primary
        guard item.state == .managed, !item.adopted, let source = item.source else { return L("Already on this Mac", "本机已有") }
        return L("Installed by AIUsage from \(toolDisplayPath(source))", "由 AIUsage 从 \(toolDisplayPath(source)) 安装")
    }

    /// MCP 的连接方式，只给个数，不显示值。
    private var connection: String? {
        guard group.kind == .mcp else { return nil }
        let summary = group.primary.summary
        var parts = [summary.transport?.rawValue, summary.endpoint].compactMap { $0 }
        if summary.arguments > 0 { parts.append(L("\(summary.arguments) arguments", "\(summary.arguments) 个参数")) }
        if summary.environment > 0 { parts.append(L("\(summary.environment) environment variables", "\(summary.environment) 个环境变量")) }
        if summary.headers > 0 { parts.append(L("\(summary.headers) headers", "\(summary.headers) 个请求头")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
}

// MARK: - 目录中的工具

struct CatalogToolDetail: View {
    let tool: LibraryTool
    let clients: [ToolAgent]
    let inventory: ToolInventory
    let version: Int
    let isWorking: Bool
    let install: (LibraryTool, ToolAgent) -> Void
    let remove: (ToolInstall) -> Void
    @State private var targets: [ToolTarget] = []

    var body: some View {
        ToolDetailPage(kind: tool.kind, title: tool.title, summary: tool.summary == tool.source ? nil : L(tool.summary, tool.summaryZh ?? tool.summary)) {
            EmptyView()
        } content: {
            ToolClientSection(title: L("Install for", "安装到"), rows: rows, sharing: nil, isWorking: isWorking, style: .button)
            VStack(alignment: .leading, spacing: 8) {
                Text(L("Source", "来源", key: "tool_library.source")).font(AppFont.bodyStrong).accessibilityAddTraits(.isHeader)
                HStack(spacing: 16) {
                    Text(toolDisplayPath(tool.source)).textSelection(.enabled)
                    if let installs = tool.installs { Text(L("\(toolCompactCount(installs)) installs", "\(toolCompactCount(installs)) 次安装")) }
                }
                .font(AppFont.note).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .task(id: version) {
            let next = await ToolLibrary.shared.targets(for: tool, in: inventory)
            if !Task.isCancelled { targets = next }
        }
    }

    private var rows: [ToolClientRow] {
        targets.filter { clients.contains($0.agent) }.map { target in
            let others = target.sharedWith.filter(clients.contains)
            let note = others.isEmpty || target.existing != nil ? nil : L("Also loaded by \(toolAgentList(others))", "\(toolAgentList(others)) 也会加载")
            if let existing = target.existing {
                return .init(agent: target.agent, path: existing.path, note: nil, isOn: true, blocker: existing.blocker.map(toolIssueText)) { remove(existing) }
            }
            var blocker: String?
            if case .unavailable(let reason) = target.action { blocker = toolIssueText(reason) }
            return .init(agent: target.agent, path: target.path, note: note, isOn: false, blocker: blocker) { install(tool, target.agent) }
        }
    }
}

// MARK: - 共用布局

private struct ToolDetailPage<Actions: View, Content: View>: View {
    let kind: ToolKind
    let title: String
    let summary: String?
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: kind.librarySymbol).font(.system(size: 19, weight: .medium)).foregroundStyle(AppAccent.control(scheme))
                        .frame(width: 44, height: 44)
                        .background(AppAccent.control(scheme).opacity(scheme == .dark ? 0.2 : 0.11), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(title).font(AppFont.heading).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(title)
                            AppTag(text: kind.libraryTitle)
                        }
                        if let summary, !summary.isEmpty {
                            Text(summary).font(AppFont.body).foregroundStyle(.secondary).lineSpacing(2).lineLimit(4).help(summary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    actions()
                }
                content()
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, 28).padding(.top, 24).padding(.bottom, 72)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

struct ToolClientRow: Identifiable {
    let agent: ToolAgent
    let path: String
    let note: String?
    let isOn: Bool
    /// 不能改动的原因；空字符串表示还在判断。
    let blocker: String?
    let toggle: () -> Void
    var id: ToolAgent { agent }
}

private struct ToolClientSection: View {
    enum Style { case toggle, button }
    let title: String
    let rows: [ToolClientRow]
    let sharing: String?
    let isWorking: Bool
    let style: Style
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title).font(AppFont.bodyStrong).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let sharing { Text(sharing).font(AppFont.note).foregroundStyle(AppContent.tertiary(scheme)).lineLimit(1) }
            }
            ForEach(rows) { row in
                line(row)
                if row.id != rows.last?.id { Divider() }
            }
            if style == .toggle {
                Text(L("Turning a client off moves the tool to an archive first, so you can bring it back at any time.", "关掉开关时会先移到归档，随时可以恢复。")).font(AppFont.note).foregroundStyle(AppContent.tertiary(scheme)).padding(.top, 6)
            }
        }
    }

    private func line(_ row: ToolClientRow) -> some View {
        HStack(spacing: 12) {
            ProviderIconView(row.agent.libraryAsset, size: 20).opacity(row.isOn || style == .button ? 1 : 0.55)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.agent.rawValue).font(AppFont.bodyStrong)
                if let blocker = row.blocker, !blocker.isEmpty {
                    Text(blocker).font(AppFont.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                } else if !row.path.isEmpty {
                    Text(toolDisplayPath(row.path)).font(.system(size: 11, design: .monospaced)).foregroundStyle(AppContent.tertiary(scheme)).lineLimit(1).truncationMode(.middle).help(row.path)
                }
            }
            Spacer(minLength: 8)
            if let note = row.note { Text(note).font(AppFont.note).monospacedDigit().foregroundStyle(.secondary).fixedSize() }
            control(row)
        }
        .frame(minHeight: 52).padding(.vertical, 2)
    }

    @ViewBuilder
    private func control(_ row: ToolClientRow) -> some View {
        let locked = row.blocker != nil
        switch style {
        case .toggle:
            Toggle(row.agent.rawValue, isOn: Binding(get: { row.isOn }, set: { _ in row.toggle() }))
                .toggleStyle(.switch).controlSize(.small).labelsHidden().disabled(locked || isWorking)
        case .button:
            if row.isOn {
                Button(L("Remove…", "卸载…", key: "tool_library.remove_preview"), action: row.toggle).buttonStyle(AppButtonStyle(isCompact: true)).disabled(locked || isWorking)
            } else {
                Button(L("Install…", "安装…", key: "tool_library.install_preview"), action: row.toggle).buttonStyle(AppButtonStyle(kind: .tinted, isCompact: true)).disabled(locked || isWorking)
            }
        }
    }
}
