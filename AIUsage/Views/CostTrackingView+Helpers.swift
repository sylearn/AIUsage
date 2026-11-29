import SwiftUI

// MARK: - CostTimelinePoint Extensions

extension CostTimelinePoint {
    nonisolated var date: Date { BucketDateParser.parse(bucket) }

    nonisolated var resolvedDate: Date? { BucketDateParser.parseOptional(bucket) }
}
