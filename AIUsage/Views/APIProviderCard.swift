import SwiftUI
import AppKit
import QuotaBackend

// MARK: - Inheritance Banner
// 链接节点编辑器顶部横幅：提示该节点继承自某「API 提供商」主配置，并提供「重置为继承」
// （丢弃本地覆盖，按主配置当前值整体重写本节点）。

struct InheritanceBanner: View {
    let providerName: String
    let onReset: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "link")
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Linked to API provider \"\(providerName)\"", "继承自 API 提供商「\(providerName)」"))
                    .font(.caption.weight(.semibold))
                Text(L(
                    "Shared fields follow the provider. Editing one here keeps it local; use Reset to follow the provider again.",
                    "共享字段跟随主配置；在此修改即转为本地覆盖，点「重置为继承」可恢复跟随。"
                ))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(L("Reset to Inherit", "重置为继承")) { onReset() }
                .controlSize(.small)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.08)))
    }
}

// MARK: - API Provider Card
// 与代理节点行同一套版式。右侧一排客户端图标就是分发状态：灰色点一下即分发，点亮的可打开或取消。

struct APIProviderCard: View {
    enum SyncPhase: Equatable {
        case idle
        case syncing
        case success
        case failure
    }

    let provider: APIProvider
    let distributedTargets: Set<ProxyTarget>
    var syncPhase: SyncPhase = .idle
    var busyTarget: ProxyTarget?
    var handle: NodeDragHandle?

    var blockReason: (ProxyTarget) -> String? = { _ in nil }
    var onSetTarget: (ProxyTarget, Bool) -> Void = { _, _ in }
    var onEdit: () -> Void = {}
    var onSync: () -> Void = {}
    var onDuplicate: () -> Void = {}
    var onDelete: () -> Void = {}
    var onCopied: (String) -> Void = { _ in }
    var onOpenTarget: (ProxyTarget) -> Void = { _ in }

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    private var formatTint: Color {
        switch provider.format {
        case .openAIChatCompletions: ProxyTint.openAI
        case .anthropic: ProxyTint.anthropic
        case .openAIResponses: ProxyTint.codex
        }
    }

    private var formatName: String {
        switch provider.format {
        case .openAIChatCompletions: ProxyProtocolName.chat
        case .anthropic: ProxyProtocolName.anthropic
        case .openAIResponses: ProxyProtocolName.responses
        }
    }

    private var balanceTarget: APIKeyBalanceTarget? {
        APIKeyBalanceTarget(baseURL: provider.baseURL, apiKey: provider.apiKey)
    }

