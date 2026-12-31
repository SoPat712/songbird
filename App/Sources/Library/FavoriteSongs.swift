import Foundation
import ServerKit
import SongbirdModels

/// The favorite songs as the Favorites page lists them, for what plays them without opening it.
enum FavoriteSongs {
    /// Every one the server has, in the page's order. That order is made here and not by the server, so all of them are
    /// read before the first one plays.
    static func all(in library: any MusicLibraryClient) async throws -> [LibraryTrack] {
        var songs: [LibraryTrack] = []
        var seen: Set<String> = []
        var start = 0
        while songs.count < FavoritesShuffle.limit {
            let page = try await library.favoriteSongs(startIndex: start, limit: 200)
            songs += page.songs.filter { seen.insert($0.id).inserted }
            start += page.songs.count
            guard !page.songs.isEmpty, start < page.total else { break }
        }
        return ordered(songs)
    }

    /// What the page last saved, in its order. First from the copy that stays: the one in Caches holds only the top of a
    /// long list, and iOS deletes it when it needs room.
    @MainActor
    static func saved(
        accountID: UUID?, libraries: [String]?, store: SavedPageStore = .shared
    ) async -> [LibraryTrack] {
        let key = "saved-songs"
        var hits = await SavedPages.list(
            SearchHit.self, accountID: accountID, key: SavedPages.key(key, libraries: libraries), store: store
        ).value?.items
        if hits == nil {
            hits = await ScreenResponseCache.loadPage(SearchHit.self, accountID: accountID, key: key)?.items
        }
        return ordered((hits ?? []).compactMap { hit in if case .song(let song) = hit { song } else { nil } })
    }

    private static func ordered(_ songs: [LibraryTrack]) -> [LibraryTrack] {
        let sort = UserDefaults.standard.string(forKey: "favoritesSort").flatMap(FavoritesSort.init) ?? .title
        return sort.resolved(among: FavoritesSort.choices(for: songs) { $0 }).ordered(songs) { $0 }
    }
}
