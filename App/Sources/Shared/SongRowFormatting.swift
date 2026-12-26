import Foundation
import SongbirdModels

enum SongRowFormatting {
    /// A row's second line with the song's length after a dot: "Juno Reyes · 3:21". With no subtitle, the length
    /// alone; with no length, the subtitle alone. The spaces around that dot don't break, so a line that wraps takes
    /// its last word down with the length: "· 3:28" stood alone on a second line all through the Songs list (seen
    /// on the simulator).
    static func subtitle(_ subtitle: String, duration: TimeInterval?) -> String {
        guard let duration, duration.isFinite, duration > 0 else {
            return subtitle.breakingAfterDots
        }
        let length = AlbumFormatting.trackDuration(duration)
        return subtitle.isEmpty ? length : "\(subtitle.breakingAfterDots)\u{00A0}·\u{00A0}\(length)"
    }
}

extension String {
    /// Facts with dots between them, for text that may take two lines: a line breaks after a dot, never before it,
    /// so the second line doesn't start with one.
    var breakingAfterDots: String { replacingOccurrences(of: " · ", with: "\u{00A0}· ") }
}

/// Which row of a list holds the song that plays.
enum CurrentSong {
    /// `recording` is asked only for songs of the same title, so a list doesn't follow the facts of all its songs.
    static func isSame(
        _ track: PlayableTrack, as current: PlayableTrack?, recording: (String) -> String?
    ) -> Bool {
        guard let current else { return false }
        if track.id == current.id { return true }
        guard track.title.caseInsensitiveCompare(current.title) == .orderedSame,
            let its = recording(track.id)
        else { return false }
        return its == recording(current.id)
    }
}
