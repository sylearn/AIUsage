import Observation
import QuotaBackend
import SwiftUI

// MARK: - Session Reader
// 会话中心右侧：头部、正文（提问 / 回复 / 步骤组 / 提示），以及提问大纲和本次会话的概况。
// 列表搜索的词会高亮，从全文搜索结果点进来会滚到命中处；会话内查找用 ⇧⌘F。
// 会话进行中、视图停在底部时跟着新内容滚动。

struct SessionReaderView: View {
    @ObservedObject var store: SessionCenterStore
    let session: SessionSummary
    @State private var isFinding = false
    @State private var width: CGFloat = 760
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(alignment: .topLeading) {
            Group {
                // ⌘↩ 继续：拆分按钮的主动作不能直接挂快捷键，用隐藏按钮承接。
                Button("") { Task { await store.resume(session) } }.keyboardShortcut(.return, modifiers: .command).disabled(session.resumeBlocker != nil)
                Button("") { isFinding = true }.keyboardShortcut("f", modifiers: [.command, .shift])
            }
            .opacity(0).accessibilityHidden(true)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(session.title).font(AppFont.heading).lineLimit(1).truncationMode(.tail).textSelection(.enabled).help(session.title).accessibilityAddTraits(.isHeader)
                    if let activity = session.activity {
                        SessionActivityLabel(activity: activity, tool: session.tool).font(.system(size: 12, weight: .medium))
                            .foregroundStyle(SessionActivityDot.tint(activity, scheme)).fixedSize()
                    } else if session.isPinned {
                        Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(AppContent.tertiary(scheme)).help(L("Pinned", "已置顶", key: "sessions.badge.pinned"))
                    }
                    if let blocker = session.resumeBlocker { AppTag(text: Self.blockerText(blocker), tint: AppSignal.fast) }
                }
                HStack(spacing: 6) {
                    ProviderIconView(session.tool.rawValue, size: 13).help(session.tool.displayName)
                    Text(subtitle).lineLimit(1).truncationMode(.middle)
                }
                .font(AppFont.note).foregroundStyle(AppContent.secondary(scheme))
                .help([session.directory, SessionDateText.full(session.updatedAt)].compactMap { $0 }.joined(separator: "\n"))
            }
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                Button { isFinding.toggle() } label: { Image(systemName: "text.magnifyingglass") }
                    .buttonStyle(AppButtonStyle(kind: .quiet)).help(L("Find in this session", "在这个会话里查找") + "  ⇧⌘F").accessibilityLabel(L("Find in this session", "在这个会话里查找"))
                if width > 620, session.tool.resumesInTerminal {
                    Button { store.copyCommand(session) } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(AppButtonStyle(kind: .quiet)).disabled(session.resumeBlocker == .directoryMissing)
                        .help(L("Copy Resume Command", "复制恢复命令", key: "sessions.action.copy_command")).accessibilityLabel(L("Copy Resume Command", "复制恢复命令", key: "sessions.action.copy_command"))
                }
                Menu { SessionActionsMenu(store: store, session: session) } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(AppButtonStyle(kind: .quiet)).fixedSize()
                    .help(L("More", "更多", key: "sessions.action.more")).accessibilityLabel(L("More", "更多", key: "sessions.action.more"))
                SessionResumeButton(store: store, session: session, compact: width < 620)
                    .disabled(session.resumeBlocker != nil).padding(.leading, 8)
            }
            .fixedSize()
        }
        .padding(.leading, 24).padding(.trailing, 20).frame(height: 68)
    }

    private var subtitle: String {
        [session.channelName, session.projectName, session.gitBranch, session.model, L("updated \(SessionDateText.short(session.updatedAt))", "\(SessionDateText.short(session.updatedAt)) 更新")]
            .compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch store.transcriptState {
        case .idle, .loading:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unavailable:
            PanelPlaceholder(
                icon: "archivebox", title: L("Preview not available", "无法预览这个会话", key: "sessions.unavailable.title"),
                message: session.tool == .codex
                    ? L("Codex kept only a compressed copy of this session. You can still resume it.", "Codex 只保留了这个会话的压缩记录，无法预览，仍可继续对话。", key: "sessions.unavailable.codex")
                    : L("The tool left no readable content for this session.", "原工具没有留下可读的内容。", key: "sessions.unavailable.generic")
            )
            .frame(maxHeight: .infinity)
        case .failed:
            PanelPlaceholder(
                icon: "exclamationmark.triangle", title: L("Couldn't read this session", "读取这个会话失败", key: "sessions.failed.title"),
                message: L("The file may be in use or in a newer format. Try rescanning.", "文件可能正被占用，或格式较新。可以重新扫描后再试。", key: "sessions.failed.detail")
            )
            .frame(maxHeight: .infinity)
        case .loaded(let transcript):
            SessionTranscriptView(session: session, transcript: transcript, terms: store.highlightTerms,
                                  focus: store.focus?.sessionID == session.id ? store.focus : nil, isFinding: $isFinding)
        }
    }

    // MARK: Text helpers

    static func blockerText(_ blocker: SessionResumeBlocker?) -> String {
        switch blocker {
        case .directoryMissing?:
            return L("Project folder is gone", "项目目录已不存在", key: "sessions.blocker.directory")
        case .recordMissing?:
            return L("Session record is gone", "会话记录已不在磁盘上", key: "sessions.blocker.record")
        case nil:
            return ""
        }
    }

    static func abbreviated(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}

