import Foundation
import LyricsKit
import SongbirdModels

/// The lyrics kept with a downloaded song, so they are there with no server even when the song was never played
/// while the server answered. They live
/// with the saved pages in Application Support; the copy the player saves of the lyrics it last showed sits in
/// Caches, which iOS empties when the phone runs short of space.
public enum DownloadedLyrics {
    static func key(_ itemId: String) -> String { "lyrics:\(itemId)" }

    /// Told when the server says a song's lyrics changed (`lyrics.updated`: a better version arrived, or the
    /// listener picked another), so the copy kept with its download can be read again. Set by the app.
    @MainActor public static var serverChanged: (@MainActor (_ itemId: String, _ accountId: UUID?) -> Void)?

    /// The lyrics kept for a song, or nil when none are.
    public static func lyrics(itemId: String, accountId: UUID, store: SavedPageStore = .shared) async -> Lyrics? {
        await store.page(Lyrics.self, accountID: accountId, key: key(itemId)).value
    }

    /// Whether lyrics are kept for a song.
    public static func has(itemId: String, accountId: UUID, store: SavedPageStore = .shared) async -> Bool {
        await lyrics(itemId: itemId, accountId: accountId, store: store) != nil
    }

    public static func keep(_ lyrics: Lyrics, itemId: String, accountId: UUID, store: SavedPageStore = .shared) async {
        guard !lyrics.lines.isEmpty else { return }
        try? await store.save(lyrics, accountID: accountId, key: key(itemId))
    }

    /// Drops the lyrics kept for a song that is no longer downloaded.
    public static func forget(itemId: String, accountId: UUID, store: SavedPageStore = .shared) async {
        await store.remove(accountID: accountId, key: key(itemId))
    }
}
