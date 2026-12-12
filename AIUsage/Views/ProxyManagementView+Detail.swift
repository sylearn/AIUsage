import SwiftUI
import QuotaBackend

extension ProxyRequestLog {
    var outputRate: OutputRate { .init(output: tokensOutput, total: responseTimeMs, first: firstTokenMs, success: success) }

    func traffic(route: String, fallbackClient: String) -> ProxyTraffic {
        let client: String
        switch clientSurface {
        case "claude_code": client = "Code"
        case "claude_desktop": client = "Desktop"
        case "claude_science": client = "Science"
        default: client = fallbackClient
        }
        let model = upstreamModel.isEmpty ? claudeModel : upstreamModel
        let details = [errorType.map(errorTypeLabel), errorMessage].compactMap { $0 }.joined(separator: " · ")
        return ProxyTraffic(id: id, date: timestamp, model: model, alias: claudeModel.isEmpty ? model : claudeModel,
            route: route, client: client, session: ProxyTraffic.sessionKey(conversationId ?? sessionId),
            success: success, status: statusCode, duration: responseTimeMs, first: firstTokenMs,
            input: tokensInput, output: tokensOutput, read: tokensCacheRead, write: tokensCacheCreation,
            cost: success ? estimatedCostUSD : nil, diagnostic: details.isEmpty ? nil : details)
    }

    private func errorTypeLabel(_ type: String) -> String {
        switch type {
        case "rate_limit_error": return L("Rate Limited", "限流")
        case "authentication_error": return L("Auth Error", "认证错误")
        case "billing_error": return L("Billing", "计费错误")
        case "permission_error": return L("Permission", "权限错误")
        case "not_found_error": return L("Not Found", "未找到")
        case "request_too_large": return L("Too Large", "请求过大")
        case "timeout_error": return L("Timeout", "超时")
        case "overloaded_error": return L("Overloaded", "过载")
        case "invalid_request_error": return L("Bad Request", "请求无效")
        case "network_error": return L("Network", "网络错误")
        case "api_error": return L("API Error", "API 错误")
        default: return type
        }
    }

}

extension ProxyManagementView {
    func statisticsSection(for config: ProxyConfiguration) -> some View {
        let stats = viewModel.statistics[config.id] ?? .empty
        let familyLabel = family.isCodex ? "Codex" : "Claude"
        let logs = viewModel.allLogs(nodeFilter: config.id, modelFilter: nil)
        let rows = logs.suffix(500).reversed().map { $0.traffic(route: config.name, fallbackClient: familyLabel) }
        return VStack(spacing: 10) {
            ProxyLedger(requests: stats.totalRequests, input: stats.totalTokensInput, output: stats.totalTokensOutput,
                        read: stats.totalTokensCacheRead, write: stats.totalTokensCacheCreation,
                        cost: stats.estimatedCostUSD, successes: stats.successfulRequests,
                        first: stats.firstTokenSamples > 0 ? stats.averageFirstTokenTime : nil)
            if !rows.isEmpty {
                HStack {
                    Text(L("Request analysis", "请求分析")).font(.headline)
                    Spacer()
                    Text(L("Last \(rows.count) requests", "最近 \(rows.count) 次请求")).font(.caption).foregroundStyle(.secondary)
                }.padding(.horizontal, 6)
                ProxyTrafficBoard(records: rows, clear: { viewModel.clearLogs(for: config.id) })
            }
        }
    }
}
