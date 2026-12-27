import SwiftUI

// MARK: - API Provider List
// API 提供商页：新增/编辑统一上游配置，并在行上直接分发到各客户端。
// 操作反馈：行内按钮即时态 + 顶部轻横幅。

struct APIProviderListView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var store = APIProviderStore.shared
    @ObservedObject private var profileStore = NodeProfileStore.shared
    @ObservedObject private var openCodeStore = OpenCodeNodeStore.shared
    @ObservedObject private var cpaLinks = APIProviderCPALinkStore.shared
    @ObservedObject private var harnessLinks = HarnessLinkStore.shared
    @ObservedObject private var gatewayNavigation = CLIProxyGatewayNavigation.shared

    @State private var editorContext: EditorContext?
    @State private var deletingProvider: APIProvider?
    @State private var flash: AppFlash?
    @State private var syncPhases: [String: APIProviderCard.SyncPhase] = [:]
    @State private var listFilter: APIProviderListFilter = .all
    @State private var searchText = ""
    @Environment(\.colorScheme) private var scheme

    private struct TargetChange: Equatable {
        let providerID: String
        let target: ProxyTarget
    }
    /// 正在写入的分发目标；完成前禁止同一行的其他分发操作。
    @State private var pendingChange: TargetChange?
    @State private var removal: (provider: APIProvider, target: ProxyTarget)?

    private var distributor: APIProviderDistributor { APIProviderDistributor.shared }

    private enum APIProviderListFilter: String, CaseIterable, Identifiable {
        case all
        case distributed
        case idle

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: return L("All", "全部")
            case .distributed: return L("Distributed", "已分发")
            case .idle: return L("Not distributed", "未分发")
            }
        }
    }

    private struct EditorContext: Identifiable {
        let id: String
        let provider: APIProvider
        let initialTargets: Set<ProxyTarget>
    }

    private var searchedProviders: [APIProvider] {
        guard !searchText.isEmpty else { return store.providers }
        return store.providers.filter {
            $0.displayName.localizedCaseInsensitiveContains(searchText)
                || $0.baseURL.localizedCaseInsensitiveContains(searchText)
        }
    }

    private var filteredProviders: [APIProvider] {
        searchedProviders.filter { provider in
            let isDistributed = !distributor.currentTargets(for: provider.id).isEmpty
            switch listFilter {
            case .all: return true
            case .distributed: return isDistributed
            case .idle: return !isDistributed
            }
        }
    }

    private var distributedCount: Int {
        store.providers.filter { !distributor.currentTargets(for: $0.id).isEmpty }.count
    }

    private var idleCount: Int {
        store.providers.count - distributedCount
    }

    var body: some View {
        VStack(spacing: 0) {
            if !store.providers.isEmpty { header }
            content
        }
        .appPageBackground(scheme)
        .appFlashOverlay(flash)
        .modelSyncFlashOverlay()
        .onAppear { harnessLinks.refresh() }
        .alert(
            L("Stop distributing to \(removal?.target.displayName ?? "")?", "取消分发到 \(removal?.target.displayName ?? "")？"),
            isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } })
        ) {
            Button(L("Remove linked node", "移除链接节点"), role: .destructive) {
                if let removal { setTarget(removal.target, enabled: false, for: removal.provider) }
                removal = nil
            }
            Button(L("Cancel", "取消"), role: .cancel) { removal = nil }
        } message: {
            Text(L("The node created from “\(removal?.provider.displayName ?? "")” is deleted there. The provider itself stays.",
                   "由「\(removal?.provider.displayName ?? "")」生成的节点会被删除，提供商本身保留。"))
        }
        .sheet(item: $editorContext) { ctx in
            APIProviderEditorView(provider: ctx.provider, initialTargets: ctx.initialTargets) { provider, targets in
                let saved = store.upsert(provider)
                Task {
                    let error = await distributor.setDistribution(saved, targets: targets)
                    if let error {
                        showFlash(.error(error))
                    } else if targets.isEmpty {
                        showFlash(.success(L("Provider saved", "已保存提供商")))
                    } else {
                        showFlash(.success(L("Saved and distributed", "已保存并分发")))
                    }
                }
            }
        }
        .confirmationDialog(
            L("Delete API Provider", "删除 API 提供商"),
            isPresented: Binding(get: { deletingProvider != nil }, set: { if !$0 { deletingProvider = nil } }),
            presenting: deletingProvider
        ) { provider in
            Button(L("Delete linked nodes too", "一并删除链接节点"), role: .destructive) {
                deleteProvider(provider, deleteChildren: true)
            }
            Button(L("Unlink, keep nodes", "解除链接，保留节点")) {
                deleteProvider(provider, deleteChildren: false)
            }
            Button(L("Cancel", "取消"), role: .cancel) {}
        } message: { provider in
            Text(L(
                "\"\(provider.displayName)\" is distributed to its linked proxy nodes. Choose how to handle them.",
                "「\(provider.displayName)」已分发到代理的链接节点，请选择如何处理它们。"
            ))
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            AppPageHeader(title: L("API Providers", "API 提供商"), status: L("Set up an API once, then click a client to use it there", "配置一次，点客户端图标就能在那里使用")) {
                Button(action: createProvider) { Label(L("New Provider", "新增提供商"), systemImage: "plus") }
                    .buttonStyle(AppButtonStyle(kind: .primary)).keyboardShortcut("n", modifiers: .command).help(L("New Provider", "新增提供商") + "  ⌘N")
            }
            HStack(spacing: 10) {
                AppSearchField(prompt: L("Name or address", "名称或地址"), text: $searchText).frame(maxWidth: 270)
                AppSegmented(segments: [
                    .init(value: .all, title: APIProviderListFilter.all.title, count: store.providers.count),
                    .init(value: .distributed, title: APIProviderListFilter.distributed.title, count: distributedCount),
                    .init(value: .idle, title: APIProviderListFilter.idle.title, count: idleCount)
                ], selection: $listFilter)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: 1_080)
        .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 14)
        .frame(maxWidth: .infinity)
    }

    private func createProvider() { editorContext = EditorContext(id: "new", provider: APIProvider(), initialTargets: []) }

    @ViewBuilder
    private var content: some View {
        if store.providers.isEmpty {
            VStack(spacing: 14) {
                PanelPlaceholder(icon: "shippingbox", title: L("No API providers yet", "还没有 API 提供商"),
                                 message: L("Set up an API once, then use it in Codex, Claude, OpenCode, Harness and CPA with one click each.",
                                            "配置一次，点一下就能用在 Codex、Claude、OpenCode、Harness 和 CPA 里。"))
                Button(action: createProvider) { Label(L("New Provider", "新增提供商"), systemImage: "plus") }
                    .buttonStyle(AppButtonStyle(kind: .primary)).keyboardShortcut("n", modifiers: .command)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if filteredProviders.isEmpty {
            VStack(spacing: 14) {
                PanelPlaceholder(icon: "magnifyingglass", title: L("Nothing matches", "没有符合条件的提供商"), message: L("Change the search or the filter.", "换个关键词或筛选条件。"))
                Button(L("Show all providers", "显示全部提供商")) { searchText = ""; listFilter = .all }.buttonStyle(AppButtonStyle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                providerList.frame(maxWidth: 1_080).padding(.horizontal, 20).padding(.bottom, 24).frame(maxWidth: .infinity)
            }
        }
    }

    /// 搜索或筛选时只显示部分条目，此时禁止拖拽，避免用部分列表重写整表顺序。
    private var providerList: some View {
        NodeReorderList(
            items: filteredProviders,
            isEnabled: searchText.isEmpty && listFilter == .all,
            onReorder: { ids, _ in store.applyOrder(ids: ids) }
        ) { provider, handle in
            providerRow(provider, handle: handle)
        }
    }

    private func providerRow(_ provider: APIProvider, handle: NodeDragHandle) -> some View {
        let targets = distributor.currentTargets(for: provider.id)
        return APIProviderCard(
            provider: provider,
            distributedTargets: targets,
            syncPhase: syncPhases[provider.id] ?? .idle,
            busyTarget: pendingChange?.providerID == provider.id ? pendingChange?.target : nil,
            handle: handle,
            blockReason: { distributor.blockReason(for: provider, target: $0) },
            onSetTarget: { target, enabled in
                if enabled { setTarget(target, enabled: true, for: provider) } else { removal = (provider, target) }
            },
            onEdit: { editorContext = EditorContext(id: provider.id, provider: provider, initialTargets: targets) },
            onSync: { syncProvider(provider) },
            onDuplicate: { duplicateProvider(provider) },
            onDelete: {
                if targets.isEmpty {
                    store.delete(id: provider.id)
                    showFlash(.success(L("Provider deleted", "已删除提供商")))
                } else {
                    deletingProvider = provider
                }
            },
            onCopied: { showFlash(.info($0)) },
            onOpenTarget: openDistributedTarget
        )
    }

    // MARK: - Actions

    private func setTarget(_ target: ProxyTarget, enabled: Bool, for provider: APIProvider) {
        guard pendingChange == nil else { return }
        pendingChange = TargetChange(providerID: provider.id, target: target)
        Task {
            let error = await distributor.setTarget(target, enabled: enabled, for: provider)
            pendingChange = nil
            if let error {
                showFlash(.error(error))
            } else {
                showFlash(.success(enabled
                    ? L("Distributed to \(target.displayName)", "已分发到 \(target.displayName)")
                    : L("Removed from \(target.displayName)", "已从 \(target.displayName) 移除")))
            }
        }
    }

    private func syncProvider(_ provider: APIProvider) {
        guard syncPhases[provider.id] != .syncing else { return }
        store.markUsed(id: provider.id)
        syncPhases[provider.id] = .syncing
        showFlash(.info(L("Syncing “\(provider.displayName)”…", "正在同步「\(provider.displayName)」…")))
        Task {
            let error = await distributor.syncFromMaster(provider)
            if let error {
                syncPhases[provider.id] = .failure
                showFlash(.error(error))
            } else {
                syncPhases[provider.id] = .success
                showFlash(.success(L("Synced “\(provider.displayName)”", "已同步「\(provider.displayName)」")))
            }
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if syncPhases[provider.id] != .syncing {
                syncPhases[provider.id] = .idle
            }
        }
    }

    private func duplicateProvider(_ provider: APIProvider) {
        var copy = provider
        copy.id = UUID().uuidString
        copy.name = provider.name.isEmpty
            ? L("Copy", "副本")
            : L("\(provider.name) copy", "\(provider.name) 副本")
        copy.createdAt = Date()
        copy.lastUsedAt = nil
        copy.sortOrder = Int.max
        let saved = store.upsert(copy)
        showFlash(.success(L("Duplicate created — review and save", "已创建副本，请确认后保存")))
        editorContext = EditorContext(id: saved.id, provider: saved, initialTargets: [])
    }

    private func deleteProvider(_ provider: APIProvider, deleteChildren: Bool) {
        Task {
            // 链接节点没删干净时保留提供商，否则残留节点会失去来源。
            if let error = await distributor.handleProviderDeletion(provider, deleteChildren: deleteChildren) {
                showFlash(.error(error))
                return
            }
            store.delete(id: provider.id)
            syncPhases[provider.id] = nil
            showFlash(.success(
                deleteChildren
                    ? L("Provider and linked nodes deleted", "已删除提供商及链接节点")
                    : L("Provider deleted; linked nodes kept", "已删除提供商，链接节点已保留")
            ))
        }
    }

    private func openDistributedTarget(_ target: ProxyTarget) {
        switch target {
        case .codex:
            appState.selectedSection = .codexProxyManagement
        case .claude:
            appState.selectedSection = .proxyManagement
        case .openCode:
            appState.selectedSection = .opencodeManagement
        case .harness:
            appState.selectedSection = .harnessManagement
        case .cpa:
            appState.selectedSection = .subscriptionGateway
            gatewayNavigation.showAccounts()
        }
    }

    private func showFlash(_ flash: AppFlash) {
        AppFlashPresenter.present(flash, into: $flash)
    }
}
