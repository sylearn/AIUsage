import SwiftUI

// MARK: - 请求
// 每个请求由哪个账号、哪个模型完成，快不快。记录只在内存里。

struct GatewayRequests: View {
    @ObservedObject var runtime: CLIProxyRuntimeController
    @ObservedObject private var monitor = GatewayTrafficMonitor.shared
    @State private var frozen: [ProxyTraffic]?

    var body: some View {
        if !monitor.enabled, monitor.records.isEmpty {
            VStack(spacing: 14) {
                PanelPlaceholder(icon: "waveform.path.ecg", title: L("See which account answered each request", "看清每个请求由谁完成"),
                                 message: L("Compare accounts and models by speed and success. The latest 500 requests are kept in memory; messages are never stored.",
                                            "对比各账号和模型的速度与成功率。只在内存里保留最近 500 条，不保存对话内容。"))
                Button(L("Start Recording", "开始记录")) { monitor.enabled = true }.buttonStyle(AppButtonStyle(kind: .primary))
                Text(L("Leave this off if another tool reads CPA's usage queue: each record can only be read once.", "如果有其他工具在读取 CPA 的用量队列，请不要开启：每条记录只能被读一次。"))
                    .font(AppFont.note).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    status
                    ProxyTrafficBoard(records: frozen ?? monitor.records, showsChannels: true, clear: { frozen = nil; monitor.clear() }).equatable()
                }
                .frame(maxWidth: GatewayView.maxWidth)
                .padding(.horizontal, 20).padding(.bottom, 24)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var status: some View {
        HStack(spacing: AppSpace.s) {
            Circle().fill(tint).frame(width: 7, height: 7)
            Text(label).font(AppFont.body).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if monitor.enabled, !monitor.records.isEmpty {
                Button { frozen = frozen == nil ? monitor.records : nil } label: {
                    Label(frozen == nil ? L("Freeze View", "定住画面") : L("Follow Live", "继续跟随"), systemImage: frozen == nil ? "pause.fill" : "play.fill")
                }
                .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).help(L("Recording continues while the view is frozen", "定住画面时仍在继续记录"))
            }
            Toggle(L("Record", "记录请求"), isOn: $monitor.enabled).toggleStyle(.switch).controlSize(.small).font(AppFont.body)
        }
    }

    private var label: String {
        if !monitor.enabled { return L("Recording is off", "没有在记录") }
        if !runtime.state.isRunning { return L("Waiting for the gateway to start", "等待网关启动") }
        if monitor.unavailable { return L("Can't read CPA's usage queue. Retrying.", "暂时读不到 CPA 的用量队列，正在重试") }
        return frozen == nil ? L("Recording", "正在记录") : L("View frozen, still recording", "画面已定住，仍在记录")
    }

    private var tint: Color {
        !monitor.enabled || !runtime.state.isRunning ? .secondary : monitor.unavailable ? AppSignal.fast : AppSignal.good
    }
}
