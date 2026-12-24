import Foundation
import ServerKit
import SongbirdModels

/// A mix's songs, kept where iOS doesn't purge them, so its page opens when the server can't be asked.
@MainActor
enum SavedMixes {
    /// A mix that is listed with songs came back without any.
    struct SongsMissing: Error {}

    static func key(_ id: String) -> String { "mix:\(id)" }

    /// The songs that came for a mix. None for one that is listed with songs means they didn't load; the page said
    /// "No songs yet" then, as for a mix that is still waiting for its first plays.
    nonisolated static func songs(_ answer: [PlayableTrack], of summary: AllstarrMix) throws -> [PlayableTrack] {
        guard !answer.isEmpty || summary.itemCount == 0 else { throw SongsMissing() }
        return answer
    }

    /// A mix's songs as they were last read: the cache's copy, which the mix's own page keeps fresh, or the one
    /// saved for offline.
    static func mix(_ id: String, accountID: UUID?, store: SavedPageStore = .shared) async -> Mix? {
        if let cached = await cached(id, accountID: accountID) { return cached }
        return await SavedPages.page(Mix.self, accountID: accountID, key: key(id), store: store).value
    }

    static func cached(_ id: String, accountID: UUID?) async -> Mix? {
        let cached = await ScreenResponseCache.load(Mix.self, accountID: accountID, key: key(id))
        return cached?.tracks.isEmpty == false ? cached : nil
    }

    /// What a mix opens as offline: the songs saved for it, else those of its playlist where that was downloaded
    /// (its tile is in full color then), else its name and cover over empty rows.
    static func offline(
        _ mix: AllstarrMix, coverURLs: [URL], accountID: UUID?, store: SavedPageStore = .shared
    ) async -> Mix {
        let saved = await Self.mix(mix.id, accountID: accountID, store: store)
        let onPhone = OnPhoneLibrary.shared
        if let saved, !onPhone.index(accountID: accountID).playable(saved.tracks).isEmpty { return saved }
        let downloaded = mix.playlistId.flatMap { onPhone.playlist(id: $0, summary: nil, accountID: accountID) }
        if downloaded == nil, let saved { return saved }
        return Mix(
            id: mix.id, title: mix.name, reason: mix.description, tracks: downloaded?.entries.map(\.song.track) ?? [],
            coverURLs: coverURLs
        )
    }

    /// Keeps a mix's songs in both places. A mix that is empty right now isn't kept: it said there were no songs
    /// long after they had come.
    static func keep(_ mix: Mix, accountID: UUID?, store: SavedPageStore = .shared) async {
        guard !mix.tracks.isEmpty else { return }
        await ScreenResponseCache.save(mix, accountID: accountID, key: key(mix.id))
        await SavedPages.save(mix, accountID: accountID, key: key(mix.id), store: store)
    }
}
