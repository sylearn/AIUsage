import SwiftUI

/// 代理的共同读数。总量沿用各代理原账本；波形和速率只使用带首包时间的成功记录。
private struct TrafficSummary {
    var success = 0
    var input = 0
    var output = 0
    var read = 0
    var write = 0
    var rate = OutputRate()
    var firstSum = 0.0
    var firstCount = 0
    var firstText: String { firstCount == 0 ? "—" : trafficDuration(firstSum / Double(firstCount)) }
    init(_ records: [ProxyTraffic]) {
        for item in records {
            input += item.input
            output += item.output
            read += item.read
            write += item.write
            guard item.success else { continue }
            success += 1
            rate.add(item.rate)
            if let first = item.first {
                firstSum += first
                firstCount += 1
            }
        }
    }
}

private func trafficDuration(_ milliseconds: Double) -> String {
    guard milliseconds.isFinite, milliseconds >= 0 else { return "—" }
    return milliseconds < 1000 ? String(format: "%.0f ms", milliseconds) : String(format: "%.2f s", milliseconds / 1000)
}

private struct TrafficRing: View {
    let percent: Double?
    var body: some View {
        let fraction = min(1, max(0, (percent ?? 0) / 100))
        let color: Color = fraction >= 0.9 ? .green : (fraction >= 0.5 ? .orange : .red)
        ZStack {
            Circle().stroke(.secondary.opacity(0.13), lineWidth: 4)
            Circle().trim(from: 0, to: fraction)
                .stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: percent == nil ? "minus" : (fraction >= 0.9 ? "checkmark" : "exclamationmark"))
                .font(.caption.bold()).foregroundStyle(percent == nil ? Color.secondary : color)
        }
        .frame(width: 30, height: 30)
        .accessibilityHidden(true)
    }
}

struct TrafficMetric: View {
    let label: String
    let value: String
    var tint: Color = .primary
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit().foregroundStyle(tint)
        }
        .lineLimit(1).minimumScaleFactor(0.72)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 单行概览，窄窗口自动折成两行。成功率只在有请求样本时显示。
