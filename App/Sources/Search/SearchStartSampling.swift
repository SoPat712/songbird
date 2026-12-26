import Foundation
import SongbirdModels

/// How the empty Search page draws genres, albums and artists from a library that has no random order to ask
/// for: a few short pages from random places, read side by side.
enum SearchStartSampling {
    /// How many albums or artists a section shows.
    static let count = 12
    /// How many genres Browse shows: whole rows in two columns and in four.
    static let genreCount = 8
    /// Albums and artists come as this many pages of `pageSize`, each from a different part of the library.
    static let pages = 4
    static let pageSize = 3

    /// Where up to `pages` pages of `size` items start among `total` items, in order. Pages never overlap or run
    /// past the end, and a library too small for all of them gets as many as fit.
    static func offsets(total: Int, pages: Int, size: Int, using generator: inout some RandomNumberGenerator) -> [Int] {
        guard total > 0, pages > 0, size > 0 else { return [] }
        let fitting = min(pages, total / size)
        guard fitting > 0 else { return [] }
        // Each start is drawn among the items no page covers; in order, with the pages before it added, the
        // pages stay apart.
        let spare = total - fitting * size
        var starts: [Int] = []
        for _ in 0..<fitting {
            starts.append(Int.random(in: 0...spare, using: &generator))
        }
        starts.sort()
        return starts.enumerated().map { index, start in start + index * size }
    }

    /// The first years of the decades Browse asks for, back to the first albums of the vinyl age, the newest first.
    static func decades(until year: Int) -> [Int] {
        Array(stride(from: year / 10 * 10, through: 1950, by: -10))
    }

    /// Up to `count` of `names` at random: trimmed, without blanks and placeholders, and one spelling of names that
    /// differ only by case.
    static func pick(_ names: [String], count: Int, using generator: inout some RandomNumberGenerator) -> [String] {
        guard count > 0 else { return [] }
        var seen: Set<String> = []
        let unique =
            names
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { MediaTitleFormatting.knownGenre($0) != nil && seen.insert($0.lowercased()).inserted }
        return Array(unique.shuffled(using: &generator).prefix(count))
    }

    /// Up to `count` items from random places in a paged list, in random order: one request for the list's size,
    /// then its pages. A list no longer than `count` is read whole. `counted` gives the size of a list whose
    /// pages only say that more follow (Subsonic's albums); it is asked when a full first page shows that.
    static func items<Item: Identifiable & Sendable>(
        page: @escaping @Sendable (_ startIndex: Int, _ limit: Int) async throws -> (items: [Item], total: Int),
        counted: (@Sendable () async throws -> Int)? = nil
    ) async throws -> [Item] {
        var total = try await page(0, 1).total
        if total <= count {
            guard total > 0 else { return [] }
            let whole = try await page(0, count)
            guard whole.total > whole.items.count, let counted,
                let size = try? await counted(), size > count
            else {
                return unique(whole.items).shuffled()
            }
            total = size
        }
        var generator = SystemRandomNumberGenerator()
        let starts = offsets(total: total, pages: pages, size: pageSize, using: &generator)
        let found = try await withThrowingTaskGroup(of: [Item].self) { group in
            for start in starts {
                group.addTask { try await page(start, pageSize).items }
            }
            var gathered: [Item] = []
            for try await pageItems in group { gathered += pageItems }
            return gathered
        }
        return unique(found).shuffled()
    }

    private static func unique<Item: Identifiable>(_ items: [Item]) -> [Item] {
        var seen: Set<Item.ID> = []
        return items.filter { seen.insert($0.id).inserted }
    }
}
