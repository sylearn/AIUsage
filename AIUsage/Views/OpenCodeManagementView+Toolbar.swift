import SwiftUI
import UniformTypeIdentifiers

// MARK: - OpenCodeManagementView Banners & Toolbar
// 状态横幅（接管态/配置层/代理异常）与顶部工具栏（全局配置/导入/导出/新建）。
// 与 Claude/Codex 页的工具栏同款容器按钮组视觉。拆出以控制单文件规模；
// 依赖主视图的 internal @State / store。

extension OpenCodeManagementView {

    // MARK: - Warning Banners
    // 仅保留异常告警（代理进程故障）；常态信息不占版面，
    // 与 Claude/Codex 页一致（接管状态由节点卡片的激活开关表达）。
    // JSONC 由统一编辑器保留注释与排版，不再提示迁移。

    /// 运行时本会话接管（建立了 Instance）、但当前进程不在运行且不在启动/重启窗口内的节点
    /// = 真·故障，需横幅提示。以「运行时是否接管」为准而非持久配置：设置关闭未恢复时为空，
    /// 不会误报；启动恢复/退避重启期间被 startingNodeIds 抑制，不闪现。
    private var stoppedManagedNodes: [OpenCodeNode] {
        proxyRuntime.managedNodeIds
            .subtracting(proxyRuntime.runningNodeIds)
            .subtracting(proxyRuntime.startingNodeIds)
            .compactMap { id in store.nodes.first { $0.id == id } }
    }

    /// 代理进程异常：崩溃多次自动重启失败，或运行时接管的节点进程未在运行。
    @ViewBuilder
    var proxyErrorBanner: some View {
        let stopped = stoppedManagedNodes
        // 仅在确有进程未运行时才报错：进程都在跑时即便残留 stale lastError 也不误报（避免横幅闪现）。
        if !stopped.isEmpty, let error = proxyRuntime.lastError {
            banner(
                icon: "bolt.trianglebadge.exclamationmark.fill",
                tint: .red,
                title: L("Local proxy error", "本地代理异常"),
                message: error,
                trailing: AnyView(restartProxyButton)
            )
        } else if !stopped.isEmpty {
            let ports = stopped.map { "127.0.0.1:\(String($0.proxyPort))" }.joined(separator: ", ")
            banner(
                icon: "bolt.trianglebadge.exclamationmark.fill",
                tint: .orange,
                title: L("Local proxy is not running", "本地代理未在运行"),
                message: L(
                    "Requests via \(ports) will fail until the proxy is restarted.",
                    "重启代理前，经 \(ports) 的请求将失败。"
                ),
                trailing: AnyView(restartProxyButton)
            )
        }
    }

