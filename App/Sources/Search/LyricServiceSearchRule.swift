import Foundation

/// When the lyrics services are asked for a line: beside the library once the line is three words long; a
/// shorter one first waits out a second without typing, so each letter doesn't cost a request to every service.
enum LyricServiceSearchRule {
    /// The wait before asking, on top of the search's own 300 ms pause after the last keystroke.
    static func pause(for query: String) -> Duration {
        query.split(whereSeparator: \.isWhitespace).count >= 3 ? .zero : .milliseconds(700)
    }
}
