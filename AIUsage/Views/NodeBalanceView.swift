import SwiftUI
import Combine
import QuotaBackend

/// API 提供商及三个产品的节点共用一份内存状态；不持久化 Key 或余额。
@MainActor
final class NodeBalanceStore: ObservableObject {
    static let shared = NodeBalanceStore()
    @Published private(set) var results: [String: APIKeyBalanceSnapshot] = [:]
    @Published private(set) var loading: Set<String> = []
    private let service = APIKeyBalanceService()

    func refresh(_ target: APIKeyBalanceTarget, force: Bool = false) async {
        guard !loading.contains(target.cacheKey) else { return }
        loading.insert(target.cacheKey)
        defer { loading.remove(target.cacheKey) }
        results[target.cacheKey] = await service.fetch(target, force: force)
    }
}

/// 节点不支持、尚未查询及失败均不保留空行，失败原因收进右键菜单；账号行的余额是主要信息，读取中和失败也直接说明。
struct NodeBalanceLine: View {
    let target: APIKeyBalanceTarget?
    /// 只在有内容时占用的上间距，没有余额时不影响所在行的居中。
    var topPadding: CGFloat = 0
    @ObservedObject private var store = NodeBalanceStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let target, let result = store.results[target.cacheKey], result.status == .available {
                HStack(spacing: 8) {
                    ForEach(Array(result.amounts.enumerated()), id: \.offset) { _, amount in
                        Label(NodeBalancePresentation.text(amount), systemImage: amount.scope == .account ? "creditcard" : "key")
                    }
                    if store.loading.contains(target.cacheKey) { ProgressView().controlSize(.mini) }
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .padding(.top, topPadding)
                .help(L("Balance checked: ", "额度查询时间：") + result.checkedAt.formatted(date: .abbreviated, time: .shortened)
                      + (target.isAccount ? "" : L(". Key limits are separate from account balance.", "。Key 限额不代表账号余额。")))
            } else if let target, target.isAccount {
                accountStatus(target).font(.system(size: 10, weight: .medium)).lineLimit(1).padding(.top, topPadding)
            }
        }
        .task(id: target?.cacheKey) {
            guard let target else { return }
            await store.refresh(target)
        }
    }

    @ViewBuilder
    private func accountStatus(_ target: APIKeyBalanceTarget) -> some View {
        if let status = store.results[target.cacheKey]?.status, !store.loading.contains(target.cacheKey) {
            HStack(spacing: 6) {
                Label(NodeBalancePresentation.status(status, isAccount: true), systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
                Button(L("Retry", "重试")) { Task { await store.refresh(target, force: true) } }
                    .buttonStyle(.plain).foregroundStyle(Color.accentColor)
            }
        } else {
            Label(L("Checking balance…", "正在读取余额…"), systemImage: "creditcard").foregroundStyle(.secondary)
        }
    }
}

struct NodeBalanceMenu: View {
    let target: APIKeyBalanceTarget?
    @ObservedObject private var store = NodeBalanceStore.shared

    var body: some View {
        if let target {
            Button {
                Task { await store.refresh(target, force: true) }
            } label: {
                Label(target.isAccount ? L("Refresh balance", "刷新余额") : L("Refresh key balance", "刷新 Key 额度"),
                      systemImage: "arrow.clockwise")
            }
            .disabled(!target.supportsLookup || store.loading.contains(target.cacheKey))
            if let status = store.results[target.cacheKey]?.status, status != .available {
                Text(NodeBalancePresentation.status(status, isAccount: target.isAccount))
            }
            Divider()
        }
    }
}

@MainActor
enum NodeBalancePresentation {
    /// 只有金额，不带「账号余额」等说明。
    static func money(_ amount: APIKeyBalanceAmount) -> String {
        guard let value = amount.remaining else { return "—" }
        let number = value.formatted(.number.precision(.fractionLength(0...2)))
        switch amount.currency {
        case "USD": return "$" + number
        case "CNY": return "¥" + number
        default: return number
        }
    }

    static func text(_ amount: APIKeyBalanceAmount) -> String {
        if amount.uncapped { return L("Key uncapped", "Key 未设限") }
        guard let value = amount.remaining else { return "" }
        let label: String
        switch amount.scope {
        case .account: label = L("Balance ", "账号余额 ")
        case .keyLimit: label = L("Key limit left ", "Key 限额剩余 ")
        case .reportedLimit: label = L("Reported limit left ", "上游限额剩余 ")
        }
        func money(_ value: Double) -> String {
            let number = value.formatted(.number.precision(.fractionLength(0...2)))
            switch amount.currency {
            case "USD": return "$" + number
            case "CNY": return "¥" + number
            default: return number + L(" quota units", " 额度单位")
            }
        }
        guard let granted = amount.granted else { return label + money(value) }
        return label + money(value) + L(" (\(money(granted)) granted)", "（含赠金 \(money(granted))）")
    }

    static func status(_ status: APIKeyBalanceSnapshot.Status, isAccount: Bool = false) -> String {
        switch status {
        case .rateLimited where isAccount: return L("Balance query rate limited", "余额查询过于频繁")
        case .failed where isAccount: return L("Balance unavailable", "余额暂不可用")
        case .available: return ""
        case .unsupported: return L("This provider has no supported key balance endpoint", "此提供商暂无支持的 Key 额度接口")
        case .unauthorized: return L("Balance query not authorized; check key permissions", "无权查询额度，请检查 Key 权限")
        case .rateLimited: return L("Balance query rate limited; retry later", "额度查询受到限流，请稍后重试")
        case .unreachable: return L("Can't reach the balance server", "连不上余额服务器")
        case .failed: return L("Balance unavailable; refresh to retry", "额度暂不可用，可刷新重试")
        }
    }
}
