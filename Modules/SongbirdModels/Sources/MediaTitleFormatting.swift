import Foundation

/// Localized display titles for missing names and the server's exact placeholder.
public enum MediaTitleFormatting {
    /// Formats an album title, preserving valid server text.
    public static func album(_ title: String?) -> String {
        displayTitle(title, fallback: String(localized: "Unknown album"))
    }

    /// Formats an artist name, preserving valid server text.
    public static func artist(_ name: String?) -> String {
        displayTitle(name, fallback: String(localized: "Unknown artist"))
    }

    /// Formats a song title, preserving valid server text.
    public static func song(_ title: String?) -> String {
        displayTitle(title, fallback: String(localized: "Unknown song"))
    }

    private static func displayTitle(_ title: String?, fallback: String) -> String {
        guard let title, title != "<Unknown>",
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return fallback }
        return title
    }
}
