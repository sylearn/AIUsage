import SwiftUI
import AppKit
import AgentTools

/// 安装、纳管、卸载共用的确认窗：写清改动什么、写在哪里、影响哪些 CLI、能否找回。
struct AgentToolReviewSheet: View {
    let plan: ToolChange, confirm: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    private var heading: String {
        switch plan.action {
        case .install: L("Review installation", "确认安装", key: "tool_library.review_install")
        case .adopt: L("Manage existing tool", "纳入管理", key: "tool_library.review_adopt")
        case .remove: L("Review removal", "确认卸载", key: "tool_library.review_removal")
        case .restore: L("Restore removed tool", "恢复卸载")
        }
    }
    private var buttonTitle: String {
        switch plan.action {
        case .install: L("Install", "安装", key: "tool_library.install")
        case .adopt: L("Manage in AIUsage", "纳入管理", key: "tool_library.adopt")
        case .remove: L("Remove", "卸载", key: "tool_library.remove")
        case .restore: L("Restore", "恢复")
        }
    }

    /// 影响范围的一句话；共享目录时点名全部 CLI。
    private var impact: String? {
        guard plan.affectedAgents.count > 1 else { return nil }
        let names = toolAgentList(plan.affectedAgents)
        switch plan.action {
        case .install, .restore: return L("This folder is shared: \(names) will all load it.", "这是共享目录：\(names) 都会加载它。")
        case .remove: return L("This folder is shared: \(names) will all stop loading it.", "这是共享目录：\(names) 都将不再加载它。")
        case .adopt: return L("This folder is shared by \(names). It is registered once.", "此目录由 \(names) 共用，只登记一次。")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: plan.kind.librarySymbol).font(.system(size: 18, weight: .medium))
                    .frame(width: 40, height: 40).foregroundStyle(plan.kind.ink(scheme))
                    .background(plan.kind.ink(scheme).opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(heading).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    Text(plan.name).font(.system(size: 19, weight: .bold)).textSelection(.enabled)
                }
                Spacer()
                ToolStatusChip(title: plan.kind.rawValue, symbol: plan.kind.librarySymbol, tone: .neutral)
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 7) {
                GridRow {
                    label(L("Client", "客户端"))
                    HStack(spacing: 6) {
                        ForEach(plan.affectedAgents.isEmpty ? [plan.agent] : plan.affectedAgents) { agent in
                            HStack(spacing: 4) {
                                ProviderIconView(agent.libraryAsset, size: 13).accessibilityHidden(true)
                                Text(agent.rawValue)
                            }
                        }
                    }
                }
                if plan.action == .adopt, let endpoint = plan.details.first {
                    GridRow { label(L("Current server", "当前服务")); Text(endpoint).textSelection(.enabled) }
                }
                if plan.source != plan.path {
                    GridRow { label(L("Source", "来源", key: "tool_library.source")); Text(plan.source).textSelection(.enabled).lineLimit(2).truncationMode(.middle) }
                }
                GridRow {
                    label(L("Location", "位置"))
                    Text(toolDisplayPath(plan.path)).textSelection(.enabled).lineLimit(2).truncationMode(.middle).help(plan.path)
                }
                if plan.action == .remove || plan.action == .restore, let archive = plan.archivePath {
                    GridRow {
                        label(L("Backup", "备份"))
                        Text(toolDisplayPath(archive)).textSelection(.enabled).lineLimit(2).truncationMode(.middle).help(archive)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .font(.system(size: 12.5)).padding(12).frame(maxWidth: .infinity, alignment: .leading).modifier(ToolSurface())
            if let impact {
                Label(impact, systemImage: "arrow.triangle.branch").font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
            content
            Divider()
            HStack {
                Spacer()
                Button(L("Cancel", "取消", key: "tool_library.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(buttonTitle, role: plan.action == .remove ? .destructive : nil, action: confirm)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 520).background(AppSurface.page(scheme))
    }

    private func label(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
    }

    @ViewBuilder private var content: some View {
        switch plan.action {
        case .install:
            if plan.kind == .mcp, let snippet = plan.snippet {
                Text(L("Entry to be written", "将写入的配置")).font(.system(size: 13, weight: .semibold))
                codeBox(snippet, maxHeight: 150)
                Text(L("The CLI connects to this server or runs this command when it loads the configuration. Nothing runs now.",
                       "CLI 加载配置时才会连接此服务或运行此命令，现在不会运行任何程序。"))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            } else {
                Text(L("Files to install", "将安装的文件", key: "tool_library.files")).font(.system(size: 13, weight: .semibold))
                codeBox(plan.details.joined(separator: "\n"), maxHeight: 96)
                if let instructions = plan.instructions {
                    Text("SKILL.md").font(.system(size: 13, weight: .semibold))
                    ScrollView { Text(instructions).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .font(.system(size: 12)).frame(height: 130)
                }
                Text(L("Nothing is executed during installation.", "安装过程中不会执行任何文件。")).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        case .adopt:
            Text(L("AIUsage records the current entry as it is. The file is not changed; afterwards you can remove it from the tool library.",
                   "AIUsage 按现状登记这一项，不改动文件；之后可在工具库卸载。"))
                .font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
            if plan.linkedSkill { linkNote }
        case .restore:
            if plan.kind == .mcp, let snippet = plan.snippet {
                Text(L("Entry to be written back", "将写回的配置")).font(.system(size: 13, weight: .semibold))
                codeBox(snippet, maxHeight: 150)
            }
            Text(plan.kind == .mcp
                 ? L("The definition saved at removal is written back to the location above and managed by AIUsage again. If an entry with this name exists now, nothing is changed.",
                     "把卸载时留存的原定义写回上面的位置，并重新由 AIUsage 托管。若现在已有同名条目，不会改动任何内容。")
                 : L("The archived folder moves back to the location above and is managed by AIUsage again.", "归档的目录移回上面的位置，并重新由 AIUsage 托管。"))
                .font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
        case .remove:
            Text(plan.kind == .mcp
                 ? L("Only this server entry is removed. Its original definition, including any headers or environment variables, is saved to the backup above (readable only by you).",
                     "只移除这一项服务。原定义（包括请求头与环境变量）先保存到上面的备份位置，仅你本人可读。")
                 : (plan.linkedSkill
                    ? L("Only the symbolic link is moved to the backup above. The original folder stays in place.", "只把软链接移到上面的备份位置，源目录保持不变。")
                    : L("The folder is moved to the backup above, so you can restore it by moving it back.", "目录移到上面的备份位置，需要时移回即可恢复。")))
                .font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var linkNote: some View {
        Text(L("This skill is a symbolic link. Removal moves only the link and leaves the original folder in place.", "此 Skill 是软链接。卸载只移走链接，源目录会保留。"))
            .font(.system(size: 12.5)).foregroundStyle(.secondary)
    }

    private func codeBox(_ text: String, maxHeight: CGFloat) -> some View {
        ScrollView {
            Text(text).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        }
        .frame(maxHeight: maxHeight).fixedSize(horizontal: false, vertical: true)
        .background(AppSurface.row(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(AppStroke.subtle(scheme)))
    }
}

struct AgentMCPEntrySheet: View {
    let add: (LibraryTool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var value = ""
    @State private var arguments = ""
    @State private var http = true
    private var valid: Bool {
        guard name.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,95}\z"#, options: .regularExpression) != nil else { return false }
        if !http { return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard let c = URLComponents(string: value) else { return false }
        return c.scheme == "https" && c.host?.isEmpty == false && c.user == nil && c.password == nil
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Add MCP Server", "添加 MCP 服务")).font(.system(size: 19, weight: .bold))
            Text(L("Describe the server, then choose which CLI to install it for. Nothing is written until you confirm.",
                   "填写服务信息后再选择安装到哪个 CLI；确认前不会写入任何文件。"))
                .font(.system(size: 12)).foregroundStyle(.secondary)
            TextField(L("Server ID (letters, digits, - or _)", "服务标识（字母、数字、- 或 _）"), text: $name)
                .accessibilityLabel(L("Server ID", "服务标识"))
            Picker(L("Transport", "连接方式"), selection: $http) { Text("HTTPS").tag(true); Text("stdio").tag(false) }
                .pickerStyle(.segmented).onChange(of: http) { _, _ in value = "" }
            TextField(http ? "https://example.com/mcp" : L("Executable path or name", "可执行文件路径或名称"), text: $value)
                .accessibilityLabel(http ? L("Server URL", "服务地址") : L("Executable", "可执行文件"))
            if !http {
                Text(L("Arguments, one per line", "参数，每行一个")).font(.callout)
                TextEditor(text: $arguments).font(.system(.body, design: .monospaced)).frame(height: 72)
                    .border(.quaternary).accessibilityLabel(L("Arguments", "参数"))
            }
            HStack {
                Spacer()
                Button(L("Cancel", "取消", key: "tool_library.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Choose Where to Install", "选择安装位置")) {
                    add(.init(name, title: name, summary: "", source: "Custom MCP", kind: .mcp,
                              payload: http ? .http(value) : .stdio(value, arguments.components(separatedBy: .newlines).filter { !$0.isEmpty })))
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .padding(24).frame(width: 440)
    }
}

/// 一键纳管的确认窗：逐项列出将登记的工具（名称、使用者、位置），以及保持只读的项与原因。
struct AgentToolBatchSheet: View {
    let batch: ToolBatch, firstRun: Bool, confirm: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @State private var showSkipped = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "checkmark.seal.fill").font(.system(size: 18, weight: .medium))
                    .frame(width: 40, height: 40).foregroundStyle(ToolKind.mcp.ink(scheme))
                    .background(ToolKind.mcp.ink(scheme).opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(firstRun ? L("Found tools you already use", "发现你已在使用的工具") : L("Manage existing tools", "纳入管理"))
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    Text(L("Manage all \(batch.changes.count) in AIUsage?", "把这 \(batch.changes.count) 个工具全部纳入管理？"))
                        .font(.system(size: 19, weight: .bold))
                }
            }
            Text(L("AIUsage records each one as it is now. No configuration or file is changed. Afterwards you can see who uses each tool and remove it from one place.",
                   "AIUsage 按现状登记每一项，不改动任何配置或文件。之后可以在这里统一查看谁在使用、并随时卸载。"))
                .font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(batch.changes.enumerated()), id: \.element.id) { index, change in
                        if index > 0 { Divider().padding(.leading, 44) }
                        row(change)
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(maxHeight: 260).fixedSize(horizontal: false, vertical: true)
            .modifier(ToolSurface())
            if !batch.skipped.isEmpty {
                DisclosureGroup(isExpanded: $showSkipped) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(batch.skipped) { skipped in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(skipped.item.name) · \(skipped.item.agent.rawValue)").font(.system(size: 12, weight: .semibold))
                                Text(toolIssueText(skipped.issue)).font(.system(size: 11.5)).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text(L("\(batch.skipped.count) more stay read-only", "另有 \(batch.skipped.count) 项保持只读"))
                        .font(.system(size: 12.5)).foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                if firstRun {
                    Text(L("You can do this later from Installed.", "也可以稍后在「已安装」中操作。"))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Spacer()
                Button(firstRun ? L("Not Now", "以后再说") : L("Cancel", "取消", key: "tool_library.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L("Manage All (\(batch.changes.count))", "全部纳入管理（\(batch.changes.count)）"), action: confirm)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(batch.changes.isEmpty)
            }
        }
        .padding(22).frame(width: 540).background(AppSurface.page(scheme))
    }

    private func row(_ change: ToolChange) -> some View {
        HStack(spacing: 10) {
            Image(systemName: change.kind.librarySymbol).font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 24).foregroundStyle(change.kind.ink(scheme))
                .background(change.kind.ink(scheme).opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(change.name).font(.system(size: 12.5, weight: .semibold))
                Text(toolDisplayPath(change.path)).font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(change.path)
            }
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                ForEach(change.affectedAgents) { agent in
                    ProviderIconView(agent.libraryAsset, size: 13).help(agent.rawValue)
                }
            }
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(change.name), \(change.kind.rawValue), \(toolAgentList(change.affectedAgents)), \(toolDisplayPath(change.path))"))
    }
}


/// 最近卸载：每项写明原位置、客户端与时间，可在访达中查看留存副本或恢复。
struct AgentToolRemovedSheet: View {
    let removals: [ToolRemoval], restore: (ToolRemoval) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L("Recently Removed", "最近卸载")).font(.system(size: 19, weight: .bold))
                Text(L("Each removal keeps a copy in AIUsage’s Removed folder. Restoring writes it back and manages it again.",
                       "每次卸载都在 AIUsage 的 Removed 文件夹留有副本。恢复会把它写回原位置并重新托管。"))
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(removals.enumerated()), id: \.element.id) { index, removal in
                        if index > 0 { Divider().padding(.leading, 44) }
                        row(removal)
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(maxHeight: 320).fixedSize(horizontal: false, vertical: true)
            .modifier(ToolSurface())
            HStack {
                Spacer()
                Button(L("Done", "完成")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 560).background(AppSurface.page(scheme))
    }

    private func row(_ removal: ToolRemoval) -> some View {
        HStack(spacing: 10) {
            Image(systemName: removal.kind.librarySymbol).font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 24).foregroundStyle(removal.kind.ink(scheme))
                .background(removal.kind.ink(scheme).opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(removal.name).font(.system(size: 12.5, weight: .semibold))
                    ProviderIconView(removal.agent.libraryAsset, size: 12).accessibilityHidden(true)
                    Text(removal.agent.rawValue).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text(toolDisplayPath(removal.path) + " · " + removal.removedAt.formatted(.relative(presentation: .named)))
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(removal.path)
            }
            Spacer(minLength: 8)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: removal.archive)])
            } label: { Image(systemName: "folder") }
                .buttonStyle(SessionIconButtonStyle())
                .help(L("Show the saved copy in Finder", "在访达中显示留存副本"))
                .accessibilityLabel(L("Show the saved copy of \(removal.name) in Finder", "在访达中显示 \(removal.name) 的留存副本"))
            Button { restore(removal) } label: {
                ProviderActionLabel(title: L("Restore…", "恢复…"), systemImage: "arrow.uturn.backward")
            }
            .buttonStyle(.plain).fixedSize()
            .accessibilityLabel(L("Restore \(removal.name) to \(removal.agent.rawValue)…", "将 \(removal.name) 恢复到 \(removal.agent.rawValue)…"))
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }
}
