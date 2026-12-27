import SwiftUI
import UniformTypeIdentifiers

// MARK: - 导入登录文件
// 选文件 → 本机识别并列出会怎么处理 → 确认后才写入 CPA。识别规则在 CLIProxyAuthImportPlanner。

struct GatewayImportSheet: View {
    @ObservedObject var manager: CLIProxyGatewayManager
    @ObservedObject var runtime: CLIProxyRuntimeController
    @State private var picksFiles = false
    @State private var isDropTarget = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    private var session: CLIProxyAuthImportSession? { manager.authImportSession }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L("Import sign-in files", "导入登录文件")).font(AppFont.heading)
                Text(L("Files exported from another CPA, or Codex's auth.json. Nothing is written until you confirm.", "从另一套 CPA 导出的文件，或 Codex 的 auth.json。确认之前不会写入任何内容。"))
                    .font(AppFont.note).foregroundStyle(.secondary)
            }
            if let error = manager.lastError { GatewayNotice(tint: AppSignal.short, icon: "exclamationmark.triangle.fill", text: error) {} }
            if let session { list(session) } else { drop }
            footer
        }
        .padding(22).frame(width: 560, height: 480)
        .background(AppSurface.page(scheme))
        .onDisappear { manager.clearAuthImportSession() }
        .fileImporter(isPresented: $picksFiles, allowedContentTypes: [.json], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { read(urls) }
        }
    }

    private func read(_ urls: [URL]) {
        manager.clearAuthImportSession()
        Task { await manager.prepareAuthImport(from: urls) }
    }

    private var drop: some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous)
        return VStack(spacing: 12) {
            Image(systemName: "doc.badge.plus").font(.system(size: 26, weight: .light)).foregroundStyle(.tertiary)
            Text(L("Drop JSON files here", "把 JSON 文件拖到这里")).font(AppFont.bodyStrong)
            Button(L("Choose Files…", "选择文件…")) { picksFiles = true }.buttonStyle(AppButtonStyle()).disabled(!runtime.state.isRunning || manager.isImportingAuthFiles)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isDropTarget ? AppSurface.selection(scheme) : .clear, in: shape)
        .overlay(shape.strokeBorder(AppStroke.card(scheme), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter { $0.pathExtension.lowercased() == "json" }
            if !files.isEmpty { read(files) }
            return !files.isEmpty
        } isTargeted: { isDropTarget = $0 }
    }

    private func list(_ session: CLIProxyAuthImportSession) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(session.items) { item in
                    let line = item.outcome.map(Self.line) ?? Self.line(item.action)
                    SettingsRow(item.fileName, note: [item.inspection.map(Self.summary), line.text].compactMap { $0 }.joined(separator: "\n"),
                                noteTint: nil, icon: AnyView(ProviderIconView(gatewayIcon(item.inspection?.providerType ?? "cliproxyapi"), size: 18))) {
                        if item.outcome == nil, session.phase == .preview, case .confirmReplace = item.action {
                            AppSegmented(segments: [.init(value: CLIProxyAuthImportConflictChoice.keepExisting, title: L("Keep", "保留现有")), .init(value: .replaceExisting, title: L("Replace", "替换"))],
                                         selection: Binding(get: { item.conflictChoice }, set: { manager.setImportConflictChoice(itemID: item.id, choice: $0) }))
                        } else {
                            Image(systemName: line.icon).foregroundStyle(line.tint)
                        }
                    }
                }
            }
            .padding(.bottom, -1).clipShape(RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous)).appPanel()
        }
        .frame(maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: AppSpace.s) {
            if manager.isImportingAuthFiles { ProgressView().controlSize(.small) }
            Spacer()
            switch session?.phase {
            case nil:
                Button(L("Cancel", "取消")) { dismiss() }.buttonStyle(AppButtonStyle()).keyboardShortcut(.cancelAction)
            case .preview:
                let count = session?.actionableCount ?? 0
                Button(L("Cancel", "取消")) { dismiss() }.buttonStyle(AppButtonStyle()).keyboardShortcut(.cancelAction)
                Button(L("Import \(count)", "导入 \(count) 个")) { Task { await manager.executeAuthImport() } }
                    .buttonStyle(AppButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction).disabled(count == 0 || manager.isImportingAuthFiles)
            case .executing:
                Text(L("Importing…", "正在导入…")).font(AppFont.body).foregroundStyle(.secondary)
            case .completed:
                if let failed = session?.failedCount, failed > 0 {
                    Button(L("Retry \(failed)", "重试 \(failed) 个")) { Task { await manager.retryFailedAuthImports() } }.buttonStyle(AppButtonStyle()).disabled(manager.isImportingAuthFiles)
                }
                Button(L("Done", "完成")) { dismiss() }.buttonStyle(AppButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction)
            }
        }
        .frame(height: 30)
    }

    // MARK: Text

    private typealias Line = (text: String, icon: String, tint: Color)

    private static func summary(_ inspection: CLIProxyAuthImportInspection) -> String {
        [gatewayProviderDisplayName(inspection.providerType), inspection.maskedIdentity, inspection.projectSummary].compactMap { $0 }.joined(separator: " · ")
    }

    private static func line(_ action: CLIProxyAuthImportAction) -> Line {
        switch action {
        case .upload(let name, let renamedFrom):
            (renamedFrom == nil ? L("Ready to import", "可以导入") : L("Imported as \(name), because the name is taken", "名称已被占用，会存为 \(name)"), "checkmark.circle", AppSignal.good)
        case .skipDuplicate: (L("Already in CPA, skipped", "CPA 里已有相同内容，会跳过"), "minus.circle", .secondary)
        case .confirmReplace: (L("CPA has this account with a different sign-in", "CPA 里已有这个账号，但登录不同"), "questionmark.circle", AppSignal.fast)
        case .blockedManagedCopy: (L("This copy comes from Subscriptions. Update it there instead", "这份登录来自订阅账号，请在账号菜单里更新"), "lock", AppSignal.fast)
        case .requiresPlugin(let hint): (L("Install the \(hint) plugin first", "请先安装 \(hint) 插件"), "puzzlepiece.extension", AppSignal.fast)
        case .blocked(let reason): (reason, "xmark.circle", AppSignal.short)
        }
    }

    private static func line(_ outcome: CLIProxyAuthImportItemOutcome) -> Line {
        switch outcome {
        case .imported, .replacedExisting: (L("Imported", "已导入"), "checkmark.circle.fill", AppSignal.good)
        case .renamedImported(let name): (L("Imported as \(name)", "已导入为 \(name)"), "checkmark.circle.fill", AppSignal.good)
        case .skippedDuplicate: (L("Already in CPA", "CPA 里已有相同内容"), "minus.circle", .secondary)
        case .keptExisting: (L("Kept the existing sign-in", "保留了现有登录"), "minus.circle", .secondary)
        case .blocked(let reason): (reason, "xmark.circle.fill", AppSignal.short)
        case .requiresPlugin(let hint): (L("Install the \(hint) plugin first", "请先安装 \(hint) 插件"), "puzzlepiece.extension", AppSignal.fast)
        case .uploadFailed(let message): (message, "xmark.circle.fill", AppSignal.short)
        case .verificationPending: (L("Imported. It couldn't be read back yet, so don't import it again", "已导入，但暂时读不到结果，不用重复导入"), "clock", AppSignal.fast)
        }
    }
}