    /// Configuration drift is a first-class state, not a generic write error.
    /// The banner gives the user the two safe choices: keep the reviewed
    /// external edit as the new baseline, or explicitly restore the snapshot.
    @ViewBuilder
    var configStateBanner: some View {
        switch store.configManagementState {
        case .unmanaged, .managed:
            EmptyView()
        case .externallyModified:
            banner(
                icon: "exclamationmark.triangle.fill",
                tint: .orange,
                title: L("OpenCode config changed outside AIUsage", "OpenCode 配置已在 AIUsage 外部修改"),
                message: L(
                    "Review \(store.configFileName). Keep those edits as the new baseline, or restore the last AIUsage snapshot.",
                    "请检查 \(store.configFileName)。可以保留这些修改作为新基线，也可以恢复 AIUsage 上一次接管前的快照。"
                ),
                trailing: AnyView(configRecoveryButtons)
            )
        case .targetMissing:
            banner(
                icon: "doc.badge.exclamationmark",
                tint: .orange,
                title: L("OpenCode config is missing", "OpenCode 配置文件已不存在"),
                message: L(
                    "\(store.configFileName) was removed while AIUsage was managing it. Restore the snapshot to reconnect OpenCode, or keep the deletion.",
                    "AIUsage 接管期间 \(store.configFileName) 被删除。可以恢复快照重新接入 OpenCode，也可以保留删除结果。"
                ),
                trailing: AnyView(missingConfigRecoveryButtons)
            )
        case .precedenceChanged(let activeFileName):
            banner(
                icon: "arrow.triangle.2.circlepath",
                tint: .orange,
                title: L("OpenCode config precedence changed", "OpenCode 配置优先级已变化"),
                message: L(
                    "A higher-priority global layer, \(activeFileName), appeared while AIUsage was managing \(store.configFileName). Restore the old layer before switching management.",
                    "AIUsage 管理 \(store.configFileName) 期间出现了更高优先级的全局层 \(activeFileName)。请先恢复旧层，再切换管理目标。"
                ),
                trailing: AnyView(precedenceRecoveryButtons)
            )
        case .overriddenByLaterLayer:
            banner(
                icon: "square.stack.3d.up.trianglebadge.exclamationmark",
                tint: .orange,
                title: L("AIUsage route is overridden", "AIUsage 路由被后续配置覆盖"),
                message: L(
                    "A later OpenCode layer from OPENCODE_CONFIG, OPENCODE_CONFIG_DIR, OPENCODE_CONFIG_CONTENT, or project configuration overrides the managed provider/model. Review that layer before reactivating.",
                    "OPENCODE_CONFIG、OPENCODE_CONFIG_DIR、OPENCODE_CONFIG_CONTENT 或项目配置中的后续配置层覆盖了受管 provider/model。请检查该层后再重新激活。"
                )
            )
        case .invalidConfigurationLayer:
            banner(
                icon: "doc.badge.ellipsis",
                tint: .red,
                title: L("OpenCode configuration cannot be parsed", "OpenCode 配置无法解析"),
                message: L(
                    "At least one visible OpenCode configuration layer contains invalid JSON/JSONC. Fix that layer before activating or restoring the proxy.",
                    "至少一个当前可见的 OpenCode 配置层不是合法 JSON/JSONC。请先修复该层，再激活或恢复代理。"
                )
            )
        }
    }

