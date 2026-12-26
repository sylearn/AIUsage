import SwiftUI
import os.log

// MARK: - Global Config Section
// Compact card with toggle and edit button. Clicking edit opens a sheet
// with a full JSON editor for the shared settings.json fragment.

private let globalConfigLog = Logger(subsystem: "com.aiusage.desktop", category: "GlobalConfig")

struct GlobalConfigSection: View {
    @EnvironmentObject var viewModel: ProxyViewModel
    @ObservedObject private var store = NodeProfileStore.shared
    @State private var showingEditor = false

    private var keyCount: Int { store.globalConfig.settings.count }

    var body: some View {
        ProxyCommonConfigRow(
            summary: keyCount > 0
                ? L("\(keyCount) shared settings merged into every node", "\(keyCount) 项共享设置，接入时合并到每个节点")
                : L("Settings shared by every node", "所有节点共享的客户端设置"),
            isOn: Binding(
                get: { store.globalConfig.enabled },
                set: { newValue in
                    store.globalConfig.enabled = newValue
                    store.saveGlobalConfig()
                }
            ),
            edit: { showingEditor = true }
        )
        .sheet(isPresented: $showingEditor) {
            GlobalConfigEditorView(store: store)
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
}

// MARK: - Global Config Editor View (Sheet)

private struct GlobalConfigEditorView: View {
    @ObservedObject var store: NodeProfileStore
    @Environment(\.dismiss) private var dismiss
    @State private var jsonText = ""
    @State private var jsonError: String?
    @State private var hasUnsavedChanges = false
    @State private var showSaveSuccess = false
    @State private var isLoading = false

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            JSONRawEditorView(jsonText: $jsonText, error: $jsonError)
                .onChange(of: jsonText) { _ in
                    guard !isLoading else { return }
                    hasUnsavedChanges = true
                    showSaveSuccess = false
                }
            if let error = store.commonConfigError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
            }
            Divider()
            footerBar
        }
        .frame(minWidth: 600, idealWidth: 700, minHeight: 500, idealHeight: 600)
        .onAppear { loadFromStore() }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "gearshape.2.fill")
                .font(.system(size: 14))
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(L("Common Config", "通用配置"))
                    .font(.system(size: 13, weight: .semibold))
                Text(L(
                    "Saved changes apply immediately to the active configuration. Node values override.",
                    "保存或切换合并开关后立即更新已激活的配置；节点配置优先。"
                ))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()

            if showSaveSuccess {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(L("Saved", "已保存"))
                        .foregroundStyle(.green)
                }
                .font(.caption.weight(.medium))
                .transition(.opacity)
            }

            if hasUnsavedChanges {
                Text(L("Unsaved", "未保存"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.orange.opacity(0.12)))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Text(L("Close", "关闭"))
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                saveToStore()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                    Text(L("Save", "保存"))
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.accentColor))
            }
            .buttonStyle(.plain)
            .disabled(!hasUnsavedChanges || jsonError != nil)
            .opacity(hasUnsavedChanges && jsonError == nil ? 1 : 0.5)
            .keyboardShortcut("s", modifiers: .command)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Persistence

    private func loadFromStore() {
        isLoading = true
        let settings = store.globalConfig.settings
        if settings.isEmpty {
            jsonText = "{\n  \n}"
        } else if let data = try? JSONSerialization.data(
            withJSONObject: settings,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ), let str = String(data: data, encoding: .utf8) {
            jsonText = str
        }
        hasUnsavedChanges = false
        DispatchQueue.main.async { isLoading = false }
    }

    private func saveToStore() {
        guard let data = jsonText.data(using: .utf8) else {
            jsonError = L("Invalid text encoding", "文本编码无效")
            return
        }
        do {
            let obj = try JSONSerialization.jsonObject(with: data)
            guard let dict = obj as? [String: Any] else {
                jsonError = L("Root must be a JSON object", "根节点必须是 JSON 对象")
                return
            }
            store.globalConfig.settings = dict
            guard store.saveGlobalConfig() else { return }
            jsonError = nil
            hasUnsavedChanges = false
            withAnimation(.easeInOut(duration: 0.25)) { showSaveSuccess = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                withAnimation(.easeOut(duration: 0.3)) { showSaveSuccess = false }
            }
            globalConfigLog.info("Global config saved")
        } catch {
            jsonError = error.localizedDescription
        }
    }
}
