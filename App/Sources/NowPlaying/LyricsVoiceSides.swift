import Foundation

/// Which side of the page each voice of a duet stands on: the first singer's lines at the leading edge, the second's at
/// the trailing one, and so on in turns.
struct LyricsVoiceSides {
    private var sides: [String: Bool] = [:]
    private var isTrailing = false

    /// A line without a singer stays on the side of the one before it.
    mutating func isTrailing(for singer: String?) -> Bool {
        guard let singer else { return isTrailing }
        if let side = sides[singer] {
            isTrailing = side
        } else {
            isTrailing = !sides.count.isMultiple(of: 2)
            sides[singer] = isTrailing
        }
        return isTrailing
    }

    /// The singer's name, or nil for what only tells the voices apart ("v1", "Voice 2").
    static func name(of singer: String?) -> String? {
        guard let singer = singer?.trimmingCharacters(in: .whitespacesAndNewlines), singer.count > 2,
            singer.range(of: #"^(v|voice|singer)?\s*\d+$"#, options: [.regularExpression, .caseInsensitive]) == nil
        else {
            return nil
        }
        return singer
    }
}
