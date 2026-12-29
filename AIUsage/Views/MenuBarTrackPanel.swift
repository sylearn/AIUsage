import SwiftUI

// MARK: - Menu Bar Track Panel
// 菜单栏里某个客户端的面板：全局代理开关、可选的账号或节点、模型。
// 轨道差异（节点来源、订阅、动作）由 MenuBarClientPanel 算成 section 和闭包传入，这里只渲染。

/// 面板内一行（节点 / 订阅账号）。
struct MenuBarTrackPanelRow: Identifiable {
    let id: String
    let name: String
    var subtitle: String? = nil
    var isActive: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void
}

/// 面板内一个分区（可选标题 + 若干行）。
struct MenuBarTrackPanelSection: Identifiable {
    let id: String
    var title: String? = nil
    let rows: [MenuBarTrackPanelRow]
}

/// 面板底部的「模型」区：当前生效节点的可选模型。
/// - 单模型轨（Codex / OpenCode）：`routes` 为空，直接切换 `current`。
/// - Claude Code：按「默认 / Opus / Sonnet / Haiku」四条路由分别覆盖，`routes` 给出各路由当前模型。
struct MenuBarModelPicker {
    struct Route: Identifiable, Equatable {
        let id: String
        let title: String
        let current: String
    }

    /// 模型所属节点名（标题里提示「改的是哪个节点」）。
    let nodeName: String
    let models: [String]
    var routes: [Route] = []
    var current: String? = nil
    /// 生效方式说明，如「热切换」「新会话生效」。
    var note: String? = nil
    /// (路由 id，单模型轨为 nil；模型名)
    let onSelect: (_ routeID: String?, _ model: String) -> Void
}

struct MenuBarTrackPanel: View {
    let title: String
    let brandAsset: String
    let accent: Color
    @ObservedObject var manager: GlobalProxyManager

    /// 该轨是否有可参与全局代理的节点（决定能否开启全局）。
    let canEnableGlobal: Bool
    /// 各分区（调用方按「全局开/关」模式算好）。
    let sections: [MenuBarTrackPanelSection]
    /// 每节点激活模式下的「停用当前节点」；无激活时为 nil。
    let onDeactivateActiveNode: (() -> Void)?
    let onEnableGlobal: () -> Void
    let onDisableGlobal: () -> Void
    /// 当前生效节点的模型选择；nil = 无生效节点或只有一个模型。
    var modelPicker: MenuBarModelPicker?

    private var isGlobal: Bool { manager.isEnabled }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MenuBarPanelTitle(icon: brandAsset, title: title, note: isGlobal ? routeSummary : nil) {
                if manager.isBusy { ProgressView().controlSize(.small) }
                Text(manager.track == .claude ? L("Gateway", "网关") : L("Global proxy", "全局代理")).font(AppFont.note).foregroundStyle(.secondary)
                Toggle(manager.track == .claude ? L("Use Gateway", "接入网关") : L("Global proxy", "全局代理"),
                       isOn: Binding(get: { isGlobal }, set: { $0 ? onEnableGlobal() : onDisableGlobal() }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    .disabled(manager.isBusy || (!isGlobal && !canEnableGlobal))
            }
            FittingScrollView(maxHeight: modelPicker == nil ? 380 : 270) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 1) {
                            if let title = section.title {
                                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.bottom, 3)
                            }
                            if section.rows.isEmpty {
                                Text(L("Nothing here yet. Add a node in the main window.", "还没有节点，请在主窗口添加。"))
                                    .font(AppFont.note).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 6)
                            }
                            ForEach(section.rows) { MenuBarPanelRow(row: $0).disabled(manager.isBusy) }
                        }
                    }
                }
                .padding(.horizontal, 6).padding(.bottom, 8)
            }
            if let modelPicker { MenuBarModelSection(picker: modelPicker, isBusy: manager.isBusy) }
            if !isGlobal, let onDeactivateActiveNode {
                Button(L("Stop using this node", "停用当前节点"), action: onDeactivateActiveNode)
                    .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).padding(.horizontal, 6).padding(.bottom, 8)
            }
        }
    }

    private var routeSummary: String {
        let needsRestart = manager.track == .claude && manager.config.effectiveClaudeCodeCatalogMode == .fullNodeCatalog
        return needsRestart
            ? L("Port \(manager.config.port) · restart Claude Code to apply", "端口 \(manager.config.port) · 重启 Claude Code 后生效")
            : L("Port \(manager.config.port) · switches instantly", "端口 \(manager.config.port) · 切换立即生效")
    }
}