// MARK: - Transcript

/// 会话内查找命中的一处：哪一条，以及在那一条里的相对位置（0 为开头）。
nonisolated struct SessionHit: Equatable, Sendable {
    let itemID: Int
    let fraction: Double

    static func find(_ query: String, in items: [TranscriptItem]) -> [SessionHit] {
        guard !query.isEmpty else { return [] }
        return items.flatMap { item in
            let text = NSString(string: text(of: item)), length = text.length
            var hits: [SessionHit] = [], start = 0
            while start < length {
                let range = text.range(of: query, options: .caseInsensitive, range: NSRange(location: start, length: length - start))
                guard range.length > 0 else { break }
                hits.append(.init(itemID: item.id, fraction: Double(range.location) / Double(length)))
                start = NSMaxRange(range)
            }
            return hits
        }
    }

    /// 与界面上显示的文字一致，搜到的都看得见。
    static func text(of item: TranscriptItem) -> String {
        switch item.entry {
        case .prompt(let text), .reply(let text): text
        case .steps(let steps): steps.map { [$0.detail, $0.failureNote ?? ""].joined(separator: " ") }.joined(separator: "\n")
        case .notice: ""
        }
    }
}

/// 正文滚到哪一轮提问。只有大纲读它，滚动时正文不用跟着重画。
@MainActor
@Observable
private final class ReadingPosition {
    private(set) var prompt: Int?
    @ObservationIgnored private var visible: Set<Int> = []
    @ObservationIgnored var prompts: [Int] = []

    func update(_ id: Int, isVisible: Bool) {
        if isVisible { visible.insert(id) } else { visible.remove(id) }
        guard let first = visible.min() else { return }
        // 屏幕最上面那条属于哪一轮；开头还没到第一个提问时算第一轮。
        let next = prompts.last { $0 <= first } ?? prompts.first
        if next != prompt { prompt = next }
    }
}

private struct SessionTranscriptView: View {
    let session: SessionSummary
    let transcript: SessionTranscript
    let terms: [String]
    let focus: SessionCenterStore.TranscriptFocus?
    @Binding var isFinding: Bool
    @State private var position = ReadingPosition()
    @State private var query = ""
    @State private var hits: [SessionHit] = []
    @State private var current = 0
    @State private var width: CGFloat = 760
    /// 正文末尾是否在可见范围内（会话进行中时据此决定要不要跟着新内容滚动）。
    @State private var atBottom = false
    @Environment(\.colorScheme) private var scheme
    /// 条目序号从 0 开始，用 -1 标记末尾。
    private static let bottomID = -1

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var highlighted: [String] { isFinding && !term.isEmpty ? [term] : terms }
    private var currentHit: SessionHit? { isFinding && hits.indices.contains(current) ? hits[current] : nil }

