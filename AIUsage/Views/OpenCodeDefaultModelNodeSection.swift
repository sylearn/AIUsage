import SwiftUI

// MARK: - OpenCode Default Model Node Section
// 多节点同时接入时，决定 OpenCode 顶层 model 跟随哪个节点；未指定时取第一个接入的节点。

struct OpenCodeDefaultModelNodeSection: View {
    @ObservedObject var store: OpenCodeNodeStore

    var body: some View {
        Picker(L("Default model from", "默认模型来自"), selection: Binding<String?>(
            get: { store.openCodeDefaultNodeId },
            set: { store.setOpenCodeDefaultNodeId($0) }
        )) {
            Text(L("First connected node", "第一个接入的节点")).tag(nil as String?)
            ForEach(store.activeNodes, id: \.id) { node in
                Text(node.displayName).tag(node.id as String?)
            }
        }
        .controlSize(.small)
        .fixedSize()
    }
}
