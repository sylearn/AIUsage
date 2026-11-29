import SwiftUI

// MARK: - Model Compare Selection
// 趋势排名与 sparkline 数据已由 StatsPageModel 在后台预先算好（StatsScopeData.trendByCost / trendByTokens），
// 这里只保留详情表「对比」勾选的交互。

extension ProxyStatsView {

    func toggleModel(_ model: String) {
        if selectedModels.contains(model) {
            selectedModels.remove(model)
        } else {
            selectedModels.insert(model)
        }
    }
}