    var body: some View {
        ScrollViewReader { proxy in
            HStack(spacing: 0) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if transcript.omittedCount > 0 {
                            Text(L(SessionPlural.en(transcript.omittedCount, "earlier item") + " omitted", "已省略 \(transcript.omittedCount) 条较早的内容"))
                                .font(AppFont.note).foregroundStyle(AppContent.tertiary(scheme)).frame(maxWidth: .infinity)
                        }
                        ForEach(transcript.items) { item in
                            TranscriptItemView(tool: session.tool, item: item, terms: highlighted, isCurrentHit: currentHit?.itemID == item.id)
                                .equatable()
                                .id(item.id)
                                .onAppear { position.update(item.id, isVisible: true) }
                                .onDisappear { position.update(item.id, isVisible: false) }
                        }
                        Color.clear.frame(height: 1).id(Self.bottomID)
                            .onAppear { atBottom = true }.onDisappear { atBottom = false }
                    }
                    .padding(.horizontal, 24).padding(.vertical, 24)
                    .frame(maxWidth: 780).frame(maxWidth: .infinity)
                }
                // 查找条浮在上面时把开头让出来。
                .contentMargins(.top, isFinding ? 40 : 0, for: .scrollContent)
                .overlay(alignment: .topTrailing) {
                    if isFinding {
                        SessionFindBar(query: $query, position: hits.isEmpty ? nil : (current + 1, hits.count), step: { step($0) }, close: { isFinding = false })
                            .padding(14).transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .animation(.easeOut(duration: 0.14), value: isFinding)
                if width > 740 {
                    Divider()
                    SessionOutline(session: session, transcript: transcript, position: position) { id in
                        withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .top) }
                    }
                    .frame(width: min(236, width * 0.28))
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onAppear { position.prompts = prompts }
            .onChange(of: transcript) { position.prompts = prompts }
            .onChange(of: isFinding) { if isFinding, query.isEmpty { query = terms.joined(separator: " ") } }
            .task(id: [term, "\(transcript.items.count)", "\(isFinding)"]) {
                guard isFinding else { return }
                // 连续输入时只查最后一次。
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled else { return }
                let term = term, items = transcript.items
                let found = await Task.detached(priority: .userInitiated) { SessionHit.find(term, in: items) }.value
                guard !Task.isCancelled else { return }
                if found != hits { hits = found; current = 0 }
            }
            .task(id: currentHit) { if let hit = currentHit { await scroll(to: hit.itemID, fraction: hit.fraction, with: proxy) } }
            .task(id: focus) {
                guard let focus, let item = transcript.items.first(where: { $0.id == focus.itemID }) else { return }
                let first = terms.compactMap { SessionHit.find($0, in: [item]).first?.fraction }.min()
                await scroll(to: focus.itemID, fraction: first ?? 0, with: proxy)
            }
            .onChange(of: transcript.items.last) { _, _ in
                guard atBottom else { return }
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
        }
    }

    private var prompts: [Int] {
        transcript.items.compactMap { if case .prompt = $0.entry { $0.id } else { nil } }
    }

    private func step(_ offset: Int) {
        guard !hits.isEmpty else { return }
        current = (current + offset + hits.count) % hits.count
    }

    /// 长回复里命中词可能在末尾：把这一条按命中词在文中的相对位置对齐到视口的同一位置，命中处就在屏幕上。
    /// 等 LazyVStack 完成首轮布局再滚；按估算高度滚一次后再校正一次。
    private func scroll(to id: Int, fraction: Double, with proxy: ScrollViewProxy) async {
        let anchor = UnitPoint(x: 0.5, y: min(0.92, max(0.12, fraction)))
        try? await Task.sleep(nanoseconds: 60_000_000)
        guard !Task.isCancelled else { return }
        proxy.scrollTo(id, anchor: anchor)
        try? await Task.sleep(nanoseconds: 140_000_000)
        guard !Task.isCancelled else { return }
        withAnimation(.easeInOut(duration: 0.18)) { proxy.scrollTo(id, anchor: anchor) }
    }
}

// MARK: - Find

/// 会话内查找：回车或 ⌘G 下一个，⇧⌘G 上一个，Esc 关闭。
private struct SessionFindBar: View {
    @Binding var query: String
    let position: (current: Int, total: Int)?
    let step: (Int) -> Void
    let close: () -> Void
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous)
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(AppContent.tertiary(scheme))
            TextField(L("Find in this session", "在这个会话里查找"), text: $query).textFieldStyle(.plain).font(AppFont.body).focused($focused)
                .onSubmit { step(1); focused = true }
                .onExitCommand(perform: close)
            if !query.isEmpty {
                Text(position.map { "\($0.current)/\($0.total)" } ?? L("None", "没有")).font(AppFont.note).monospacedDigit().foregroundStyle(AppContent.tertiary(scheme)).fixedSize()
            }
            Button { step(-1) } label: { Image(systemName: "chevron.up") }.keyboardShortcut("g", modifiers: [.command, .shift])
                .help(L("Previous", "上一个") + "  ⇧⌘G").accessibilityLabel(L("Previous", "上一个")).disabled(position == nil)
            Button { step(1) } label: { Image(systemName: "chevron.down") }.keyboardShortcut("g", modifiers: .command)
                .help(L("Next", "下一个") + "  ⌘G").accessibilityLabel(L("Next", "下一个")).disabled(position == nil)
            Button(action: close) { Image(systemName: "xmark") }.help(L("Close", "关闭")).accessibilityLabel(L("Close", "关闭"))
        }
        .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true))
        .padding(.leading, 12).padding(.trailing, 4).frame(width: 330, height: 38)
        .background(AppSurface.floatingPanel(scheme), in: shape)
        .overlay(shape.strokeBorder(AppStroke.card(scheme)).allowsHitTesting(false))
        .shadow(color: AppShadow.floatingPanel(scheme), radius: 10, y: 4)
        .onAppear { focused = true }
    }
}

