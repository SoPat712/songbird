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

    private static func displayTitle(_ title: String?, fallback: String) -> String {
        guard let title, !isMissing(title) else { return fallback }
        return title
    }

    private static func isMissing(_ title: String?) -> Bool {
        guard let title, title != "<Unknown>" else { return true }
        return title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
