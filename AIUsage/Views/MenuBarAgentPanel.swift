import AgentTools
import SwiftUI

/// 菜单栏里 Pi、OpenClaw、Hermes 的面板：换新会话用的节点和模型。
struct MenuBarAgentPanel: View {
    let client: AgentClient
    @State private var profile: AgentProfile?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MenuBarPanelTitle(icon: client.icon, title: client.displayName, note: L("Applies to new sessions", "新会话生效"))
            if let problem {
                Text(problem).font(AppFont.note).foregroundStyle(AppSignal.short).padding(.horizontal, 16).padding(.bottom, 8)
            }
            if let profile {
                FittingScrollView(maxHeight: 300) {
                    VStack(spacing: 1) {
                        // 用的是客户端自带的提供商时，把它列在最前，说明现在用谁。
                        if !profile.nodes.contains(where: { $0.id == profile.defaultProvider }) {
                            row("own", profile.defaultProvider ?? L("Chosen by \(client.displayName)", "由 \(client.displayName) 选择"), subtitle: profile.defaultModel, isActive: true) {}
                        }
                        ForEach(profile.nodes) { node in
                            row(node.id, node.name, subtitle: profile.defaultProvider == node.id ? profile.defaultModel : node.models.first?.id,
                                isActive: profile.defaultProvider == node.id) {
                                guard profile.defaultProvider != node.id, let model = node.models.first?.id else { return }
                                try profile.select(node, model: model)
                            }
                        }
                        if let current = profile.nodes.first(where: { $0.id == profile.defaultProvider }), current.isManaged {
                            row("previous", L("Previous model", "之前的模型"), subtitle: L("Not managed by AIUsage", "不由 AIUsage 接管"), isActive: false) { try profile.clearSelection() }
                        }
                    }
                    .padding(.horizontal, 6).padding(.bottom, 8)
                }
                if let node = profile.nodes.first(where: { $0.id == profile.defaultProvider }), let current = profile.defaultModel, node.models.count > 1 {
                    MenuBarModelSection(picker: .init(nodeName: "", models: node.models.map(\.id), current: current) { _, model in
                        change { try profile.select(node, model: model) }
                    }, isBusy: false)
                }
            }
        }
        .onAppear(perform: load)
    }

    private func row(_ id: String, _ name: String, subtitle: String?, isActive: Bool, action: @escaping () throws -> Void) -> some View {
        MenuBarPanelRow(row: .init(id: id, name: name, subtitle: subtitle, isActive: isActive) { change(action) })
    }

    private func change(_ action: () throws -> Void) {
        do { try action(); load() } catch { problem = agentMessage(error, client) }
    }

    private func load() {
        do { profile = try AgentProfile(client); problem = nil } catch { problem = agentMessage(error, client) }
    }
}