// MARK: - Outline

private struct SessionOutline: View {
    let session: SessionSummary
    let transcript: SessionTranscript
    let position: ReadingPosition
    let open: (Int) -> Void
    @Environment(\.colorScheme) private var scheme

    private var prompts: [(item: TranscriptItem, text: String)] {
        transcript.items.compactMap { item in
            guard case .prompt(let text) = item.entry else { return nil }
            return (item, text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text)
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    title(L("Prompts", "提问"))
                    ForEach(prompts, id: \.item.id) { entry in
                        let isCurrent = position.prompt == entry.item.id
                        OutlineRow(time: entry.item.date.map(SessionClock.text), text: entry.text, isCurrent: isCurrent) { open(entry.item.id) }.id(entry.item.id)
                    }
                    Divider().padding(.horizontal, 10).padding(.vertical, 14)
                    title(L("This session", "本次会话"))
                    VStack(spacing: 9) { ForEach(facts, id: \.0) { fact(title: $0.0, value: $0.1, tint: $0.2) } }.padding(.horizontal, 10).padding(.top, 4)
                    details.padding(.horizontal, 10).padding(.top, 16)
                }
                .padding(.horizontal, 8).padding(.vertical, 18)
            }
            .onChange(of: position.prompt) { _, id in if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } } }
        }
        .background(AppSurface.sidebar(scheme).opacity(scheme == .dark ? 0.35 : 0.45))
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(AppContent.tertiary(scheme)).padding(.horizontal, 10).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
    }

    private var facts: [(String, String, Color?)] {
        let stats = transcript.stats
        var facts: [(String, String, Color?)] = [(L("Prompts", "提问"), formatNumber(session.promptCount ?? stats.prompts), nil)]
        if let time = Self.activeTime(transcript.items) { facts.append((L("Active time", "用时"), time, nil)) }
        if let tokens = session.tokens { facts.append(("Tokens", formatCompactNumber(Double(tokens)), nil)) }
        facts.append((L("Tool calls", "工具调用"), formatNumber(stats.toolCalls), nil))
        facts.append((L("Files changed", "改动文件"), formatNumber(stats.filesChanged), nil))
        if stats.failures > 0 { facts.append((L("Failures", "失败"), formatNumber(stats.failures), AppSignal.fast)) }
        return facts
    }

    private func fact(title: String, value: String, tint: Color?) -> some View {
        HStack {
            Text(title).foregroundStyle(AppContent.secondary(scheme))
            Spacer(minLength: 8)
            Text(value).font(AppFont.number()).foregroundStyle(tint ?? AppContent.primary(scheme))
        }
        .font(AppFont.body).accessibilityElement(children: .combine)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let directory = session.directory {
                Button { SessionCenterStore.shared.revealInFinder(session) } label: { Text(SessionReaderView.abbreviated(directory)).lineLimit(1).truncationMode(.head) }
                    .help(directory + "\n" + L("Show Project in Finder", "在 Finder 中显示项目", key: "sessions.action.reveal"))
            }
            Button { SessionCenterStore.shared.copySessionID(session) } label: { Text(session.sessionID).lineLimit(1).truncationMode(.middle) }
                .help(L("Copy Session ID", "复制会话 ID", key: "sessions.action.copy_id"))
        }
        .buttonStyle(.plain).font(.system(size: 11, design: .monospaced)).foregroundStyle(AppContent.tertiary(scheme))
    }

    /// 相邻两条相隔超过 10 分钟就当作离开了，不计入。
    static func activeTime(_ items: [TranscriptItem]) -> String? {
        let dates = items.compactMap(\.date), seconds = zip(dates, dates.dropFirst()).reduce(0.0) { total, pair in
            let gap = pair.1.timeIntervalSince(pair.0)
            return gap > 0 && gap <= 600 ? total + gap : total
        }
        let minutes = Int((seconds / 60).rounded())
        guard minutes > 0 else { return nil }
        return minutes < 60 ? L("\(minutes) min", "\(minutes) 分钟") : L("\(minutes / 60) h \(minutes % 60) min", "\(minutes / 60) 小时 \(minutes % 60) 分")
    }
}

