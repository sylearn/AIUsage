import SwiftUI

// MARK: - OpenCode Global Config Section
// 节点列表上方的「通用配置」卡片（与 Claude 页 GlobalConfigSection 同款视觉）：
// 开关 + 编辑按钮，编辑打开语法高亮 JSON 编辑器。
// 片段在激活节点时深合并进当前 OpenCode 全局配置文件（用户原文 ← 通用配置 ← 受管块），
// 节点可用合并策略（跟随全局/始终合并/从不合并）覆盖全局开关。

struct OpenCodeGlobalConfigSection: View {
    @ObservedObject var store: OpenCodeNodeStore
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
            OpenCodeGlobalConfigEditorView(store: store)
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

// MARK: - Editor Sheet

private struct OpenCodeGlobalConfigEditorView: View {
    @ObservedObject var store: OpenCodeNodeStore
    @Environment(\.dismiss) private var dismiss
    @State private var jsonText = ""
    @State private var jsonError: String?
    @State private var hasUnsavedChanges = false
    @State private var isLoading = false

    private var targetFileName: String { store.configFileName }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            JSONRawEditorView(jsonText: $jsonText, error: $jsonError, title: L("Common fragment", "通用配置片段"))
                .onChange(of: jsonText) { _, _ in
                    guard !isLoading else { return }
                    hasUnsavedChanges = true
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

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "gearshape.2.fill")
                .font(.system(size: 14))
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(L("Common Config", "通用配置"))
                    .font(.system(size: 13, weight: .semibold))
                Text(L(
                    "Saved changes apply immediately to active \(targetFileName) (your config ← common ← managed node block).",
                    "保存或切换合并开关后立即更新已激活的 \(targetFileName)（用户配置 ← 通用配置 ← 受管节点块）。"
                ))
                .font(.caption2)
                .foregroundStyle(.secondary)
                if !store.lowerPriorityConfigFileNames.isEmpty {
                    let lower = store.lowerPriorityConfigFileNames.joined(separator: ", ")
                    Text(L(
                        "Also merged before \(targetFileName): \(lower). Later keys override earlier keys.",
                        "\(targetFileName) 之前还会合并：\(lower)。同名字段以后加载的配置为准。"
                    ))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                if let custom = store.customConfigPath {
                    Text(L(
                        "OPENCODE_CONFIG adds \(custom) after the global layers for launches that set it.",
                        "设置 OPENCODE_CONFIG 的启动会在全局配置层之后再合并 \(custom)。"
                    ))
                    .font(.caption2)
                    .foregroundStyle(.orange)
                }
                if let directory = store.customConfigDirectory {
                    Text(L(
                        "OPENCODE_CONFIG_DIR adds config from \(directory) later; AIUsage manages the global layer above.",
                        "OPENCODE_CONFIG_DIR 会在后续追加 \(directory) 中的配置；AIUsage 管理的是上面的全局配置层。"
                    ))
                    .font(.caption2)
                    .foregroundStyle(.orange)
                }
                if store.hasInlineConfigContent {
                    Text(L(
                        store.inlineConfigContentIsInvalid
                            ? "OPENCODE_CONFIG_CONTENT is present but invalid."
                            : "OPENCODE_CONFIG_CONTENT adds an inline configuration layer last.",
                        store.inlineConfigContentIsInvalid
                            ? "OPENCODE_CONFIG_CONTENT 已设置，但内容无法解析。"
                            : "OPENCODE_CONFIG_CONTENT 会在最后追加一层内联配置。"
                    ))
                    .font(.caption2)
                    .foregroundStyle(store.inlineConfigContentIsInvalid ? Color.red : Color.orange)
                }
            }
            Spacer()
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

    private var footerBar: some View {
        HStack {
            Button(L("Close", "关闭")) { dismiss() }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 6)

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

    private func loadFromStore() {
        isLoading = true
        let settings = store.globalConfig.settings
        if settings.isEmpty {
            jsonText = "{\n  \n}"
        } else {
            jsonText = OpenCodeConfigManager.jsonString(settings)
        }
        hasUnsavedChanges = false
        DispatchQueue.main.async { isLoading = false }
    }

    private func saveToStore() {
        guard let data = jsonText.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else {
            jsonError = L("Root must be a JSON object", "根节点必须是 JSON 对象")
            return
        }
        store.globalConfig.settings = dict
        guard store.saveGlobalConfig() else { return }
        jsonError = nil
        hasUnsavedChanges = false
        dismiss()
    }
}
