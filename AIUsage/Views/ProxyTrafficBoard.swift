import QuotaBackend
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

/// 单行概览，窄窗口自动折成两行。成功率只在有请求样本时显示。
struct ProxyOverviewBand: View {
    let nodeCount: Int
    let active: Int
    let requests: Int
    let success: Double?
    /// 输入里来自缓存的百分比。
    var cache: Double?
    let tokens: Int
    let cost: Double
    let latest: ProxyTraffic?
    /// 有说明时，没有成功率也留着这一格，悬停能看到原因。
    var successNote: String?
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
                      tint: success >= 90 ? .primary : (success >= 50 ? .orange : .red)).help(successNote ?? "")
            } else if let successNote {
                total("—", L("success", "成功率")).help(successNote)
            }
            if let cache {
                total(String(format: "%.0f%%", cache), L("cached", "缓存命中")).help(L("Share of input read from the cache", "输入里从缓存读取的比例"))
            } else if successNote != nil {
                total("—", L("cached", "缓存命中")).help(L("Share of input read from the cache", "输入里从缓存读取的比例"))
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

/// 最近几次有效测速的走势。
private struct RateTrace: View {
    let samples: [Double]

    var body: some View {
        Canvas { context, size in
            guard samples.count > 1, let low = samples.min(), let high = samples.max() else { return }
            let span = max(high - low, high * 0.1, 1), step = size.width / CGFloat(samples.count - 1)
            var line = Path()
            for (index, sample) in samples.enumerated() {
                let point = CGPoint(x: CGFloat(index) * step, y: 2 + (size.height - 4) * (1 - (sample - low) / span))
                if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            context.stroke(line, with: .color(AppSignal.meter), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Board

/// 请求记录：总体表现、按模型或账号对比、逐条记录。网关和各代理页共用。
struct ProxyTrafficBoard: View, Equatable {
    let records: [ProxyTraffic]
    /// 网关里一个模型可能由好几个账号提供，这时可以改按账号对比。
    var showsChannels = false
    var clear: (() -> Void)? = nil
    @State private var search = ""
    @State private var failuresOnly = false
    @State private var groupByChannel = false
    @State private var selectedGroup: String?
    @State private var session: String?
    @State private var selectedID: String?
    @State private var showMore = false
    @State private var limit = 12
    @State private var confirmClear = false
    @State private var width: CGFloat = 560

    /// 记录只会在开头增加，比较两端就知道变没变。
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.records.count == b.records.count && a.records.first?.id == b.records.first?.id && a.records.last?.id == b.records.last?.id && a.showsChannels == b.showsChannels
    }

    private var hasFilter: Bool { failuresOnly || !search.isEmpty || selectedGroup != nil || session != nil }
    private func groupKey(_ item: ProxyTraffic) -> String { groupByChannel ? item.route : item.model }

    var body: some View {
        let base = records.filter { item in
            if let session, item.session != session { return false }
            if failuresOnly && item.success { return false }
            return search.isEmpty || [item.route, item.model, item.alias, item.client, String((item.session ?? "").prefix(8))]
                .contains { $0.localizedCaseInsensitiveContains(search) }
        }
        let visible = selectedGroup == nil ? base : base.filter { groupKey($0) == selectedGroup }
        VStack(alignment: .leading, spacing: 14) {
            // 量工具栏而不是整块内容：表格放不下时，整块的宽度会一直偏大，再也缩不回来。
            toolbar.frame(maxWidth: .infinity).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            if visible.isEmpty {
                VStack(spacing: 12) {
                    PanelPlaceholder(icon: hasFilter ? "magnifyingglass" : "waveform.path.ecg",
                                     title: hasFilter ? L("Nothing matches", "没有符合条件的请求") : L("Waiting for the first request", "等待第一条请求"),
                                     message: hasFilter ? L("Change the search or the filter.", "换个关键词或筛选条件。") : L("Finished requests appear here.", "请求完成后会显示在这里。"))
                    if hasFilter { Button(L("Show everything", "显示全部")) { reset() }.buttonStyle(AppButtonStyle()) }
                }
                .appPanel()
            } else {
                summary(visible)
                breakdown(base)
                requests(visible)
            }
        }
        .confirmationDialog(L("Clear these records?", "清除这些记录？"), isPresented: $confirmClear) {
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
        limit = 12
    }

    // MARK: Toolbar

    private var toolbar: some View {
        let failed = records.count { !$0.success }
        return HStack(spacing: 10) {
            AppSearchField(prompt: showsChannels ? L("Model, account or client", "搜索模型、账号或客户端") : L("Model or client", "搜索模型或客户端"), text: $search, hasShortcut: showsChannels)
                .frame(minWidth: 120, idealWidth: 250, maxWidth: 250)
            AppSegmented(segments: [.init(value: false, title: L("All", "全部"), count: records.count),
                                    .init(value: true, title: L("Failed", "失败"), count: failed, countTint: failed > 0 ? AppSignal.short : nil)], selection: $failuresOnly)
            if let session { chip(L("Session ", "会话 ") + session.prefix(8)) { self.session = nil } }
            if let selectedGroup { chip(selectedGroup) { self.selectedGroup = nil } }
            Spacer(minLength: 0)
            if clear != nil {
                Button { confirmClear = true } label: { Image(systemName: "trash") }.buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true))
                    .help(L("Clear records", "清除记录")).accessibilityLabel(L("Clear records", "清除记录"))
            }
        }
    }

    private func chip(_ title: String, remove: @escaping () -> Void) -> some View {
        Button(action: remove) {
            HStack(spacing: 5) { Text(title).lineLimit(1).truncationMode(.middle).frame(maxWidth: 180); Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
        }
        .buttonStyle(AppButtonStyle(kind: .tinted, isCompact: true)).fixedSize().help(L("Clear this filter", "取消这个筛选"))
    }

    // MARK: Summary

    private func summary(_ rows: [ProxyTraffic]) -> some View {
        let stats = TrafficSummary(rows), success = Double(stats.success) * 100 / Double(max(1, rows.count))
        let speeds = Array(rows.lazy.compactMap { $0.rate.value }.prefix(40).reversed())
        return HStack(alignment: .bottom, spacing: 28) {
            HStack(alignment: .bottom, spacing: 14) {
                StatFigure(title: L("Output speed", "输出速度"), value: stats.rate.value == nil ? "—" : stats.rate.text + " tok/s", isHero: true)
                if speeds.count > 1, width > 760 { RateTrace(samples: speeds).frame(width: 120, height: 32).padding(.bottom, 4) }
            }
            .help(L("Output tokens divided by the time after the first token. The line shows the last 40 timed replies.", "输出 Token 除以首字之后的时间。曲线是最近 40 次有效测速。"))
            StatFigure(title: L("Success", "成功率"), value: Self.percent(success), tint: success < 90 ? AppSignal.short : nil)
            StatFigure(title: L("First token", "首字时间"), value: stats.firstText)
            StatFigure(title: L("Input", "输入"), value: formatCompactNumber(Double(stats.input)))
            StatFigure(title: L("Output", "输出"), value: formatCompactNumber(Double(stats.output)))
            if width > 700 { StatFigure(title: L("Cached", "缓存读取"), value: formatCompactNumber(Double(stats.read))) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .appPanel()
    }

    private static func percent(_ value: Double) -> String { String(format: value >= 99.95 || value == 0 ? "%.0f%%" : "%.1f%%", value) }

    // MARK: Breakdown

    private func breakdown(_ rows: [ProxyTraffic]) -> some View {
        let groups = Dictionary(grouping: rows, by: groupKey).sorted { $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count }
        let peak = Double(groups.first?.value.count ?? 1), shown = showMore ? groups : Array(groups.prefix(5))
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                if showsChannels {
                    AppSegmented(segments: [.init(value: false, title: L("By model", "按模型")), .init(value: true, title: L("By account", "按账号"))],
                                 selection: Binding(get: { groupByChannel }, set: { groupByChannel = $0; selectedGroup = nil }))
                } else {
                    Text(L("By model", "按模型")).font(AppFont.bodyStrong)
                }
                Spacer(minLength: 12)
                Group {
                    column(L("Requests", "请求"), 64); column(L("Success", "成功率"), 72)
                    if width > 620 { column(L("First token", "首字"), 82) }
                    column(L("Speed", "速度"), 104)
                }
                .font(AppFont.note).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).padding(.bottom, 8)
            ForEach(shown, id: \.key) { name, items in
                let stats = TrafficSummary(items), success = Double(stats.success) * 100 / Double(items.count)
                TrafficTableRow(isSelected: selectedGroup == name, action: { selectedGroup = selectedGroup == name ? nil : name; limit = 12 }) {
                    Text(name).font(AppFont.body).lineLimit(1).truncationMode(.middle).frame(maxWidth: 300, alignment: .leading).help(name)
                    ShareBar(fraction: Double(items.count) / peak, tint: AppSignal.meter).frame(minWidth: 40, maxWidth: 220, minHeight: 8, maxHeight: 8).padding(.leading, 12)
                    Spacer(minLength: 12)
                    column("\(items.count)", 64)
                    column(Self.percent(success), 72).foregroundStyle(success < 90 ? AppSignal.short : .primary)
                    if width > 620 { column(stats.firstText, 82).foregroundStyle(.secondary) }
                    column(stats.rate.value == nil ? "—" : stats.rate.text + " tok/s", 104)
                }
            }
            if groups.count > 5 {
                Button(showMore ? L("Show fewer", "收起") : L("Show all \(groups.count)", "显示全部 \(groups.count) 个")) { showMore.toggle() }
                    .buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).padding(.top, 4)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 14)
        .appPanel()
    }

    private func column(_ text: String, _ width: CGFloat) -> some View {
        Text(text).font(AppFont.number(13, weight: .medium)).lineLimit(1).frame(width: width, alignment: .trailing)
    }

    // MARK: Requests

    private func requests(_ rows: [ProxyTraffic]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(L("Requests", "请求记录")).font(AppFont.bodyStrong)
                Text("\(rows.count)").font(AppFont.number(12, weight: .medium)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10).padding(.bottom, 8)
            ForEach(rows.prefix(limit)) { item in
                TrafficTableRow(isSelected: selectedID == item.id, action: { selectedID = selectedID == item.id ? nil : item.id }) {
                    Circle().fill(item.success ? AppSignal.good : AppSignal.short).frame(width: 7, height: 7).accessibilityLabel(item.success ? L("Succeeded", "成功") : L("Failed", "失败"))
                    Text(clock(item.date)).font(AppFont.number(12, weight: .regular)).foregroundStyle(.secondary).frame(width: 62, alignment: .leading).padding(.leading, 8)
                    Text(item.model).font(AppFont.body).lineLimit(1).truncationMode(.middle).frame(maxWidth: 230, alignment: .leading).help(item.model)
                    if width > 560 {
                        Text(showsChannels ? "\(item.client) → \(item.route)" : item.client).font(AppFont.note).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).padding(.leading, 12)
                    }
                    Spacer(minLength: 12)
                    if item.success {
                        if width > 700 { column("↑ \(formatCompactNumber(Double(item.input)))  ↓ \(formatCompactNumber(Double(item.output)))", 130).foregroundStyle(.secondary) }
                        column(trafficDuration(item.duration), 72).foregroundStyle(.secondary)
                        column(item.rate.value == nil ? "—" : item.rate.text + " tok/s", 104)
                    } else {
                        Text(item.status.map { "HTTP \($0)" } ?? L("Failed", "失败")).font(AppFont.number(13, weight: .medium)).foregroundStyle(AppSignal.short)
                    }
                }
                if selectedID == item.id { detail(item) }
            }
            if limit < rows.count {
                Button(L("Show more", "显示更多")) { limit += 30 }.buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).padding(.top, 4)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 14)
        .appPanel()
    }

    private func clock(_ date: Date) -> String { DateFormat.string(from: date, format: "HH:mm:ss") }

    private func detail(_ item: ProxyTraffic) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                fact(L("Asked for", "请求的模型"), item.alias == item.model ? item.model : "\(item.alias) → \(item.model)")
                fact(showsChannels ? L("Answered by", "由谁提供") : L("Node", "节点"), item.route)
                if item.success {
                    fact(L("First token", "首字时间"), item.first.map(trafficDuration) ?? L("Not a streamed reply", "不是流式回复"))
                    fact(L("Cache read / write", "缓存读取 / 写入"), "\(formatNumber(item.read)) / \(formatNumber(item.write))")
                }
                if let cost = item.cost { fact(L("Cost", "费用"), formatCurrency(cost)) }
            }
            .font(AppFont.note)
            if let diagnostic = item.diagnostic, !item.success {
                Text(diagnostic).font(AppFont.note).foregroundStyle(AppSignal.short).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let key = item.session {
                Button(session == key ? L("Show all sessions", "显示全部会话") : L("Show only this session", "只看这个会话")) {
                    let next = session == key ? nil : key
                    reset()
                    session = next
                }
                .buttonStyle(AppButtonStyle(isCompact: true))
            }
        }
        .padding(.leading, 25).padding(.trailing, 10).padding(.top, 6).padding(.bottom, 14)
    }

    private func fact(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
        }
    }
}

