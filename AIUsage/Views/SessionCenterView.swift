import Combine
import QuotaBackend
import SwiftUI

// MARK: - Session Center
// 主窗口「会话」页：左侧会话列表（搜索 / 工具筛选 / 分组），右侧阅读视图与大纲。
// 状态见 SessionCenterStore；设计文档 docs/SESSION_CENTER_DESIGN.md §5。
// 页面可见期间实时更新（文件监听），另有 30 秒定时扫描兜底：进程退出、「进行中」过期不一定伴随文件变化。

struct SessionCenterView: View {
    @ObservedObject private var store = SessionCenterStore.shared
    @State private var width: CGFloat = 1_060
    @Environment(\.colorScheme) private var colorScheme

    private let autoRefresh = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 0) {
            SessionListColumn(store: store)
                .frame(width: min(308, max(252, width * 0.29)))
                .background(AppSurface.sidebar(colorScheme))
            Divider()
            Group {
                if let session = store.selectedSession {
                    SessionReaderView(store: store, session: session)
                        .id(session.id)
                } else {
                    SessionPlaceholder(isEmpty: store.hasScanned && store.sessions.isEmpty)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .appPageBackground(colorScheme)
        .appFlashOverlay(store.flash)
        .onAppear { store.beginObserving() }
        .onDisappear { store.endObserving() }
        .task { await store.refresh() }
        .onReceive(autoRefresh) { _ in Task { await store.refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await store.refresh() }
        }
    }
}

// MARK: - List column

private struct SessionListColumn: View {
    @ObservedObject var store: SessionCenterStore
    @Environment(\.colorScheme) private var scheme
    @FocusState private var listFocused: Bool
    @State private var confirmingFullText = false

    var body: some View {
        let groups = store.groups
        VStack(spacing: 0) {
            header
            list(groups)
        }
        .alert(L("Search replies and tool calls too?", "也搜索回复和工具调用？", key: "sessions.full_text.confirm_title"),
               isPresented: $confirmingFullText) {
            Button(L("Turn On", "开启", key: "sessions.full_text.turn_on")) { store.setFullTextSearch(true) }
            Button(L("Cancel", "取消", key: "sessions.resume_active.cancel"), role: .cancel) {}
        } message: {
            Text(L("AIUsage builds an index of session text in ~/Library/Caches/AIUsage. It stays on this Mac, is never uploaded, and is deleted when you turn this off.",
                   "AIUsage 会在本机缓存目录（~/Library/Caches/AIUsage）为会话正文建一份索引。索引只留在这台 Mac 上，不上传；关闭全文搜索时一并删除。",
                   key: "sessions.full_text.confirm_message"))
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 2) {
                Text(L("Sessions", "会话", key: "nav.sessions")).font(AppFont.title).accessibilityAddTraits(.isHeader)
                Spacer()
                if store.isRescanning { ProgressView().controlSize(.small).padding(.trailing, 6) }
                Menu {
                    Picker(L("Group by", "分组"), selection: $store.grouping) {
                        Text(L("By time", "按时间", key: "sessions.group_by.time")).tag(SessionCenterStore.Grouping.time)
                        Text(L("By project", "按项目", key: "sessions.group_by.project")).tag(SessionCenterStore.Grouping.project)
                    }
                    .pickerStyle(.inline)
                } label: { Image(systemName: store.grouping == .time ? "clock" : "folder") }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(AppButtonStyle(kind: .quiet)).fixedSize()
                    .help(L("Group by time or project", "按时间或项目分组")).accessibilityLabel(L("Group by time or project", "按时间或项目分组"))
                Menu {
                    Button(L("Rescan Local Sessions", "重新扫描本机会话", key: "sessions.refresh"), systemImage: "arrow.clockwise") { Task { await store.rescan() } }
                    Divider()
                    Toggle(L("Search Replies and Tool Calls", "搜索回复和工具调用", key: "sessions.full_text.toggle"), isOn: fullTextBinding)
                    if let size = store.indexFileSize {
                        Text(L("Index uses \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))",
                               "索引占用 \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))"))
                    }
                    Divider()
                    Text(L("Read-only. Nothing is uploaded or modified.", "只读本机记录，不上传，不修改原文件", key: "sessions.footer.privacy"))
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(AppButtonStyle(kind: .quiet)).fixedSize()
                    .help(L("More", "更多", key: "sessions.action.more")).accessibilityLabel(L("More", "更多", key: "sessions.action.more"))
            }
            AppSearchField(prompt: L("Title, project or prompt", "标题、项目或提问"), text: $store.query)
            if store.isSearching { searchScope }
            toolFilter
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.top, 18).padding(.bottom, 6)
    }

    private var fullTextBinding: Binding<Bool> {
        Binding(get: { store.isFullTextEnabled }, set: { if $0 { confirmingFullText = true } else { store.setFullTextSearch(false) } })
    }

    /// 搜索时说明搜了哪些内容：没开全文搜索时给开启入口，首次建索引时显示进度。
    @ViewBuilder
    private var searchScope: some View {
        switch store.indexState {
        case .off:
            HStack(spacing: 6) {
                Text(L("Titles, folders and prompts only.", "只搜了标题、目录和提问。", key: "sessions.search.scope_basic")).foregroundStyle(AppContent.tertiary(scheme))
                Button(L("Include replies", "也搜回复", key: "sessions.search.include_replies")) { confirmingFullText = true }
                    .buttonStyle(.plain).foregroundStyle(AppAccent.control(scheme))
            }
            .font(AppFont.note).lineLimit(1)
        case .building(let done, let total):
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(total > 0 ? L("Indexing \(done)/\(total) sessions; results may be incomplete", "正在建立全文索引 \(done)/\(total)，结果可能不全")
                     : L("Preparing the full-text index…", "正在准备全文索引…", key: "sessions.search.index_preparing"))
                    .monospacedDigit()
            }
            .font(AppFont.note).foregroundStyle(AppContent.tertiary(scheme)).lineLimit(1)
        case .ready:
            EmptyView()
        }
    }

    /// 前三个始终显示，其余有会话才占位置。
    private var toolFilter: some View {
        let tools = SessionTool.sidebarOrder.filter { [.codex, .claude, .opencode].contains($0) || store.toolFilter == $0 || store.count(for: $0) > 0 }
        return AppSegmented(segments: [.init(value: SessionTool?.none, title: L("All", "全部", key: "sessions.filter.all"))] + tools.map { tool in
            .init(value: tool, title: tool == .claude ? "Claude" : tool == .harness ? "Harness" : tool.displayName, providerIcon: tool.rawValue)
        }, selection: $store.toolFilter, isCompact: true)
    }

    // MARK: List

    @ViewBuilder
    private func list(_ groups: [SessionGroup]) -> some View {
        if !store.hasScanned {
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(L("Reading local sessions…", "正在读取本机会话…", key: "sessions.loading")).font(AppFont.note).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if groups.isEmpty {
            empty
        } else {
            // 自绘列表：选中与悬停用 AppSurface 色阶，键盘 ↑↓ 选择、↩ 继续（系统 List 的失焦选中色与本应用风格不一致）。
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1, pinnedViews: [.sectionHeaders]) {
                        ForEach(groups) { group in
                            Section {
                                ForEach(group.sessions) { session in
                                    SessionRow(session: session, isSelected: store.selectedID == session.id, excerpt: store.excerpt(for: session), terms: store.highlightTerms,
                                               showsProject: store.grouping != .project, resumeTitle: store.resumeTitle(for: session))
                                        .equatable()
                                        .id(session.id)
                                        .contentShape(Rectangle())
                                        .onTapGesture { listFocused = true; store.select(session.id) }
                                        .contextMenu { SessionActionsMenu(store: store, session: session) }
                                }
                            } header: { groupHeader(group) }
                        }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 14)
                }
                .focusable().focusEffectDisabled().focused($listFocused)
                .onKeyPress(.upArrow) { store.selectAdjacent(-1); return .handled }
                .onKeyPress(.downArrow) { store.selectAdjacent(1); return .handled }
                .onKeyPress(.return) {
                    guard let session = store.selectedSession else { return .ignored }
                    Task { await store.resume(session) }
                    return .handled
                }
                .onChange(of: store.selectedID) { _, id in
                    guard let id else { return }
                    withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) }
                }
            }
        }
    }

    private func groupHeader(_ group: SessionGroup) -> some View {
        HStack {
            Text(group.title).lineLimit(1)
            Spacer()
            Text("\(group.sessions.count)").monospacedDigit()
        }
        .font(.system(size: 12, weight: .semibold)).foregroundStyle(AppContent.tertiary(scheme))
        .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 5)
        .background(AppSurface.sidebar(scheme))
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    private var empty: some View {
        VStack(spacing: 14) {
            if store.sessions.isEmpty {
                PanelPlaceholder(icon: "tray", title: L("No sessions yet", "还没有会话记录", key: "sessions.empty.title"),
                                 message: L("Sessions from the coding agents on this Mac appear here.",
                                            "本机各个编程工具的会话会出现在这里。", key: "sessions.empty.hint.all"))
            } else {
                PanelPlaceholder(icon: "magnifyingglass", title: L("No matching sessions", "没有匹配的会话", key: "sessions.empty.filtered"),
                                 message: L("Try another keyword or switch back to All.", "换个关键词，或者切回「全部」。", key: "sessions.empty.filtered_hint"))
                // 直接给出能走通的下一步，不用用户自己找入口。
                VStack(spacing: 8) {
                    if store.toolFilter != nil {
                        Button(L("Show All Tools", "显示全部工具", key: "sessions.empty.show_all")) { store.toolFilter = nil }
                    }
                    if store.isSearching, store.indexState == .off {
                        Button(L("Include replies", "也搜回复", key: "sessions.search.include_replies")) { confirmingFullText = true }
                    }
                    if store.isSearching {
                        Button(L("Clear Search", "清除搜索", key: "sessions.empty.clear_search")) { store.query = "" }
                    }
                }
                .buttonStyle(AppButtonStyle(isCompact: true))
            }
        }
        .padding(.horizontal, 20).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Row

/// 一条会话：标题一行，状态与所在位置一行，时间在右。悬停或选中时，时间换成「继续」。
private struct SessionRow: View, Equatable {
    let session: SessionSummary
    let isSelected: Bool
    let excerpt: SessionExcerpt?
    let terms: [String]
    /// 按项目分组时组标题已经是项目名，行里不再重复。
    let showsProject: Bool
    let resumeTitle: String
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.session == b.session && a.isSelected == b.isSelected && a.excerpt == b.excerpt && a.terms == b.terms
            && a.showsProject == b.showsProject && a.resumeTitle == b.resumeTitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                ProviderIconView(session.tool.rawValue, size: 19)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title).font(AppFont.bodyStrong).foregroundStyle(AppContent.primary(scheme)).lineLimit(1).help(session.title)
                    HStack(spacing: 5) {
                        if let activity = session.activity {
                            SessionActivityLabel(activity: activity, tool: session.tool).fontWeight(.medium)
                                .foregroundStyle(SessionActivityDot.tint(activity, scheme)).fixedSize()
                        }
                        Text(place).lineLimit(1).truncationMode(.middle)
                    }
                    .font(AppFont.note).foregroundStyle(AppContent.tertiary(scheme))
                }
                Spacer(minLength: 4)
                trailing
            }
            if let excerpt {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: SessionHighlight.symbol(for: excerpt.kind)).font(.system(size: 10, weight: .semibold)).foregroundStyle(AppContent.tertiary(scheme))
                    Text(SessionHighlight.attributed(excerpt.text, terms: terms, scheme: scheme)).foregroundStyle(AppContent.secondary(scheme)).lineLimit(2)
                }
                .font(AppFont.note).padding(.leading, 29)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(isSelected ? AppSurface.selection(scheme) : Color.primary.opacity(hovering ? 0.04 : 0), in: RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous))
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var place: String {
        let place = [session.channelName, showsProject ? session.projectName : nil, session.gitBranch].compactMap { $0 }.joined(separator: " · ")
        return place.isEmpty ? session.tool.displayName : place
    }

    @ViewBuilder
    private var trailing: some View {
        if session.resumeBlocker != nil {
            Image(systemName: "exclamationmark.circle").foregroundStyle(AppSignal.fast).help(SessionReaderView.blockerText(session.resumeBlocker))
        }
        if (hovering || isSelected), session.resumeBlocker == nil {
            Button { Task { await SessionCenterStore.shared.resume(session) } } label: { Image(systemName: session.tool.resumeSymbol) }
                .buttonStyle(AppButtonStyle(isCompact: true)).help(resumeTitle).accessibilityLabel(resumeTitle)
        } else if session.activity == nil {
            Text(SessionDateText.row(session.updatedAt, inTimeGroup: showsProject && !session.isPinned)).font(AppFont.note).monospacedDigit().foregroundStyle(AppContent.tertiary(scheme)).lineLimit(1).fixedSize()
        }
    }
}

