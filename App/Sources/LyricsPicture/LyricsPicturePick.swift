/// The lines picked for a card: always neighbours, and never none.
struct LyricsPicturePick: Equatable {
    /// More lines than this are small print on a phone.
    static let limit = 6

    /// Positions in the song's list of lines.
    private(set) var range: ClosedRange<Int>

    init(_ line: Int) { range = line...line }

    func contains(_ line: Int) -> Bool { range.contains(line) }

    /// A picked line is taken away, with the shorter end beyond it, since what is left has to stay in one piece. One
    /// that isn't picked joins, with the lines between. Too far away for that, it starts a new pick. Right beside a
    /// full one it doesn't, or a line too many would throw the others away.
    /// False when the card has no room for the line.
    mutating func tap(_ line: Int, fits: (ClosedRange<Int>) -> Bool) -> Bool {
        if range.contains(line) {
            guard range.count > 1 else { return true }
            range =
                line - range.lowerBound < range.upperBound - line
                ? (line + 1)...range.upperBound : range.lowerBound...(line - 1)
            return true
        }
        let joined = min(line, range.lowerBound)...max(line, range.upperBound)
        if joined.count <= Self.limit, fits(joined) {
            range = joined
        } else if joined.count == range.count + 1 {
            return false
        } else {
            range = line...line
        }
        return true
    }

    /// Lets go of lines at the end until the rest fits, for when each needs more room than before.
    mutating func shrink(toFit fits: (ClosedRange<Int>) -> Bool) {
        while range.count > 1, !fits(range) { range = range.lowerBound...(range.upperBound - 1) }
    }
}