struct ProxyOverviewBand: View {
    let nodeCount: Int
    let active: Int
    let requests: Int
    let success: Double?
    let tokens: Int
    let cost: Double
    let latest: ProxyTraffic?
    var activeLabel: String = L("Active", "已激活")
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) {
                totals
                Spacer(minLength: 12)
                if let latest { TrafficPath(item: latest, showTime: true, compact: true).fixedSize() }
            }
            VStack(alignment: .leading, spacing: 10) {
                totals
                if let latest { TrafficPath(item: latest, showTime: true, compact: true) }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppSurface.card(scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(AppStroke.card(scheme)))
    }

    private var totals: some View {
        HStack(spacing: 18) {
            total("\(active)/\(nodeCount)", activeLabel)
            total(formatCompactNumber(Double(requests)), L("requests", "请求"))
            if let success {
                total(String(format: success >= 99.95 ? "%.0f%%" : "%.1f%%", success), L("success", "成功率"),
                      tint: success >= 90 ? .primary : (success >= 50 ? .orange : .red))
            }
            total(formatCompactNumber(Double(tokens)), "tokens")
            total(formatCurrency(cost), L("cost", "费用"))
        }
        .fixedSize()
    }

    private func total(_ value: String, _ label: String, tint: Color = .primary) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(value).font(.system(size: 14, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(tint)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct TrafficPath: View {
    let item: ProxyTraffic
    var showTime = false
    /// 概览条里客户端已由页面标题说明，不再重复。
    var compact = false

    var body: some View {
        HStack(spacing: 8) {
            if showTime {
                Text(L("Latest", "最近")).font(.caption).foregroundStyle(.secondary)
                Text(item.date, style: .time).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Image(systemName: item.success ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(item.success ? Color.green : Color.red)
            if !compact {
                Text(item.client).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            Text(item.model).font(compact ? .caption.weight(.semibold) : .callout.weight(.semibold)).truncationMode(.middle)
                .layoutPriority(1).help(item.model)
            Image(systemName: "arrow.right").foregroundStyle(.tertiary)
            Text(item.route).font(.caption.weight(.medium)).truncationMode(.middle)
                .padding(.vertical, 4).padding(.horizontal, 9)
                .background(Color.teal.opacity(0.11), in: Capsule()).help(item.route)
            Spacer(minLength: 0)
            if item.rate.value != nil {
                Text(item.rate.text + " tok/s").font(.system(compact ? .caption : .callout, design: .rounded).bold())
                    .monospacedDigit().foregroundStyle(ProxyTint.speed).fixedSize()
            } else if !item.success {
                Text(item.status.map { "HTTP \($0)" } ?? L("Failed", "失败")).foregroundStyle(.red)
            }
        }
        .font(.caption2)
        .lineLimit(1)
    }
}

private struct RateTrace: View {
    let samples: [Double]
    var body: some View {
        GeometryReader { geo in
            let peak = samples.max() ?? 1
            let step = geo.size.width / CGFloat(max(samples.count - 1, 1))
            Path { path in
                for (offset, sample) in samples.enumerated() {
                    let point = CGPoint(x: CGFloat(offset) * step, y: geo.size.height * (1 - sample / peak))
                    if offset == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
            }
            .stroke(Color.teal, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        .frame(height: 30)
        .accessibilityHidden(true)
    }
}


struct ProxyTrafficBoard: View {
    let records: [ProxyTraffic]
    var showsChannels = false
    var clear: (() -> Void)? = nil
    @Environment(\.colorScheme) private var scheme
    @State private var search = ""
    @State private var failuresOnly = false
    @State private var groupByChannel = false
    @State private var selectedGroup: String?
    @State private var session: String?
    @State private var selectedID: String?
    @State private var showMore = false
    @State private var limit = 8
    @State private var confirmClear = false

    private var hasFilter: Bool { failuresOnly || !search.isEmpty || selectedGroup != nil || session != nil }
    private func groupKey(_ item: ProxyTraffic) -> String { groupByChannel ? item.route : item.model }

    var body: some View {
        let base = records.filter { item in
            if let session, item.session != session { return false }
            if failuresOnly && item.success { return false }
            return search.isEmpty || [item.route, item.model, item.alias, item.client, String((item.session ?? "").prefix(8))]
                .contains { $0.localizedCaseInsensitiveContains(search) }
        }
        let visible = base.filter { selectedGroup == nil || groupKey($0) == selectedGroup }
        VStack(alignment: .leading, spacing: 14) {
            controls
            if let session {
                Button { self.session = nil } label: {
                    Label(L("Conversation ", "会话 ") + String(session.prefix(8)), systemImage: "xmark.circle.fill")
                }.buttonStyle(.borderless)
            }
            if !visible.isEmpty { measurements(visible) }
            if !base.isEmpty { breakdown(base) }
            if visible.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: hasFilter ? "line.3.horizontal.decrease.circle" : "waveform.path.ecg")
                        .font(.title2).foregroundStyle(.secondary)
                    Text(hasFilter ? L("No matches", "没有符合条件的请求") : L("Waiting for the first completed request", "等待第一条已完成的请求"))
                    if hasFilter { Button(L("Reset filters", "重置筛选")) { reset() } }
                }
                .frame(maxWidth: .infinity, minHeight: 100)
            } else {
                Divider()
                HStack {
                    Text(L("Recent requests", "最近请求")).font(.headline)
                    Text("\(visible.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    if let selectedGroup {
                        Button { self.selectedGroup = nil } label: {
                            Label(selectedGroup, systemImage: "xmark.circle.fill").lineLimit(1).truncationMode(.middle)
                        }.buttonStyle(.borderless)
                    }
                }
                VStack(spacing: 3) {
                    ForEach(visible.prefix(limit)) { item in
                        request(item)
                    }
                    if limit < visible.count {
                        Button(L("Show more", "显示更多")) { limit += 20 }
                            .buttonStyle(.borderless).padding(.top, 8)
                    }
                }
            }
        }
        .padding(16)
        .background(AppSurface.card(scheme), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(AppStroke.card(scheme)))
        .confirmationDialog(L("Clear request history?", "清除请求记录？"), isPresented: $confirmClear) {
            Button(L("Clear", "清除"), role: .destructive) { clear?(); reset() }
            Button(L("Cancel", "取消"), role: .cancel) {}
        }
    }

    private func reset() {
        failuresOnly = false
        search = ""
        selectedGroup = nil
        session = nil
        selectedID = nil
        limit = 8
    }

    private var controls: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(L("Model, route or conversation", "搜索模型、渠道或会话"), text: $search)
                    .textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Color.primary.opacity(0.05), in: Capsule())
            Toggle(L("Failures", "仅失败"), isOn: $failuresOnly).toggleStyle(.button).tint(.red)
            if hasFilter {
                Button(L("Reset", "重置")) { reset() }.buttonStyle(.borderless)
            }
            if clear != nil {
                Button { confirmClear = true } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).help(L("Clear request history", "清除请求记录"))
            }
        }
    }

    private func measurements(_ rows: [ProxyTraffic]) -> some View {
        let stats = TrafficSummary(rows)
        let pct = Double(stats.success) * 100 / Double(rows.count)
        let points = Array(rows.lazy.compactMap { $0.rate.value }.prefix(24))
        return VStack(spacing: 12) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 7) {
                    Label(L("Output speed", "输出速率"), systemImage: "waveform.path.ecg")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(stats.rate.text).font(.system(size: 26, weight: .bold, design: .rounded))
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                        Text("tok/s").font(.callout).foregroundStyle(.secondary)
                        if points.count > 1 { RateTrace(samples: Array(points.reversed())).padding(.leading, 6) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(13)
                .background(Color.teal.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
                .help(L("Output tokens divided by time after the first chunk. The line shows the last 24 timed responses.",
                        "成功流式请求的输出量除以首包后的总时长。曲线显示最近 24 次有效测速。"))
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 10) {
                        TrafficRing(percent: pct)
                        TrafficMetric(label: L("Success", "成功率"), value: String(format: "%.1f%%", pct))
                        TrafficMetric(label: L("Avg TTFT", "平均首字"), value: stats.firstText)
                    }
                    HStack {
                        Text(L("Passed \(stats.success)", "成功 \(stats.success)"))
                        Text(L("Failed \(rows.count - stats.success)", "失败 \(rows.count - stats.success)"))
                            .foregroundStyle(rows.count > stats.success ? Color.red : Color.secondary)
                        Spacer()
                        Text(L("Timed \(stats.rate.samples)", "测速 \(stats.rate.samples)"))
                    }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) {
                TrafficMetric(label: L("Input", "输入"), value: formatCompactNumber(Double(stats.input)))
                TrafficMetric(label: L("Output", "输出"), value: formatCompactNumber(Double(stats.output)))
                TrafficMetric(label: L("Cache read", "缓存读取"), value: formatCompactNumber(Double(stats.read)))
                TrafficMetric(label: L("Cache write", "缓存写入"), value: formatCompactNumber(Double(stats.write)))
            }
            .padding(.horizontal, 12)
        }
    }


    private func breakdown(_ rows: [ProxyTraffic]) -> some View {
        let groups = Dictionary(grouping: rows, by: groupKey)
        let names = groups.keys.sorted {
            let a = groups[$0]?.count ?? 0, b = groups[$1]?.count ?? 0
            return a == b ? $0 < $1 : a > b
        }
        return VStack(spacing: 6) {
            HStack {
                Text(groupByChannel ? L("Channel performance", "渠道表现") : L("Model availability", "模型可用性"))
                    .font(.headline)
                Spacer()
                if showsChannels {
                    Picker("", selection: $groupByChannel) {
                        Text(L("Model", "模型")).tag(false)
                        Text(L("Route", "渠道")).tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 155)
                    .onChange(of: groupByChannel) { _, _ in selectedGroup = nil }
                }
                if names.count > 4 {
                    Button(showMore ? L("Collapse", "收起") : L("All \(names.count)", "全部 \(names.count)")) {
                        showMore.toggle()
                    }.buttonStyle(.borderless)
                }
            }
            ForEach(names.prefix(showMore ? names.count : 4), id: \.self) { name in
                let items = groups[name] ?? []
                let stats = TrafficSummary(items)
                let ratio = Double(stats.success) / Double(max(1, items.count))
                let tint: Color = ratio >= 0.9 ? .green : (ratio >= 0.5 ? .orange : .red)
                Button {
                    selectedGroup = selectedGroup == name ? nil : name
                    limit = 8
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(name).font(.callout.weight(.medium)).truncationMode(.middle).lineLimit(1)
                            ProgressView(value: ratio).progressViewStyle(.linear).tint(tint).controlSize(.small)
                        }
                        Text("\(items.count)").font(.caption).foregroundStyle(.secondary).frame(minWidth: 30)
                        Text("TTFT " + stats.firstText).font(.caption).foregroundStyle(.secondary)
                            .frame(width: 93, alignment: .trailing)
                        Text(stats.rate.value == nil ? "—" : stats.rate.text + " tok/s")
                            .frame(width: 86, alignment: .trailing).foregroundStyle(.teal)
                        Text(String(format: "%.1f%%", ratio * 100)).foregroundStyle(tint).frame(width: 58, alignment: .trailing)
                    }
                    .font(.callout.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(selectedGroup == name ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.025),
                                in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(name + " · " + L("Filter requests", "筛选请求"))
                .accessibilityAddTraits(selectedGroup == name ? .isSelected : [])
            }
        }
    }

    private func request(_ item: ProxyTraffic) -> some View {
        let expanded = selectedID == item.id
        return VStack(alignment: .leading, spacing: 9) {
            Button {
                selectedID = expanded ? nil : item.id
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    TrafficPath(item: item)
                    HStack(spacing: 9) {
                        Text(item.date, format: .dateTime.hour().minute().second())
                        if let key = item.session { Text("#" + String(key.prefix(8))) }
                        Text("↑ \(item.input)  ↓ \(item.output)")
                        Spacer()
                        if let cost = item.cost { Text(formatCurrency(cost)) }
                        if let first = item.first { Text("TTFT " + trafficDuration(first)) }
                        Text(trafficDuration(item.duration))
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    }
                    .monospacedDigit().font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
            if expanded {
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                    GridRow {
                        Text(L("Requested → upstream", "请求 → 上游")).foregroundStyle(.secondary)
                        Text(item.alias == item.model ? item.model : "\(item.alias) → \(item.model)")
                    }
                    GridRow {
                        Text(L("Channel", "实际渠道")).foregroundStyle(.secondary)
                        Text(item.route).textSelection(.enabled)
                    }
                    GridRow {
                        Text(L("Cache read / write", "缓存读取 / 写入")).foregroundStyle(.secondary)
                        Text("\(item.read) / \(item.write)").monospacedDigit()
                    }
                    if item.rate.value == nil, item.success {
                        GridRow {
                            Text(L("Output speed", "输出速率")).foregroundStyle(.secondary)
                            Text(L("No usable stream timing or output", "缺少有效的流式计时或输出量"))
                        }
                    }
                }
                .font(.callout)
                if let diagnostic = item.diagnostic, !item.success {
                    Text(diagnostic).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                }
                if let key = item.session {
                    Button {
                        session = session == key ? nil : key
                        failuresOnly = false
                        selectedGroup = nil
                        search = ""
                        limit = 8
                    } label: {
                        Label(session == key ? L("All conversations", "查看全部会话") : L("Follow this conversation", "追踪此会话"), systemImage: "bubble.left.and.bubble.right")
                    }.buttonStyle(.borderless)
                }
            }
        }
        .padding(10)
        .background((expanded ? Color.accentColor : (item.success ? Color.primary : Color.red))
            .opacity(expanded ? 0.09 : (item.success ? 0.025 : 0.055)), in: RoundedRectangle(cornerRadius: 11))
    }
}