/// 列表右键菜单与阅读视图「更多」菜单共用。
struct SessionActionsMenu: View {
    @ObservedObject var store: SessionCenterStore
    let session: SessionSummary

    var body: some View {
        Button(store.resumeTitle(for: session)) {
            Task { await store.resume(session) }
        }
        .disabled(session.resumeBlocker != nil)
        if session.tool.resumesInTerminal {
            Button(L("Copy Resume Command", "复制恢复命令", key: "sessions.action.copy_command")) {
                store.copyCommand(session)
            }
            .disabled(session.resumeBlocker == .directoryMissing)
        }
        Button(L("Copy Session ID", "复制会话 ID", key: "sessions.action.copy_id")) {
            store.copySessionID(session)
        }
        Divider()
        Button(L("Show Project in Finder", "在 Finder 中显示项目", key: "sessions.action.reveal")) {
            store.revealInFinder(session)
        }
        Button(L("Export as Markdown…", "导出为 Markdown…", key: "sessions.action.export")) {
            Task { await store.exportMarkdown(session) }
        }
        .disabled(!session.hasTranscript)
    }
}

extension SessionTool {
    /// 主动作的图标：终端里继续，或打开应用。
    var resumeSymbol: String { resumesInTerminal ? "terminal" : "arrow.up.forward.app" }
}

