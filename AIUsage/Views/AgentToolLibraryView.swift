import AppKit
import SwiftUI
import AgentTools

private func issueText(_ error: Error) -> String {
    if let issue = error as? LibraryIssue { return toolIssueText(issue) }
    return error.localizedDescription
}

private struct ToolFeedback: Identifiable {
    let id = UUID(), message: String
    var isError = false
    /// 刚卸载的项：浮层提供「撤销」。
    var undo: ToolRemoval? = nil
}

/// 工具库页面：只负责呈现 AgentTools 给出的状态与可执行操作，不自行推断。
/// 「发现」回答"能装什么、装到哪、还有谁会加载"；「已安装」以物理位置为单位回答"在哪、谁在用、谁管理、下一步"。
struct AgentToolLibraryView: View {
    private enum Mode: Hashable { case discover, installed }

    @State private var mode = Mode.discover
    @State private var kind: ToolKind?
    @State private var client: ToolAgent?
    @State private var query = ""
    @State private var inventory = ToolInventory()
    @State private var inventoryVersion = 0
    @State private var loaded = false
    @State private var refreshing = false
    @State private var online: [LibraryTool] = []
    @State private var added: [LibraryTool] = []
    @State private var selection: String?
    @State private var targets: [ToolTarget] = []
    /// targets 所属的工具；切换选中项时旧结果不再显示，避免短暂呈现上一个工具的状态。
    @State private var targetsTool: String?
    @State private var change: ToolChange?
    @State private var customMCP = false
    @State private var busy = false
    @State private var searchTask: Task<Void, Never>?
    @State private var searching = false
    @State private var searchID = UUID()
    @State private var feedback: ToolFeedback?
    @State private var preparation: Task<Void, Never>?
    @State private var showNotices = false
    @State private var batch: ToolBatch?
    @State private var showRemovals = false
    @State private var batchIsFirstRun = false
    /// 首次进入且 AIUsage 尚未托管任何工具时，只主动询问一次是否全部纳管。
    @AppStorage("agentTools.adoptAllPrompted") private var adoptAllPrompted = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @FocusState private var searchFocused: Bool

    private let library: ToolLibrary
    init(library: ToolLibrary = .shared) { self.library = library }

    // MARK: - 数据

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var catalog: [LibraryTool] {
        var seen = Set<String>()
        let local = (added + ToolCatalog.featured).filter {
            term.isEmpty || [$0.title, $0.name, $0.source, $0.summary, $0.summaryZh ?? ""].contains { $0.localizedCaseInsensitiveContains(term) }
        }
        return (local + online).filter { (kind == nil || $0.kind == kind) && seen.insert($0.id).inserted }
    }

    private var installed: [ToolInstall] {
        inventory.locations.filter { item in
            (kind == nil || item.kind == kind) && (client == nil || item.readers.contains(client!)) &&
            (term.isEmpty || ([item.name, item.path, item.summary.endpoint ?? "", item.summary.description ?? ""] + item.readers.map(\.rawValue))
                .contains { $0.localizedCaseInsensitiveContains(term) })
        }
    }

    private var hasIsland: Bool { preparation != nil || searching || busy || feedback != nil }
    private var expiryID: UUID? {
        guard preparation == nil, !busy, !searching, !voiceOver, let feedback, !feedback.isError, feedback.undo == nil else { return nil }
        return feedback.id
    }

    // MARK: - 页面

