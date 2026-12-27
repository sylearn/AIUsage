import SwiftUI
import AppKit
import AgentTools

/// 安装、卸载、恢复共用的确认窗：写清改动什么、写在哪里、影响哪些客户端、能否找回。
struct AgentToolReviewSheet: View {
    let plan: ToolChange
    /// 本机有的客户端；没装的不提。
    let clients: [ToolAgent]
    let confirm: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    private var heading: String {
        switch plan.action {
        case .install, .adopt: L("Install \(plan.name)?", "安装 \(plan.name)？")
        case .remove: L("Remove \(plan.name)?", "卸载 \(plan.name)？")
        case .restore: L("Restore \(plan.name)?", "恢复 \(plan.name)？")
        }
    }
    private var buttonTitle: String {
        switch plan.action {
        case .install, .adopt: L("Install", "安装", key: "tool_library.install")
        case .remove: L("Remove", "卸载", key: "tool_library.remove")
        case .restore: L("Restore", "恢复")
        }
    }

    /// 影响范围的一句话；共享目录时点名全部 CLI。
    private var impact: String? {
        guard affected.count > 1 else { return nil }
        let names = toolAgentList(affected)
        return plan.action == .remove
            ? L("\(names) share this folder and will stop loading it.", "\(names) 共用这个目录，都将不再加载它。")
            : L("\(names) share this folder and will load it.", "\(names) 共用这个目录，都会加载它。")
    }

