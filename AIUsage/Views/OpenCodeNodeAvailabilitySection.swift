import SwiftUI
import QuotaBackend

struct OpenCodeNodeAvailabilitySection: View {
    let node: OpenCodeNode
    @ObservedObject var statsStore: OpenCodeNodeStatsStore
    @ObservedObject var proxyRuntime: OpenCodeProxyRuntime
    @State private var showMessages = false

    var body: some View {
        let logs = proxyRuntime.logs(forNodeId: node.id)
        let messages = statsStore.recentMessages(for: node)
        if !logs.isEmpty || !messages.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if !logs.isEmpty && !messages.isEmpty {
                    Picker("", selection: $showMessages) {
                        Text(L("Proxy requests", "代理请求")).tag(false)
                        Text(L("Local messages", "本地消息")).tag(true)
                    }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 280)
                }
                // 直连记录没有失败或首字样本，不能由此推断节点可用率、生成速率。
                if logs.isEmpty || (showMessages && !messages.isEmpty) {
                    ForEach(messages.prefix(20)) { message in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(message.modelID).font(.callout.weight(.semibold)).lineLimit(1)
                                Text("IN \(message.inputTokens)  ·  OUT \(message.outputTokens)  ·  CR \(message.cacheReadTokens)  ·  CW \(message.cacheCreateTokens)")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let ms = message.durationMs { Text("\(ms) ms") }
                            Text(formatProxyCurrency(message.costUsd)).foregroundStyle(.orange)
                            Text(message.date, style: .relative).foregroundStyle(.secondary)
                        }.font(.caption).padding(.horizontal, 12)
                        Divider()
                    }
                } else {
                    ProxyTrafficBoard(records: logs.prefix(500).map {
                        $0.traffic(route: node.displayName, fallbackClient: "OpenCode")
                    })
                }
            }
        }
    }
}