private struct OutlineRow: View {
    let time: String?
    let text: String
    let isCurrent: Bool
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if let time { Text(time).font(AppFont.note).monospacedDigit().foregroundStyle(AppContent.tertiary(scheme)) }
                Text(text).font(isCurrent ? .system(size: 12, weight: .semibold) : AppFont.note).foregroundStyle(isCurrent ? AppContent.primary(scheme) : AppContent.secondary(scheme))
                    .lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(isCurrent ? AppSurface.selection(scheme) : Color.primary.opacity(hovered ? 0.04 : 0), in: RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }.help(text).accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

private enum SessionClock {
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    static func text(_ date: Date) -> String { formatter.string(from: date) }
}

// MARK: - Items

private struct TranscriptItemView: View, Equatable {
    let tool: SessionTool
    let item: TranscriptItem
    let terms: [String]
    let isCurrentHit: Bool
    @Environment(\.colorScheme) private var scheme

    nonisolated static func == (a: Self, b: Self) -> Bool { a.item == b.item && a.terms == b.terms && a.isCurrentHit == b.isCurrentHit && a.tool == b.tool }

    var body: some View {
        switch item.entry {
        case .prompt(let text):
            VStack(alignment: .trailing, spacing: 5) {
                Text(SessionHighlight.attributed(text, terms: terms, scheme: scheme, isCurrent: isCurrentHit))
                    .font(.system(size: 13.5)).lineSpacing(2).foregroundStyle(AppContent.primary(scheme)).textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(scheme == .dark ? AppAccent.control(scheme).opacity(0.24) : AppSurface.selection(scheme), in: UnevenRoundedRectangle(
                        topLeadingRadius: 14, bottomLeadingRadius: 14, bottomTrailingRadius: 4, topTrailingRadius: 14, style: .continuous))
                if let date = item.date { Text(SessionClock.text(date)).font(AppFont.tick).monospacedDigit().foregroundStyle(AppContent.tertiary(scheme)) }
            }
            .padding(.leading, 60).frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityElement(children: .combine).accessibilityLabel(L("You: ", "你：") + text)
        case .reply(let text):
            HStack(alignment: .top, spacing: 11) {
                ProviderIconView(tool.rawValue, size: 19).padding(.top, 1)
                MessageText(text: text, terms: terms, isCurrentHit: isCurrentHit)
            }
            .padding(.trailing, 16)
        case .steps(let steps):
            StepGroupView(steps: steps, terms: terms, isCurrentHit: isCurrentHit).padding(.leading, 30)
        case .notice(let notice):
            HStack(spacing: 10) {
                line
                Text(notice == .contextCompacted ? L("Context compacted", "上下文已压缩", key: "sessions.notice.compacted") : L("Interrupted", "已中断", key: "sessions.notice.interrupted"))
                    .font(AppFont.note).foregroundStyle(AppContent.tertiary(scheme)).fixedSize()
                line
            }
        }
    }

    private var line: some View { Rectangle().fill(AppStroke.subtle(scheme)).frame(height: 1) }
}

// MARK: - Steps

private struct StepGroupView: View {
    let steps: [ToolStep]
    let terms: [String]
    let isCurrentHit: Bool
    @State private var expanded: Bool
    @Environment(\.colorScheme) private var scheme

    /// 有失败、步骤又不多，或搜索词命中某一步时默认展开。
    init(steps: [ToolStep], terms: [String], isCurrentHit: Bool) {
        self.steps = steps
        self.terms = terms
        self.isCurrentHit = isCurrentHit
        _expanded = State(initialValue: steps.count <= 8 && steps.contains(where: \.failed) || Self.matches(steps, terms: terms))
    }

    private static func matches(_ steps: [ToolStep], terms: [String]) -> Bool {
        steps.contains { step in terms.contains { step.detail.localizedCaseInsensitiveContains($0) || step.failureNote?.localizedCaseInsensitiveContains($0) == true } }
    }

    private var failures: Int { steps.filter(\.failed).count }

