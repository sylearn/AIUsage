import QuotaBackend
import SwiftUI

extension SettingsView {
    /// 三种状态各一条，改设置时当场能看到变化。
    var quotaIndicatorPreview: some View {
        let now = Date()
        func sample(_ remaining: Double, hours: Double) -> QuotaPace {
            QuotaPace(remaining: remaining, resetAt: now.addingTimeInterval(hours * 3_600), duration: 5 * 3_600, now: now)
        }
        return VStack(spacing: 12) {
            ForEach(Array([(sample(63, hours: 2.3), L("Enough", "够用")), (sample(42, hours: 3), L("Running fast", "偏快")),
                           (sample(19, hours: 2.7), L("Runs out early", "会提前用完"))].enumerated()), id: \.offset) { _, item in
                HStack(spacing: 12) {
                    PacePercent(pace: item.0).frame(width: 40, alignment: .trailing)
                    PaceMeter(pace: item.0).frame(maxWidth: 260)
                    Text(item.1).font(AppFont.note).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
            }
        }
        .environment(\.quotaShowsUsed, settings.quotaIndicatorMetric == .used)
    }
}
