import Foundation

/// What is known of a list the server sorts by title: how long it is, and the titles at some of its places.
///
/// The server can't say where a letter starts. Its only filters by letter (`nameLessThan`, `nameStartsWithOrGreater`)
/// compare an item's sort name, and a song's sort name begins with its disc and track number ("0001 - 0003 - Title"), so
/// before every letter they counted the whole library. The place is found by looking at single songs of the list instead.
struct SongTitlePositions: Sendable {
    /// Sorts after every title that begins with a letter.
    static let afterLetters = "{"
    /// How many single songs one round looks at, side by side.
    static let probesPerRound = 8
    /// As many titles as are read in one request once a place is known this closely.
    static let readAtOnce = 200

    let total: Int
    private(set) var titles: [Int: String]

    init(total: Int, titles: [Int: String] = [:]) {
        self.total = total
        self.titles = titles.filter { $0.key < total }
    }

    enum Step: Equatable, Sendable {
        case found(Int)
        /// Single songs to look at.
        case look([Int])
        /// The titles of a stretch of the list, whole.
        case read(Range<Int>)
    }

    mutating func note(_ found: [Int: String]) {
        // While the server's library is being read, a title can come from past the count sent with it.
        titles.merge(found.filter { $0.key < total }) { _, new in new }
    }

    /// What to do next to find the first song whose title doesn't sort before `boundary`, a capital letter or
    /// `afterLetters`.
    func nextStep(to boundary: String) -> Step {
        guard total > 0 else { return .found(0) }
        let known = titles.sorted { $0.key < $1.key }
        let ranges = SongTitleOrder.fitting([known.map(\.value)]).map { place(of: boundary, in: $0, known: known) }
        guard let first = ranges.first else { return .found(0) }
        // Few titles can fit several orders that put the letter in different places: a list that begins with "'Til Dawn"
        // begins at T on one server and before A on another. What lies between tells them apart.
        let all = ranges.reduce(first) { min($0.lowerBound, $1.lowerBound)..<max($0.upperBound, $1.upperBound) }
        let step = step(in: all)
        if all != first, looksAtMore(step) { return step }
        return self.step(in: first)
    }

    private func looksAtMore(_ step: Step) -> Bool {
        switch step {
        case .found: false
        case .look(let places): places.contains { titles[$0] == nil }
        case .read(let range): range.contains { titles[$0] == nil }
        }
    }

    private func step(in range: Range<Int>) -> Step {
        guard !range.isEmpty else { return .found(range.lowerBound) }
        if range.count <= Self.readAtOnce { return .read(range) }
        let parts = Self.probesPerRound + 1
        var places = (1..<parts).map { range.lowerBound + range.count * $0 / parts }
        // The list's last title tells a server that sorts small letters after Z from the others.
        if titles[total - 1] == nil { places.append(total - 1) }
        return .look(places)
    }

    /// Between which places the boundary lies. A title can stand far from where its first letter says, one with a letter
    /// the server spells another way for instance, so the split is where the fewest known titles are on the wrong side.
    private func place(
        of boundary: String, in order: SongTitleOrder, known: [(key: Int, value: String)]
    ) -> Range<Int> {
        let limit = Array((order == .bytes ? boundary : boundary.lowercased()).utf8)
        let isBefore = known.map { order.key($0.value).utf8.lexicographicallyPrecedes(limit) }
        var misplaced = isBefore.count { $0 }
        var best = (split: 0, misplaced: misplaced)
        for (index, before) in isBefore.enumerated() {
            misplaced += before ? -1 : 1
            if misplaced < best.misplaced { best = (index + 1, misplaced) }
        }
        let lower = best.split == 0 ? 0 : known[best.split - 1].key + 1
        return lower..<(best.split == known.count ? total : max(lower, known[best.split].key))
    }
}