    private var summary: String {
        let reads = Set(steps.filter { $0.kind == .read }.flatMap(\.paths)).count
        let edits = Set(steps.filter { $0.kind == .edit && !$0.failed }.flatMap(\.paths)).count
        let commands = steps.filter { $0.kind == .command }.count
        let others = steps.filter { ![.read, .edit, .command].contains($0.kind) }.count
        var parts: [String] = []
        if reads > 0 { parts.append(L("read " + SessionPlural.en(reads, "file"), "读 \(reads) 个文件")) }
        if edits > 0 { parts.append(L("changed " + SessionPlural.en(edits, "file"), "改 \(edits) 个文件")) }
        if commands > 0 { parts.append(L("ran " + SessionPlural.en(commands, "command"), "运行 \(commands) 条命令")) }
        if parts.isEmpty { return L(SessionPlural.en(steps.count, "step"), "\(steps.count) 步") }
        if others > 0 { parts.append(L("\(others) more", "另外 \(others) 步")) }
        let text = parts.joined(separator: L(", ", "，"))
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.easeInOut(duration: 0.16)) { expanded.toggle() } } label: {
                HStack(spacing: 9) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(AppContent.tertiary(scheme)).rotationEffect(.degrees(expanded ? 90 : 0)).frame(width: 10)
                    Text(summary).font(AppFont.note).foregroundStyle(AppContent.secondary(scheme)).lineLimit(1)
                    if failures > 0 { Text(L("\(failures) failed", "失败 \(failures) 次")).font(AppFont.note).foregroundStyle(AppSignal.fast) }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12).frame(height: 34).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(summary)
            .accessibilityValue(expanded ? L("Expanded", "已展开", key: "sessions.a11y.expanded") : L("Collapsed", "已折叠", key: "sessions.a11y.collapsed"))
            if expanded {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { _, step in StepRow(step: step, terms: terms, isCurrentHit: isCurrentHit) }
                }
                .padding(.horizontal, 12).padding(.top, 2).padding(.bottom, 12)
            }
        }
        .background(AppSurface.card(scheme), in: shape)
        .overlay(shape.strokeBorder(AppStroke.subtle(scheme)).allowsHitTesting(false))
        .onChange(of: terms) { if Self.matches(steps, terms: terms) { expanded = true } }
    }
}

private struct StepRow: View {
    let step: ToolStep
    let terms: [String]
    let isCurrentHit: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: step.failed ? "xmark.circle.fill" : symbol).font(.system(size: 11, weight: .medium)).foregroundStyle(step.failed ? AppSignal.fast : AppContent.tertiary(scheme)).frame(width: 14)
                .accessibilityLabel(step.failed ? L("Failed", "失败", key: "sessions.step.failed") : L("Succeeded", "成功", key: "sessions.step.ok"))
            Text(verb).font(AppFont.note).foregroundStyle(AppContent.secondary(scheme)).lineLimit(1).fixedSize().help(step.name)
            VStack(alignment: .leading, spacing: 3) {
                if !step.detail.isEmpty {
                    Text(SessionHighlight.attributed(step.detail, terms: terms, scheme: scheme, isCurrent: isCurrentHit))
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(AppContent.primary(scheme)).lineLimit(2).textSelection(.enabled)
                }
                if let note = step.failureNote, !note.isEmpty {
                    Text(SessionHighlight.attributed(note, terms: terms, scheme: scheme, isCurrent: isCurrentHit))
                        .font(AppFont.note).foregroundStyle(AppSignal.fast).lineLimit(3).textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var verb: String {
        switch step.kind {
        case .read: L("Read", "读取")
        case .edit: L("Edit", "修改")
        case .command: L("Run", "运行")
        case .search: L("Search", "搜索")
        case .web: L("Web", "联网")
        case .agent: L("Agent", "子代理")
        case .mcp, .other: step.name
        }
    }

    private var symbol: String {
        switch step.kind {
        case .read: "doc"
        case .edit: "pencil"
        case .command: "terminal"
        case .search: "magnifyingglass"
        case .web: "globe"
        case .agent: "person"
        case .mcp: ToolSymbol.server
        case .other: "wrench.adjustable"
        }
    }
}

private enum ToolSymbol { static let server = "point.3.connected.trianglepath.dotted" }

// MARK: - Message text

/// 回复正文：``` 代码块用等宽底色块显示，其余按行内 Markdown 渲染（粗体、行内代码、链接）。
private struct MessageText: View {
    let text: String
    let terms: [String]
    let isCurrentHit: Bool
    @Environment(\.colorScheme) private var colorScheme

    private enum Segment: Hashable {
        case prose(String)
        case code(String)
    }

    private var segments: [Segment] {
        var result: [Segment] = []
        var prose: [Substring] = []
        var code: [Substring] = []
        var inCode = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if inCode {
                    result.append(.code(code.joined(separator: "\n")))
                    code = []
                } else if !prose.isEmpty {
                    result.append(.prose(prose.joined(separator: "\n")))
                    prose = []
                }
                inCode.toggle()
            } else if inCode {
                code.append(line)
            } else {
                prose.append(line)
            }
        }
        if inCode, !code.isEmpty { result.append(.code(code.joined(separator: "\n"))) }
        let rest = prose.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !rest.isEmpty { result.append(.prose(rest)) }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .prose(let prose):
                    Text(highlighted(Self.attributed(prose)))
                        .font(.system(size: 13.5))
                        .foregroundStyle(AppContent.primary(colorScheme))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                case .code(let code):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(SessionHighlight.attributed(code, terms: terms, scheme: colorScheme, isCurrent: isCurrentHit))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(AppContent.primary(colorScheme))
                            .textSelection(.enabled)
                            .padding(10)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppSurface.chip(colorScheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
    }

    private func highlighted(_ string: AttributedString) -> AttributedString {
        var string = string
        // 行内代码只有等宽字体不够醒目，加一层浅底色；搜索高亮在后面覆盖。
        let codeBackground = AppSurface.chip(colorScheme)
        for run in string.runs where run.inlinePresentationIntent?.contains(.code) == true {
            string[run.range].backgroundColor = codeBackground
        }
        SessionHighlight.apply(to: &string, terms: terms, scheme: colorScheme, isCurrent: isCurrentHit)
        return string
    }

    /// 行内 Markdown 之外，把列表符号换成「•」，标题行加粗。
    private static func attributed(_ text: String) -> AttributedString {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let trimmed = line.drop(while: { $0 == " " })
            let indent = String(line.prefix(line.count - trimmed.count))
            if let marker = trimmed.first, "-*+".contains(marker), trimmed.dropFirst().first == " " {
                return indent + "• " + trimmed.dropFirst(2)
            }
            if trimmed.hasPrefix("#") {
                let heading = trimmed.drop(while: { $0 == "#" })
                if heading.first == " ", trimmed.count - heading.count <= 6 {
                    return "**" + heading.trimmingCharacters(in: .whitespaces) + "**"
                }
            }
            return String(line)
        }
        let source = lines.joined(separator: "\n")
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: source, options: options)) ?? AttributedString(text)
    }
}

