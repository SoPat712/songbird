import SongbirdModels
import ServerKit

extension SongDetail {
    /// allstarr's play count and last listen, imports included, when it offers them; Jellyfin's otherwise.
    @MainActor
    func withAllstarrListening(_ store: ItemFactsStore?) -> SongDetail {
        guard let store else { return self }
        var detail = self
        detail.song.playCount = store.playCount(for: song.id, fallback: song.playCount)
        detail.lastPlayed = store.lastPlayedAt(for: song.id, fallback: lastPlayed)
        return detail
    }
}

extension LibraryTrack {
    /// The song with allstarr's play count when it offers one.
    @MainActor
    func withAllstarrPlayCount(_ store: ItemFactsStore?) -> LibraryTrack {
        guard let store else { return self }
        var song = self
        song.playCount = store.playCount(for: id, fallback: playCount)
        return song
    }
}