    var body: some View {
        let tools = mode == .discover ? catalog : []
        let installs = mode == .installed ? installed : []
        let selectedTool = tools.first { $0.id == selection } ?? tools.first
        let selectedInstall = installs.first { $0.location == selection } ?? installs.first
        VStack(spacing: 0) {
            header
            GeometryReader { geo in
                let wide = geo.size.width >= 700
                let listWidth = min(380, max(280, geo.size.width * 0.38))
                Group {
                    if wide {
                        HStack(alignment: .top, spacing: 12) {
                            listCard(tools: tools, installs: installs, selected: selectedTool?.id ?? selectedInstall?.location)
                                .frame(width: listWidth)
                            detailColumn(tool: selectedTool, install: selectedInstall)
                        }
                    } else {
                        VStack(spacing: 10) {
                            listCard(tools: tools, installs: installs, selected: selectedTool?.id ?? selectedInstall?.location)
                                .frame(height: min(260, max(170, geo.size.height * 0.4)))
                            detailColumn(tool: selectedTool, install: selectedInstall)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .padding(.horizontal, 16).padding(.bottom, 14)
        }
        .background(AppSurface.page(scheme))
        .background(alignment: .topLeading) {
            // ⌘F 聚焦搜索框，与会话页一致。
            Button("") { searchFocused = true }.keyboardShortcut("f", modifiers: .command).hidden()
        }
        .disabled(busy)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if hasIsland {
                island.frame(maxWidth: 560).padding(.horizontal, 16).padding(.bottom, 10)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: hasIsland)
        .task(id: expiryID) {
            guard let id = expiryID else { return }
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled && feedback?.id == id { feedback = nil }
        }
        .task {
            await refresh()
            let locations = inventory.locations
            if !adoptAllPrompted, !locations.contains(where: { $0.state == .managed }), locations.contains(where: { $0.nextAction == .adopt }) {
                adoptAllPrompted = true
                openBatch(locations, firstRun: true)
            }
        }
        .task(id: TargetKey(tool: selectedTool?.id, version: inventoryVersion)) {
            guard let tool = selectedTool else { targets = []; targetsTool = nil; return }
            let next = await library.targets(for: tool, in: inventory)
            if !Task.isCancelled { targets = next; targetsTool = tool.id }
        }
        .onDisappear { preparation?.cancel(); resetSearch() }
        .onChange(of: query) { _, _ in if mode == .discover { resetSearch() } }
        .onChange(of: mode) { _, _ in resetSearch(keepFeedback: true); query = ""; selection = nil }
        .sheet(item: $change) { plan in
            AgentToolReviewSheet(plan: plan) {
                change = nil
                perform {
                    try await library.apply(plan)
                    await refresh()
                    feedback = .init(message: completionMessage(plan), undo: plan.action == .remove ? plan.removal : nil)
                }
            }
        }
        .sheet(isPresented: $customMCP) { AgentMCPEntrySheet { tool in customMCP = false; add(tool) } }
        .sheet(isPresented: $showRemovals) {
            AgentToolRemovedSheet(removals: inventory.removals) { removal in
                showRemovals = false
                perform { change = try await library.previewRestore(removal) }
            }
        }
        .sheet(item: $batch) { pending in
            AgentToolBatchSheet(batch: pending, firstRun: batchIsFirstRun) {
                batch = nil
                perform {
                    let result = await library.applyAll(pending)
                    await refresh()
                    if !result.applied.isEmpty, mode == .discover { mode = .installed }
                    let failures = result.failed.map { "\($0.change.name)：\(toolIssueText($0.issue))" }
                    let done = L("AIUsage now manages \(result.applied.count) tools.", "已将 \(result.applied.count) 个工具纳入管理。")
                    feedback = .init(message: failures.isEmpty ? done : ([done] + failures).joined(separator: "\n"), isError: !failures.isEmpty)
                }
            }
        }
    }

    private func openBatch(_ items: [ToolInstall], firstRun: Bool) {
        perform {
            let preview = await library.previewAdoptions(items)
            guard !preview.changes.isEmpty else {
                feedback = .init(message: L("Nothing here can be managed right now.", "当前没有可以纳入管理的工具。"), isError: true)
                return
            }
            batchIsFirstRun = firstRun
            batch = preview
        }
    }

    private struct TargetKey: Hashable { let tool: String?, version: Int }

    // MARK: - 页头

    private var header: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(L("Tool Library", "工具库", key: "nav.agent_tools")).font(.system(size: 20, weight: .bold))
                if loaded {
                    Text(headerSummary).font(.system(size: 11.5)).foregroundStyle(AppContent.tertiary(scheme))
                        .lineLimit(1).monospacedDigit()
                }
                Spacer(minLength: 8)
                if refreshing { ProgressView().controlSize(.small) }
                if !inventory.removals.isEmpty {
                    Button { showRemovals = true } label: { Image(systemName: "clock.arrow.circlepath") }
                        .buttonStyle(SessionIconButtonStyle())
                        .help(L("Recently removed (\(inventory.removals.count))", "最近卸载（\(inventory.removals.count)）"))
                        .accessibilityLabel(L("Recently removed, \(inventory.removals.count) items", "最近卸载，\(inventory.removals.count) 项"))
                }
                Button { Task { await refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(SessionIconButtonStyle())
                    .keyboardShortcut("r", modifiers: .command)
                    .help(L("Rescan installed tools (⌘R)", "重新读取本机安装状态（⌘R）"))
                    .accessibilityLabel(L("Rescan installed tools", "重新读取本机安装状态"))
                Menu {
                    Button(L("Add MCP Server…", "添加 MCP 服务…")) { customMCP = true }
                    Button(L("Import Skill Folder…", "导入 Skill 文件夹…")) { pickFolder() }
                } label: {
                    ProviderActionLabel(title: L("Add", "添加", key: "tool_library.add"), systemImage: "plus")
                }
                .accessibilityLabel(L("Add", "添加", key: "tool_library.add"))
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help(L("Add an MCP server or import a skill folder", "添加 MCP 服务或导入 Skill 文件夹"))
            }
            HStack(spacing: 10) {
                ToolSegmentTrack {
                    ToolSegmentButton(selected: mode == .discover, action: { mode = .discover }) {
                        Text(L("Discover", "发现", key: "tool_library.discover"))
                    }
                    ToolSegmentButton(selected: mode == .installed, action: { mode = .installed }) {
                        Text(L("Installed", "已安装", key: "tool_library.installed"))
                        if loaded { Text("\(inventory.locations.count)").monospacedDigit().foregroundStyle(AppContent.tertiary(scheme)) }
                    }
                }
                .fixedSize()
                .accessibilityElement(children: .contain).accessibilityLabel(L("Library view", "工具库视图"))
                Spacer(minLength: 8)
                ToolSegmentTrack {
                    ForEach([nil, ToolKind.mcp, ToolKind.skill], id: \.self) { value in
                        ToolSegmentButton(selected: kind == value, action: { kind = value }) {
                            if let value { Image(systemName: value.librarySymbol).imageScale(.small).accessibilityHidden(true) }
                            Text(value?.rawValue ?? L("All", "全部", key: "common.all"))
                        }
                    }
                }
                .fixedSize()
                .accessibilityElement(children: .contain).accessibilityLabel(L("Type", "类型", key: "tool_library.type"))
            }
            HStack(spacing: 8) {
                searchField
                if mode == .discover {
                    Button { search() } label: {
                        ProviderActionLabel(title: L("Search Online", "在线搜索"), systemImage: "globe")
                    }
                    .buttonStyle(.plain).fixedSize()
                    .disabled(term.isEmpty || searching)
                    .help(L("Search MCP Registry and skills.sh (Return)", "搜索 MCP Registry 与 skills.sh（回车）"))
                }
            }
            if mode == .installed { clientFilter }
        }
        .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 12)
    }

    private var headerSummary: String {
        let all = inventory.locations
        let managed = all.filter { $0.state == .managed }.count
        return L("\(all.count) on this Mac · \(managed) managed by AIUsage", "此 Mac 上 \(all.count) 个 · AIUsage 托管 \(managed) 个")
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(AppContent.tertiary(scheme)).accessibilityHidden(true)
            TextField(mode == .discover ? L("Search tools or publishers", "搜索工具或发布者") : L("Filter by name, path or client", "按名称、路径或客户端筛选"),
                      text: $query)
                .textFieldStyle(.plain).font(.system(size: 13))
                .focused($searchFocused)
                .onSubmit { if mode == .discover { search() } }
                .onExitCommand { query = "" }
                .accessibilityLabel(mode == .discover ? L("Search tools", "搜索工具") : L("Filter installed tools", "筛选已安装工具"))
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(AppContent.tertiary(scheme)) }
                    .buttonStyle(.plain).accessibilityLabel(L("Clear search", "清除搜索"))
            } else {
                Text("⌘F").font(.system(size: 10.5, weight: .medium)).foregroundStyle(AppContent.tertiary(scheme))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(AppStroke.subtle(scheme)))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 10).frame(height: 32)
        .background(AppSurface.elevated(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .stroke(searchFocused ? AppAccent.control(scheme).opacity(0.6) : AppStroke.subtle(scheme)))
    }