    var body: some View {
        HStack(spacing: 10) {
            handle
            UpstreamIcon(name: provider.displayName, baseURL: provider.baseURL)
            identity.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 4) {
                ForEach(ProxyTarget.allCases) { target in targetButton(target) }
            }
            .fixedSize()
            HStack(spacing: 0) {
                ProxyIconButton(systemImage: syncSymbol, help: syncHelp, tint: syncTint, isBusy: syncPhase == .syncing, action: onSync)
                    .disabled(distributedTargets.isEmpty || syncPhase == .syncing)
                ProxyIconButton(systemImage: "square.and.pencil", help: L("Edit", "编辑"), action: onEdit)
                ProxyRowMenu { menuItems }
            }
            .fixedSize()
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AppSurface.card(scheme))
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(hovered ? 0.02 : 0))
        }
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(AppStroke.card(scheme)).allowsHitTesting(false))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(perform: onEdit)
        .contextMenu { menuItems }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(provider.displayName)
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(provider.displayName).font(.system(size: 14, weight: .semibold))
                .lineLimit(1).truncationMode(.middle).help(provider.displayName)
            HStack(spacing: 6) {
                Text(formatName).fontWeight(.semibold).foregroundStyle(formatTint).fixedSize()
                Text(proxyHostLabel(provider.baseURL).nilIfBlank ?? L("Address not set", "未设置地址"))
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(provider.baseURL)
                if let model = provider.effectiveDefaultModel.nilIfBlank {
                    Text("·").foregroundStyle(.secondary)
                    Text(model).lineLimit(1).truncationMode(.middle)
                    if provider.models.count > 1 {
                        Text("+\(provider.models.count - 1)").foregroundStyle(.secondary).fixedSize()
                            .help(provider.models.map(\.name).joined(separator: "\n"))
                    }
                }
            }
            .font(.caption)
            .padding(.top, 4)
            NodeBalanceLine(target: balanceTarget, topPadding: 4)
        }
    }

    // MARK: - Distribution

    @ViewBuilder
    private func targetButton(_ target: ProxyTarget) -> some View {
        if busyTarget == target {
            ProgressView().controlSize(.small).frame(width: 30, height: 30)
        } else if distributedTargets.contains(target) {
            Menu {
                Button(L("Open \(target.displayName)", "打开 \(target.displayName)"), systemImage: "arrow.up.right") { onOpenTarget(target) }
                Divider()
                Button(L("Stop distributing…", "取消分发…"), systemImage: "minus.circle", role: .destructive) { onSetTarget(target, false) }
            } label: { targetIcon(target, isOn: true, isBlocked: false) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help(L("\(target.displayName): distributed", "\(target.displayName)：已分发"))
            .accessibilityLabel(target.displayName).accessibilityValue(L("Distributed", "已分发"))
        } else {
            let reason = blockReason(target)
            Button { onSetTarget(target, true) } label: { targetIcon(target, isOn: false, isBlocked: reason != nil) }
                .buttonStyle(.plain)
                .disabled(reason != nil || busyTarget != nil)
                .help(reason ?? L("Distribute to \(target.displayName)", "分发到 \(target.displayName)"))
                .accessibilityLabel(L("Distribute to \(target.displayName)", "分发到 \(target.displayName)"))
        }
    }

    private func targetIcon(_ target: ProxyTarget, isOn: Bool, isBlocked: Bool) -> some View {
        ProviderIconView(target.gatewayProviderID, size: 17)
            .saturation(isOn ? 1 : 0)
            .opacity(isOn ? 1 : (isBlocked ? 0.16 : 0.42))
            .frame(width: 30, height: 30)
            .background(isOn ? Color.accentColor.opacity(scheme == .dark ? 0.20 : 0.12) : .clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isOn ? Color.accentColor.opacity(0.45) : Color.primary.opacity(isBlocked ? 0.04 : 0.10),
                                  style: StrokeStyle(lineWidth: 1, dash: isOn || isBlocked ? [] : [3, 2]))
            }
            .contentShape(Rectangle())
    }

    // MARK: - Sync

    private var syncSymbol: String {
        switch syncPhase {
        case .idle, .syncing: "arrow.triangle.2.circlepath"
        case .success: "checkmark"
        case .failure: "exclamationmark.triangle"
        }
    }

    private var syncTint: Color {
        switch syncPhase {
        case .idle, .syncing: .secondary
        case .success: .green
        case .failure: .red
        }
    }

    private var syncHelp: String {
        switch syncPhase {
        case .idle: L("Re-apply to all linked nodes", "重新应用到所有链接节点")
        case .syncing: L("Syncing…", "同步中…")
        case .success: L("Synced", "已同步")
        case .failure: L("Sync failed", "同步失败")
        }
    }

    // MARK: - Menu

    @ViewBuilder
    private var menuItems: some View {
        Button(L("Edit…", "编辑…"), systemImage: "square.and.pencil", action: onEdit)
        Button(L("Sync now", "立即同步"), systemImage: "arrow.triangle.2.circlepath", action: onSync)
            .disabled(distributedTargets.isEmpty || syncPhase == .syncing)
        Button(L("Update models & prices", "更新模型与价格"), systemImage: "arrow.down.circle") {
            ModelAutoSyncCoordinator.shared.syncNow(.provider(provider.id))
        }
        .disabled(provider.baseURL.nilIfBlank == nil)
        NodeBalanceMenu(target: balanceTarget)
        Button(L("Duplicate", "创建副本"), systemImage: "plus.square.on.square", action: onDuplicate)
        Divider()
        copyButton(L("Copy Base URL", "复制 Base URL"), "link", provider.baseURL, L("Base URL copied", "已复制 Base URL"))
        copyButton(L("Copy API Key", "复制 API Key"), "key", provider.apiKey, L("API Key copied", "已复制 API Key"))
        copyButton(L("Copy default model", "复制默认模型"), "cube", provider.effectiveDefaultModel, L("Default model copied", "已复制默认模型"))
        Divider()
        Button(L("Delete…", "删除…"), systemImage: "trash", role: .destructive, action: onDelete)
    }

    private func copyButton(_ title: String, _ icon: String, _ value: String, _ message: String) -> some View {
        Button(title, systemImage: icon) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            onCopied(message)
        }
        .disabled(value.nilIfBlank == nil)
    }
}
