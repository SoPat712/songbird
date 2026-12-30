import Foundation

/// What ends a paged list: nothing, a More… row that loads the next page into it, or a More… row that opens
/// the rest in a new list because this one reached the car's item limit.
public enum CarPlayPageEnd: Equatable, Sendable {
    case none, more, continued
}

public struct CarPlayPageLayout: Equatable, Sendable {
    /// Rows shown before the end row.
    public let visibleCount: Int
    public let end: CarPlayPageEnd

    public init(visibleCount: Int, end: CarPlayPageEnd) {
        self.visibleCount = visibleCount
        self.end = end
    }
}

/// Fits lists to `CPListTemplate.maximumItemCount` and `maximumSectionCount`, which the car trims silently.
public enum CarPlayPaging {
    /// Rows of a list that stay while a car limits lists for the drive.
    static let whileLimited = 12

    /// How many rows a list may have now. `CPListTemplate.maximumItemCount` stays the same while a car limits lists for
    /// the drive: the car showed the first twelve, and the More… row behind them was cut off with the rest.
    public static func itemLimit(maximumItemCount: Int, listsAreLimited: Bool) -> Int {
        listsAreLimited ? min(whileLimited, maximumItemCount) : maximumItemCount
    }

    /// Rows a list shows from `loaded` items of `total` (nil when unknown), leaving room for its More… row.
    public static func layout(loaded: Int, total: Int?, maximumItemCount: Int) -> CarPlayPageLayout {
        let capacity = max(2, maximumItemCount)
        let loaded = max(0, loaded)
        let hasMore = total.map { loaded < $0 } ?? false
        if !hasMore, loaded <= capacity { return CarPlayPageLayout(visibleCount: loaded, end: .none) }
        if hasMore, loaded < capacity - 1 { return CarPlayPageLayout(visibleCount: loaded, end: .more) }
        return CarPlayPageLayout(visibleCount: min(loaded, capacity - 1), end: .continued)
    }

    /// How many items the next page asks for, so the list never grows past its More… row.
    public static func nextPageLimit(loaded: Int, maximumItemCount: Int, pageSize: Int) -> Int {
        max(0, min(pageSize, max(2, maximumItemCount) - 1 - max(0, loaded)))
    }

    /// Each section's visible row count once the car's limits apply, aligned with `counts`. Empty sections
    /// don't use up a section; sections past either limit get zero.
    public static func fit(_ counts: [Int], maximumItemCount: Int, maximumSectionCount: Int) -> [Int] {
        var result = Array(repeating: 0, count: counts.count)
        var remaining = max(0, maximumItemCount)
        var sections = 0
        for (index, count) in counts.enumerated() where count > 0 {
            guard sections < maximumSectionCount, remaining > 0 else { break }
            let shown = min(count, remaining)
            result[index] = shown
            remaining -= shown
            sections += 1
        }
        return result
    }
}