    private var configRecoveryButtons: some View {
        HStack(spacing: 8) {
            Button(L("Keep changes", "保留修改")) {
                Task { await keepExternalConfigChanges() }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button(L("Restore snapshot", "恢复快照")) {
                restoreConfigDiscardingExternalChanges()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
    }

    private var missingConfigRecoveryButtons: some View {
        HStack(spacing: 8) {
            Button(L("Keep deletion", "保留删除")) {
                Task { await keepMissingConfigDeletion() }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button(L("Restore snapshot", "恢复快照")) {
                restoreConfigDiscardingExternalChanges()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
    }

    private var precedenceRecoveryButtons: some View {
        HStack(spacing: 8) {
            Button(L("Use new layer", "使用新配置层")) {
                Task { await switchToPreferredConfig() }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button(L("Restore old file", "恢复旧文件")) {
                restoreConfigDiscardingExternalChanges()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
    }

    private func restoreConfigDiscardingExternalChanges() {
        Task { @MainActor in
            if GlobalProxyManager.opencode.isEnabled {
                await GlobalProxyManager.opencode.disableDiscardingExternalConfigChanges()
            } else {
                do {
                    try store.discardExternalConfigChanges()
                } catch {
                    actionError = error.localizedDescription
                }
            }
            store.refreshConfigContext()
        }
    }

    private var restartProxyButton: some View {
        Button(L("Restart Proxy", "重启代理")) {
            Task { await proxyRuntime.restartStopped() }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func banner(icon: String, tint: Color, title: String, message: String, trailing: AnyView? = nil) -> some View {
        ProxyNotice(icon: icon, tint: tint, title: title, message: message) { trailing }
    }

    // MARK: - Page Header

    private var routeStatus: ProxyRouteStatus {
        let gateway = GlobalProxyManager.opencode
        if gateway.isEnabled {
            let id = gateway.activeNodeId ?? ""
            let node = store.nodes.first { $0.id == id }?.displayName
            let route = [node, gateway.routedModel(for: id)].compactMap { $0 }.joined(separator: "  ›  ")
            return .init(phase: GlobalProxyRuntime.opencode.isRunning ? .live : .pending,
                         text: L("Global proxy  ›  \(route)", "全局代理  ›  \(route)"))
        }
        let active = store.activeNodes
        if active.count > 1 {
            return .init(phase: .live, text: L("\(active.count) nodes connected", "已接入 \(active.count) 个节点"))
        }
        if let node = active.first {
            return .init(phase: .live, text: [node.displayName, node.effectiveDefaultModel].compactMap { $0 }.joined(separator: "  ›  "))
        }
        return .init(phase: .idle, text: L("Using OpenCode's own configuration", "使用 OpenCode 自身的配置"))
    }

    var pageHeader: some View {
        ProxyPageHeader(icon: "opencode", title: "OpenCode", status: routeStatus) {
            Button { showConfigFileEditor = true } label: {
                Label(store.configFileName, systemImage: "doc.text")
            }
            .buttonStyle(ProxyToolbarButtonStyle())
            .help(configFileHelp)
            ProxyMoreMenu(isBusy: isSyncingCCSwitch) {
                Button(L("Import from cc-switch", "从 cc-switch 导入"), systemImage: "arrow.triangle.2.circlepath", action: syncCCSwitch)
                    .disabled(isSyncingCCSwitch)
                Divider()
                Button(L("Import nodes…", "导入节点…"), systemImage: "square.and.arrow.down", action: importNodesFromFile)
                Button(L("Export nodes (includes keys)…", "导出节点（含密钥）…"), systemImage: "square.and.arrow.up", action: exportNodesToFile)
            }
            ProxyNewNodeButton { editingNode = OpenCodeNode() }
        }
    }

    /// OpenCode 会合并多层配置，没有哪个文件独自生效，因此说明 AIUsage 管理的是哪一层。
    private var configFileHelp: String {
        var parts = [L("View and edit the global layer managed by AIUsage.", "查看并编辑 AIUsage 管理的全局配置层。")]
        if !store.lowerPriorityConfigFileNames.isEmpty {
            let names = store.lowerPriorityConfigFileNames.joined(separator: ", ")
            parts.append(L("Merged first: \(names).", "先合并：\(names)。"))
        }
        if let path = store.customConfigPath { parts.append(L("OPENCODE_CONFIG adds \(path).", "OPENCODE_CONFIG 追加 \(path)。")) }
        if let path = store.customConfigDirectory { parts.append(L("OPENCODE_CONFIG_DIR adds \(path).", "OPENCODE_CONFIG_DIR 追加 \(path)。")) }
        if store.hasInlineConfigContent { parts.append(L("OPENCODE_CONFIG_CONTENT is applied last.", "OPENCODE_CONFIG_CONTENT 最后生效。")) }
        return parts.joined(separator: "\n")
    }

    // MARK: - cc-switch Sync

    func syncCCSwitch() {
        guard !isSyncingCCSwitch else { return }
        isSyncingCCSwitch = true
        Task { @MainActor in
            let result = await store.importCCSwitchOpenCodeNodes()
            isSyncingCCSwitch = false
            if result.imported == 0, result.updated == 0 {
                actionError = result.errors.first.map { error in
                    L("cc-switch sync failed: \(error)", "cc-switch 同步失败：\(error)")
                } ?? L("No cc-switch OpenCode providers found.", "未在 cc-switch 中找到 OpenCode 供应商。")
            } else {
                var summary = L(
                    "Synced from cc-switch: \(result.imported) new, \(result.updated) updated.",
                    "已从 cc-switch 同步：新增 \(result.imported) 个，更新 \(result.updated) 个。"
                )
                if result.failed > 0 {
                    summary += L(" \(result.failed) failed.", " 失败 \(result.failed) 个。")
                }
                importSummary = summary
            }
        }
    }

    // MARK: - Import / Export

    func importNodesFromFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = L("Choose an exported OpenCode nodes JSON file", "选择导出的 OpenCode 节点 JSON 文件")
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let data = try Data(contentsOf: url)
            let result = try store.importNodes(from: data)
            importSummary = L(
                "Imported \(result.imported) node(s), skipped \(result.skipped) duplicate(s).",
                "已导入 \(result.imported) 个节点，跳过 \(result.skipped) 个重复项。"
            )
        } catch {
            actionError = L(
                "Import failed: the file is not a valid OpenCode nodes export.",
                "导入失败：文件不是有效的 OpenCode 节点导出。"
            )
        }
    }

    func exportNodesToFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "opencode-nodes.json"
        panel.message = L("Exported file includes API keys — keep it safe.", "导出文件包含 API Key，请妥善保管。")
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let data = try store.exportNodes()
            try data.write(to: url, options: .atomic)
        } catch {
            actionError = error.localizedDescription
        }
    }
}
