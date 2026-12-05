import Foundation

/// Favorite changes made to a song while it plays, to be sent again when it stops.
///
/// Jellyfin saves a finished play with the user data it read when the song started, favorite flag included, so a
/// heart given during a song is gone the moment the song ends. Allstarr found it in Jellyfin's own log on
/// 2026-11-18 (after a heart given to a song in an album was lost) and reproduced it on a plain
/// Jellyfin: start, heart, stop, and the song is no favorite. The reporter asks here once its stop report has been
/// answered, which is when Jellyfin has saved the play, and sends again what it is given. Through Allstarr the
/// server does the same; a second identical write changes nothing.
actor JellyfinPlayingFavorites {
    static let shared = JellyfinPlayingFavorites()

    struct Key: Hashable, Sendable {
        let server: URL
        let userId: String
        let itemId: String
    }

    /// How many plays of each song have started and not stopped.
    private var playing: [Key: Int] = [:]
    private var changes: [Key: Bool] = [:]

    func started(_ key: Key) {
        playing[key, default: 0] += 1
    }

    /// Notes a favorite written while its song plays. One written at any other time needs nothing.
    func favoriteChanged(_ isFavorite: Bool, for key: Key) {
        guard playing[key] != nil else { return }
        changes[key] = isFavorite
    }

    /// The favorite to send again now that a play of the song has been saved, if it changed during the play. It is
    /// given for each play of the song that stops, until none is left.
    func stopped(_ key: Key) -> Bool? {
        if let count = playing[key] { playing[key] = count > 1 ? count - 1 : nil }
        guard let change = changes[key] else { return nil }
        if playing[key] == nil { changes[key] = nil }
        return change
    }
}
