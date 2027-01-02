import AgentTools
import AppKit
import QuotaBackend
import SwiftUI

// MARK: - Tool Library
// 工具库：左边是本机装的 MCP 与技能（同名的合成一行），右边决定它在哪些客户端启用。
// 「发现」用同样的布局浏览精选和在线目录。能做什么、为什么不能做，都由 AgentTools 判断。

struct AgentToolLibraryView: View {
    private enum Mode: String { case installed, discover }
    private enum Filter: Hashable { case all, mcp, skill, idle }

    private var store = ToolInventoryStore.shared
    private var calls = CallAnalyticsStore.shared
    private let library = ToolLibrary.shared
    @AppStorage("agentTools.mode") private var mode = Mode.installed
    @State private var filter = Filter.all
    @State private var client: ToolAgent?
    @State private var query = ""
    @State private var selection: String?
    @State private var idle: Set<String> = []
    @State private var online: [LibraryTool] = []
    @State private var added: [LibraryTool] = []
    @State private var searchTask: Task<Void, Never>?
    @State private var preparation: Task<Void, Never>?
    @State private var busy = false
    @State private var feedback: Feedback?
    @State private var plan: ToolChange?
    @State private var addsServer = false
    @State private var showsRemovals = false
    @State private var showsNotices = false
    @State private var width: CGFloat = 1_000
    @FocusState private var listFocused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private struct Feedback: Identifiable {
        let id = UUID()
        let message: String
        var isError = false
        /// 刚卸载的项可以撤销。
        var undo: ToolRemoval?
    }

    private var inventory: ToolInventory { store.inventory }
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// 本机有的客户端；都没检测到时全部列出，好让人知道支持哪些。
    private var clients: [ToolAgent] {
        let present = ToolAgent.allCases.filter { agent in inventory.detected.contains(agent) || inventory.entries.contains { $0.agent == agent } }
        return present.isEmpty ? ToolAgent.allCases : present
    }
    /// 放不下并排时，详情浮在列表上面。
    private var floats: Bool { width < 820 }

