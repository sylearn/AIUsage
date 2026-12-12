import SwiftUI

struct GatewayTrafficShortcut: View {
    @ObservedObject private var monitor = GatewayTrafficMonitor.shared

    var body: some View {
        Button {
            CLIProxyGatewayNavigation.shared.selectedSection = .traffic
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "waveform.path.ecg").foregroundStyle(.teal)
                if monitor.enabled, let last = monitor.records.first {
                    TrafficPath(item: last, showTime: true)
                } else {
                    Text(L("Route activity", "路由实况")).font(.callout.weight(.semibold))
                    Text(L("Inspect channels, conversations and output speed", "查看请求渠道、会话与输出速率"))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            .padding(.vertical, 9).padding(.horizontal, 14)
            .background(Color.teal.opacity(0.07), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct GatewayTrafficView: View {
    @ObservedObject var runtime: CLIProxyRuntimeController
    @ObservedObject private var monitor = GatewayTrafficMonitor.shared
    @State private var frozen: [ProxyTraffic]?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "waveform.path.ecg").foregroundStyle(.teal)
                Text(L("Route activity", "路由实况")).font(.headline)
                Text(stateLabel).font(.caption.weight(.medium))
                    .padding(.vertical, 4).padding(.horizontal, 9)
                    .background(Color.secondary.opacity(0.11), in: Capsule())
                Spacer()
                if !monitor.records.isEmpty {
                    Button {
                        frozen = frozen == nil ? monitor.records : nil
                    } label: {
                        Label(frozen == nil ? L("Freeze", "定格") : L("Resume", "跟随"),
                              systemImage: frozen == nil ? "pause.fill" : "play.fill")
                    }
                    .controlSize(.small)
                    .help(L("Freeze the view while collection continues", "固定当前画面，继续接收新记录"))
                }
                Toggle(L("Collect", "采集"), isOn: $monitor.enabled)
                    .toggleStyle(.switch).controlSize(.small)
            }
            .padding(.horizontal, 15).padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: Color.black.opacity(0.06), radius: 9, y: 3)
            .padding(.horizontal, 18).padding(.vertical, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if monitor.unavailable && monitor.enabled {
                        Label(L("Usage queue unavailable. Check CPA version and management access. Retrying automatically.",
                                "暂时无法读取队列，请检查 CPA 版本与管理连接。将自动重试。"), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange).font(.callout)
                    }
                    if !monitor.enabled || monitor.records.isEmpty {
                        GatewayCard(padding: 18) {
                            VStack(alignment: .leading, spacing: 9) {
                                Label(L("Client → Model → Upstream", "客户端 → 模型 → 实际渠道"), systemImage: "arrow.triangle.branch")
                                    .font(.headline)
                                Text(L("After a request completes, inspect its account or masked key, first chunk and output speed. Select a conversation to follow changes across requests.",
                                       "请求完成后可查看实际账号或脱敏 Key、首字与输出速率。有会话标识时，点开请求可追踪同一会话的渠道变化。"))
                                Text(L("Collecting consumes CPA’s usage queue, including in the background. Leave it off if another tool reads the queue. Only the latest 500 records are held in memory.",
                                       "开启后会持续取走 CPA 用量队列中的记录，包括后台运行时。若其他工具依赖该队列，请保持关闭。仅在内存保留最近 500 条。"))
                                    .foregroundStyle(.secondary)
                            }.font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    let rows = frozen ?? monitor.records
                    if let latest = rows.first {
                        TrafficPath(item: latest, showTime: true)
                            .padding(.vertical, 11).padding(.horizontal, 15)
                            .background(Color.teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                        ProxyTrafficBoard(records: rows, showsChannels: true, clear: {
                            frozen = nil
                            monitor.clear()
                        })
                        Text(L("Counts reflect collected upstream attempts, including retries. No message content is stored.",
                               "按已采集的上游请求统计，包含重试。不会保存对话正文。"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: 1080, alignment: .leading)
                .padding(.horizontal, 18).padding(.bottom, 20)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var stateLabel: String {
        if !monitor.enabled { return L("Off", "采集已关") }
        if !runtime.state.isRunning { return L("CPA stopped", "CPA 未运行") }
        if frozen != nil { return L("Frozen", "画面已定格") }
        if monitor.unavailable { return L("Retrying", "重试中") }
        if let date = monitor.lastRead {
            return L("Updated ", "更新于 ") + date.formatted(date: .omitted, time: .standard)
        }
        return L("Connecting", "连接中")
    }
}