    private var affected: [ToolAgent] {
        let shown = plan.affectedAgents.filter(clients.contains)
        return shown.isEmpty ? [plan.agent] : shown
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: plan.kind.librarySymbol).font(.system(size: 17, weight: .medium)).foregroundStyle(AppAccent.control(scheme))
                    .frame(width: 40, height: 40)
                    .background(AppAccent.control(scheme).opacity(scheme == .dark ? 0.2 : 0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                Text(heading).font(.system(size: 18, weight: .bold)).lineLimit(2).textSelection(.enabled).accessibilityAddTraits(.isHeader)
                AppTag(text: plan.kind.libraryTitle)
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 7) {
                GridRow {
                    label(L("Client", "客户端"))
                    HStack(spacing: 6) {
                        ForEach(affected) { agent in
                            HStack(spacing: 4) {
                                ProviderIconView(agent.libraryAsset, size: 13).accessibilityHidden(true)
                                Text(agent.rawValue)
                            }
                        }
                    }
                }
                if plan.source != plan.path {
                    GridRow { label(L("Source", "来源", key: "tool_library.source")); Text(toolDisplayPath(plan.source)).textSelection(.enabled).lineLimit(2).truncationMode(.middle).help(plan.source) }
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
            .font(AppFont.body).padding(14).frame(maxWidth: .infinity, alignment: .leading).appPanel(radius: AppRadius.row)
            if let impact { Text(impact).font(AppFont.body).fixedSize(horizontal: false, vertical: true) }
            content
            HStack {
                Spacer()
                Button(L("Cancel", "取消", key: "tool_library.cancel")) { dismiss() }.buttonStyle(AppButtonStyle()).keyboardShortcut(.cancelAction)
                Button(buttonTitle, action: confirm).buttonStyle(AppButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 520).background(AppSurface.page(scheme))
    }

    private func label(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
    }

    @ViewBuilder private var content: some View {
        switch plan.action {
        case .install, .adopt:
            if plan.kind == .mcp, let snippet = plan.snippet {
                Text(L("Entry to be written", "将写入的配置")).font(AppFont.bodyStrong)
                codeBox(snippet, maxHeight: 150)
                Text(L("The CLI connects to this server or runs this command when it loads the configuration. Nothing runs now.",
                       "CLI 加载配置时才会连接此服务或运行此命令，现在不会运行任何程序。"))
                    .font(AppFont.note).foregroundStyle(.secondary)
            } else {
                Text(L("Files to install", "将安装的文件", key: "tool_library.files")).font(AppFont.bodyStrong)
                codeBox(plan.details.map(toolDisplayPath).joined(separator: "\n"), maxHeight: 96)
                if let instructions = plan.instructions {
                    Text("SKILL.md").font(AppFont.bodyStrong)
                    ScrollView { Text(instructions).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .font(.system(size: 12)).frame(height: 130)
                }
                Text(L("Nothing is executed during installation.", "安装过程中不会执行任何文件。")).font(AppFont.note).foregroundStyle(.secondary)
            }
        case .restore:
            if plan.kind == .mcp, let snippet = plan.snippet {
                Text(L("Entry to be written back", "将写回的配置")).font(AppFont.bodyStrong)
                codeBox(snippet, maxHeight: 150)
            }
            Text(plan.kind == .mcp
                 ? L("The definition saved at removal is written back to the location above. If a server with this name exists now, nothing is changed.",
                     "把卸载时留存的原定义写回上面的位置。如果现在已有同名的服务，不会改动任何内容。")
                 : L("The archived folder moves back to the location above.", "归档的目录移回上面的位置。"))
                .font(AppFont.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        case .remove:
            Text(plan.kind == .mcp
                 ? L("Only this server entry is removed. Its original definition, including any headers or environment variables, is saved to the backup above (readable only by you).",
                     "只移除这一项服务。原定义（包括请求头与环境变量）先保存到上面的备份位置，仅你本人可读。")
                 : (plan.linkedSkill
                    ? L("Only the symbolic link is moved to the backup above. The original folder stays in place.", "只把软链接移到上面的备份位置，源目录保持不变。")
                    : L("The folder is moved to the backup above, so you can restore it by moving it back.", "目录移到上面的备份位置，需要时移回即可恢复。")))
                .font(AppFont.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func codeBox(_ text: String, maxHeight: CGFloat) -> some View {
        ScrollView {
            Text(text).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        }
        .frame(maxHeight: maxHeight).fixedSize(horizontal: false, vertical: true)
        .background(AppSurface.chip(scheme), in: RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
    }
}

struct AgentMCPEntrySheet: View {
    let add: (LibraryTool) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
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
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Add an MCP Server", "添加 MCP 服务")).font(.system(size: 18, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text(L("Describe it here, then choose which clients to install it for.", "先填好信息，再选装到哪些客户端。")).font(AppFont.body).foregroundStyle(.secondary)
            }
            field(L("Name", "名称"), note: L("Letters, digits, - or _", "字母、数字、- 或 _")) { TextField("", text: $name, prompt: Text(verbatim: "my-server")).accessibilityLabel(L("Name", "名称")) }
            field(L("Connection", "连接方式")) {
                AppSegmented(segments: [.init(value: true, title: L("Web address", "网址")), .init(value: false, title: L("Local command", "本地命令"))], selection: $http)
                    .onChange(of: http) { value = "" }
            }
            if http {
                field(L("Address", "地址")) { TextField("", text: $value, prompt: Text(verbatim: "https://example.com/mcp")).accessibilityLabel(L("Address", "地址")) }
            } else {
                field(L("Command", "命令")) { TextField("", text: $value, prompt: Text(verbatim: "npx")).accessibilityLabel(L("Command", "命令")) }
                field(L("Arguments", "参数"), note: L("One per line", "每行一个")) {
                    TextEditor(text: $arguments).font(.system(size: 12, design: .monospaced)).scrollContentBackground(.hidden).padding(6).frame(height: 74)
                        .background(AppSurface.chip(scheme), in: RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)).accessibilityLabel(L("Arguments", "参数"))
                }
            }
            HStack {
                Spacer()
                Button(L("Cancel", "取消", key: "tool_library.cancel")) { dismiss() }.buttonStyle(AppButtonStyle()).keyboardShortcut(.cancelAction)
                Button(L("Choose clients", "选择客户端")) {
                    add(.init(name, title: name, summary: "", source: L("Added by hand", "手动添加"), kind: .mcp,
                              payload: http ? .http(value) : .stdio(value, arguments.components(separatedBy: .newlines).filter { !$0.isEmpty })))
                }
                .buttonStyle(AppButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .textFieldStyle(.roundedBorder).padding(22).frame(width: 440).background(AppSurface.page(scheme))
    }

    private func field<Content: View>(_ title: String, note: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title).font(AppFont.bodyStrong)
                if let note { Text(note).font(AppFont.note).foregroundStyle(.tertiary) }
            }
            content()
        }
    }
}

/// 最近卸载：每项写明原位置、客户端与时间，可在访达中查看留存副本或恢复。
struct AgentToolRemovedSheet: View {
    let removals: [ToolRemoval], restore: (ToolRemoval) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Recently Removed", "最近卸载")).font(.system(size: 18, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text(L("Each one keeps a copy, so you can put it back where it was.", "每一项都留有副本，可以放回原来的位置。")).font(AppFont.body).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(removals) { removal in
                        row(removal)
                        if removal.id != removals.last?.id { Divider() }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 4)
            }
            .frame(maxHeight: 340).fixedSize(horizontal: false, vertical: true)
            .appPanel(radius: AppRadius.row)
            HStack {
                Spacer()
                Button(L("Done", "完成")) { dismiss() }.buttonStyle(AppButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 560).background(AppSurface.page(scheme))
    }

    private func row(_ removal: ToolRemoval) -> some View {
        HStack(spacing: 10) {
            ProviderIconView(removal.agent.libraryAsset, size: 18)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) { Text(removal.name).font(AppFont.bodyStrong).lineLimit(1); AppTag(text: removal.kind.libraryTitle) }
                Text(formatRelativeRefreshTime(removal.removedAt, language: AppSettings.shared.language) + " · " + toolDisplayPath(removal.path))
                    .font(AppFont.note).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(removal.path)
            }
            Spacer(minLength: 8)
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: removal.archive)]) } label: { Image(systemName: "folder") }
                .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).help(L("Show the saved copy in Finder", "在访达中显示留存的副本"))
                .accessibilityLabel(L("Show the saved copy of \(removal.name) in Finder", "在访达中显示 \(removal.name) 的留存副本"))
            Button(L("Restore…", "恢复…")) { restore(removal) }.buttonStyle(AppButtonStyle(isCompact: true))
                .accessibilityLabel(L("Restore \(removal.name) to \(removal.agent.rawValue)…", "将 \(removal.name) 恢复到 \(removal.agent.rawValue)…"))
        }
        .frame(height: 52)
    }
}
