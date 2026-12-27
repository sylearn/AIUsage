import QuotaBackend
import SwiftUI

// 账号的行、卡片和其中的零件。只依赖快照和传入的动作，不碰任何单例，发布脚本的预览也直接编译这个文件。

/// 列表、卡片和详情共用的动作。
struct AccountActions {
    let activate: (String) -> Void
    let refresh: (String) -> Void
    let togglePin: (String) -> Void
    let editNote: (String) -> Void
    /// 参数是服务商 ID。
    let signIn: (String) -> Void
    let hide: (String) -> Void
    let delete: (String) -> Void
    let show: (String) -> Void
}

// MARK: - Row

struct AccountRow: View, Equatable {
    let account: AccountSnapshot
    let isSelected: Bool
    let windowLimit: Int
    let handle: NodeDragHandle
    let actions: AccountActions
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.account == b.account && a.isSelected == b.isSelected && a.windowLimit == b.windowLimit && a.handle.isEnabled == b.handle.isEnabled
    }

    var body: some View {
        HStack(spacing: AppSpace.l) {
            HStack(spacing: AppSpace.s) {
                handle.opacity(hovered || isSelected ? 1 : 0)
                AccountName(account: account)
            }
            .frame(minWidth: 130, maxWidth: windowLimit == 1 ? 200 : 236, alignment: .leading)
            AccountRowDetail(account: account, windowLimit: windowLimit)
            // 没有按钮的行也占住这一列，上下行的余量条才能对齐。
            ZStack(alignment: .trailing) { Color.clear; AccountTrailing(account: account, actions: actions) }.frame(width: 84)
        }
        .padding(.leading, 8).padding(.trailing, 12).frame(height: 54)
        .background(background, in: RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous))
        .onHover { hovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var background: Color {
        if isSelected { return AppSurface.selection(scheme) }
        return Color.primary.opacity(hovered ? 0.035 : 0)
    }
}

struct AccountName: View {
    let account: AccountSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(account.name).font(AppFont.bodyStrong).lineLimit(1).truncationMode(.middle).help(account.name)
                if account.isPinned {
                    Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(.tertiary)
                        .help(L("Shown in the menu bar", "已固定到菜单栏"))
                }
            }
            if let line = subtitle { Text(line).font(AppFont.note).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
        }
    }

    private var subtitle: String? { [account.plan, account.detail].compactMap { $0 }.joined(separator: " · ").nilIfBlank }
}

/// 行中间：余量条，或者出了什么问题。
private struct AccountRowDetail: View {
    let account: AccountSnapshot
    let windowLimit: Int
    /// 窗口很宽时不再拉长，数字和条才不会离得太远。
    private static let maxColumn: CGFloat = 340

    var body: some View {
        switch account.health {
        case .loading:
            Text(L("Fetching usage…", "正在获取用量…")).font(AppFont.note).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        case .signIn, .failed:
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 13))
                Text(AccountProblemText.line(account)).font(AppFont.body).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(account.health == .signIn ? AppSignal.short : AppSignal.fast)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(AccountProblemText.line(account))
        case .ok, .fast, .short:
            let windows = account.visibleWindows(limit: windowLimit)
            if windows.isEmpty {
                Text(account.value ?? L("Connected", "已连接")).font(AppFont.number(14)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(windows) { AccountWindowLine(window: $0).frame(maxWidth: Self.maxColumn) }
                if windows.count < windowLimit { Color.clear.frame(maxWidth: Self.maxColumn, maxHeight: 1) }
                Spacer(minLength: 0)
            }
        }
    }
}

struct AccountWindowLine: View {
    let window: AccountSnapshot.Window

    var body: some View {
        if let pace = window.pace {
            VStack(spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    PacePercent(pace: pace)
                    Text(window.label).font(AppFont.note).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if let left = PaceText.untilReset(pace) {
                        Text(left).font(AppFont.note).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
                    }
                }
                PaceMeter(pace: pace)
            }
            .frame(maxWidth: .infinity)
            .help([PaceText.verdict(pace), PaceText.resetClock(pace), PaceText.comparison(pace)].compactMap { $0 }.joined(separator: "\n"))
        }
    }
}

/// 行尾：在用、切换、重新登录或重试，只出现一个。
struct AccountTrailing: View {
    let account: AccountSnapshot
    let actions: AccountActions
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if account.isRefreshing {
            ProgressView().controlSize(.small).accessibilityLabel(L("Refreshing", "正在刷新"))
        } else if account.health == .signIn {
            Button(L("Sign In", "登录")) { actions.signIn(account.providerId) }.buttonStyle(AppButtonStyle(isCompact: true))
        } else if account.health == .failed {
            Button(L("Retry", "重试")) { actions.refresh(account.id) }.buttonStyle(AppButtonStyle(isCompact: true))
        } else if account.isActive {
            HStack(spacing: 6) {
                Circle().fill(AppAccent.control(scheme)).frame(width: 7, height: 7)
                Text(L("In use", "使用中")).font(.system(size: 12, weight: .semibold)).foregroundStyle(AppAccent.control(scheme))
            }
            .fixedSize()
        } else if account.canSwitch {
            Button(L("Switch", "切换")) { actions.activate(account.id) }.buttonStyle(AppButtonStyle(isCompact: true))
        } else if account.isViewOnly {
            Text(L("View only", "仅查看")).font(AppFont.note).foregroundStyle(.tertiary).help(ProviderActivationManager.remoteViewOnlyLabel)
        }
    }
}

@MainActor enum AccountProblemText {
    static func line(_ account: AccountSnapshot) -> String {
        let reason = account.problem ?? L("Refresh failed", "刷新失败")
        guard let percent = account.lastKnownPercent else { return reason }
        let when = account.updatedAt.map { formatRelativeRefreshTime($0, language: AppSettings.shared.language) }
        return reason + (when.map { L(" · last seen at \(percent)%, \($0)", "，\($0)还剩 \(percent)%") } ?? L(" · last seen at \(percent)%", "，上次还剩 \(percent)%"))
    }
}

// MARK: - Card

struct AccountCard: View, Equatable {
    let account: AccountSnapshot
    let isSelected: Bool
    let height: CGFloat
    let actions: AccountActions
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.account == b.account && a.isSelected == b.isSelected && a.height == b.height
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: AppSpace.s) {
                AccountName(account: account)
                Spacer(minLength: 0)
                AccountTrailing(account: account, actions: actions).frame(height: 26)
            }
            Spacer(minLength: 10)
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
        .appPanel()
        .overlay {
            RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous)
                .strokeBorder(isSelected ? AppAccent.control(scheme) : Color.primary.opacity(hovered ? 0.12 : 0), lineWidth: isSelected ? 1.5 : 1)
        }
        .onHover { hovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var content: some View {
        switch account.health {
        case .loading:
            Text(L("Fetching usage…", "正在获取用量…")).font(AppFont.note).foregroundStyle(.secondary)
        case .signIn, .failed:
            Text(AccountProblemText.line(account)).font(AppFont.note).lineLimit(3)
                .foregroundStyle(account.health == .signIn ? AppSignal.short : AppSignal.fast)
        case .ok, .fast, .short:
            let windows = account.visibleWindows(limit: 2)
            if windows.isEmpty {
                Text(account.value ?? L("Connected", "已连接")).font(AppFont.number(22)).lineLimit(1).minimumScaleFactor(0.7)
            } else {
                VStack(spacing: 10) { ForEach(windows) { AccountWindowLine(window: $0) } }
            }
        }
    }
}