// MARK: - Parts

struct MenuBarPanelTitle<Trailing: View>: View {
    let icon: String
    let title: String
    var note: String?
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 8) {
            ProviderIconView(icon, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 14, weight: .bold)).lineLimit(1)
                if let note { Text(note).font(AppFont.tick).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 10)
    }
}

extension MenuBarPanelTitle where Trailing == EmptyView {
    init(icon: String, title: String, note: String? = nil) { self.init(icon: icon, title: title, note: note) { EmptyView() } }
}

struct MenuBarPanelRow: View {
    let row: MenuBarTrackPanelRow
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: row.action) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold))
                    .foregroundStyle(AppAccent.control(scheme)).opacity(row.isActive ? 1 : 0).frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.name).font(.system(size: 13, weight: row.isActive ? .semibold : .regular)).lineLimit(1).truncationMode(.middle)
                    if let subtitle = row.subtitle { Text(subtitle).font(AppFont.tick).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(minHeight: row.subtitle == nil ? 34 : 42)
            .background(row.isActive ? AppSurface.selection(scheme) : Color.primary.opacity(hovered ? 0.06 : 0),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(row.isDisabled).opacity(row.isDisabled ? 0.5 : 1)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(row.isActive ? .isSelected : [])
    }
}

/// 模型：Claude Code 有四条路由，先选改哪一条；其他客户端直接选。
struct MenuBarModelSection: View {
    let picker: MenuBarModelPicker
    let isBusy: Bool
    @State private var routeID: String?
    @State private var query = ""
    @Environment(\.colorScheme) private var scheme

    private var route: MenuBarModelPicker.Route? { picker.routes.first { $0.id == routeID } ?? picker.routes.first }
    private var current: String? { route?.current ?? picker.current }
    private var hasFilter: Bool { picker.models.count > 8 }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(L("Model", "模型")).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                if let note = picker.note { Text(note).font(AppFont.tick).foregroundStyle(.tertiary).lineLimit(1) }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            if let route {
                AppSegmented(segments: picker.routes.map { .init(value: $0.id, title: $0.title) },
                             selection: Binding(get: { route.id }, set: { routeID = $0 }))
                    .padding(.horizontal, 8)
            }
            if hasFilter {
                TextField(L("Filter models", "筛选模型"), text: $query).textFieldStyle(.plain).font(AppFont.note)
                    .padding(.horizontal, 9).frame(height: 26)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous)).padding(.horizontal, 8)
            }
            FittingScrollView(maxHeight: 132) {
                VStack(spacing: 0) {
                    ForEach(models, id: \.self) { model in
                        MenuBarModelRow(model: model, isCurrent: model == current) { picker.onSelect(route?.id, model) }
                    }
                    if models.isEmpty { Text(L("No matching models", "没有匹配的模型")).font(AppFont.note).foregroundStyle(.secondary).padding(8) }
                }
            }
            // 边输入边筛时列表会变短，留住高度，面板不跟着一伸一缩。
            .frame(minHeight: hasFilter ? 132 : nil, alignment: .top)
        }
        .padding(.horizontal, 6).padding(.vertical, 9)
        .overlay(alignment: .top) { Divider().padding(.horizontal, 16) }
        .disabled(isBusy)
    }

    private var models: [String] {
        guard let query = query.nilIfBlank else { return picker.models }
        return picker.models.filter { $0.localizedCaseInsensitiveContains(query) }
    }
}

private struct MenuBarModelRow: View {
    let model: String
    let isCurrent: Bool
    let select: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: select) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(AppAccent.control(scheme)).opacity(isCurrent ? 1 : 0).frame(width: 14)
                Text(model).font(.system(size: 12, weight: isCurrent ? .semibold : .regular)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(height: 28)
            .background(Color.primary.opacity(hovered ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }.help(model)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
