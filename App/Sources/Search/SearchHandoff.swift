import Foundation
import Observation

/// Words another page asks the Search tab to look for: an artist's name, from an artist page that came up with
/// nothing. The main view shows the
/// Search tab and the tab takes the words.
@MainActor
@Observable
final class SearchHandoff {
    static let shared = SearchHandoff()

    /// What to search for; nil once Search has taken it.
    private(set) var query: String?
    /// Counts the asks, so asking for the same words again still opens Search.
    private(set) var asks = 0

    func open(_ query: String) {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        self.query = words
        asks += 1
    }

    func take() -> String? {
        defer { query = nil }
        return query
    }
}
