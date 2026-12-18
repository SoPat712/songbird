import Foundation
import SongbirdModels

/// An alphabetic artist section prepared independently of view evaluation.
public struct ArtistLetterSection: Identifiable, Sendable {
    /// The index letter, or the nonalphabetic bucket.
    public let id: String
    /// Artists in localized name order.
    public let artists: [ArtistSummary]
    /// The display order of alphabetic and nonalphabetic sections.
    public static let index = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init) + ["#"]

    /// Groups names using the listener's locale and sorts each populated section.
    public static func group(_ artists: [ArtistSummary]) -> [Self] {
        let grouped = Dictionary(grouping: artists) { artist in
            let first = String(artist.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1))
                .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                .uppercased()
            return index.contains(first) ? first : "#"
        }
        return index.compactMap { letter in
            guard let entries = grouped[letter] else { return nil }
            return Self(
                id: letter, artists: entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        }
    }
}
