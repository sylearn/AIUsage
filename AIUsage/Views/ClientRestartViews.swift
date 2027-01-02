import QuotaBackend
import SwiftUI

// MARK: - 重启提醒
// 改了客户端配置、而它还开着旧的时候出现。主窗口在底部，不论停在哪一页都看得到；菜单栏面板在总览最上面。
// 客户端重启或退出后自己消失。

/// 主窗口底部的提醒。
struct ClientRestartBar: View {
    @ObservedObject private var center = ClientRestartCenter.shared
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if !center.notices.isEmpty {
                VStack(spacing: 0) {
                    ForEach(center.notices) { notice in
                        if notice.id != center.notices.first?.id { Divider().padding(.leading, 48) }
                        ClientRestartRow(notice: notice)
                    }
                }
                .background {
                    // 底色略透明，阴影只加在底板上，不然文字和按钮也会各带一圈。
                    let shape = RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous)
                    shape.fill(AppSurface.page(scheme)).shadow(color: AppShadow.floatingPanel(scheme), radius: 14, y: 5)
                    shape.fill(AppSurface.floatingPanel(scheme))
                    shape.strokeBorder(AppSignal.fastBar.opacity(0.45))
                }
                .frame(maxWidth: 760)
                .padding(.horizontal, AppSpace.page).padding(.top, AppSpace.s).padding(.bottom, AppSpace.l)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: center.notices)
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
        }
        .padding(.horizontal, 10).padding(.bottom, notices.isEmpty ? 0 : 8)
    }
}
