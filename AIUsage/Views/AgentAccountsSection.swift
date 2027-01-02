import AgentTools
import QuotaBackend
import SwiftUI

// MARK: - 在客户端里登录的账号
// Pi、OpenClaw、Hermes 能自己登录 ChatGPT、Claude 等订阅账号。这里列出已经登录的，和节点之间一键切换。
// 只存了 API Key 的不在这里，它们是节点。登录和退出仍在客户端里做；同一提供商有几份登录时，换先后顺序也交给客户端自己的命令。

struct AgentAccountsSection: View {
    let track: GlobalProxyTrack
    let tint: Color
    let accounts: [AgentAccount]
    /// 客户端配置里写着的默认来源和模型。
    let provider: String?
    let model: String?
    let signIn: () -> Void
    /// 关掉现在用的来源后，有没有之前的选择可以恢复。
    let canClear: Bool
    let select: (_ provider: String, _ model: String) throws -> Void
    let clear: () throws -> Void
    let didChange: (String) -> Void
    let didFail: (String) -> Void

    @State private var busyID: String?
    @ObservedObject private var manager: GlobalProxyManager
    @ObservedObject private var lists = ClientModelLists.shared
    @ObservedObject private var usage = AgentProxyUsageStore.shared
    @State private var expandedID: String?

    init(track: GlobalProxyTrack, tint: Color, accounts: [AgentAccount], provider: String?, model: String?, signIn: @escaping () -> Void, canClear: Bool,
         select: @escaping (String, String) throws -> Void, clear: @escaping () throws -> Void, didChange: @escaping (String) -> Void, didFail: @escaping (String) -> Void) {
        self.track = track; self.tint = tint; self.accounts = accounts; self.provider = provider; self.model = model; self.signIn = signIn; self.canClear = canClear
        self.select = select; self.clear = clear; self.didChange = didChange; self.didFail = didFail
        _manager = ObservedObject(wrappedValue: .agent(track))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProxySectionHeader(title: L("Accounts", "账号"), count: accounts.count) {
                if manager.isEnabled {
                    Text(L("Turn off the global proxy to use an account", "停用全局代理后可切换到账号")).font(.caption).foregroundStyle(.secondary)
                }
                Button(L("Sign In…", "登录…"), action: signIn).controlSize(.small)
                    .help(L("\(track.agentTitle) signs in and keeps the account", "登录由 \(track.agentTitle) 完成并保存"))
            }
            ForEach(accounts, content: row)
        }
    }

    private func row(_ account: AgentAccount) -> some View {
        let isOn = !manager.isEnabled && provider == account.provider && account.isPreferred
        let current = provider == account.provider ? model : nil, known = lists.models(track, account.provider)
        let models = known + [current].compactMap { $0 }.filter { !known.contains($0) }
        let chosen = current ?? manager.config.routedModelOverride(for: account.provider).flatMap { models.contains($0) ? $0 : nil } ?? models.first
        let title = AgentProviderName.title(account.provider), used = usage.usage(ofAccount: account.provider, in: track)
        return ProxyNodeRow(
            content: .init(
                name: title, upstream: "", endpoint: account.label ?? L("Signed in", "已登录"),
                protocolName: account.isBroken ? L("Sign in again", "需要重新登录") : L("Account", "账号"), protocolTint: account.isBroken ? .orange : .green, metrics: used.metrics, models: models, currentModel: chosen, tint: tint,
                isOn: isOn, isBusy: busyID == account.id, isToggleDisabled: manager.isEnabled || account.isBroken && !isOn || chosen == nil && !isOn || isOn && !canClear,
                toggleHelp: chosen == nil ? (lists.isLoading(track) ? L("Reading the model list…", "正在读取模型列表…") : L("Choose a model once in \(track.agentTitle) first", "请先在 \(track.agentTitle) 里选一次模型"))
                    : isOn && !canClear ? L("In use. Choose another node to switch.", "正在使用。打开别的节点就会换过去。") : isOn ? L("Go back to the previous model", "恢复成之前的模型") : L("Use for new sessions", "用于新会话"),
                isExpanded: expandedID == account.id),
            onToggle: { isOn ? restore() : chosen.map { use(account, $0) } },
            onSelectModel: { next in
                if isOn { use(account, next) } else {
                    manager.rememberModel(next, for: account.provider)
                    didChange(L("\(title) will use \(next)", "\(title) 打开后使用 \(next)"))
                }
            },
            onExpand: { withAnimation(.easeInOut(duration: 0.2)) { expandedID = expandedID == account.id ? nil : account.id } },
            menu: {
                Button(L("Reload models", "重新读取模型"), systemImage: "arrow.clockwise") { Task { await AgentNodeCatalog.shared.loadModels(track, only: account.provider) } }
                Button(L("Manage in \(track.agentTitle)", "在 \(track.agentTitle) 里管理"), systemImage: "terminal", action: signIn)
            },
            detail: { AgentUsageLedgerView(track: track, usage: used) })
    }

    private func restore() {
        do {
            try clear()
            didChange(L("Restored the previous model", "已恢复成之前的模型"))
        } catch { didFail(track.agentClient.map { agentMessage(error, $0) } ?? harnessMessage(error)) }
    }

    private func use(_ account: AgentAccount, _ model: String) {
        guard busyID == nil else { return }
        busyID = account.id
        Task {
            defer { busyID = nil }
            do {
                try await AgentRouter.prefer(account, among: AgentNodeCatalog.shared.state(track).accounts, in: track)
                try select(account.provider, model)
                manager.rememberModel(model, for: account.provider)
                didChange(L("Now using \(model)", "已换到 \(model)"))
            } catch let error as ClientCommand.Failure { didFail(error.message) } catch {
                didFail(track.agentClient.map { agentMessage(error, $0) } ?? harnessMessage(error))
            }
        }
    }
}
