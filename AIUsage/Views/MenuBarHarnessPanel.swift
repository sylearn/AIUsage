import AgentTools
import QuotaBackend
import SwiftUI

enum HarnessHome {
    static var path: String { HarnessProfile.defaultHome.path }
}

/// Harness 新会话现在用谁。菜单栏只看 Web 配置档：桌面版和网页版默认都用它。
struct HarnessRoute: Equatable {
    var name: String?
    var model: String?

    static func current() -> Self {
        guard let profile = try? HarnessProfile(name: "web"), let model = profile.defaultModel else { return .init() }
        if profile.usesAccount { return .init(name: L("Account", "账号"), model: model) }
        return .init(name: profile.nodes.first { $0.id == profile.defaultProvider }?.name ?? model, model: model)
    }
}

struct MenuBarHarnessPanel: View {
    let close: () -> Void
    @ObservedObject private var balances = NodeBalanceStore.shared
    @State private var profile: HarnessProfile?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MenuBarPanelTitle(icon: "dsh", title: "DeepSeek Harness", note: L("Applies to new sessions", "新会话生效"))
            if let problem {
                Text(problem).font(AppFont.note).foregroundStyle(AppSignal.short).padding(.horizontal, 16).padding(.bottom, 8)
            }
            if let profile {
                FittingScrollView(maxHeight: 300) {
                    VStack(spacing: 1) {
                        if profile.isSignedIn() || profile.usesAccount {
                            row("account", L("DeepSeek account", "DeepSeek 账号"), subtitle: accountLine(profile), isActive: profile.usesAccount) {
                                try profile.selectAccount(model: HarnessAccount.models[0])
                            }
                        }
                        ForEach(profile.nodes) { node in
                            row(node.id, node.name, subtitle: node.models.first, isActive: profile.defaultProvider == node.id) {
                                guard let model = node.models.first else { return }
                                try profile.save(node, key: nil, select: model)
                            }
                        }
                        row("preset", L("Harness preset", "Harness 预设"), subtitle: L("Not managed by AIUsage", "不由 AIUsage 接管"),
                            isActive: profile.defaultModel == nil) { try profile.clearSelection() }
                    }
                    .padding(.horizontal, 6).padding(.bottom, 8)
                }
                if let current = profile.defaultModel, models(profile).count > 1 {
                    MenuBarModelSection(picker: .init(nodeName: "", models: models(profile), current: current) { _, model in
                        change { try select(model, in: profile) }
                    }, isBusy: false)
                }
            }
        }
        .onAppear(perform: load)
    }

    private func row(_ id: String, _ name: String, subtitle: String?, isActive: Bool, action: @escaping () throws -> Void) -> some View {
        MenuBarPanelRow(row: .init(id: id, name: name, subtitle: subtitle, isActive: isActive) { change(action) })
    }

    private func models(_ profile: HarnessProfile) -> [String] {
        if profile.usesAccount { return HarnessAccount.models + [profile.defaultModel].compactMap { $0 }.filter { !HarnessAccount.models.contains($0) } }
        return profile.nodes.first { $0.id == profile.defaultProvider }?.models ?? []
    }

    private func select(_ model: String, in profile: HarnessProfile) throws {
        if profile.usesAccount { try profile.selectAccount(model: model); return }
        guard let node = profile.nodes.first(where: { $0.id == profile.defaultProvider }) else { return }
        try profile.save(node, key: nil, select: model)
    }

    private func accountLine(_ profile: HarnessProfile) -> String {
        guard profile.isSignedIn() else { return L("Not signed in", "还没有登录") }
        let amounts = profile.accountBalance().flatMap { balances.results[$0.cacheKey]?.amounts } ?? []
        return amounts.isEmpty ? L("Billed to your balance", "从账户余额扣费") : amounts.map(NodeBalancePresentation.text).joined(separator: " · ")
    }

    private func change(_ action: () throws -> Void) {
        do { try action(); load(); HarnessLinkStore.shared.refresh() } catch { problem = L("Couldn't change Harness: open its page for details.", "没有改成功，请到 Harness 页查看原因。") }
    }

    private func load() {
        do {
            let loaded = try HarnessProfile(name: "web")
            profile = loaded
            problem = nil
            if let target = loaded.accountBalance() { Task { await balances.refresh(target) } }
        } catch {
            problem = L("Harness settings can't be read.", "读不出 Harness 的设置。")
        }
    }
}
