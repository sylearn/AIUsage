import Foundation
import QuotaBackend

/// 给 DeepSeek Harness 用过的模型补上单价。Harness 的日志只记 token，不记金额；
/// 价格取自 models.dev，存进本机价目表，之后的费用都按它估算。没有用过 Harness 时不联网。
@MainActor
enum HarnessPricing {
    private static var lastCheck = Date.distantPast

    /// 返回价目表有没有变化。
    static func update(now: Date = Date()) async -> Bool {
        let (routes, book) = await Task.detached(priority: .utility) { (HarnessPriceBook.routes(), HarnessPriceBook.load()) }.value
        guard !routes.isEmpty else { return false }
        // 有模型还没价格时每小时再试一次，否则一天核对一次有没有调价。
        let interval: TimeInterval = routes.allSatisfy(book.hasPrice) ? 86_400 : 3_600
        guard now.timeIntervalSince(lastCheck) >= interval, let catalog = try? await ModelsDevPricingService.catalog() else { return false }
        lastCheck = now

        let day = Calendar.current.dateComponents([.year, .month, .day], from: now)
        let today = String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
        var updated = book
        for (provider, group) in Dictionary(grouping: routes, by: \.provider) {
            let prices = ModelsDevPricingService.pricingMap(models: group.map(\.model), upstreamBaseURL: address(of: provider), in: catalog)
            for route in group {
                guard let price = prices[route.model] else { continue }
                updated.record(.init(from: today, input: price.inputPerMillion, output: price.outputPerMillion,
                                     cacheRead: price.cacheReadPerMillion, cacheWrite: price.cacheCreatePerMillion), for: route)
            }
        }
        guard updated != book else { return false }
        return (try? updated.save()) != nil
    }

    /// 同名模型在各家价格不同，按来源的接口地址认准是哪一家。
    private static func address(of provider: String) -> String? {
        if provider.hasPrefix("deepseek") { return "https://api.deepseek.com" }
        let id = provider.replacingOccurrences(of: "aiusage-", with: "").uppercased()
        return APIProviderStore.shared.providers.first { $0.id.uppercased() == id }?.baseURL
    }
}
