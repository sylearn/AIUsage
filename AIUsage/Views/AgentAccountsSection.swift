import AgentTools
import Combine
import QuotaBackend
import SwiftUI

// MARK: - 在客户端里登录的账号
// Pi、OpenClaw、Hermes 能自己登录 ChatGPT、Claude 等账号。这里列出已经登录的，和 API 节点之间一键切换。
// 登录和退出仍在客户端里做；同一提供商有几份登录时，换先后顺序也交给客户端自己的命令。

struct AgentAccountsSection: View {
    let track: GlobalProxyTrack
    let tint: Color
    let accounts: [AgentAccount]
    /// 客户端配置里写着的默认来源和模型。
    let provider: String?
    let model: String?
    let showsHeader: Bool
    let signIn: () -> Void
    let select: (_ provider: String, _ model: String) throws -> Void
    let clear: () throws -> Void
    let didChange: (String) -> Void
    let didFail: (String) -> Void

    @State private var busyID: String?
    @ObservedObject private var manager: GlobalProxyManager
    @ObservedObject private var lists = ClientModelLists.shared
    @Environment(\.colorScheme) private var scheme

    init(track: GlobalProxyTrack, tint: Color, accounts: [AgentAccount], provider: String?, model: String?, showsHeader: Bool = true, signIn: @escaping () -> Void,
         select: @escaping (String, String) throws -> Void, clear: @escaping () throws -> Void, didChange: @escaping (String) -> Void, didFail: @escaping (String) -> Void) {
        self.track = track; self.tint = tint; self.accounts = accounts; self.provider = provider; self.model = model; self.showsHeader = showsHeader; self.signIn = signIn
        self.select = select; self.clear = clear; self.didChange = didChange; self.didFail = didFail
        _manager = ObservedObject(wrappedValue: .agent(track))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsHeader { ProxySectionHeader(title: L("Accounts", "账号"), count: accounts.isEmpty ? nil : accounts.count) {
                if manager.isEnabled, !accounts.isEmpty {
                    Text(L("Turn off the global proxy to use an account", "停用全局代理后可切换到账号")).font(.caption).foregroundStyle(.secondary)
                }
                Button(L("Sign In…", "登录…"), action: signIn).controlSize(.small)
                    .help(L("\(track.agentTitle) signs in and keeps the account", "登录由 \(track.agentTitle) 完成并保存"))
            } }
            if accounts.isEmpty { empty } else { ForEach(accounts, content: row) }
        }
        .task(id: "\(track.rawValue) \(Set(accounts.map(\.provider)).sorted())") { await lists.load(track, providers: Set(accounts.map(\.provider))) }
    }

    private var empty: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.badge.plus").font(.system(size: 17)).foregroundStyle(.secondary).frame(width: 34)
            Text(L("Sign in to ChatGPT, Claude and others inside \(track.agentTitle), then switch between them and your API nodes here.",
                   "在 \(track.agentTitle) 里登录 ChatGPT、Claude 等账号后，可以在这里和 API 节点之间切换。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(AppSurface.card(scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(AppStroke.card(scheme)))
    }

    private func row(_ account: AgentAccount) -> some View {
        let isOn = !manager.isEnabled && provider == account.provider && account.isPreferred
        let current = provider == account.provider ? model : nil, known = lists.models(track, account.provider)
        let models = known + [current].compactMap { $0 }.filter { !known.contains($0) }
        let chosen = current ?? manager.config.routedModelOverride(for: account.provider).flatMap { models.contains($0) ? $0 : nil } ?? models.first
        let isLogin = account.kind == .login, title = AgentProviderName.title(account.provider)
        return ProxyNodeRow(
            content: .init(
                name: title, upstream: "", endpoint: account.label ?? (isLogin ? L("Signed in", "已登录") : L("Saved in \(track.agentTitle)", "保存在 \(track.agentTitle) 里")),
                protocolName: account.isBroken ? L("Sign in again", "需要重新登录") : isLogin ? L("Account", "账号") : "API Key",
                protocolTint: account.isBroken ? .orange : isLogin ? .green : .secondary, models: models, currentModel: chosen, tint: tint,
                isOn: isOn, isBusy: busyID == account.id, isToggleDisabled: manager.isEnabled || account.isBroken || chosen == nil && !isOn,
                toggleHelp: chosen == nil ? (lists.isLoading(track) ? L("Reading the model list…", "正在读取模型列表…") : L("Choose a model once in \(track.agentTitle) first", "请先在 \(track.agentTitle) 里选一次模型"))
                    : isOn ? L("Go back to the previous model", "恢复成之前的模型") : L("Use for new sessions", "用于新会话")),
            onToggle: { isOn ? restore() : chosen.map { use(account, $0) } },
            onSelectModel: { next in
                if isOn { use(account, next) } else {
                    manager.rememberModel(next, for: account.provider)
                    didChange(L("\(title) will use \(next)", "\(title) 打开后使用 \(next)"))
                }
            },
            menu: {
                Button(L("Reload models", "重新读取模型"), systemImage: "arrow.clockwise") { Task { await lists.load(track, providers: [account.provider], force: true) } }
                Button(L("Manage in \(track.agentTitle)", "在 \(track.agentTitle) 里管理"), systemImage: "terminal", action: signIn)
            },
            detail: { EmptyView() })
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
                // OpenClaw 没排过顺序时，读不出它会先用哪一份，有几份就都排一次。
                let hasSiblings = accounts.contains { $0.provider == account.provider && $0.key != account.key }
                if !account.isPreferred || track == .openclaw && hasSiblings { _ = try await ClientCommand.run(preferCommand(account)) }
                try select(account.provider, model)
                manager.rememberModel(model, for: account.provider)
                didChange(L("New sessions use \(model)", "新会话将使用 \(model)"))
            } catch let error as ClientCommand.Failure { didFail(error.message) } catch {
                didFail(track.agentClient.map { agentMessage(error, $0) } ?? harnessMessage(error))
            }
        }
    }

    /// 让这份登录排在最前。直接改账号文件会和正在运行的客户端抢着写，所以用它自己的命令。
    private func preferCommand(_ account: AgentAccount) -> [String] {
        if track == .hermes { return ["hermes", "auth", "priority", account.provider, account.key, "0"] }
        let rest = accounts.filter { $0.provider == account.provider && $0.key != account.key }.map(\.key)
        return ["openclaw", "models", "auth", "order", "set", "--provider", account.provider, account.key] + rest
    }
}