    /// 「谁在用」的筛选：数量按物理位置计，共享目录单独注明，未检测到的客户端照实标出。
    private var clientFilter: some View {
        ToolSegmentTrack {
            ToolSegmentButton(selected: client == nil, action: { client = nil }) {
                Text(L("All clients", "全部客户端"))
                Text("\(inventory.locations.count)").monospacedDigit().foregroundStyle(AppContent.tertiary(scheme))
            }
            ForEach(ToolAgent.allCases) { agent in
                let usage = inventory.usage(of: agent)
                ToolSegmentButton(selected: client == agent, action: { client = agent }) {
                    ProviderIconView(agent.libraryAsset, size: 12).accessibilityHidden(true)
                    Text(agent.rawValue)
                    Text("\(usage.own + usage.shared)").monospacedDigit().foregroundStyle(AppContent.tertiary(scheme))
                }
                .help(clientHelp(agent, usage))
                .accessibilityLabel(Text(agent.rawValue + ", " + clientHelp(agent, usage)))
                .opacity(inventory.detected.contains(agent) || usage.own + usage.shared > 0 ? 1 : 0.55)
            }
        }
        .frame(maxWidth: 620, alignment: .leading)
        .accessibilityElement(children: .contain).accessibilityLabel(L("Client", "客户端"))
    }

