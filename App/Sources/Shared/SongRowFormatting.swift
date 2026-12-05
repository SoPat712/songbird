import Foundation

enum SongRowFormatting {
    /// A row's second line with the song's length after a dot: "Juno Reyes · 3:21". With no subtitle, the length
    /// alone; with no length, the subtitle alone. The spaces around that dot don't break, so a line that wraps takes
    /// its last word down with the length: "· 3:28" stood alone on a second line all through the Songs list (seen
    /// on the simulator, 2026-11-18).
    static func subtitle(_ subtitle: String, duration: TimeInterval?) -> String {
        guard let duration, duration.isFinite, duration > 0 else { return subtitle }
        let length = AlbumFormatting.trackDuration(duration)
        return subtitle.isEmpty ? length : "\(subtitle)\u{00A0}·\u{00A0}\(length)"
    }
}
