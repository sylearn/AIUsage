import QuotaBackend
import SwiftUI

// MARK: - 改完配置后的提醒
// 每次改了客户端配置都会出现：要重启的留到重启或退出为止，不用重启的说明几秒后自己消失。
// 主窗口在底部，不论停在哪一页都看得到；菜单栏面板在总览最上面。

/// 主窗口底部的提醒。
struct ClientRestartBar: View {
    @ObservedObject private var center = ClientRestartCenter.shared
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if !center.notices.isEmpty || !center.hints.isEmpty {
                VStack(spacing: 0) {
                    ForEach(center.notices) { notice in
                        if notice.id != center.notices.first?.id { Divider().padding(.leading, 48) }
                        ClientRestartRow(notice: notice)
                    }
                    ForEach(center.hints) { hint in
                        if !center.notices.isEmpty || hint.id != center.hints.first?.id { Divider().padding(.leading, 48) }
                        ClientHintRow(hint: hint)
                    }
                }
                .background {
                    // 底色略透明，阴影只加在底板上，不然文字和按钮也会各带一圈。
                    let shape = RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous)
                    shape.fill(AppSurface.page(scheme)).shadow(color: AppShadow.floatingPanel(scheme), radius: 14, y: 5)
                    shape.fill(AppSurface.floatingPanel(scheme))
                    shape.strokeBorder(center.notices.isEmpty ? AnyShapeStyle(AppStroke.card(scheme)) : AnyShapeStyle(AppSignal.fastBar.opacity(0.45)))
                }
                .frame(maxWidth: 760)
                .padding(.horizontal, AppSpace.page).padding(.top, AppSpace.s).padding(.bottom, AppSpace.l)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: center.notices)
        .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: center.hints)
    }
}

private struct ClientRestartRow: View {
    let notice: ClientRestartCenter.Notice
    @ObservedObject private var center = ClientRestartCenter.shared

    var body: some View {
        HStack(spacing: AppSpace.m) {
            ProviderIconView(notice.client.icon, size: 22)
            // 窗口算最小尺寸时会按零宽度来量。没有最小宽度，文字会变成一字一行，高得把整页顶出窗口。
            ClientRestartText(notice: notice).frame(minWidth: 240, alignment: .leading)
            Spacer(minLength: AppSpace.s)
            ClientRestartActions(notice: notice)
        }
        .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }
}

/// 不用重启时的说明。
private struct ClientHintRow: View {
    let hint: ClientRestartCenter.Hint

    var body: some View {
        HStack(spacing: AppSpace.m) {
            ProviderIconView(hint.client.icon, size: 22)
            ClientHintText(hint: hint).frame(minWidth: 240, alignment: .leading)
            Spacer(minLength: AppSpace.s)
            ClientHintClose(hint: hint)
        }
        .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }
}

private struct ClientHintText: View {
    let hint: ClientRestartCenter.Hint

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Text(hint.title).font(AppFont.bodyStrong)
                if hint.effect != .newSession { Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(.green).accessibilityHidden(true) }
            }
            Text(hint.note).font(AppFont.note).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ClientHintClose: View {
    let hint: ClientRestartCenter.Hint

    var body: some View {
        Button { ClientRestartCenter.shared.dismissHint(hint.client) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
            .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).fixedSize()
            .help(L("Close", "关闭")).accessibilityLabel(L("Close", "关闭"))
    }
}

private struct ClientRestartText: View {
    let notice: ClientRestartCenter.Notice
    @ObservedObject private var center = ClientRestartCenter.shared

    var body: some View {
        let failure = center.failures[notice.client]
        VStack(alignment: .leading, spacing: 2) {
            Text(notice.title).font(AppFont.bodyStrong)
            Text(failure ?? notice.note).font(AppFont.note).foregroundStyle(failure == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(AppSignal.short))
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ClientRestartActions: View {
    let notice: ClientRestartCenter.Notice
    @ObservedObject private var center = ClientRestartCenter.shared

    var body: some View {
        let isBusy = center.restarting.contains(notice.client)
        HStack(spacing: AppSpace.s) {
            if isBusy { ProgressView().controlSize(.small) }
            Button(notice.apps.isEmpty ? L("Got It", "知道了") : L("Later", "稍后")) { center.dismiss(notice.client) }
                .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).disabled(isBusy)
            if !notice.apps.isEmpty {
                Button(isBusy ? L("Restarting…", "正在重启…") : notice.apps.count == 1 ? L("Restart \(notice.apps[0].name)", "重启 \(notice.apps[0].name)") : L("Restart", "重启")) { center.restart(notice.client) }
                    .buttonStyle(AppButtonStyle(kind: .primary, isCompact: true)).disabled(isBusy)
            } else if let app = notice.terminals.count == 1 ? notice.terminals.first : notice.sessions == 0 ? notice.editors.first : nil {
                Button(L("Show \(app.name)", "切到 \(app.name)")) { center.show(app) }.buttonStyle(AppButtonStyle(isCompact: true))
            }
        }
        .fixedSize()
    }
}

/// 菜单栏面板里的提醒。窄，所以按钮放到文字下面。总览里全部列出，客户端面板里只说它自己。
struct MenuBarRestartNotices: View {
    var client: MenuBarClient?
    @ObservedObject private var center = ClientRestartCenter.shared

    var body: some View {
        let notices = center.notices.filter { client == nil || $0.client.rawValue == client?.rawValue }
        let hints = center.hints.filter { client == nil || $0.client.rawValue == client?.rawValue }
        VStack(spacing: 6) {
            ForEach(notices) { notice in
                HStack(alignment: .top, spacing: 10) {
                    ProviderIconView(notice.client.icon, size: 18)
                    VStack(alignment: .leading, spacing: 8) {
                        ClientRestartText(notice: notice)
                        ClientRestartActions(notice: notice).frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .padding(10)
                .background(AppSignal.fastBar.opacity(0.1), in: RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous))
            }
            ForEach(hints) { hint in
                HStack(alignment: .top, spacing: 10) {
                    ProviderIconView(hint.client.icon, size: 18)
                    ClientHintText(hint: hint).frame(maxWidth: .infinity, alignment: .leading)
                    ClientHintClose(hint: hint)
                }
                .padding(10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous))
            }
        }
        .padding(.horizontal, 10).padding(.bottom, notices.isEmpty && hints.isEmpty ? 0 : 8)
    }
}
