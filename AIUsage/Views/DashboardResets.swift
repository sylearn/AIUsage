import QuotaBackend
import SwiftUI

/// 接下来 12 小时里，哪些额度什么时候恢复、能回来多少。
struct DashboardResets: View {
    @ObservedObject private var model = AccountsModel.shared
    @State private var width: CGFloat = 0
    @Environment(\.colorScheme) private var scheme

    private static let hours = 12.0
    private static let rowHeight: CGFloat = 31
    private static let rows = 4

    private struct Event: Identifiable {
        let id: String
        let account: AccountSnapshot
        let window: String
        let date: Date
        let gain: Int
        var x: CGFloat = 0
        var width: CGFloat = 0
        var row = 0
        var flips = false
    }

    var body: some View {
        let now = Date(), all = events(now: now)
        let (placed, hiddenCount) = Self.place(all.filter { $0.date.timeIntervalSince(now) <= Self.hours * 3_600 }, now: now, width: width)
        VStack(alignment: .leading, spacing: AppSpace.m) {
            HStack(spacing: AppSpace.s) {
                Text(L("Quota coming back", "额度恢复")).font(AppFont.bodyStrong).accessibilityAddTraits(.isHeader)
                Text(L("next 12 hours", "接下来 12 小时")).font(AppFont.note).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if hiddenCount > 0 { Text(L("\(hiddenCount) more", "另有 \(hiddenCount) 个")).font(AppFont.note).foregroundStyle(.tertiary) }
            }
            ZStack(alignment: .topLeading) {
                Color.clear
                if placed.isEmpty { empty(next: all.first, now: now) } else { ForEach(placed) { chip($0) } }
                axis(now: now)
            }
            .frame(height: Self.rowHeight * CGFloat(Self.rows) + 26)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .appPanel()
    }

    private var baseline: CGFloat { Self.rowHeight * CGFloat(Self.rows) + 5 }

    private func chip(_ event: Event) -> some View {
        let y = CGFloat(event.row) * Self.rowHeight, left = event.flips ? event.x - event.width : event.x
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(AppStroke.subtle(scheme)).frame(width: 1, height: max(0, baseline - y - 26)).offset(x: event.x, y: y + 26).allowsHitTesting(false)
            Button { model.reveal(event.account.id) } label: {
                HStack(spacing: 6) {
                    ProviderIconView(event.account.providerId, size: 14)
                    Text(event.account.name).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    Text("+\(event.gain)%").font(AppFont.number(12)).foregroundStyle(event.gain >= 60 ? AppSignal.good : .secondary)
                }
                .padding(.leading, 6).padding(.trailing, 9).frame(width: event.width, height: 26, alignment: .leading)
                .background(scheme == .dark ? Color.white.opacity(0.07) : AppSurface.elevated(scheme), in: shape)
                .overlay(shape.strokeBorder(AppStroke.card(scheme)))
                .contentShape(shape)
            }
            .buttonStyle(.plain)
            .offset(x: left, y: y)
            .help("\(event.account.providerTitle) · \(event.account.name)\n\(event.window) · \(event.date.formatted(date: .omitted, time: .shortened))")
        }
    }

    private func axis(now: Date) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(AppStroke.card(scheme)).frame(height: 1).offset(y: baseline)
            Circle().fill(AppAccent.control(scheme)).frame(width: 7, height: 7).offset(y: baseline - 3)
            Text(L("Now", "现在")).offset(y: baseline + 7)
            ForEach(Self.ticks(now: now), id: \.self) { date in
                Text(date.formatted(.dateTime.hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits))).monospacedDigit().fixedSize()
                    .frame(width: 60).offset(x: Self.position(date, now: now, width: width) - 30, y: baseline + 7)
            }
        }
        .font(AppFont.tick).foregroundStyle(.secondary).allowsHitTesting(false)
    }

    private func empty(next: Event?, now: Date) -> some View {
        Text(next.map { L("Nothing resets in the next 12 hours. Next: \($0.account.name) in \(PaceText.span($0.date.timeIntervalSince(now))).",
                          "接下来 12 小时没有额度恢复。最近的是 \($0.account.name)，\(PaceText.span($0.date.timeIntervalSince(now)))后。") }
             ?? L("Reset times appear here once an account reports them.", "账号有恢复时间后会显示在这里。"))
            .font(AppFont.note).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: baseline - 10)
    }

    // MARK: Layout

    /// 回来不到 5% 的不值得等，不列。
    private func events(now: Date) -> [Event] {
        model.groups.flatMap(\.accounts).flatMap { account in
            account.windows.compactMap { window -> Event? in
                guard let pace = window.pace, let date = pace.resetAt, date > now, pace.remaining <= 95 else { return nil }
                return Event(id: account.id + window.id, account: account, window: window.label, date: date, gain: Int((100 - pace.remaining).rounded()))
            }
        }
        .sorted { $0.date < $1.date }
    }

    /// 从左到右放进第一条放得下的行；放不下时先保住回来得多的。
    private static func place(_ events: [Event], now: Date, width: CGFloat) -> (placed: [Event], hidden: Int) {
        guard width > 0 else { return ([], 0) }
        var chosen = events
        while true {
            var ends = Array(repeating: -CGFloat.infinity, count: rows), result: [Event] = [], failed = false
            for var event in chosen {
                event.x = position(event.date, now: now, width: width)
                let text = (event.account.name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width
                event.width = min(170, ceil(text) + 72)
                event.flips = event.x + event.width > width
                let left = event.flips ? event.x - event.width : event.x
                guard let row = ends.firstIndex(where: { $0 + 6 <= left }) else { failed = true; break }
                event.row = row
                ends[row] = left + event.width
                result.append(event)
            }
            if !failed { return (result, events.count - result.count) }
            guard let least = chosen.indices.min(by: { chosen[$0].gain < chosen[$1].gain }) else { return ([], events.count) }
            chosen.remove(at: least)
        }
    }

    private static func position(_ date: Date, now: Date, width: CGFloat) -> CGFloat {
        width * min(1, max(0, date.timeIntervalSince(now) / (hours * 3_600)))
    }

    /// 每两小时一个整点，离「现在」太近的不画。
    private static func ticks(now: Date) -> [Date] {
        let calendar = Calendar.current
        guard let hour = calendar.dateInterval(of: .hour, for: now)?.end else { return [] }
        return (0..<12).compactMap { calendar.date(byAdding: .hour, value: $0, to: hour) }
            .filter { calendar.component(.hour, from: $0) % 2 == 1 && $0.timeIntervalSince(now) > 4_200 && $0.timeIntervalSince(now) < (hours - 0.4) * 3_600 }
    }
}