extension SessionSummary {
    /// 从聊天软件里来的对话，写明是哪一个。
    var channelName: String? {
        guard let channel else { return nil }
        return ["whatsapp": "WhatsApp", "imessage": "iMessage", "bluebubbles": "iMessage", "msteams": "Teams", "googlechat": "Google Chat",
                "wecom": "企业微信", "weixin": "微信", "qqbot": "QQ", "feishu": "飞书", "dingtalk": "钉钉"][channel] ?? channel.prefix(1).uppercased() + channel.dropFirst()
    }
}

extension SessionTool {
    /// 与侧栏一致的顺序。
    static let sidebarOrder: [SessionTool] = [.codex, .claude, .opencode, .harness, .pi, .openclaw, .hermes]
}

// MARK: - Placeholder

private struct SessionPlaceholder: View {
    let isEmpty: Bool

    var body: some View {
        PanelPlaceholder(
            icon: "bubble.left.and.text.bubble.right",
            title: isEmpty ? L("No local sessions found", "没有找到本机会话", key: "sessions.placeholder.empty") : L("Select a session", "选择一个会话", key: "sessions.placeholder.select"),
            message: isEmpty
                ? L("Claude Code keeps sessions for 30 days by default (cleanupPeriodDays in settings.json).",
                    "Claude Code 默认只保留 30 天会话（settings.json 的 cleanupPeriodDays 可调）。", key: "sessions.placeholder.retention")
                : L("Use ↑ and ↓ to move through the list, Return to resume.", "用 ↑ ↓ 在列表里移动，按回车继续对话。")
        )
        .padding(32)
    }
}
