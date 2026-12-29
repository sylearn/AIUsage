import QuotaBackend
import SwiftUI

/// 今天和本月花了多少，加最近 14 天的走势。展开后按客户端列出。
/// 数据是各客户端的本地账本（costSummary），口径与用量统计一致：订阅渠道没有单独费用，只计 Tokens。
struct MenuBarCostSection: View {
    let openStats: () -> Void
    @ObservedObject private var refresh = ProviderRefreshCoordinator.shared
    @ObservedObject private var settings = AppSettings.shared
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    private struct Row: Identifiable {
        let id: String
        let title: String
        let icon: String
        let summary: CostSummary
        var tint: Color { StatsDataAdapter.SourceFamily(costSource: id)?.textTint ?? .primary }
    }

    private static let sources = [("codex-cost", "Codex", "codex"), ("claude", "Claude", "claude"),
                                  ("opencode", "OpenCode", "opencode"), ("harness-cost", "Harness", "dsh"),
                                  ("pi-cost", "Pi", "pi"), ("openclaw-cost", "OpenClaw", "openclaw"), ("hermes-cost", "Hermes", "hermes"),
                                  ("antigravity-cost", "Antigravity", "antigravity")]

    var body: some View {
        let rows = rows
        if !rows.isEmpty {
            VStack(spacing: 0) {
                Button { withAnimation(PanelMotion.resize) { settings.menuBarCostExpanded.toggle() } } label: { summary(rows) }
                    .buttonStyle(.plain)
                    .accessibilityValue(settings.menuBarCostExpanded ? L("Expanded", "已展开") : L("Collapsed", "已收起"))
                if settings.menuBarCostExpanded { table(rows) }
            }
            .modifier(PanelReveal())
            .padding(.horizontal, 6)
            .overlay(alignment: .top) { Divider().padding(.horizontal, 16) }
        }
    }

    private func summary(_ rows: [Row]) -> some View {
        HStack(spacing: 10) {
            Text(L("Today", "今天")).font(AppFont.note).foregroundStyle(.secondary)
            Text(formatCurrencyCompact(rows.reduce(0) { $0 + ($1.summary.today?.usd ?? 0) })).font(AppFont.number(14))
            Text(L("Month ", "本月 ") + formatCurrencyCompact(rows.reduce(0) { $0 + ($1.summary.month?.usd ?? 0) }))
                .font(AppFont.note).monospacedDigit().foregroundStyle(.secondary)
            Spacer(minLength: 4)
            MiniBars(values: recentDays(rows), highlight: AppAccent.control(scheme)).frame(width: 78, height: 20)
        }
        .lineLimit(1).padding(.horizontal, 10).frame(height: 44)
        .background(Color.primary.opacity(hovered ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .contentShape(Rectangle()).onHover { hovered = $0 }
    }

    private func table(_ rows: [Row]) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 7) {
            GridRow {
                Button(L("Open Usage Stats", "打开用量统计"), action: openStats).buttonStyle(.plain).foregroundStyle(AppAccent.control(scheme)).gridColumnAlignment(.leading)
                Text(L("Today", "今天")); Text(L("Month", "本月")); Text(L("Month tokens", "本月 Tokens"))
            }
            .font(AppFont.tick).foregroundStyle(.secondary)
            ForEach(rows) { row in
                GridRow {
                    HStack(spacing: 7) { ProviderIconView(row.icon, size: 14); Text(row.title).font(AppFont.note).lineLimit(1) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(formatCurrencyCompact(row.summary.today?.usd ?? 0)).font(AppFont.number(12)).foregroundStyle(row.tint)
                    Text(formatCurrencyCompact(row.summary.month?.usd ?? 0)).font(AppFont.number(12)).foregroundStyle(row.tint)
                    Text(row.summary.month?.tokens.flatMap { $0 > 0 ? formatCompactNumber(Double($0)) : nil } ?? "—")
                        .font(AppFont.number(12, weight: .medium)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 10).padding(.top, 2).padding(.bottom, 11)
    }

    private var rows: [Row] {
        let hidden = AgentVisibility.hiddenCostProviderIds(hidden: settings.hiddenStatisticsSections)
        let providers = AppState.shared.localCostProviders(from: refresh.providers)
        return Self.sources.compactMap { id, title, icon in
            guard !hidden.contains(id), let summary = providers.first(where: { $0.baseProviderId == id })?.costSummary else { return nil }
            return Row(id: id, title: title, icon: icon, summary: summary)
        }
    }

    private func recentDays(_ rows: [Row]) -> [Double] {
        let days = (0..<14).reversed().map { DateFormat.string(from: Date().addingTimeInterval(-Double($0) * 86_400), format: "yyyy-MM-dd") }
        var totals: [String: Double] = [:]
        for point in rows.flatMap({ $0.summary.timeline?.daily.suffix(20) ?? [] }) { totals[String(point.bucket.prefix(10)), default: 0] += point.usd }
        return days.map { totals[$0] ?? 0 }
    }
}

/// 很小的柱状走势，最后一根是今天。一次画完，不为每根柱子建视图。
struct MiniBars: View {
    let values: [Double]
    let highlight: Color

    var body: some View {
        Canvas { context, size in
            guard let peak = values.max(), peak > 0 else { return }
            let gap: CGFloat = 2, width = (size.width - gap * CGFloat(values.count - 1)) / CGFloat(values.count)
            for (index, value) in values.enumerated() {
                let height = max(1.5, size.height * value / peak)
                let bar = Path(roundedRect: CGRect(x: CGFloat(index) * (width + gap), y: size.height - height, width: width, height: height), cornerRadius: 1)
                context.fill(bar, with: .color(index == values.count - 1 ? highlight : .secondary.opacity(0.45)))
            }
        }
        .accessibilityHidden(true)
    }
}
