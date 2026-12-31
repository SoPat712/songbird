import Foundation
import JellyfinAPI
import SongbirdModels

extension JellyfinLibrary {
    /// Returns one page of the listener's favorite songs, in the order that pages exactly (below). Each song
    /// carries its genres, the file's library date, and the day it was favorited where allstarr says it.
    public func favoriteSongs(startIndex: Int, limit: Int) async throws -> (songs: [LibraryTrack], total: Int) {
        guard startIndex >= 0, limit > 0,
            let start = Int32(exactly: startIndex), let count = Int32(exactly: limit)
        else {
            throw JellyfinFavoritesError.invalidPage
        }
        var query = Operations.GetItems.Input.Query()
        query.userId = connection.userId
        query.isFavorite = true
        query.recursive = true
        query.includeItemTypes = [.audio]
        query.startIndex = start
        query.limit = count
        query.fields = [.mediaSources, .dateCreated, .genres]
        query.enableUserData = true
        query.enableTotalRecordCount = true
        query.enableImageTypes = [.primary]
        // By album artist, album and name, not by name alone: on allstarr the favorites are library songs and
        // streamed ones joined, and its name order sorts the two together a window at a time, so songs could be
        // skipped or repeated from one page to the next. This order passes Jellyfin's pages through and puts the
        // streamed songs after them, which is exact across pages (allstarr). Callers that show the
        // list order it themselves (`FavoritesSort`).
        query.sortBy = [.albumArtist, .album, .sortName]
        query.sortOrder = [.ascending]
        let page = try await musicLibraryItems(query)
        let songs = try (page.items ?? []).map { item in
            let albumArtists = (item.albumArtists ?? []).compactMap(\.name) + [item.albumArtist].compactMap { $0 }
            let primaryArtists = albumArtists.isEmpty ? Array((item.artists ?? []).prefix(1)) : albumArtists
            var seen = Set(primaryArtists.map { $0.lowercased() })
            let featuring = (item.artists ?? []).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
            return LibraryTrack(
                track: try playableTrack(from: item),
                playCount: item.userData?.value1.playCount.map(Int.init) ?? 0,
                isFavorite: item.userData?.value1.isFavorite ?? false,
                featuring: featuring, hasLyrics: item.hasLyrics ?? false, genres: item.genres ?? [],
                favoritedAt: item.allstarrFavoritedAt, dateAdded: item.dateCreated?.known
            )
        }
        return (songs, page.totalRecordCount.map(Int.init) ?? songs.count)
    }
}

private enum JellyfinFavoritesError: Error {
    case invalidPage
}