    var body: some View {
        let groups = mode == .installed ? installed : [], tools = mode == .discover ? catalog : []
        let group = groups.first { $0.id == selection } ?? (floats ? nil : groups.first)
        let tool = tools.first { $0.id == selection } ?? (floats ? nil : tools.first)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) { header; toolbar }
                .padding(.horizontal, floats ? 20 : AppSpace.page).padding(.top, 18).padding(.bottom, 14)
            Divider()
            HStack(spacing: 0) {
                list(groups: groups, tools: tools, selected: group?.id ?? tool?.id)
                    .frame(maxWidth: floats ? .infinity : min(420, max(320, width * 0.38)))
                if !floats { Divider(); detail(group: group, tool: tool) }
            }
            .frame(maxHeight: .infinity)
            .overlay(alignment: .trailing) { if floats, group != nil || tool != nil { floatingDetail(group: group, tool: tool) } }
            .clipped()
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .appPageBackground(scheme)
        .overlay(alignment: .bottom) { toast.padding(.horizontal, 20).padding(.bottom, 16) }
        .animation(.easeOut(duration: 0.18), value: feedback?.id)
        .task(id: feedback?.id) { await expireFeedback() }
        .task { reveal(); async let usage: Void = calls.refresh(); await store.refresh(); reveal(); await usage }
        .task(id: [store.version, calls.version]) {
            let usage = calls.toolUsage, inventory = inventory
            idle = await Task.detached(priority: .utility) { Set(usage.unused(in: inventory, now: Date()).map(\.id)) }.value
        }
        .onChange(of: mode) { cancelSearch(); query = ""; selection = nil }
        .onChange(of: query) { if mode == .discover { cancelSearch() } }
        .onDisappear { preparation?.cancel(); cancelSearch() }
        .sheet(item: $plan) { plan in AgentToolReviewSheet(plan: plan, clients: clients) { self.plan = nil; apply(plan) } }
        .sheet(isPresented: $addsServer) { AgentMCPEntrySheet { tool in addsServer = false; add(tool) } }
        .sheet(isPresented: $showsRemovals) {
            AgentToolRemovedSheet(removals: inventory.removals) { removal in
                showsRemovals = false
                perform { plan = try await library.previewRestore(removal) }
            }
        }
    }

    // MARK: Header

    private var header: some View {
        AppPageHeader(title: L("Tool Library", "工具库", key: "nav.agent_tools"), status: status) {
            if !inventory.notices.isEmpty {
                Button { showsNotices = true } label: { Image(systemName: "exclamationmark.triangle").foregroundStyle(AppSignal.fast) }
                    .buttonStyle(AppButtonStyle()).help(L("Some locations could not be read", "部分位置未能读取")).accessibilityLabel(L("Some locations could not be read", "部分位置未能读取"))
                    .popover(isPresented: $showsNotices, arrowEdge: .bottom) { notices }
            }
            if !inventory.removals.isEmpty {
                Button { showsRemovals = true } label: { Image(systemName: "clock.arrow.circlepath") }
                    .buttonStyle(AppButtonStyle()).help(L("Recently removed (\(inventory.removals.count))", "最近卸载（\(inventory.removals.count)）"))
                    .accessibilityLabel(L("Recently removed, \(inventory.removals.count) items", "最近卸载，\(inventory.removals.count) 项"))
            }
            Button { Task { await store.refresh(); await calls.refresh() } } label: {
                if store.isRefreshing { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
            }
            .buttonStyle(AppButtonStyle()).keyboardShortcut("r", modifiers: .command).disabled(store.isRefreshing)
            .help(L("Rescan installed tools", "重新读取本机安装状态") + "  ⌘R").accessibilityLabel(L("Rescan installed tools", "重新读取本机安装状态"))
            Menu {
                Button(L("MCP Server…", "MCP 服务…"), systemImage: ToolKind.mcp.librarySymbol) { addsServer = true }
                Button(L("Skill Folder…", "技能文件夹…"), systemImage: ToolKind.skill.librarySymbol) { pickFolder() }
            } label: { Label(L("Add", "添加", key: "tool_library.add"), systemImage: "plus") }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(AppButtonStyle(kind: .primary)).fixedSize()
                .help(L("Add an MCP server or import a skill folder", "添加 MCP 服务或导入技能文件夹"))
        }
    }

    private var status: String {
        guard store.hasLoaded else { return L("Reading installed tools…", "正在读取本机的工具…") }
        let groups = ToolGroup.build(inventory), idle = groups.filter(isIdle).count
        let total = L("\(groups.count) tools on this Mac", "本机 \(groups.count) 个工具")
        return idle > 0 ? total + L(" · \(idle) not used lately", " · \(idle) 个很久没用") : total
    }

    @ViewBuilder
    private var toolbar: some View {
        let search = AppSearchField(prompt: mode == .installed ? L("Name, path or client", "名称、路径或客户端") : L("Tool or publisher", "工具或发布者"), text: $query)
            .onSubmit { if mode == .discover { searchOnline() } }
        if width >= 900 {
            HStack(spacing: 10) { modePicker; filterPicker; if mode == .installed { clientPicker }; Spacer(minLength: 0); search.frame(maxWidth: 250) }
        } else {
            HStack(spacing: 10) { modePicker; Spacer(minLength: 0); search.frame(maxWidth: 260) }
            HStack(spacing: 10) { filterPicker; if mode == .installed { clientPicker }; Spacer(minLength: 0) }
        }
    }

    private var modePicker: some View {
        AppSegmented(segments: [.init(value: .installed, title: L("Installed", "已安装", key: "tool_library.installed")),
                                .init(value: .discover, title: L("Discover", "发现", key: "tool_library.discover"))], selection: $mode)
    }

    private var filterPicker: some View {
        let count = ToolGroup.build(inventory).filter(isIdle).count
        return AppSegmented(segments: [.init(value: .all, title: L("All", "全部")), .init(value: .mcp, title: "MCP"), .init(value: .skill, title: L("Skills", "技能"))]
            + (mode == .installed && (count > 0 || filter == .idle) ? [.init(value: .idle, title: L("Idle", "很久没用"), count: count)] : []),
            selection: Binding(get: { mode == .discover && filter == .idle ? .all : filter }, set: { filter = $0 }))
    }

    private var clientPicker: some View {
        AppSegmented(segments: [.init(value: nil, title: L("Any client", "全部客户端"))] + clients.map { agent in
            AppSegment<ToolAgent?>(value: agent, title: agent.rawValue, providerIcon: agent.libraryAsset, iconOnly: true)
        }, selection: $client)
    }

    private var notices: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Some locations could not be read", "部分位置未能读取")).font(AppFont.heading)
            ForEach(inventory.notices.indices, id: \.self) { index in
                let notice = inventory.notices[index]
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(notice.agent.rawValue) · \(notice.kind.libraryTitle)").font(AppFont.bodyStrong)
                    Text(toolIssueText(notice.issue)).font(AppFont.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
        }
        .padding(18).frame(width: 360, alignment: .leading)
    }

    // MARK: Data

    private func isIdle(_ group: ToolGroup) -> Bool { !group.shared.isEmpty && group.shared.allSatisfy { idle.contains($0.location) } }
    private func recentCalls(_ group: ToolGroup) -> Int { calls.toolUsage.tools[group.usageKey]?.recent ?? 0 }

    /// 用得多的在前，没用过的按名字排在后面。
    private var installed: [ToolGroup] {
        ToolGroup.build(inventory).filter { group in
            let kind = switch filter { case .all: true; case .mcp: group.kind == .mcp; case .skill: group.kind == .skill; case .idle: isIdle(group) }
            return kind && client.map(group.readers.contains) ?? true && (term.isEmpty || group.installs.contains { item in
                ([item.name, item.path, item.summary.endpoint ?? "", item.summary.description ?? ""] + item.readers.map(\.rawValue)).contains { $0.localizedCaseInsensitiveContains(term) }
            })
        }
        .sorted { a, b in
            if a.kind != b.kind { return a.kind == .mcp }
            let x = recentCalls(a), y = recentCalls(b)
            return x != y ? x > y : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    private var catalog: [LibraryTool] {
        var seen = Set<String>()
        let local = (added + ToolCatalog.featured).filter { tool in
            term.isEmpty || [tool.title, tool.name, tool.source, tool.summary, tool.summaryZh ?? ""].contains { $0.localizedCaseInsensitiveContains(term) }
        }
        return (local + online).filter { tool in
            let kind = switch filter { case .mcp: tool.kind == .mcp; case .skill: tool.kind == .skill; default: true }
            return kind && seen.insert(tool.id).inserted
        }
    }

    // MARK: List

    private func list(groups: [ToolGroup], tools: [LibraryTool], selected: String?) -> some View {
        let ids = groups.map(\.id) + tools.map(\.id)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if mode == .installed {
                        ForEach(ToolKind.allCases, id: \.self) { kind in
                            let members = groups.filter { $0.kind == kind }
                            if !members.isEmpty {
                                sectionTitle(kind == .mcp ? "MCP" : L("Skills", "技能"), count: members.count)
                                ForEach(members) { group in
                                    ToolRow(kind: kind, title: group.name, isSelected: group.id == selected, action: { select(group.id) }) {
                                        ToolClientIcons(readers: group.readers, columns: clients)
                                        usageText(group).frame(width: 60, alignment: .trailing)
                                    }
                                    .id(group.id)
                                }
                            }
                        }
                    } else {
                        sectionTitle(online.isEmpty ? L("Featured", "精选") : L("Featured and online", "精选与在线结果"), count: tools.count)
                        ForEach(tools) { tool in
                            ToolRow(kind: tool.kind, title: tool.title, subtitle: tool.source, isSelected: tool.id == selected, action: { select(tool.id) }) {
                                if let installs = tool.installs { Text(L("\(toolCompactCount(installs)) installs", "\(toolCompactCount(installs)) 次安装")).font(AppFont.note).foregroundStyle(.tertiary) }
                                else if isInstalled(tool) { AppTag(text: L("Installed", "已安装", key: "tool_library.installed")) }
                            }
                            .id(tool.id)
                        }
                        onlineHint
                    }
                    if ids.isEmpty, mode == .installed { empty }
                }
                .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 20)
            }
            .focusable().focusEffectDisabled().focused($listFocused)
            .onMoveCommand { direction in
                guard !ids.isEmpty, direction == .up || direction == .down else { return }
                let current = (selection ?? selected).flatMap(ids.firstIndex)
                let next = ids[current.map { min(ids.count - 1, max(0, $0 + (direction == .down ? 1 : -1))) } ?? 0]
                selection = next
                proxy.scrollTo(next)
            }
            .onExitCommand { selection = nil }
            .onChange(of: store.version) { if let selection { proxy.scrollTo(selection) } }
        }
    }

    private func select(_ id: String) { listFocused = true; selection = floats && selection == id ? nil : id }

    private func isInstalled(_ tool: LibraryTool) -> Bool { inventory.entries.contains { $0.kind == tool.kind && $0.name == tool.name } }

    private func sectionTitle(_ title: String, count: Int) -> some View {
        HStack(spacing: 7) {
            Text(title).fontWeight(.semibold)
            Text("\(count)").monospacedDigit()
        }
        .font(AppFont.note).foregroundStyle(.tertiary).padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 4)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func usageText(_ group: ToolGroup) -> some View {
        let recent = recentCalls(group)
        if !calls.hasLoaded { Text("") }
        else if recent > 0 { Text(L("\(formatNumber(recent))×", "\(formatNumber(recent)) 次")).font(AppFont.number(12, weight: .medium)).foregroundStyle(.secondary).help(L("Calls in the last 30 days", "近 30 天的调用次数")) }
        else if isIdle(group) { Text(L("Idle", "很久没用")).font(AppFont.note).foregroundStyle(AppSignal.fast).help(L("No calls on record in the last 60 days", "近 60 天没有调用记录")) }
        else { Text("—").foregroundStyle(.tertiary) }
    }

    @ViewBuilder
    private var onlineHint: some View {
        if searchTask == nil {
            HStack(spacing: 10) {
                Text(term.isEmpty ? L("Type a name, then press Return to search MCP Registry and skills.sh.", "输入名称后按回车，搜索 MCP Registry 和 skills.sh。")
                     : L("Not here? Search MCP Registry and skills.sh.", "没找到？可以搜索 MCP Registry 和 skills.sh。"))
                    .font(AppFont.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !term.isEmpty { Button(L("Search online", "在线搜索"), action: searchOnline).buttonStyle(AppButtonStyle(isCompact: true)) }
            }
            .padding(.horizontal, 10).padding(.top, 14)
        }
    }

    @ViewBuilder
    private var empty: some View {
        if !store.hasLoaded {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 220)
        } else if inventory.locations.isEmpty {
            VStack(spacing: 12) {
                PanelPlaceholder(icon: "book.closed", title: L("No tools installed yet", "还没有装工具"),
                                 message: L("MCP servers and skills in your coding agents appear here.", "各个编程工具里的 MCP 与技能会列在这里。"))
                Button(L("Browse tools", "看看有什么可装")) { mode = .discover }.buttonStyle(AppButtonStyle(kind: .primary))
            }
        } else {
            VStack(spacing: 12) {
                PanelPlaceholder(icon: "magnifyingglass", title: L("Nothing matches", "没有符合条件的工具"), message: L("Change the search or the filters.", "换个关键词或筛选条件。"))
                Button(L("Show all tools", "显示全部工具")) { query = ""; filter = .all; client = nil }.buttonStyle(AppButtonStyle())
            }
        }
    }

    // MARK: Detail

    @ViewBuilder
    private func detail(group: ToolGroup?, tool: LibraryTool?) -> some View {
        let isWorking = busy || preparation != nil
        if let group {
            InstalledToolDetail(group: group, clients: clients, inventory: inventory, version: store.version, usage: calls.toolUsage.tools[group.usageKey],
                                hasUsage: calls.hasLoaded, isWorking: isWorking, install: prepare, remove: uninstall).id(group.id)
        } else if let tool {
            CatalogToolDetail(tool: tool, clients: clients, inventory: inventory, version: store.version, isWorking: isWorking, install: prepare, remove: uninstall).id(tool.id)
        } else {
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func floatingDetail(group: ToolGroup?, tool: LibraryTool?) -> some View {
        HStack(spacing: 0) {
            Divider()
            detail(group: group, tool: tool)
                .overlay(alignment: .topTrailing) {
                    Button { selection = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).padding(12).keyboardShortcut(.cancelAction).accessibilityLabel(L("Close", "关闭"))
                }
        }
        .frame(width: min(440, width - 60))
        .background { AppSurface.floatingPanel(scheme).shadow(color: AppShadow.floatingPanel(scheme), radius: 18, x: -4) }
    }

    /// 从调用分析等页面跳过来时，选中对应的工具。
    private func reveal() {
        guard let location = store.reveal, let item = inventory.locations.first(where: { $0.location == location }) else { return }
        store.reveal = nil
        mode = .installed
        filter = .all; client = nil; query = ""
        // mode 变化会清空选择，等它生效后再选。
        DispatchQueue.main.async { selection = "\(item.kind.rawValue)/\(item.name)" }
    }

    // MARK: Feedback

    @ViewBuilder
    private var toast: some View {
        if preparation != nil {
            ToolToast(message: L("Fetching the files to install…", "正在获取要安装的文件…"), tone: .working, action: (L("Cancel", "取消", key: "tool_library.cancel"), { preparation?.cancel() }))
        } else if searchTask != nil {
            ToolToast(message: L("Searching MCP Registry and skills.sh…", "正在搜索 MCP Registry 与 skills.sh…"), tone: .working, action: (L("Cancel", "取消", key: "tool_library.cancel"), cancelSearch))
        } else if let feedback {
            ToolToast(message: feedback.message, tone: feedback.isError ? .failed : .done,
                      action: feedback.undo.map { removal in (L("Undo", "撤销"), { undo(removal) }) }, close: { self.feedback = nil })
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// 普通提示几秒后自动消失；出错和可撤销的留着，等用户处理。
    private func expireFeedback() async {
        guard let current = feedback, !current.isError, current.undo == nil, !voiceOver else { return }
        try? await Task.sleep(for: .seconds(5))
        if !Task.isCancelled, feedback?.id == current.id { feedback = nil }
    }

    // MARK: Actions

    private func perform(_ action: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        feedback = nil
        Task {
            defer { busy = false }
            do { try await action() } catch {
                feedback = .init(message: toolErrorText(error), isError: true)
                await store.refresh()
            }
        }
    }

    private func prepare(_ tool: LibraryTool, _ agent: ToolAgent) {
        guard preparation == nil, !busy else { return }
        feedback = nil
        preparation = Task {
            defer { preparation = nil }
            do {
                let bundle = try await ToolCatalog.prepare(tool)
                let next = try await library.preview(tool, agent: agent, bundle: bundle)
                try Task.checkCancellation()
                plan = next
            } catch {
                if !Task.isCancelled { feedback = .init(message: toolErrorText(error), isError: true) }
            }
        }
    }

    private func uninstall(_ install: ToolInstall) { perform { plan = try await library.previewUninstall(install) } }

    private func apply(_ plan: ToolChange) {
        perform {
            try await write(plan)
            await store.refresh()
            feedback = .init(message: done(plan), undo: plan.action == .remove ? plan.removal : nil)
        }
    }

    /// OpenCode 只在启动时读 MCP 配置，改了要提醒重启；其他客户端的新会话会自己读。
    private func write(_ plan: ToolChange) async throws {
        ClientConfigHistory.shared.begin(.opencode)
        defer { ClientConfigHistory.shared.end(.opencode) }
        try await library.apply(plan)
    }

    private func undo(_ removal: ToolRemoval) {
        perform {
            try await write(library.previewRestore(removal))
            await store.refresh()
            feedback = .init(message: L("\(removal.name) is back.", "\(removal.name) 已恢复。"))
        }
    }

    private func done(_ plan: ToolChange) -> String {
        let names = toolAgentList(plan.affectedAgents.filter(clients.contains))
        return switch plan.action {
        case .install, .restore:
            plan.kind == .mcp && plan.affectedAgents == [.openCode]
                ? L("\(plan.name) is on for OpenCode. Restart OpenCode to load it.", "\(plan.name) 已在 OpenCode 启用，重启 OpenCode 后加载。")
                : L("\(plan.name) is on for \(names). New sessions will load it.", "\(plan.name) 已在 \(names) 启用，新会话会加载它。")
        case .remove: L("\(plan.name) is off for \(names).", "\(plan.name) 已在 \(names) 停用。")
        case .adopt: ""
        }
    }

    private func cancelSearch() { searchTask?.cancel(); searchTask = nil; online = [] }

    /// 两个在线来源并行请求；任一来源失败只影响它自己的结果。
    private func searchOnline() {
        guard !term.isEmpty else { return }
        cancelSearch()
        feedback = nil
        let text = term, kinds: [ToolKind] = switch filter { case .mcp: [.mcp]; case .skill: [.skill]; default: ToolKind.allCases }
        searchTask = Task {
            let result = await ToolCatalog.search(text, kinds: kinds)
            guard !Task.isCancelled else { return }
            online = result.tools
            searchTask = nil
            let failures = result.failures.map { "\($0.0 == .mcp ? "MCP Registry" : "skills.sh")：\(toolErrorText($0.1))" }
            feedback = failures.isEmpty ? .init(message: L("\(result.tools.count) results online", "在线找到 \(result.tools.count) 项")) : .init(message: failures.joined(separator: "\n"), isError: true)
        }
    }

    private func add(_ tool: LibraryTool) {
        mode = .discover
        added.removeAll { $0.id == tool.id }
        added.insert(tool, at: 0)
        filter = .all
        DispatchQueue.main.async { selection = tool.id }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        panel.message = L("Choose a folder that contains SKILL.md", "选择包含 SKILL.md 的文件夹")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform {
            let bundle = try await Task.detached { try SkillBundle.read(folder: url) }.value
            add(.init(bundle.name, title: bundle.name, summary: "", source: url.path, kind: .skill, payload: .folder(url)))
        }
    }
}

/// 列表里的一行。
private struct ToolRow<Trailing: View>: View {
    let kind: ToolKind
    let title: String
    var subtitle: String?
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let trailing: () -> Trailing
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: kind.librarySymbol).font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(isSelected ? AppFont.bodyStrong : AppFont.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    if let subtitle { Text(subtitle).font(AppFont.tick).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                }
                Spacer(minLength: 4)
                trailing()
            }
            .padding(.horizontal, 10).frame(height: subtitle == nil ? 38 : 46)
            .background(isSelected ? AppSurface.selection(scheme) : Color.primary.opacity(hovered ? 0.035 : 0), in: RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

#Preview {
    AgentToolLibraryView().frame(width: 1_080, height: 760)
}