// MARK: - Search highlight

/// 搜索词高亮：列表摘录与阅读视图共用。不区分大小写，与搜索的匹配规则一致。
enum SessionHighlight {
    /// isCurrent 是会话内查找停在的那一条，颜色更深。
    static func attributed(_ text: String, terms: [String], scheme: ColorScheme, isCurrent: Bool = false) -> AttributedString {
        var string = AttributedString(text)
        apply(to: &string, terms: terms, scheme: scheme, isCurrent: isCurrent)
        return string
    }

    static func apply(to string: inout AttributedString, terms: [String], scheme: ColorScheme, isCurrent: Bool = false) {
        let color = isCurrent ? Color.orange.opacity(scheme == .dark ? 0.55 : 0.5) : Color.yellow.opacity(scheme == .dark ? 0.32 : 0.42)
        for term in terms where !term.isEmpty {
            var lower = string.startIndex
            while lower < string.endIndex, let range = string[lower...].range(of: term, options: .caseInsensitive) {
                string[range].backgroundColor = color
                lower = range.upperBound
            }
        }
    }

    static func symbol(for kind: SessionExcerpt.Kind) -> String {
        switch kind {
        case .prompt: return "person"
        case .reply: return "text.bubble"
        case .steps: return "wrench.and.screwdriver"
        }
    }
}

// MARK: - Activity

/// 「进行中」：圆点（运行时呼吸）加文字，悬停说明判断依据。列表行、阅读视图头部、菜单栏共用。
struct SessionActivityLabel: View {
    let activity: SessionActivity
    let tool: SessionTool

    var body: some View {
        // 文字颜色随所在位置（列表行、菜单栏、头部徽标）。
        HStack(spacing: 4) {
            SessionActivityDot(activity: activity)
            Text(Self.title(activity))
        }
        .help(Self.detail(activity, tool: tool))
        .accessibilityElement(children: .combine)
    }

    static func title(_ activity: SessionActivity) -> String {
        switch activity {
        case .working: return L("In progress", "进行中", key: "sessions.activity.working")
        case .waiting: return L("Waiting for input", "等待输入", key: "sessions.activity.waiting")
        }
    }

    static func detail(_ activity: SessionActivity, tool: SessionTool) -> String {
        switch (activity, tool) {
        case (.waiting, _):
            return L("Open in Claude Code and waiting for your input.", "Claude Code 开着这个会话，在等你输入。",
                     key: "sessions.activity.waiting_help")
        case (.working, .claude):
            return L("Claude Code is working on this session right now.", "Claude Code 正在处理这个会话。",
                     key: "sessions.activity.claude_help")
        case (.working, _):
            return L("\(tool.displayName) started a turn here in the last 30 minutes that hasn't finished.",
                     "\(tool.displayName) 在这个会话里有一轮还没结束（30 分钟内有动静）。")
        }
    }
}

