import SwiftUI
import QuotaBackend
import Combine

// MARK: - Codex Subscription Order Store
// 持久化 Codex 订阅账号的自定义展示顺序（账号 id 列表，存 UserDefaults）。
// 订阅账号本身由发现/导入生成、无内建排序字段，故单独维护顺序，菜单栏与代理页共用。

@MainActor
final class CodexSubscriptionOrderStore: ObservableObject {
    static let shared = CodexSubscriptionOrderStore()

    @Published private(set) var order: [String]
    private let key = "codexSubscriptionOrder"

    private init() {
        order = UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    /// 按持久顺序排序：已知 id 按存储次序在前；未知（新增）条目保持传入相对序、追加在后。
    func ordered(_ entries: [ProviderAccountEntry]) -> [ProviderAccountEntry] {
        guard !order.isEmpty else { return entries }
        let rank = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
        return entries.enumerated().sorted { lhs, rhs in
            switch (rank[lhs.element.id], rank[rhs.element.id]) {
            case let (l?, r?): return l < r
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    /// 用「当前展示顺序」整表持久化（手势拖拽结束时一次性提交最终顺序）。
    /// 保留不在当前展示集合中的历史顺序项，避免误丢。
    func reorder(_ displayedIds: [String]) {
        let extra = order.filter { !displayedIds.contains($0) }
        order = displayedIds + extra
        UserDefaults.standard.set(order, forKey: key)
    }
}

// MARK: - Codex Proxy Management View
// 侧边栏「Codex 代理」菜单。复用 ProxyManagementView 的卡片/列表/统计 UI，
// 通过 family = .codex 过滤只展示 Codex 节点，并走 Codex 专用编辑器与独立激活轨道。
//
// 本文件还承载 Codex 专属的统一切换 UI 组件：
//   - CodexSubscriptionSection：列出订阅账号（~/.codex/auth.json），与 API 节点单一互斥激活
//   - CodexGlobalConfigSection：通用配置卡片，入口指向 config.toml 编辑器（见 CodexConfigEditorView.swift）

struct CodexProxyManagementView: View {
    var body: some View {
        ProxyManagementView(family: .codex)
    }
}

// MARK: - Subscription Accounts Section (unified switcher, app side)
// 与「节点配置」并列的订阅账号区。激活订阅账号会通过 ProviderActivationManager 写
// ~/.codex/auth.json，并自动停用正在运行的 Codex 代理节点（互斥），反之亦然。

struct CodexSubscriptionSection: View {
    let entries: [ProviderAccountEntry]
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var activation = ProviderActivationManager.shared
    @ObservedObject private var proxyVM = ProxyViewModel.shared
    @ObservedObject private var globalProxy = GlobalProxyManager.shared
    @ObservedObject private var orderStore = CodexSubscriptionOrderStore.shared
    @Environment(\.colorScheme) private var colorScheme

    @State private var editingNoteEntry: ProviderAccountEntry?
    @State private var activationError: String?
    @State private var failedEntry: ProviderAccountEntry?

    /// 代理占用 config.toml（每节点代理 或 全局统一代理）时即为生效身份，订阅一律视为未激活
    /// （与菜单栏一致，杜绝双高亮）。全局代理启用时还会禁用激活开关（单独激活被互斥拦截）。
    private var proxyActive: Bool { proxyVM.activatedId(isCodex: true) != nil || globalProxy.isEnabled }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProxySectionHeader(title: L("Subscription accounts", "订阅账号"), count: entries.count) {
                if globalProxy.isEnabled {
                    Text(L("Turn off the global proxy to use an account", "停用全局代理后可切换到账号"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            NodeReorderList(items: orderStore.ordered(entries), onReorder: { ids, _ in orderStore.reorder(ids) }) { entry, handle in
                subscriptionRow(entry, handle: handle)
            }
        }
        .sheet(item: $editingNoteEntry) { entry in
            AccountNoteEditorView(
                providerTitle: entry.providerTitle,
                accountLabel: entry.accountPrimaryLabel,
                note: entry.accountNote
            ) { updatedNote in
                appState.updateAccountNote(for: entry, note: updatedNote)
            }
            .environmentObject(appState)
        }
        .alert(L("Could not switch account", "无法切换账号"), isPresented: Binding(
            get: { activationError != nil }, set: { if !$0 { activationError = nil } }
        )) {
            // 重新连接在订阅账号页，直接带过去选中它。
            if let failedEntry { Button(L("Show Account", "查看账号")) { AccountsModel.shared.reveal(failedEntry.id) } }
            Button(L("OK", "确定"), role: .cancel) { activationError = nil }
        } message: {
            Text(activationError ?? "")
        }
    }

    private func toggle(_ entry: ProviderAccountEntry, on: Bool) {
        guard on else { return activation.deactivateAccount(entry: entry) }
        do { try activation.activateAccount(entry: entry) } catch {
            failedEntry = entry
            activationError = ProviderActivationManager.reason(for: error)
        }
    }

    // 色彩 plan 标签（对齐服务商卡片样式）：Free/Plus/Pro/Business/Enterprise 用统一色板。
    @ViewBuilder
    private func planBadge(_ label: String) -> some View {
        let tint = membershipBadgeTint(for: label)
        Text(label)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.14)))
            .overlay(Capsule().stroke(tint.opacity(0.30), lineWidth: 1))
    }

    // 订阅走 OAuth 直连，没有代理请求日志，改用 ChatGPT 用量窗口作为监控指标。
    private func windowColumn(_ window: QuotaWindow) -> some View {
        let remaining = window.remainingPercent
        // 和订阅账号页同一套判断，同一个百分比不会两处两个颜色。
        let tint: Color = remaining.map {
            QuotaPace(remaining: $0, resetAt: window.resetAt.flatMap(SharedFormatters.parseISO8601), duration: window.duration).tone.textColor
        } ?? .secondary
        return VStack(alignment: .trailing, spacing: 2) {
            Text(remaining.map { "\(Int($0.rounded()))%" } ?? "∞")
                .font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(tint)
            Text(window.label.replacingOccurrences(of: " Window", with: ""))
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .frame(width: 58, alignment: .trailing)
        .help("\(window.label): \(window.value) · \(window.note)")
        .accessibilityElement(children: .combine)
    }

    private func subscriptionRow(_ entry: ProviderAccountEntry, handle: NodeDragHandle) -> some View {
        let isActive = !proxyActive && activation.isActiveAccount(entry)
        let remoteOnly = activation.isRemoteViewOnly(entry)
        return HStack(spacing: 10) {
            handle
            ProviderIconView("codex", size: 24).frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(entry.accountPrimaryLabel).font(.system(size: 14, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle).help(entry.accountPrimaryLabel)
                    if let plan = entry.liveProvider?.membershipLabel?.nilIfBlank { planBadge(plan) }
                    if let note = entry.accountNote?.nilIfBlank {
                        Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(note)
                    }
                }
                if let provider = entry.liveProvider {
                    CodexSubscriptionBalanceControl(provider: provider, accountLabel: entry.accountPrimaryLabel)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 4) {
                ForEach((entry.liveProvider?.windows ?? []).prefix(3)) { windowColumn($0) }
            }
            Button { editingNoteEntry = entry } label: {
                Image(systemName: "square.and.pencil").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Edit note", "编辑备注")).accessibilityLabel(L("Edit note", "编辑备注"))
            // 远程模式下本机没有凭据的账号只读展示，不给开关。
            if remoteOnly {
                GatewayQuietBadge(text: ProviderActivationManager.remoteViewOnlyLabel)
            } else {
                Toggle(L("Use this account", "使用此账号"), isOn: Binding(get: { isActive }, set: { toggle(entry, on: $0) }))
                    .labelsHidden()
                    .toggleStyle(ProxyActivationToggleStyle(brandColor: ProxyTint.codex, isBusy: false))
                    .disabled(globalProxy.isEnabled)
                    .opacity(globalProxy.isEnabled ? 0.45 : 1)
                    .help(isActive ? L("Stop using this account", "停用此账号") : L("Use this account in Codex", "在 Codex 中使用此账号"))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(AppSurface.card(colorScheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .background(isActive ? ProxyTint.codex.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isActive ? ProxyTint.codex.opacity(0.55) : AppStroke.card(colorScheme), lineWidth: isActive ? 1.5 : 1)
                .allowsHitTesting(false)
        }
        .contextMenu {
            Button(L("Edit note…", "编辑备注…"), systemImage: "square.and.pencil") { editingNoteEntry = entry }
        }
    }
}

// MARK: - Codex Global Config Section
// 通用配置基底片段（CodexGlobalConfig）—— 激活节点/订阅时按顶层键合并写入 config.toml，
// 节点 extraTOML 优先级更高；带 Merge 开关，可编辑原文 TOML（高亮 + 轻量检查）。
// 实时 ~/.codex/config.toml 文件入口统一放在 ProxyManagementView 顶部工具栏。

struct CodexGlobalConfigSection: View {
    @ObservedObject private var store = NodeProfileStore.shared
    @State private var showingFragmentEditor = false

    private var fragment: CodexGlobalConfig { store.codexGlobalConfig }
    private var keyCount: Int { CodexGlobalConfig.topLevelEntryCount(in: fragment.tomlText) }

    var body: some View {
        fragmentCard
        .sheet(isPresented: $showingFragmentEditor) {
            CodexGlobalConfigEditorView(store: store)
        }
        .alert(L("Could not apply common config", "通用配置未能应用"), isPresented: Binding(
            get: { store.commonConfigError != nil },
            set: { if !$0 { store.commonConfigError = nil } }
        )) {
            Button(L("OK", "确定"), role: .cancel) { store.commonConfigError = nil }
        } message: {
            Text(store.commonConfigError ?? "")
        }
    }

    private var fragmentCard: some View {
        ProxyCommonConfigRow(
            summary: keyCount > 0
                ? L("\(keyCount) shared settings merged into every node", "\(keyCount) 项共享设置，接入时合并到每个节点")
                : L("Settings shared by every node", "所有节点共享的客户端设置"),
            isOn: Binding(
                get: { store.codexGlobalConfig.enabled },
                set: { newValue in
                    store.codexGlobalConfig.enabled = newValue
                    store.saveCodexGlobalConfig()
                }
            ),
            edit: { showingFragmentEditor = true }
        )
    }
}

#Preview {
    CodexProxyManagementView()
        .environmentObject(AppState.shared)
        .environmentObject(ProxyViewModel())
        .frame(width: 1100, height: 700)
}