    private func clientHelp(_ agent: ToolAgent, _ usage: (own: Int, shared: Int)) -> String {
        if !inventory.detected.contains(agent) && usage.own + usage.shared == 0 {
            return L("No configuration found for \(agent.rawValue) on this Mac.", "此 Mac 上未检测到 \(agent.rawValue) 的配置。")
        }
        return usage.shared > 0
            ? L("\(usage.own) in its own locations, \(usage.shared) read from shared skill folders", "自有位置 \(usage.own) 个，经共享 Skill 目录读取 \(usage.shared) 个")
            : L("\(usage.own) tools", "\(usage.own) 个工具")
    }

    // MARK: - 列表

    private func listCard(tools: [LibraryTool], installs: [ToolInstall], selected: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(mode == .discover ? (online.isEmpty ? L("Featured", "精选") : L("Featured and online", "精选与在线结果")) : L("Locations", "安装位置"))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if !inventory.notices.isEmpty {
                    Button { showNotices = true } label: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                        .buttonStyle(.plain)
                        .help(L("Some locations could not be read", "部分位置未能读取"))
                        .accessibilityLabel(L("Some locations could not be read", "部分位置未能读取"))
                        .popover(isPresented: $showNotices) { noticeList }
                }
                Text("\(mode == .discover ? tools.count : installs.count)")
                    .font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(.secondary)
                    .padding(.horizontal, 7).padding(.vertical, 1.5).background(AppSurface.chip(scheme), in: Capsule())
            }
            .padding(.horizontal, 12).padding(.top, 11).padding(.bottom, 6)
            if mode == .installed { adoptAllBanner(installs) }
            if (mode == .discover ? tools.isEmpty : installs.isEmpty) {
                emptyList
            } else {
                List(selection: Binding(get: { selected }, set: { selection = $0 })) {
                    if mode == .discover {
                        ForEach(tools) { tool in
                            ToolListRow(kind: tool.kind, title: tool.title, subtitle: tool.source, tag: catalogTag(tool)).tag(tool.id)
                        }
                    } else {
                        ForEach(installs, id: \.location) { item in
                            ToolListRow(kind: item.kind, title: item.name, subtitle: locationSubtitle(item), chip: item.statusChip).tag(item.location)
                        }
                    }
                }
                .listStyle(.inset).scrollContentBackground(.hidden)
            }
            if mode == .discover { macOverview }
        }
        .modifier(ToolSurface())
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// 列表里有未托管的工具时，一键纳管当前列表（随类型与客户端筛选）。
    @ViewBuilder
    private func adoptAllBanner(_ installs: [ToolInstall]) -> some View {
        let pending = installs.filter { $0.nextAction == .adopt }
        if !pending.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal").foregroundStyle(ToolKind.mcp.ink(scheme)).accessibilityHidden(true)
                Text(L("\(pending.count) not managed yet", "\(pending.count) 个尚未托管"))
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(AppContent.secondary(scheme))
                Spacer(minLength: 6)
                Button { openBatch(installs, firstRun: false) } label: {
                    Text(L("Manage All…", "全部纳入管理…")).font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(AppAccent.control(scheme))
                }
                .buttonStyle(.plain)
                .help(L("Register every tool in this list without changing any file", "登记当前列表中的全部工具，不改动任何文件"))
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(ToolKind.mcp.ink(scheme).opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(.horizontal, 10).padding(.bottom, 4)
        }
    }

    private func catalogTag(_ tool: LibraryTool) -> String? {
        if case .unavailable = tool.payload { return L("Manual setup", "需手动配置") }
        if let installs = tool.installs { return L("\(toolCompactCount(installs)) installs", "\(toolCompactCount(installs)) 次安装") }
        return nil
    }

    private func locationSubtitle(_ item: ToolInstall) -> String {
        let place = item.scope.map { L("Project ", "项目 ") + toolDisplayPath($0) } ?? toolDisplayPath(item.kind == .skill ? (item.path as NSString).deletingLastPathComponent : item.path)
        return toolAgentList(item.readers) + " · " + place
    }

    private var emptyList: some View {
        ContentUnavailableView {
            Label(L("No matching tools", "没有匹配的工具"), systemImage: "magnifyingglass")
        } description: {
            Text(mode == .installed
                 ? (inventory.locations.isEmpty ? L("No MCP servers or skills were found for Codex, Claude Code or OpenCode.", "没有在 Codex、Claude Code 或 OpenCode 中找到 MCP 服务或 Skill。")
                    : L("Change the filter or client.", "调整筛选条件或客户端。"))
                 : L("Press Return to search MCP Registry and skills.sh.", "按回车搜索 MCP Registry 与 skills.sh。"))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 「此 Mac 上」：每个客户端在用多少；点一下即进入「已安装」并按该客户端筛选。
    private var macOverview: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack(spacing: 6) {
                Text(L("On this Mac", "此 Mac 上", key: "tool_library.on_mac"))
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(AppContent.secondary(scheme))
                Spacer(minLength: 4)
                ForEach(ToolAgent.allCases) { agent in
                    let usage = inventory.usage(of: agent)
                    Button { mode = .installed; DispatchQueue.main.async { client = agent } } label: {
                        HStack(spacing: 4) {
                            ProviderIconView(agent.libraryAsset, size: 12).accessibilityHidden(true)
                            Text(loaded ? "\(usage.own + usage.shared)" : "–").monospacedDigit()
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 7).frame(height: 22)
                        .background(AppSurface.chip(scheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .opacity(inventory.detected.contains(agent) || usage.own + usage.shared > 0 ? 1 : 0.5)
                    }
                    .buttonStyle(.plain)
                    .help(agent.rawValue + " · " + clientHelp(agent, usage))
                    .accessibilityLabel(Text(agent.rawValue + ", " + clientHelp(agent, usage)))
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 9)
        }
    }

    private var noticeList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Some locations could not be read", "部分位置未能读取")).font(.headline)
            ForEach(inventory.notices.indices, id: \.self) { index in
                let notice = inventory.notices[index]
                Text("\(notice.agent.rawValue) · \(notice.kind.rawValue)：\(toolIssueText(notice.issue))")
                    .font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        .padding(16).frame(width: 360)
    }

    // MARK: - 详情

    @ViewBuilder
    private func detailColumn(tool: LibraryTool?, install: ToolInstall?) -> some View {
        if mode == .discover, let tool {
            VStack(spacing: 12) {
                ToolIdentityCard(kind: tool.kind, title: tool.title, caption: tool.source,
                                 summary: tool.summary == tool.source ? nil : L(tool.summary, tool.summaryZh ?? tool.summary),
                                 trailing: catalogTag(tool))
                ScrollView { targetList(tool).modifier(ToolSurface()) }.scrollBounceBehavior(.basedOnSize)
            }
        } else if mode == .installed, let install {
            VStack(spacing: 12) {
                ToolIdentityCard(kind: install.kind, title: install.name,
                                 caption: L("Used by ", "使用者：") + toolAgentList(install.readers),
                                 summary: install.kind == .skill ? install.summary.description : nil,
                                 trailing: install.statusChip.title)
                ScrollView { locationDetail(install).modifier(ToolSurface()) }.scrollBounceBehavior(.basedOnSize)
            }
        } else {
            ContentUnavailableView(L("Select a tool", "选择一个工具"), systemImage: "sidebar.left")
                .frame(maxWidth: .infinity, maxHeight: .infinity).modifier(ToolSurface())
        }
    }

    private func targetList(_ tool: LibraryTool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L("Install for", "安装到")).font(.system(size: 13, weight: .semibold)).padding(.bottom, 4)
            let current = targetsTool == tool.id ? targets : []
            if current.isEmpty { ProgressView().controlSize(.small).padding(.vertical, 12) }
            ForEach(Array(current.enumerated()), id: \.element.id) { index, target in
                if index > 0 { Divider() }
                targetRow(tool, target)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func targetRow(_ tool: LibraryTool, _ target: ToolTarget) -> some View {
        HStack(alignment: .top, spacing: 10) {
            ProviderIconView(target.agent.libraryAsset, size: 17)
                .frame(width: 30, height: 30)
                .background(AppSurface.row(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(target.agent.rawValue).font(.system(size: 13, weight: .semibold))
                    if let existing = target.existing { existing.statusChip }
                    else if !target.detected { ToolStatusChip(title: L("Not detected", "未检测到"), symbol: "questionmark.circle", tone: .neutral) }
                }
                Text(toolDisplayPath(target.path)).font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(target.path).textSelection(.enabled)
                if !target.sharedWith.isEmpty {
                    Label(L("Same folder is also loaded by \(toolAgentList(target.sharedWith))", "同一目录也由 \(toolAgentList(target.sharedWith)) 加载"),
                          systemImage: "arrow.triangle.branch")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if case .unavailable(let reason) = target.action {
                    Text(toolIssueText(reason)).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            Spacer(minLength: 6)
            targetButton(tool, target)
        }
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private func targetButton(_ tool: LibraryTool, _ target: ToolTarget) -> some View {
        switch target.action {
        case .install:
            Button { prepare(tool, target.agent) } label: {
                ProviderActionLabel(title: L("Install…", "安装…", key: "tool_library.install_preview"), systemImage: "plus",
                                    style: target.detected ? .primary : .secondary)
            }
            .buttonStyle(.plain).fixedSize().disabled(preparation != nil)
            .accessibilityLabel(L("Install for \(target.agent.rawValue)…", "安装到 \(target.agent.rawValue)…"))
        case .adopt:
            if let existing = target.existing {
                Button { perform { change = try await library.previewAdoption(existing) } } label: {
                    ProviderActionLabel(title: L("Manage…", "纳入管理…", key: "tool_library.adopt_preview"), systemImage: "checkmark.circle")
                }
                .buttonStyle(.plain).fixedSize()
                .accessibilityLabel(L("Manage the \(target.agent.rawValue) installation…", "将 \(target.agent.rawValue) 中的这一项纳入管理…"))
            }
        case .remove:
            if let existing = target.existing {
                Button { perform { change = try await library.previewRemoval(existing) } } label: {
                    ProviderActionLabel(title: L("Remove…", "卸载…", key: "tool_library.remove_preview"), systemImage: "trash")
                }
                .buttonStyle(.plain).fixedSize()
                .accessibilityLabel(L("Remove from \(target.agent.rawValue)…", "从 \(target.agent.rawValue) 卸载…"))
            }
        case .unavailable:
            Image(systemName: "lock.fill").foregroundStyle(AppContent.tertiary(scheme)).padding(.top, 8)
                .accessibilityLabel(L("Not available", "不可操作"))
        }
    }

    private func locationDetail(_ item: ToolInstall) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 11) {
                GridRow {
                    detailLabel(L("Location", "位置"))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(toolDisplayPath(item.path)).font(.system(size: 12.5)).textSelection(.enabled)
                            .lineLimit(2).truncationMode(.middle).help(item.path)
                        if let scope = item.scope {
                            Text(L("Project: ", "项目：") + toolDisplayPath(scope)).font(.system(size: 11.5)).foregroundStyle(.secondary)
                        }
                        Button(L("Show in Finder", "在访达中显示", key: "tool_library.reveal")) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
                        }
                        .buttonStyle(.link).font(.system(size: 11.5))
                    }
                }
                GridRow {
                    detailLabel(L("Used by", "使用者"))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            ForEach(item.readers) { agent in
                                HStack(spacing: 4) {
                                    ProviderIconView(agent.libraryAsset, size: 12).accessibilityHidden(true)
                                    Text(agent.rawValue)
                                }
                                .font(.system(size: 11.5, weight: .medium))
                                .padding(.horizontal, 7).frame(height: 22)
                                .background(AppSurface.chip(scheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                        }
                        if item.readers.count > 1 {
                            Text(L("Shared folder: changes here affect every client listed.", "共享目录：在这里的改动会同时影响以上客户端。"))
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                }
                GridRow {
                    detailLabel(L("Managed by", "管理"))
                    VStack(alignment: .leading, spacing: 3) {
                        item.statusChip
                        Text(managementText(item)).font(.system(size: 11.5)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
                if let summary = item.summaryText {
                    GridRow {
                        detailLabel(item.kind == .mcp ? L("Configuration", "配置") : L("Description", "说明"))
                        Text(summary).font(.system(size: 12)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Divider()
            nextStep(item)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detailLabel(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(AppContent.secondary(scheme)).gridColumnAlignment(.trailing)
    }

    private func managementText(_ item: ToolInstall) -> String {
        if let blocker = item.blocker { return toolIssueText(blocker) }
        switch item.state {
        case .managed:
            return item.adopted ? L("Registered from an existing installation. AIUsage can remove it.", "由本机已有安装登记而来，可在这里卸载。")
                : L("Installed by AIUsage from \(item.source ?? "?").", "由 AIUsage 从 \(item.source ?? "?") 安装。")
        case .external: return L("Not registered with AIUsage yet. Manage it to remove it here later.", "尚未在 AIUsage 登记。纳入管理后可在这里卸载。")
        case .modified:
            if case .unavailable(let reason) = item.nextAction { return toolIssueText(reason) }
            return ""
        }
    }

    /// 唯一的下一步：按钮旁边一句话说明会改动什么、影响谁。
    @ViewBuilder
    private func nextStep(_ item: ToolInstall) -> some View {
        switch item.nextAction {
        case .adopt:
            actionRow(button: L("Manage…", "纳入管理…", key: "tool_library.adopt_preview"), symbol: "checkmark.circle", primary: true,
                      note: L("Only registers it with AIUsage; no file is changed.", "只在 AIUsage 登记，不改动任何文件。")) {
                perform { change = try await library.previewAdoption(item) }
            }
        case .remove:
            actionRow(button: L("Remove…", "卸载…", key: "tool_library.remove_preview"), symbol: "trash", primary: false,
                      note: item.kind == .mcp
                        ? L("Removes only this entry. Its definition is kept, so you can undo or restore it later.", "只移除这一项。原定义会留存，可以撤销或稍后恢复。")
                        : L("Moves the folder aside; \(toolAgentList(item.readers)) will stop loading it. You can undo or restore it later.", "目录移入归档，\(toolAgentList(item.readers)) 将不再加载它；可以撤销或稍后恢复。")) {
                perform { change = try await library.previewRemoval(item) }
            }
        case .unavailable(let reason):
            Label(toolIssueText(reason), systemImage: "lock.fill")
                .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func actionRow(button: String, symbol: String, primary: Bool, note: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Button(action: action) { ProviderActionLabel(title: button, systemImage: symbol, style: primary ? .primary : .secondary) }
                .buttonStyle(.plain).fixedSize()
            Text(note).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 浮层

    @ViewBuilder private var island: some View {
        if preparation != nil {
            ToolOperationIsland(message: L("Preparing installation preview…", "正在准备安装预览…"), tone: .working,
                                actionLabel: L("Cancel", "取消", key: "tool_library.cancel")) { preparation?.cancel() }
        } else if busy {
            ToolOperationIsland(message: L("Processing changes…", "正在处理变更…"), tone: .working, actionLabel: nil) {}
        } else if searching {
            ToolOperationIsland(message: L("Searching MCP Registry and skills.sh…", "正在搜索 MCP Registry 与 skills.sh…"), tone: .working,
                                actionLabel: L("Cancel", "取消", key: "tool_library.cancel")) { resetSearch() }
        } else if let feedback {
            ToolOperationIsland(message: feedback.message, tone: feedback.isError ? .warning : .success,
                                actionLabel: L("Dismiss", "关闭"), action: { self.feedback = nil },
                                secondaryLabel: feedback.undo == nil ? nil : L("Undo", "撤销"),
                                secondaryAction: { if let removal = feedback.undo { undo(removal) } })
        }
    }

    private func completionMessage(_ plan: ToolChange) -> String {
        let others = plan.affectedAgents.filter { $0 != plan.agent }
        switch plan.action {
        case .install:
            let also = others.isEmpty ? "" : L(" \(toolAgentList(others)) will load it too.", "\(toolAgentList(others)) 也会加载。")
            return L("Installed for \(plan.agent.rawValue).\(also) Start a new CLI session to use it.",
                     "已安装到 \(plan.agent.rawValue)。\(also)新建 CLI 会话后生效。")
        case .remove:
            return plan.kind == .mcp
                ? L("Removed from \(plan.agent.rawValue). The original definition was backed up.", "已从 \(plan.agent.rawValue) 卸载，原定义已备份。")
                : L("Removed from \(toolAgentList(plan.affectedAgents)). The folder was moved to Removed.", "已从 \(toolAgentList(plan.affectedAgents)) 卸载，目录已移入 Removed。")
        case .adopt: return L("AIUsage now manages \(plan.name).", "已将 \(plan.name) 纳入管理。")
        case .restore: return L("Restored \(plan.name) for \(toolAgentList(plan.affectedAgents)).", "已恢复 \(plan.name)，\(toolAgentList(plan.affectedAgents)) 可以再次加载。")
        }
    }

    /// 撤销刚才的卸载：与「最近卸载」中的恢复走同一套预览与核对，只是不再弹确认窗。
    private func undo(_ removal: ToolRemoval) {
        perform {
            let plan = try await library.previewRestore(removal)
            try await library.apply(plan)
            await refresh()
            feedback = .init(message: L("Removal undone. \(removal.name) is back.", "已撤销卸载，\(removal.name) 已恢复。"))
        }
    }

    // MARK: - 操作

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

    private func refresh() async {
        refreshing = true
        inventory = await library.inventory()
        inventoryVersion += 1
        loaded = true; refreshing = false
    }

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

    /// 结束在线搜索。切换视图时保留操作结果提示（例如一键纳管后自动切到「已安装」）。
    private func resetSearch(keepFeedback: Bool = false) {
        searchTask?.cancel()
        searchTask = nil
        searchID = UUID()
        searching = false
        online = []
        if !keepFeedback, feedback?.undo == nil, feedback?.isError != true { feedback = nil }
    }

    /// 两个在线来源并行请求；任一来源失败只影响它自己的结果。
    private func search() {
        guard !term.isEmpty else { return }
        let text = term
        resetSearch()
        let token = searchID, kinds = kind.map { [$0] } ?? ToolKind.allCases
        searching = true
        searchTask = Task {
            let result = await ToolCatalog.search(text, kinds: kinds)
            guard searchID == token, !Task.isCancelled else { return }
            online = result.tools; searching = false; searchTask = nil
            let failures = result.failures.map { "\($0.0 == .mcp ? "MCP Registry" : "skills.sh")：\(issueText($0.1))" }
            feedback = .init(message: failures.isEmpty ? L("\(result.tools.count) online results", "在线目录返回 \(result.tools.count) 项")
                                                       : failures.joined(separator: "\n"),
                             isError: !failures.isEmpty)
        }
    }

    private func add(_ tool: LibraryTool) {
        mode = .discover; query = ""; kind = nil; resetSearch(); added.removeAll { $0.id == tool.id }
        added.insert(tool, at: 0)
        DispatchQueue.main.async { selection = tool.id }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        panel.message = L("Choose a folder that contains SKILL.md", "选择包含 SKILL.md 的文件夹")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform {
            let bundle = try await Task.detached { try SkillBundle.read(folder: url) }.value
            add(.init(bundle.name, title: bundle.name, summary: "SKILL.md", source: url.path, kind: .skill, payload: .folder(url)))
        }
    }
}
