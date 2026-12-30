import Foundation

/// Localized display titles for missing names and the server's exact placeholder.
public enum MediaTitleFormatting {
    /// Formats an album title, preserving valid server text.
    public static func album(_ title: String?) -> String {
        displayTitle(title, fallback: String(localized: "Unknown album"))
    }

    /// An album title for a line that names it beside other facts ("artist · album"), or nil when the server gives
    /// none: such a line leaves the album out instead of saying it is unknown.
    public static func knownAlbum(_ title: String?) -> String? {
        isMissing(title) ? nil : title
    }

    /// Formats an artist name, preserving valid server text.
    public static func artist(_ name: String?) -> String {
        displayTitle(name, fallback: String(localized: "Unknown artist"))
    }

    /// Formats a song title, preserving valid server text.
    public static func song(_ title: String?) -> String {
        displayTitle(title, fallback: String(localized: "Unknown song"))
    }

    /// Formats a genre, preserving valid server text. Files tagged by a program that didn't know their genre can carry
    /// the placeholder as one.
    public static func genre(_ name: String?) -> String {
        displayTitle(name, fallback: String(localized: "Unknown genre"))
    }

    /// The genre, or nil when it says nothing, for places that can leave it out.
    public static func knownGenre(_ name: String?) -> String? {
        isMissing(name) ? nil : name
    }

    /// A genre as every page writes it: with its capitals, and nil when it says nothing.
    public static func shownGenre(_ name: String?) -> String? {
        guard let name = knownGenre(name)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return nil
        }
        return capitalizedGenre(name)
    }

    /// A genre written all in lowercase ("afrobeat", "hip hop") with its capitals. A name with any capital of its own
    /// ("R&B", "K-Pop") is left as written.
    public static func capitalizedGenre(_ name: String) -> String {
        guard name == name.lowercased() else { return name }
        let words = name.localizedCapitalized.split(separator: " ", omittingEmptySubsequences: false)
        return words.enumerated().map { index, word in
            let plain = word.lowercased()
            if initialisms.contains(plain) { return word.uppercased() }
            return index > 0 && smallWords.contains(plain) ? plain : String(word)
        }.joined(separator: " ")
    }

    private static let smallWords: Set<String> = ["and", "of", "the"]

    /// Genres named by their first letters. MusicBrainz and most taggers write all genres in lowercase, these included.
    private static let initialisms: Set<String> = [
        "aor", "asmr", "ccm", "dj", "ebm", "edm", "idm", "mor", "mpb", "nwobhm", "opm", "uk", "us", "vgm",
    ]

    private static func displayTitle(_ title: String?, fallback: String) -> String {
        guard let title, !isMissing(title) else { return fallback }
        return title
    }

    private static func isMissing(_ title: String?) -> Bool {
        guard let title, title != "<Unknown>" else { return true }
        return title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
