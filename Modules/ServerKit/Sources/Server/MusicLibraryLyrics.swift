import LyricsKit

/// Reads the shared lyrics model. Subsonic maps structured or plain lyrics into `Lyrics`, returns nil
/// when none exist, and ignores `allstarrRich` because it has no Allstarr rich-lyrics route.
public protocol MusicLibraryLyrics: Sendable {
    /// Returns the best available lyrics for one song.
    func lyrics(itemId: String, allstarrRich: Bool) async throws -> Lyrics?
}
