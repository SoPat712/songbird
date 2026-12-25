import Foundation

/// The rows a screen shows at first: two before the current line and six from it. While they wait hidden for an
/// entrance (another song's lyrics after a skip, or an opened player's first), they are built one a display frame,
/// nearest the current line first. Built together, they were one main-thread turn of 87–190 ms on the phone right
/// after about half the skips, nearly all of it their text being laid out (in-app stall stacks).
/// `-SongbirdDebugRowsAtOnce` (debug builds) builds them all at once as before, to compare the two in one build.
enum LyricsFirstRows {
    static let areSpread: Bool = {
        #if DEBUG
        !ProcessInfo.processInfo.arguments.contains("-SongbirdDebugRowsAtOnce")
        #else
        true
        #endif
    }()

    /// How long an entrance waits for the first rows before it plays with what it has.
    static let longestWait: Duration = .milliseconds(600)

    static func range(around center: Int, count: Int) -> Range<Int> {
        let lower = min(max(0, center - 2), count)
        return lower..<max(lower, min(count, center + 6))
    }

    /// How far below the current line a pane this tall can show rows, if each of them is a single line. Rows beyond
    /// it, and those above the first screen, are for scrolling: they wait until the page has come to rest.
    static func reach(ofPane height: CGFloat) -> Int { max(0, Int((height / leastRowHeight).rounded(.up))) }
    private static let leastRowHeight: CGFloat = 52

    /// The rows still to build: those the pane can show, then the others, each nearest `center` first.
    static func rest(of count: Int, without built: Set<Int>, around center: Int, reach: Int) -> [Int] {
        (0..<count).filter { !built.contains($0) }.sorted {
            let (first, second) = (center...center + reach ~= $0, center...center + reach ~= $1)
            return first == second ? abs($0 - center) < abs($1 - center) : first
        }
    }

    /// The rows of `range`, nearest `center` first; of two as near, the earlier.
    static func order(of range: Range<Int>, around center: Int) -> [Int] {
        range.sorted { (abs($0 - center), $0) < (abs($1 - center), $1) }
    }
}