struct SessionActivityDot: View {
    let activity: SessionActivity
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        PulsingDot(color: Self.tint(activity, colorScheme), isPulsing: activity == .working && !reduceMotion)
            .frame(width: 6, height: 6)
    }

    /// 进行中用绿色；等待输入用琥珀色，提示需要你回去处理。两种外观各调一档，保证文字对比度。
    static func tint(_ activity: SessionActivity, _ scheme: ColorScheme) -> Color {
        switch (activity, scheme) {
        case (.working, .dark): return Color(red: 0.36, green: 0.82, blue: 0.52)
        case (.working, _): return Color(red: 0.10, green: 0.56, blue: 0.29)
        case (.waiting, .dark): return Color(red: 0.97, green: 0.74, blue: 0.32)
        case (.waiting, _): return Color(red: 0.76, green: 0.47, blue: 0.02)
        }
    }
}

// MARK: - Shared controls

/// 主按钮「在 X 中继续」：左半边直接继续，右半边的箭头选终端。
/// 系统的拆分按钮（Menu + primaryAction）不吃 borderedProminent，这里自己画成强调色，两种外观下都醒目。
struct SessionResumeButton: View {
    @ObservedObject var store: SessionCenterStore
    let session: SessionSummary
    let compact: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 0) {
            Button {
                Task { await store.resume(session) }
            } label: {
                Label(compact && usesTerminal
                      ? L("Resume", "继续", key: "sessions.action.resume_short")
                      : store.resumeTitle(for: session),
                      systemImage: session.tool.resumeSymbol)
                    .labelStyle(SessionCompactLabelStyle(spacing: 6))
                    .padding(.leading, 11)
                    .padding(.trailing, 9)
            }
            .buttonStyle(SessionPrimarySegmentStyle())
            .help(help)

            if usesTerminal { terminalMenu }
        }
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(.white)
        .frame(height: 30)
        .background(AppAccent.control(colorScheme))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
        .opacity(isEnabled ? 1 : 0.45)
        .fixedSize()
    }

    private var usesTerminal: Bool { session.tool.resumesInTerminal }

    private var help: String {
        if let blocker = session.resumeBlocker { return SessionReaderView.blockerText(blocker) }
        guard usesTerminal else {
            return L("Harness can't open a specific session; pick it in the Harness sidebar (⌘↩)",
                     "Harness 不能直接打开指定会话，打开后请在它的侧边栏选择（⌘↩）", key: "sessions.action.open_harness_help")
        }
        return L("Resume this session (⌘↩)", "继续这个会话（⌘↩）", key: "sessions.action.resume_help")
            + (store.terminal.confirmationNote.map { " · " + $0 } ?? "")
    }

    private var terminalMenu: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(Color.white.opacity(0.28))
                .frame(width: 1, height: 16)

            Menu {
                Section(L("Resume in", "在哪个终端继续", key: "sessions.terminal.menu_title")) {
                    ForEach(store.availableTerminals) { terminal in
                        Button {
                            store.setTerminal(terminal)
                        } label: {
                            if terminal == store.terminal {
                                Label(terminal.displayName, systemImage: "checkmark")
                            } else {
                                Text(terminal.displayName)
                            }
                        }
                    }
                }
                if let note = store.terminal.confirmationNote {
                    Text(note)
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .bold))
                    .frame(width: 26)
            }
            .menuStyle(.button)
            .buttonStyle(SessionPrimarySegmentStyle())
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("Choose terminal", "选择终端", key: "sessions.terminal.choose"))
        }
    }
}

/// 主按钮每一半的按压与悬停反馈：在强调色上叠白（悬停）或叠黑（按下）。
struct SessionPrimarySegmentStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration)
    }

    private struct StyledLabel: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .frame(maxHeight: .infinity)
                .background(configuration.isPressed ? Color.black.opacity(0.14) : hovering ? Color.white.opacity(0.12) : .clear)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

/// 图标和文字靠得更近的 Label，用于小号徽标。
struct SessionCompactLabelStyle: LabelStyle {
    var spacing: CGFloat = 3

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: spacing) {
            configuration.icon
            configuration.title
        }
    }
}

/// 英文单复数。中文没有这个问题，直接写在中文文案里。
enum SessionPlural {
    static func en(_ count: Int, _ singular: String, _ plural: String? = nil) -> String {
        "\(count) " + (count == 1 ? singular : plural ?? singular + "s")
    }
}
