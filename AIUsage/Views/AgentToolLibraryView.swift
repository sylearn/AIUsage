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

private struct ToolFeedback: Identifiable {
    let id = UUID(), message: String
    var isError = false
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
    @State private var searchTask: Task<Void, Never>?
    @State private var searching = false
    @State private var searchID = UUID()
    @State private var feedback: ToolFeedback?
    @State private var locations: [ToolAgent: String] = [:]
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @FocusState private var searchFocus: Bool
    @State private var loaded = false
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
                .init(tool: .init($0.name, title: $0.name, summary: "", source: $0.adopted ? L("Existing local installation", "本机已有安装") : ($0.source ?? $0.agent.rawValue), kind: $0.kind, payload: .unavailable("installed")), install: $0)
            }
        }
        var seen = Set<String>()
        let local = (added + ToolCatalog.featured).filter { matches([$0.title, $0.name, $0.source, $0.summary, $0.summaryZh ?? ""]) }
        return (local + online).filter { (kind == nil || $0.kind == kind) && seen.insert($0.id).inserted }.map { .init(tool: $0) }
    }
    private var current: ToolListEntry? { entries.first { $0.id == selected } ?? entries.first }
    private var hasIsland: Bool { preparation != nil || searching || busy || feedback != nil }
    private var expiryID: UUID? {
        guard preparation == nil, !busy, !searching, !voiceOver, let feedback, !feedback.isError else { return nil }
        return feedback.id
    }
    @ViewBuilder private var island: some View {
        if preparation != nil {
            ToolOperationIsland(message: L("Preparing installation preview…", "正在准备安装预览…"), tone: .working,
                                actionLabel: L("Cancel", "取消", key: "tool_library.cancel")) { preparation?.cancel() }
        } else if busy {
            ToolOperationIsland(message: L("Processing changes…", "正在处理变更…"), tone: .working, actionLabel: nil) {}
        } else if searching {
            ToolOperationIsland(message: L("Searching online…", "正在搜索在线目录…"), tone: .working,
                                actionLabel: L("Cancel", "取消", key: "tool_library.cancel")) { resetSearch() }
        } else if let feedback {
            ToolOperationIsland(message: feedback.message, tone: feedback.isError ? .warning : .success,
                                actionLabel: L("Dismiss", "关闭")) { self.feedback = nil }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(L("Tool Library", "工具库", key: "nav.agent_tools")).font(.system(size: 26, weight: .bold))
                Spacer(minLength: 2)
                Picker("", selection: $installed) {
                    Text(L("Discover", "发现", key: "tool_library.discover")).tag(false)
                    Text(L("Installed", "已安装", key: "tool_library.installed")).tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    .accessibilityLabel(L("Library view", "工具库视图"))
                Menu {
                    Button(L("Add MCP server…", "添加 MCP 服务…")) { customMCP = true }
                    Button(L("Import skill folder…", "导入 Skill 文件夹…")) { pickFolder() }
                } label: { Label(L("Add", "添加", key: "tool_library.add"), systemImage: "plus") }
                    .fixedSize().buttonBorderShape(.capsule)
                Button { Task { await refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help(L("Refresh installed tools", "刷新本机安装状态"))
                    .accessibilityLabel(L("Refresh installed tools", "刷新本机安装状态"))
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { searchField.frame(minWidth: 215); filters }
                VStack(alignment: .leading, spacing: 6) { searchField; filters }
            }
            if !inventory.notices.isEmpty {
                DisclosureGroup(L("Some locations could not be read", "部分位置未能读取")) {
                    ForEach(inventory.notices.indices, id: \.self) { index in
                        let n = inventory.notices[index]
                        Text("\(n.agent.rawValue) · \(n.kind.rawValue): \(issueText(n.issue))").font(.caption)
                    }
                }
            }
            workspace
        }
        .padding(18)
        .background(AppSurface.page(scheme))
        .disabled(busy)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if hasIsland {
                island.frame(maxWidth: 510).padding(.horizontal, 16).padding(.bottom, 10)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: hasIsland)
        .task(id: expiryID) {
            guard let id = expiryID else { return }
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled && feedback?.id == id { feedback = nil }
        }

        .task { await refresh() }
        .onDisappear { preparation?.cancel(); resetSearch() }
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
        .onChange(of: kind) { _, _ in feedback = nil }
        .onChange(of: installed) { _, _ in resetSearch(); query = ""; selected = nil }
        .sheet(item: $change) { plan in
            AgentToolReviewSheet(plan: plan) {
                change = nil
                perform {
                    try await library.apply(plan)
                    await refresh()
                    let message: String = switch plan.action {
                    case .install: L("Installed for \(plan.agent.rawValue). Start a new CLI session to load it.", "已安装到 \(plan.agent.rawValue)，新建 CLI 会话即可加载。")
                    case .remove: L("Removed from \(plan.agent.rawValue).", "已从 \(plan.agent.rawValue) 卸载。")
                    case .adopt: L("AIUsage now manages \(plan.name).", "已将 \(plan.name) 纳入管理。")
                    }
                    feedback = .init(message: message)
                }
            }
        }
        .sheet(isPresented: $customMCP) { AgentMCPEntrySheet { tool in customMCP = false; add(tool) } }
    }

    private var workspace: some View {
        GeometryReader { geo in
            if geo.size.width >= 570 {
                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        if let row = current { ToolSpotlight(tool: row.tool) }
                        ToolInventoryTile(inventory: inventory, loaded: loaded)
                            .frame(width: current == nil ? nil : min(280, max(204, geo.size.width * 0.32)))
                    }.frame(height: 130)
                    if current != nil {
                        HStack(alignment: .top, spacing: 12) {
                            results.frame(width: min(335, max(195, geo.size.width * 0.355)))
                            inspector
                        }
                    } else { emptyResults }
                }
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        if let row = current { ToolSpotlight(tool: row.tool).frame(height: 118) }
                        HStack {
                            Image(systemName: "desktopcomputer")
                            Text(L("On this Mac", "此 Mac 上", key: "tool_library.on_mac"))
                            Spacer()
                            Text(loaded ? L("\(inventory.entries.count) entries", "\(inventory.entries.count) 条工具记录") : L("Reading…", "读取中…"))
                        }.font(.caption).padding(.horizontal, 10).foregroundStyle(.secondary)
                        if current != nil {
                            results.frame(height: 180)
                            installationPanel.modifier(ToolSurface())
                        } else { emptyResults }
                    }
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(installed ? L("Filter installed tools", "筛选已安装工具") : L("Search tools or publishers", "搜索工具或发布者"), text: $query)
                .textFieldStyle(.plain).focused($searchFocus).onSubmit { if !installed { search() } }
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(L("Clear search", "清除搜索"))
            }
            if !installed {
                Button { search() } label: {
                    Label(L("Search online", "搜索在线目录", key: "tool_library.search_online"), systemImage: "globe")
                        .font(.caption.weight(.medium)).fixedSize()
                }
                    .buttonStyle(.borderless).disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || searching)
                    .help(L("Search online", "搜索在线目录", key: "tool_library.search_online"))
                    .accessibilityLabel(L("Search online", "搜索在线目录", key: "tool_library.search_online"))
            }
        }.padding(.horizontal, 12).frame(height: 34)
            .background(AppSurface.elevated(scheme), in: Capsule())
            .overlay { Capsule().strokeBorder(searchFocus ? Color.accentColor : AppStroke.subtle(scheme), lineWidth: searchFocus ? 1.5 : 0.75).allowsHitTesting(false) }
    }

    private var filters: some View {
        HStack(spacing: 3) {
            ForEach([nil, ToolKind.mcp, ToolKind.skill], id: \.self) { value in
                let active = kind == value
                Button { kind = value } label: {
                    HStack(spacing: 5) {
                        if let value { Image(systemName: value.librarySymbol) }
                        Text(value?.rawValue ?? L("All", "全部", key: "common.all"))
                    }
                    .font(.callout.weight(active ? .semibold : .regular))
                    .padding(.horizontal, 10).frame(height: 26)
                    .foregroundStyle(active ? AppContent.primary(scheme) : AppContent.secondary(scheme))
                    .background { if active { Capsule().fill(AppSurface.elevated(scheme)).shadow(color: .black.opacity(0.13), radius: 1, y: 1) } }
                    .contentShape(Capsule())
                }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
            }
        }.padding(3).background(AppSurface.chip(scheme), in: Capsule()).fixedSize()
            .accessibilityElement(children: .contain).accessibilityLabel(L("Type", "类型", key: "tool_library.type"))
    }

    private var emptyResults: some View {
        ContentUnavailableView(L("No matching tools", "没有匹配的工具"), systemImage: "magnifyingglass",
            description: Text(installed ? L("Change your filter, or install a tool from Discover.", "调整筛选条件，或前往「发现」安装工具。") : L("Try a different name or search the online directory.", "换个名称，或搜索在线目录。")))
            .frame(maxWidth: .infinity, maxHeight: .infinity).modifier(ToolSurface())
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(installed ? L("Local installations", "本机安装") : L("Catalog", "工具目录")).font(.headline)
                Spacer()
                Text("\(entries.count)").font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
                    .padding(.horizontal, 7).padding(.vertical, 2).background(AppSurface.chip(scheme), in: Capsule())
            }.padding(.horizontal, 14).padding(.top, 13).padding(.bottom, 6)
            List(selection: Binding(get: { current?.id }, set: { selected = $0 })) {
                ForEach(entries) { row in
                    HStack(spacing: 9) {
                        let tint = row.tool.kind.ink(scheme)
                        Image(systemName: row.tool.kind.librarySymbol).font(.system(size: 15, weight: .medium))
                            .frame(width: 28, height: 28).foregroundStyle(tint)
                            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.tool.title).font(.callout.weight(.semibold)).lineLimit(1)
                            Text(row.install?.agent.rawValue ?? row.tool.source).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }.padding(.vertical, 2).tag(row.id)
                }
            }.listStyle(.inset).scrollContentBackground(.hidden).padding(.bottom, 5)
        }.modifier(ToolSurface()).clipShape(RoundedRectangle(cornerRadius: 18))
    }

    private var inspector: some View {
        ScrollView { installationPanel }.frame(maxWidth: .infinity, maxHeight: .infinity).modifier(ToolSurface())
    }

    @ViewBuilder private var installationPanel: some View {
        if let row = current {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(L("Installation locations", "安装位置", key: "tool_library.locations")).font(.headline)
                    Spacer()
                }.padding(.bottom, 7)
                if let item = row.install {
                    target(row.tool, item.agent, item)
                } else if case .unavailable = row.tool.payload {
                    Label(L("This registry entry requires a package or extra credentials. Use Add MCP server to configure it manually.", "此目录项需要软件包或额外凭据，请通过「添加 MCP 服务」手动配置。"), systemImage: "info.circle").font(.callout)
                } else {
                    ForEach(ToolAgent.allCases) { agent in
                        if agent != .codex { Divider() }
                        let existing = inventory.entries.first { $0.agent == agent && $0.name == row.tool.name && $0.kind == row.tool.kind }
                        target(row.tool, agent, existing)
                    }
                }
                if row.tool.kind == .skill {
                    Label(L("OpenCode also reads the standard Codex and Claude skill directories.", "OpenCode 也会读取 Codex 和 Claude 的标准共享技能目录。"), systemImage: "arrow.triangle.branch")
                        .font(.caption).foregroundStyle(.secondary).padding(.top, 6)
                }
            }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func target(_ tool: LibraryTool, _ agent: ToolAgent, _ item: ToolInstall?) -> some View {
        let removable = item?.state == .managed && (installed || item?.adopted == true || item?.source == tool.source)
        let path = item?.path ?? locations[agent] ?? ""
        return HStack(spacing: 10) {
            ProviderIconView(agent.libraryAsset, size: 20)
                .frame(width: 33, height: 33)
                .background(AppSurface.row(scheme), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 5) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { Text(agent.rawValue).font(.body.weight(.semibold)); if let item { badge(item, removable) } }
                    VStack(alignment: .leading, spacing: 3) { Text(agent.rawValue).font(.body.weight(.semibold)); if let item { badge(item, removable) } }
                }
                Text((path as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle).help(path).textSelection(.enabled)
                if installed, let item, item.path.hasPrefix("/") {
                    Button(L("Show in Finder", "在访达中显示", key: "tool_library.reveal")) {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
                    }.buttonStyle(.link).font(.caption)
                }
            }
            Spacer(minLength: 0)
            if let item {
                if removable {
                    Button(L("Remove…", "卸载…", key: "tool_library.remove_preview")) { perform { change = try await library.previewRemoval(item) } }
                        .buttonBorderShape(.capsule).controlSize(.small)
                } else if item.state == .external {
                    Button(L("Manage…", "纳入管理…", key: "tool_library.adopt_preview")) {
                        perform { change = try await library.previewAdoption(item) }
                    }.buttonBorderShape(.capsule).controlSize(.small)
                }
            } else {
                Button { prepare(tool, agent) } label: {
                    Label(L("Install…", "安装…", key: "tool_library.install_preview"), systemImage: "plus")
                }.buttonBorderShape(.capsule).controlSize(.small).disabled(preparation != nil)
            }
        }.padding(.vertical, 11)
    }

    private func badge(_ item: ToolInstall, _ removable: Bool) -> ToolBadge {
        switch item.state {
        case .managed where removable: ToolBadge(title: L("Managed", "已托管"), symbol: "checkmark", color: ToolKind.mcp.ink(scheme))
        case .managed: ToolBadge(title: L("Name in use", "名称已占用"), symbol: "equal.circle", color: .secondary)
        case .external: ToolBadge(title: L("Unmanaged", "未托管", key: "tool_library.unmanaged"), symbol: "arrow.up.right", color: .secondary)
        case .modified: ToolBadge(title: L("Modified", "已修改", key: "tool_library.modified"), symbol: "pencil", color: .orange)
        }
    }


    private func prepare(_ tool: LibraryTool, _ agent: ToolAgent) {
        guard preparation == nil else { return }
        feedback = nil
        preparation = Task {
            defer { preparation = nil }
            do {
                let bundle = try await ToolCatalog.prepare(tool)
                try Task.checkCancellation()
                let preview = try await library.preview(tool, agent: agent, bundle: bundle)
                try Task.checkCancellation()
                change = preview
            } catch {
                if !Task.isCancelled {
                    feedback = .init(message: issueText(error), isError: true)
                    await refresh()
                }
            }
        }
    }
    private func refresh() async { inventory = await library.inventory(); loaded = true }
    private func perform(_ action: @escaping () async throws -> Void) {
        guard !busy else { return }; busy = true; feedback = nil
        Task {
            defer { busy = false }
            do { try await action() }
            catch {
                feedback = .init(message: issueText(error), isError: true)
                await refresh()
            }
        }
    }
    private func resetSearch() {
        searchTask?.cancel()
        searchTask = nil
        searchID = UUID()
        searching = false
        online = []
        feedback = nil
    }
    private func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        resetSearch()
        let token = searchID, kinds = kind.map { [$0] } ?? ToolKind.allCases
        searching = true
        searchTask = Task {
            var rows: [LibraryTool] = [], errors: [String] = []
            for k in kinds {
                guard searchID == token else { return }
                do { rows += try await ToolCatalog.search(text, kind: k) }
                catch { errors.append("\(k.rawValue): \(issueText(error))") }
            }
            guard searchID == token else { return }
            online = rows; searching = false; searchTask = nil
            feedback = .init(message: errors.isEmpty ? L("\(rows.count) online results", "在线目录返回 \(rows.count) 项") : errors.joined(separator: "\n"), isError: !errors.isEmpty)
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
