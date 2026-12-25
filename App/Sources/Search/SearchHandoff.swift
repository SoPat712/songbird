import Foundation
import Observation

/// Words another page asks the Search tab to look for: an artist's name, from an artist page that came up with
/// nothing, or an album's, to find it on more services. The main view shows the Search tab and the tab takes the words.
@MainActor
@Observable
final class SearchHandoff {
    static let shared = SearchHandoff()

    struct Ask {
        let query: String
        /// The tab of the results to show.
        let filter: SearchFilter
    }

    /// What to search for; nil once Search has taken it.
    private(set) var ask: Ask?
    /// Counts the asks, so asking for the same words again still opens Search.
    private(set) var asks = 0

    func open(_ query: String, filter: SearchFilter = .all) {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        ask = Ask(query: words, filter: filter)
        asks += 1
    }

    func take() -> Ask? {
        defer { ask = nil }
        return ask
    }
}
