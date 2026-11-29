import SwiftUI

// MARK: - Model Colors
// 模型配色按近 30 天趋势排名分配（StatsPageModel 已在后台排好），饼图、图例与详情表共用同一映射；
// 不在排名里的模型由 StatsModelInsights 按名字哈希取稳定色。

extension ProxyStatsView {

    func buildModelColorMap(from rankedModels: [String]) -> [String: Color] {
        let palette = StatsModelInsights.palette
        var map: [String: Color] = [:]
        for (idx, model) in rankedModels.enumerated() {
            map[model] = palette[idx % palette.count]
        }
        return map
    }
}
