import AppKit
import SwiftUI
import AgentTools

private func issueText(_ error: Error) -> String {
    if let issue = error as? LibraryIssue { return L(issue.en, issue.zh) }
    return error.localizedDescription
}

private struct ToolListEntry: Identifiable {
    let tool: LibraryTool
    var install: ToolInstall? = nil
    var id: String { install?.id ?? tool.id }
}

struct AgentToolLibraryView: View {
    @State private var inventory = ToolInventory()
    @State private var installed = false
    @State private var kind: ToolKind?
    @State private var query = ""
    @State private var online: [LibraryTool] = []
    @State private var added: [LibraryTool] = []
    @State private var selected: String?
    @State private var change: ToolChange?
    @State private var customMCP = false
    @State private var busy = false
    @State private var searching = false
    @State private var searchID = UUID()
    @State private var feedback = ""
    @State private var searchMessage = ""
    @State private var locations: [ToolAgent: String] = [:]
    @State private var preparation: Task<Void, Never>?

    private let library: ToolLibrary
    init(library: ToolLibrary = .shared) { self.library = library }

    private var entries: [ToolListEntry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        func matches(_ fields: [String]) -> Bool {
            term.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(term) }
        }
        if installed {
            return inventory.entries.filter { (kind == nil || $0.kind == kind) && matches([$0.name, $0.agent.rawValue, $0.source ?? ""]) }.map {
                .init(tool: .init($0.name, title: $0.name, summary: "", source: $0.source ?? $0.agent.rawValue, kind: $0.kind, payload: .unavailable("installed")), install: $0)
            }
        }
        var seen = Set<String>()
        let local = (added + ToolCatalog.featured).filter { matches([$0.title, $0.name, $0.source, $0.summary, $0.summaryZh ?? ""]) }
        return (local + online).filter { (kind == nil || $0.kind == kind) && seen.insert($0.id).inserted }.map { .init(tool: $0) }
    }
    private var current: ToolListEntry? { entries.first { $0.id == selected } ?? entries.first }
    private var visibleMessage: String { feedback.isEmpty ? searchMessage : feedback }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Text(L("Tool Library", "工具库", key: "nav.agent_tools")).font(.system(size: 28, weight: .bold))
                Spacer()
                Picker("", selection: $installed) {
                    Text(L("Discover", "发现", key: "tool_library.discover")).tag(false)
                    Text(L("Installed", "已安装", key: "tool_library.installed")).tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 146)
                Menu {
                    Button(L("Add MCP server…", "添加 MCP 服务…")) { customMCP = true }
                    Button(L("Import skill folder…", "导入 Skill 文件夹…")) { pickFolder() }
                } label: { Label(L("Add", "添加", key: "tool_library.add"), systemImage: "plus") }.fixedSize()
                Button { Task { await refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .help(L("Refresh installed tools", "刷新本机安装状态"))
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(installed ? L("Filter installed tools", "筛选已安装工具") : L("Search tools or publishers", "搜索工具或发布者"), text: $query)
                    .textFieldStyle(.plain).onSubmit { if !installed { search() } }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                        .accessibilityLabel(L("Clear search", "清除搜索"))
                }
                if !installed {
                    Divider().frame(height: 18)
                    Button(L("Search online", "搜索在线目录", key: "tool_library.search_online")) { search() }.buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor).disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || searching)
                }
            }
            .padding(.horizontal, 12).frame(height: 38)
            .background(.background, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.quaternary))
            HStack {
                Picker(L("Type", "类型", key: "tool_library.type"), selection: $kind) {
                    Text(L("All", "全部", key: "common.all")).tag(nil as ToolKind?)
                    ForEach(ToolKind.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }.pickerStyle(.segmented).labelsHidden().frame(width: 183)
                Spacer()
                if searching || busy { ProgressView().controlSize(.small) }
                Text(L("\(entries.count) results", "\(entries.count) 项结果")).font(.caption).foregroundStyle(.secondary)
            }
            if preparation != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(L("Preparing installation preview…", "正在准备安装预览…")).font(.callout)
                    Spacer()
                    Button(L("Cancel", "取消", key: "tool_library.cancel")) { preparation?.cancel() }
                }
            }
            if !visibleMessage.isEmpty {
                Text(visibleMessage).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if !inventory.notices.isEmpty {
                DisclosureGroup(L("Some locations could not be read", "部分位置未能读取")) {
                    ForEach(inventory.notices.indices, id: \.self) { index in
                        let n = inventory.notices[index]
                        Text("\(n.agent.rawValue) · \(n.kind.rawValue): \(issueText(n.issue))").font(.caption)
                    }
                }
            }
            GeometryReader { geo in
                if entries.isEmpty {
                    ContentUnavailableView(L("No matching tools", "没有匹配的工具"), systemImage: "magnifyingglass",
                        description: Text(installed ? L("Change your filter, or install a tool from Discover.", "调整筛选条件，或前往「发现」安装工具。") : L("Try a different name or search the online directory.", "换个名称，或搜索在线目录。")))
                } else if geo.size.width >= 610 {
                    HStack(alignment: .top, spacing: 0) {
                        results.frame(width: min(320, max(218, geo.size.width * 0.39)))
                        Divider()
                        inspector.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }.background(.background, in: RoundedRectangle(cornerRadius: 12))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                } else {
                    VStack(spacing: 0) {
                        results.frame(height: max(100, geo.size.height * 0.32)); Divider(); inspector
                    }.background(.background, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .padding(20)
        .disabled(busy)
        .task { await refresh() }
        .onDisappear { preparation?.cancel(); searchID = UUID() }
        .task(id: current?.id) {
            locations = [:]
            guard let row = current else { return }
            var next: [ToolAgent: String] = [:]
            for agent in ToolAgent.allCases {
                next[agent] = await library.destination(agent, kind: row.tool.kind, name: row.tool.name)
            }
            if !Task.isCancelled { locations = next }
        }
        .onChange(of: query) { _, _ in resetSearch() }
        .onChange(of: kind) { _, _ in feedback = "" }
        .onChange(of: installed) { _, _ in resetSearch(); query = ""; selected = nil }
        .sheet(item: $change) { plan in
            AgentToolReviewSheet(plan: plan) {
                change = nil
                perform {
                    try await library.apply(plan)
                    await refresh()
                    feedback = plan.removing ? L("Removed from \(plan.agent.rawValue).", "已从 \(plan.agent.rawValue) 卸载。")
                        : L("Installed for \(plan.agent.rawValue). Start a new CLI session to load it.", "已安装到 \(plan.agent.rawValue)，新建 CLI 会话即可加载。")
                }
            }
        }
        .sheet(isPresented: $customMCP) { AgentMCPEntrySheet { tool in customMCP = false; add(tool) } }
    }

    private var results: some View {
        List(selection: Binding(get: { current?.id }, set: { selected = $0 })) {
            ForEach(entries) { row in
                HStack(spacing: 10) {
                    ToolGlyph(kind: row.tool.kind, large: false)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.tool.title).font(.body.weight(.medium)).lineLimit(1)
                        Text(row.install?.agent.rawValue ?? row.tool.source).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.padding(.vertical, 4).tag(row.id)
            }
        }.listStyle(.inset).scrollContentBackground(.hidden)
    }

    @ViewBuilder private var inspector: some View {
        if let row = current {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack { ToolGlyph(kind: row.tool.kind, large: true); Spacer(); Text(row.tool.kind.rawValue).font(.callout).foregroundStyle(.secondary) }
                    Text(row.tool.title).font(.system(size: 23, weight: .semibold)).textSelection(.enabled)
                    Text(row.tool.source).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    if !row.tool.summary.isEmpty && row.tool.summary != row.tool.source {
                        Text(L(row.tool.summary, row.tool.summaryZh ?? row.tool.summary)).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    Divider()
                    Text(L("Installation locations", "安装位置", key: "tool_library.locations")).font(.headline)
                    if let item = row.install {
                        target(row.tool, item.agent, item)
                    } else if case .unavailable = row.tool.payload {
                        Label(L("This registry entry requires a package or extra credentials. Use Add MCP server to configure it manually.", "此目录项需要软件包或额外凭据，请通过「添加 MCP 服务」手动配置。"), systemImage: "info.circle").font(.callout)
                    } else {
                        ForEach(ToolAgent.allCases) { agent in
                            let existing = inventory.entries.first { $0.agent == agent && $0.name == row.tool.name && $0.kind == row.tool.kind }
                            target(row.tool, agent, existing)
                        }
                    }
                    if row.tool.kind == .skill {
                        Text(L("OpenCode also reads the standard Codex and Claude skill directories.", "OpenCode 也会读取 Codex 和 Claude 的标准共享技能目录。")).font(.caption).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
            }
        }
    }

    private func target(_ tool: LibraryTool, _ agent: ToolAgent, _ item: ToolInstall?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                ProviderIconView(agent == .claude ? "claude" : (agent == .codex ? "codex" : "opencode"), size: 17)
                Text(agent.rawValue).font(.body.weight(.medium)); Spacer()
                if let item {
                    if item.state == .managed && (installed || item.source == tool.source) {
                        Button(L("Remove…", "卸载…", key: "tool_library.remove_preview")) { perform { change = try await library.previewRemoval(item) } }
                    } else {
                        Text(item.state == .modified ? L("Modified", "已修改", key: "tool_library.modified") : (item.state == .managed ? L("Name in use", "名称已占用") : L("External", "外部管理", key: "tool_library.external")))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Button(L("Install…", "安装…", key: "tool_library.install_preview")) { prepare(tool, agent) }
                        .disabled(preparation != nil)
                }
            }
            Text(item?.path ?? locations[agent] ?? "").font(.caption).foregroundStyle(.secondary)
                .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            if installed, let item, item.path.hasPrefix("/") {
                Button(L("Show in Finder", "在访达中显示", key: "tool_library.reveal")) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
                }.buttonStyle(.link).font(.caption)
            }
        }
    }

    private func prepare(_ tool: LibraryTool, _ agent: ToolAgent) {
        guard preparation == nil else { return }
        feedback = ""
        preparation = Task {
            defer { preparation = nil }
            do {
                let bundle = try await ToolCatalog.prepare(tool)
                try Task.checkCancellation()
                let preview = try await library.preview(tool, agent: agent, bundle: bundle)
                try Task.checkCancellation()
                change = preview
            } catch {
                if !Task.isCancelled { feedback = issueText(error); await refresh() }
            }
        }
    }
    private func refresh() async { inventory = await library.inventory() }
    private func perform(_ action: @escaping () async throws -> Void) {
        guard !busy else { return }; busy = true; feedback = ""
        Task { defer { busy = false }; do { try await action() } catch { feedback = issueText(error); await refresh() } }
    }
    private func resetSearch() { searchID = UUID(); searching = false; online = []; searchMessage = ""; feedback = "" }
    private func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        resetSearch()
        let token = searchID, kinds = kind.map { [$0] } ?? ToolKind.allCases
        searching = true
        Task {
            var rows: [LibraryTool] = [], errors: [String] = []
            for k in kinds {
                guard searchID == token else { return }
                do { rows += try await ToolCatalog.search(text, kind: k) }
                catch { errors.append("\(k.rawValue): \(issueText(error))") }
            }
            guard searchID == token else { return }
            online = rows; searching = false
            searchMessage = errors.isEmpty ? L("\(rows.count) online results", "在线目录返回 \(rows.count) 项") : errors.joined(separator: "\n")
        }
    }
    private func add(_ tool: LibraryTool) {
        installed = false; query = ""; kind = nil; resetSearch(); added.removeAll { $0.id == tool.id }
        added.insert(tool, at: 0); selected = tool.id
    }
    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform {
            let bundle = try await Task.detached { try SkillBundle.read(folder: url) }.value
            add(.init(bundle.name, title: bundle.name, summary: "SKILL.md", source: url.path, kind: .skill, payload: .folder(url)))
        }
    }
}

private struct ToolGlyph: View {
    let kind: ToolKind, large: Bool
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let base: Color = kind == .skill ? Color(red: 0.46, green: 0.34, blue: 0.70) : Color(red: 0.14, green: 0.48, blue: 0.57)
        let color = scheme == .light ? base : (kind == .skill ? Color(red: 0.76, green: 0.65, blue: 0.97) : Color(red: 0.45, green: 0.79, blue: 0.85))
        Image(systemName: kind == .skill ? "text.book.closed" : "point.3.connected.trianglepath.dotted")
            .font(.system(size: large ? 25 : 15, weight: .medium)).foregroundStyle(color)
            .frame(width: large ? 48 : 32, height: large ? 48 : 32)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: large ? 12 : 8))
    }
}

