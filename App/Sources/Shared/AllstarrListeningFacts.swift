import ServerKit
import SongbirdModels

extension SongDetail {
    /// allstarr's play count and last listen, imports included, when it offers them; Jellyfin's otherwise. Until
    /// allstarr has answered there is neither, and `ItemFactsStore.awaitsPlays(of:)` tells that from a song never
    /// played.
    @MainActor
    func withAllstarrListening(_ store: ItemFactsStore?) -> SongDetail {
        guard let store else { return self }
        var detail = self
        detail.song.playCount = store.playCount(for: song.id, fallback: song.playCount) ?? 0
        detail.lastPlayed = store.lastPlayedAt(for: song.id, fallback: lastPlayed)
        return detail
    }
}

extension LibraryTrack {
    /// The plays to show for the song: allstarr's count when it offers one, or nil until it has arrived.
    @MainActor
    func shownPlayCount(_ store: ItemFactsStore?) -> Int? {
        guard let store else { return playCount }
        return store.playCount(for: id, fallback: playCount)
    }
}

extension AlbumDetail {
    /// The plays of the album's songs together, the same numbers its rows show, or nil until every one is known: a
    /// sum that grows as the songs arrive is as wrong as the media server's own.
    @MainActor
    func shownPlayCount(_ store: ItemFactsStore?) -> Int? {
        var total = 0
        for track in tracks {
            guard let count = track.shownPlayCount(store) else { return nil }
            total += count
        }
        return store?.countsPlays == true ? total : max(playCount, total)
    }
}