/// 客户端登录的账号能用哪些模型。向客户端自己要；它没装在常见位置时，用公开目录代替。
@MainActor
final class ClientModelLists: ObservableObject {
    static let shared = ClientModelLists()

    @Published private var lists: [GlobalProxyTrack: [String: [String]]] = [:]
    @Published private var loading: Set<GlobalProxyTrack> = []

    func models(_ track: GlobalProxyTrack, _ provider: String) -> [String] { lists[track]?[provider] ?? [] }
    func isLoading(_ track: GlobalProxyTrack) -> Bool { loading.contains(track) }

    func load(_ track: GlobalProxyTrack, providers: Set<String>, force: Bool = false) async {
        let wanted = force ? providers : providers.filter { lists[track]?[$0] == nil }
        guard !wanted.isEmpty, loading.insert(track).inserted else { return }
        defer { loading.remove(track) }
        var found: [String: [String]] = [:]
        switch track {
        case .pi:
            if let text = try? await ClientCommand.run(["pi", "--list-models"]) { found = Self.parsePi(text) }
        case .openclaw:
            for provider in wanted {
                if let text = try? await ClientCommand.run(["openclaw", "models", "list", "--provider", provider, "--all", "--json"]) { found[provider] = Self.parseOpenClaw(text, provider) }
            }
        case .hermes:
            for provider in wanted { found[provider] = AgentProfile.hermesModels(provider) }
        default:
            break
        }
        let missing = wanted.filter { found[$0]?.isEmpty != false }
        if !missing.isEmpty, let catalog = try? await ModelsDevPricingService.catalog() {
            for provider in missing { found[provider] = ModelsDevPricingService.models(of: Self.publicNames[provider] ?? provider, in: catalog) }
        }
        for provider in wanted { lists[track, default: [:]][provider] = found[provider] ?? [] }
    }

    /// 客户端与公开目录叫法不同的几家。
    private static let publicNames = ["openai-codex": "openai", "openai-api": "openai", "copilot": "github-copilot", "copilot-acp": "github-copilot", "gemini": "google",
                                      "google-gemini-cli": "google", "kimi-coding": "moonshotai", "ai-gateway": "vercel", "vercel-ai-gateway": "vercel", "xai-oauth": "xai", "bedrock": "amazon-bedrock"]

    /// `pi --list-models` 每行一个模型，前两列是提供商和模型名。
    nonisolated static func parsePi(_ text: String) -> [String: [String]] {
        text.split(separator: "\n").dropFirst().reduce(into: [:]) { result, line in
            let columns = line.split(separator: " ", omittingEmptySubsequences: true)
            guard columns.count >= 4 else { return }
            result[String(columns[0]), default: []].append(String(columns[1]))
        }
    }

    nonisolated static func parseOpenClaw(_ text: String, _ provider: String) -> [String] {
        // 启动时的提示可能混在前面。
        guard let start = text.firstIndex(of: "{"), let root = try? JSONSerialization.jsonObject(with: Data(text[start...].utf8)) as? [String: Any] else { return [] }
        return (root["models"] as? [[String: Any]] ?? []).compactMap { $0["key"] as? String }.filter { $0.hasPrefix(provider + "/") }.map { String($0.dropFirst(provider.count + 1)) }
    }
}
