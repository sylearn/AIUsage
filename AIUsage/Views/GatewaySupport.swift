import Combine
import SwiftUI

// MARK: - CPA 网关共用
// 导航、服务商名称、账号来源和还没应用的设置。

enum CLIProxyGatewaySection: String, CaseIterable, Identifiable {
    case overview, accounts, requests, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: L("Overview", "概览")
        case .accounts: L("Accounts", "账号")
        case .requests: L("Requests", "请求")
        case .settings: L("Settings", "设置", key: "nav.settings")
        }
    }
}

@MainActor
final class CLIProxyGatewayNavigation: ObservableObject {
    static let shared = CLIProxyGatewayNavigation()
    @Published var selectedSection: CLIProxyGatewaySection = .overview
    /// 打开账号页时预填的搜索词，用完清空。
    @Published var accountQuery: String?
    @Published var isAddingAccount = false
    /// 改了但要重启 CPA 才生效的设置。放在这里，离开页面再回来也还在。
    @Published var draft: GatewaySettingsDraft?

    func showAccounts(openAddAccount: Bool = false, query: String? = nil) {
        accountQuery = query
        selectedSection = .accounts
        if openAddAccount { isAddingAccount = true }
    }
}

struct GatewaySettingsDraft: Equatable {
    var base: CLIProxyGatewaySettings
    var value: CLIProxyGatewaySettings

    /// 没改过的项跟随当前设置，改过的保留。
    func merged(with live: CLIProxyGatewaySettings) -> CLIProxyGatewaySettings { value.mergingExternalChange(from: base, to: live) }
}

// MARK: - Names

func gatewayProviderDisplayName(_ providerID: String) -> String {
    switch providerID.lowercased() {
    case "codex", "openai": "Codex"
    case "anthropic", "claude": "Claude"
    case "antigravity": "Antigravity"
    case "kimi": "Kimi"
    case "xai": "Grok"
    case "gemini", "gemini-cli": "Gemini CLI"
    case "vertex": "Vertex AI"
    case "openai-compatibility": L("API providers", "API 接口")
    case "codex-api-key": L("API · Responses", "API · Responses")
    case "claude-api-key": L("API · Anthropic", "API · Anthropic")
    case "github-copilot", "copilot": "GitHub Copilot"
    case "qwen": "Qwen"
    case "iflow": "iFlow"
    case "unknown": L("Unrecognised", "无法识别")
    default: providerID.replacingOccurrences(of: "-", with: " ").capitalized
    }
}

/// CPA 的服务商 ID → 图标名。
func gatewayIcon(_ providerID: String) -> String {
    switch providerID.lowercased() {
    case "anthropic", "claude-code", "claude-api-key": "claude"
    case "codex-api-key", "openai-compatibility", "chatgpt": "openai"
    case "gemini-cli", "aistudio": "gemini"
    case "github-copilot": "copilot"
    default: providerID.lowercased()
    }
}

extension CLIProxyOAuthProvider {
    var title: String {
        switch self {
        case .codex: "Codex"
        case .anthropic: "Claude"
        case .antigravity: "Antigravity"
        case .kimi: "Kimi"
        case .xai: "Grok"
        }
    }

    var icon: String { self == .anthropic ? "claude" : rawValue }

    var note: String {
        switch self {
        case .codex: L("ChatGPT subscription", "ChatGPT 订阅")
        case .anthropic: L("Claude Pro or Max", "Claude Pro 或 Max")
        case .antigravity: L("Google account", "Google 账号")
        case .kimi: L("Kimi account", "Kimi 账号")
        case .xai: L("xAI account", "xAI 账号")
        }
    }
}

extension ProxyTarget {
    var gatewayIcon: String {
        switch self {
        case .codex: "codex"
        case .claude: "claude"
        case .openCode: "opencode"
        case .harness: "dsh"
        case .pi, .openClaw, .hermes: agentClient?.icon ?? ""
        case .cpa: "cliproxyapi"
        }
    }

    var section: AppSection {
        switch self {
        case .codex: .codexProxyManagement
        case .claude: .proxyManagement
        case .openCode: .opencodeManagement
        case .harness: .harnessManagement
        case .pi: .piManagement
        case .openClaw: .openClawManagement
        case .hermes: .hermesManagement
        case .cpa: .subscriptionGateway
        }
    }
}

// MARK: - Auth files

enum GatewayAccountNote {
    /// 过滤系统自动写入的备注；用户备注原样返回。
    static func visible(_ raw: String?) -> String? {
        guard let note = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty else { return nil }
        return ["synced from aiusage", "来自 aiusage 的同步副本"].contains(note.lowercased()) ? nil : note
    }
}

extension CLIProxyAuthFile {
    var gatewayProviderID: String {
        let value = (provider ?? type ?? "unknown").lowercased()
        return value == "anthropic" ? "claude" : value
    }

    /// 直接在 CPA 登录的是最常见的情况，列表里不用注明。
    var isPlainSignIn: Bool {
        !name.hasPrefix("aiusage-") && !runtimeOnly && !isAPIConfigRuntime && source?.lowercased().contains("config") != true && source?.lowercased().contains("plugin") != true
    }

    /// 这个账号是怎么进 CPA 的。
    var gatewaySourceShortTitle: String {
        if name.hasPrefix("aiusage-") { return L("From Subscriptions", "来自订阅账号") }
        if isAPIConfigRuntime || source?.lowercased().contains("config") == true { return "API Key" }
        if runtimeOnly || source?.lowercased().contains("plugin") == true { return L("Plugin", "插件") }
        return L("Signed in here", "在 CPA 登录")
    }

    var gatewayNeedsAttention: Bool {
        guard !disabled else { return false }
        return unavailable || ["error", "failed", "invalid", "expired", "unavailable"].contains(status?.lowercased() ?? "")
    }

    var gatewayVisibleNote: String? { GatewayAccountNote.visible(note) }

    /// 登录邮箱。项目记录的名字是「邮箱 / 项目」，只取前半段。
    var gatewayAccountDisplayLabel: String {
        if let value = [email, account].compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank }).first { return value }
        guard let value = label?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank else { return name }
        let account = value.range(of: " / ").map { value[..<$0.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines) }
        return account?.nilIfBlank ?? value
    }

    /// CPA 返回的项目名。旧版插件把它写在 label 里。
    var gatewayProjectDisplayLabel: String? {
        if let value = projectID?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank { return value }
        guard let value = label?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank else { return nil }
        for account in [email, account].compactMap({ $0 }) where value.lowercased().hasPrefix("\(account) / ".lowercased()) {
            if let project = String(value.dropFirst(account.count + 3)).trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank { return project }
        }
        return runtimeOnly && value.caseInsensitiveCompare(gatewayAccountDisplayLabel) != .orderedSame ? value : nil
    }
}

// MARK: - Notice

/// 页面顶部的一行提示：图标、一句话和操作。
struct GatewayNotice<Actions: View>: View {
    let tint: Color
    let icon: String
    let text: String
    @ViewBuilder let actions: () -> Actions
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(tint)
            Text(text).font(AppFont.body).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: AppSpace.m)
            HStack(spacing: 6) { actions() }.buttonStyle(AppButtonStyle(isCompact: true)).fixedSize()
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 7).frame(minHeight: 40)
        .background(tint.opacity(scheme == .dark ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}
