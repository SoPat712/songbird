import Foundation

/// How a Jellyfin server compares titles when it sorts by name, which changed twice. The answers don't say which, so it's
/// told from titles that came sorted.
enum SongTitleOrder: CaseIterable, Sendable {
    /// Jellyfin 12: without case, accents or punctuation, so "(Just One) Touch" stands under J.
    case words
    /// Jellyfin 10.11: without case or accents. A title that begins with punctuation stands before the digits.
    case folded
    /// Jellyfin 10.10 and older: byte by byte, small letters after Z.
    case bytes

    func key(_ title: String) -> String {
        switch self {
        case .bytes: title
        case .folded: Self.withoutCase(title)
        case .words:
            Self.withoutCase(title).split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        }
    }

    /// The order these titles are in: the one with the fewest out of place. The newest, where they don't tell.
    static func of(_ runs: [[String]]) -> Self {
        func misplaced(_ order: Self) -> Int {
            runs.reduce(0) { count, titles in
                let keys = titles.map(order.key)
                return count + zip(keys, keys.dropFirst()).count { $1.utf8.lexicographicallyPrecedes($0.utf8) }
            }
        }
        var best: (order: Self, misplaced: Int)?
        for order in allCases {
            let misplaced = misplaced(order)
            if misplaced < best?.misplaced ?? .max { best = (order, misplaced) }
        }
        return best?.order ?? .words
    }

    static func withoutCase(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}