struct ProxyLedger: View {
    let requests: Int
    let input: Int
    let output: Int
    let read: Int
    let write: Int
    let cost: Double
    let successes: Int?
    let first: Double?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let eligible = input + read + write
        VStack(spacing: 12) {
            HStack {
                Text(L("Usage totals", "累计用量")).font(.headline)
                Spacer()
                if let successes {
                    Text(L("\(requests) requests", "\(requests) 次请求"))
                    Text(L("\(successes) passed", "成功 \(successes)")).foregroundStyle(.green)
                    Text(L("\(requests - successes) failed", "失败 \(requests - successes)"))
                        .foregroundStyle(requests == successes ? Color.secondary : Color.red)
                } else {
                    Text(L("\(requests) requests", "\(requests) 次请求"))
                }
            }
            .font(.caption.monospacedDigit())
            HStack(spacing: 16) {
                TrafficMetric(label: L("Est. cost", "预估费用"), value: formatCurrency(cost))
                TrafficMetric(label: L("Cache hit", "缓存命中"), value: eligible > 0 ? String(format: "%.1f%%", 100 * Double(read) / Double(eligible)) : "—")
                if let first { TrafficMetric(label: L("Avg TTFT", "平均首字"), value: trafficDuration(first)) }
                TrafficMetric(label: L("Input", "输入"), value: formatCompactNumber(Double(input)))
                TrafficMetric(label: L("Output", "输出"), value: formatCompactNumber(Double(output)))
            }
            HStack(spacing: 12) {
                Label(L("Cache read", "缓存读取") + "  " + formatCompactNumber(Double(read)), systemImage: "arrow.down.doc")
                Label(L("Cache write", "缓存写入") + "  " + formatCompactNumber(Double(write)), systemImage: "square.and.arrow.down")
                Spacer()
            }.font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .background(AppSurface.card(scheme), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(AppStroke.card(scheme)))
    }
}
