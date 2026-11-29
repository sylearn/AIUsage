import SwiftUI
import AgentTools

struct AgentToolReviewSheet: View {
    let plan: ToolChange, confirm: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    private var heading: String {
        switch plan.action {
        case .install: L("Review installation", "确认安装", key: "tool_library.review_install")
        case .adopt: L("Manage existing tool", "纳入管理", key: "tool_library.review_adopt")
        case .remove: L("Review removal", "确认卸载", key: "tool_library.review_removal")
        }
    }
    private var buttonTitle: String {
        switch plan.action {
        case .install: L("Install", "安装", key: "tool_library.install")
        case .adopt: L("Manage in AIUsage", "纳入管理", key: "tool_library.adopt")
        case .remove: L("Remove", "卸载", key: "tool_library.remove")
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: plan.kind.librarySymbol).font(.title2.weight(.medium))
                    .frame(width: 46, height: 46).foregroundStyle(plan.kind.ink(scheme))
                    .background(plan.kind.ink(scheme).opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 3) {
                    Text(heading)
                        .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    Text(plan.name).font(.title2.bold()).textSelection(.enabled)
                }
                Spacer()
                ToolBadge(title: plan.kind.rawValue, symbol: plan.kind.librarySymbol, color: plan.kind.ink(scheme))
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow { Text(L("Client", "客户端")).foregroundStyle(.secondary); Label { Text(plan.agent.rawValue) } icon: { ProviderIconView(plan.agent.libraryAsset, size: 15) } }
                if plan.action == .adopt, let endpoint = plan.details.first {
                    GridRow { Text(L("Current server", "当前服务")).foregroundStyle(.secondary); Text(endpoint).textSelection(.enabled) }
                }
                if plan.source != plan.path {
                    GridRow { Text(L("Source", "来源", key: "tool_library.source")).foregroundStyle(.secondary); Text(plan.source).textSelection(.enabled) }
                }
                GridRow { Text(L("Target", "目标", key: "tool_library.target")).foregroundStyle(.secondary); Text(plan.path).textSelection(.enabled) }
            }.font(.callout).padding(12).frame(maxWidth: .infinity, alignment: .leading).modifier(ToolSurface())
            if plan.affectedAgents.count > 1 {
                Label(L("Shared location: ", "共用此位置的客户端：") + ListFormatter.localizedString(byJoining: plan.affectedAgents.map(\.rawValue)), systemImage: "arrow.triangle.branch")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if plan.action == .adopt {
                Text(L("Keep the installation at its current location and register it with AIUsage. You can then remove it from the tool library.",
                       "保留当前位置和内容，在 AIUsage 登记这条已有安装。确认后即可在工具库卸载。"))
            }
            if plan.linkedSkill {
                Text(L("This skill is a symbolic link. Removal moves only the link and leaves the original folder in place.", "此 Skill 是软链接。卸载只移走链接，源目录会保留。"))
                    .font(.callout)
            }
            if plan.action == .install {
                Divider()
                Text(plan.kind == .skill ? L("Files to install", "将安装的文件", key: "tool_library.files") : L("Server configuration", "服务配置", key: "tool_library.server_config")).font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(plan.details.indices, id: \.self) { Text(plan.details[$0]) }
                    }.font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: plan.kind == .skill ? 110 : 60)
                if let instructions = plan.instructions {
                    Text("SKILL.md").font(.headline)
                    ScrollView { Text(instructions).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .font(.callout).frame(height: 140)
                }
                Text(plan.kind == .mcp ? L("The CLI will connect to this server or run this command when it loads the configuration.", "CLI 加载配置后会连接此服务或运行此命令。")
                     : L("This skill adds instructions and files that the CLI can use in future sessions.", "此 Skill 的指令和文件可供后续 CLI 会话使用。")).font(.caption).foregroundStyle(.secondary)
            } else if plan.action == .remove && plan.kind == .skill && !plan.linkedSkill {
                Text(L("The skill folder will move to AIUsage’s Removed folder. CLIs using this location will stop loading it.", "Skill 将移至工具库的 Removed 归档目录，使用此位置的 CLI 将不再加载它。"))
            } else if plan.action == .remove && plan.kind == .mcp {
                Text(L("Only this server entry will be removed from the target configuration.", "仅从目标配置中移除此 MCP 服务。"))
            }
            Divider()
            HStack {
                Spacer(); Button(L("Cancel", "取消", key: "tool_library.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(buttonTitle, role: plan.action == .remove ? .destructive : nil, action: confirm)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 510).background(AppSurface.page(scheme))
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
            Text(L("Add MCP server", "添加 MCP 服务", key: "tool_library.new_mcp")).font(.title2.bold())
            TextField(L("Server ID (letters, digits, - or _)", "服务标识（字母、数字、- 或 _）"), text: $name)
            Picker(L("Transport", "连接方式"), selection: $http) { Text("HTTPS").tag(true); Text("stdio").tag(false) }
                .pickerStyle(.segmented).onChange(of: http) { _, _ in value = "" }
            TextField(http ? "https://example.com/mcp" : L("Executable path or name", "可执行文件路径或名称"), text: $value)
            if !http {
                Text(L("Arguments, one per line", "参数，每行一个")).font(.callout)
                TextEditor(text: $arguments).font(.system(.body, design: .monospaced)).frame(height: 72)
                    .border(.quaternary)
            }
            HStack {
                Spacer()
                Button(L("Cancel", "取消", key: "tool_library.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Choose a target", "选择安装位置")) {
                    add(.init(name, title: name, summary: "", source: "Custom MCP", kind: .mcp,
                              payload: http ? .http(value) : .stdio(value, arguments.components(separatedBy: .newlines).filter { !$0.isEmpty })))
                }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }.padding(24).frame(width: 440)
    }
}