/// 表格里的一行，整行可点。
private struct TrafficTableRow<Content: View>: View {
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) { content() }
                .padding(.horizontal, 10).frame(height: 32)
                .background(isSelected ? AppSurface.selection(scheme) : Color.primary.opacity(hovered ? 0.035 : 0), in: RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}


/// 节点的累计用量，来自各代理自己的账本。
struct ProxyLedger: View {
    let requests: Int
    let input: Int
    let output: Int
    let read: Int
    let write: Int
    let cost: Double
    let successes: Int?
    /// 已经算好的成功率；没有时用 successes / requests。
    var success: Double?
    let first: Double?
    /// 有就在右上角显示刷新按钮。
    var refresh: (() -> Void)?
    var isRefreshing = false

    var body: some View {
        let eligible = input + read + write
        HStack(alignment: .bottom, spacing: 28) {
            StatFigure(title: L("Cost so far", "累计费用"), value: formatCurrency(cost), isHero: true)
            StatFigure(title: L("Requests", "请求"), value: formatNumber(requests))
            if let share = success ?? successes.flatMap({ requests > 0 ? Double($0) * 100 / Double(requests) : nil }) {
                StatFigure(title: L("Success", "成功率"), value: String(format: share >= 99.95 ? "%.0f%%" : "%.1f%%", share), tint: share < 90 ? AppSignal.short : nil)
            }
            if let first { StatFigure(title: L("First token", "首字时间"), value: trafficDuration(first)) }
            StatFigure(title: L("Input", "输入"), value: formatCompactNumber(Double(input)))
            StatFigure(title: L("Output", "输出"), value: formatCompactNumber(Double(output)))
            StatFigure(title: L("Cache hits", "缓存命中"), value: eligible > 0 ? String(format: "%.0f%%", 100 * Double(read) / Double(eligible)) : "—")
                .help(L("Read \(formatNumber(read)), written \(formatNumber(write))", "读取 \(formatNumber(read))，写入 \(formatNumber(write))"))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .topTrailing) {
            if isRefreshing {
                ProgressView().controlSize(.small).padding(12)
            } else if let refresh {
                Button(action: refresh) { Image(systemName: "arrow.clockwise") }.buttonStyle(AppButtonStyle(kind: .quiet, isCompact: true)).padding(6)
                    .help(L("Read again", "重新读取")).accessibilityLabel(L("Read again", "重新读取"))
            }
        }
        .appPanel()
    }
}
