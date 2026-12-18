import Foundation
import JellyfinAPI
import SongbirdModels

/// The server cannot supply an offset for the song letter index.
public enum SongOffsetError: Error, Equatable, Sendable {
    /// The count query was rejected or omitted its total.
    case unavailable
}

extension JellyfinLibrary {
    /// Counts title-sorted songs before a letter without downloading their records. With several music
    /// libraries it's the sum of each one's count, and the title list's next page starts each library at its own.
    public func songOffset(before letter: String) async throws -> Int {
        guard letter.count == 1, ("A"..."Z").contains(letter) else { throw LibraryPagingError.invalidLetter }
        let list = songsQuery(sort: .title)
        var query = list
        query.nameLessThan = letter
        query.limit = 0
        let counts = try await musicLibrarySongCounts(query)
        let offset = counts.reduce(0, +)
        if case .several(let ids) = musicLibraryScope(parentId: nil, isPlaylists: false) {
            await MergedListPositions.shared.record(mergedListKey(list, libraries: ids), index: offset, offsets: counts)
        }
        return offset
    }

    /// Returns one page of an artist's songs in album, disc and track order.
    public func artistSongs(id: String, startIndex: Int, limit: Int) async throws -> (songs: [LibraryTrack], total: Int)
    {
        let (start, count) = try collectionPage(startIndex: startIndex, limit: limit)
        var query = collectionQuery(type: .audio)
        query.artistIds = [id]
        query.startIndex = start
        query.limit = count
        query.sortBy = [.album, .parentIndexNumber, .indexNumber]
        query.sortOrder = [.ascending]
        query.fields = [.mediaSources]
        query.enableUserData = true
        let page = try await musicLibraryItems(query)
        let items = page.items ?? []
        return (
            try items.map { try collectionTrack(from: $0) },
            pagingTotal(page.totalRecordCount, startIndex: startIndex, count: items.count, limit: limit)
        )
    }

    /// Returns a page of favorites, advancing by raw records even if a record has an unknown type.
    public func savedItemsPage(
        startIndex: Int, limit: Int
    ) async throws -> (items: [SearchHit], total: Int, nextStartIndex: Int) {
        let (start, count) = try collectionPage(startIndex: startIndex, limit: limit)
        var query = collectionQuery(type: .audio)
        query.includeItemTypes = [.audio, .musicAlbum, .musicArtist, .playlist]
        query.isFavorite = true
        query.startIndex = start
        query.limit = count
        query.sortBy = [.dateCreated]
        query.sortOrder = [.descending]
        query.fields = [.mediaSources, .childCount, .cumulativeRunTimeTicks, .dateCreated, .itemCounts]
        query.enableUserData = true
        let page = try await musicLibraryItems(query)
        let records = page.items ?? []
        let items: [SearchHit] = try records.compactMap { item in
            switch item._type?.value1 {
            case .audio: return .song(try collectionTrack(from: item))
            case .musicAlbum: return .album(try collectionAlbumSummary(from: item))
            case .musicArtist: return .artist(try collectionArtistSummary(from: item))
            case .playlist:
                var summary = try collectionPlaylistSummary(from: item)
                summary.songCount = (item.childCount ?? item.songCount).map(Int.init) ?? 0
                summary.duration =
                    (item.runTimeTicks ?? item.cumulativeRunTimeTicks).map { Double($0) / 10_000_000 } ?? 0
                return .playlist(summary)
            default: return nil
            }
        }
        return (
            items, pagingTotal(page.totalRecordCount, startIndex: startIndex, count: records.count, limit: limit),
            startIndex + records.count
        )
    }

    /// Returns playlist entries in server order, preserving duplicate songs by entry identity.
    public func playlistEntries(
        id: String, startIndex: Int, limit: Int
    ) async throws -> (entries: [PlaylistDetail.Entry], total: Int) {
        let page = try await playlistEntryItems(id: id, startIndex: startIndex, limit: limit)
        let entries = try page.items.map { item in
            guard let entryID = item.playlistItemId, !entryID.isEmpty else { throw LibraryPagingError.missingEntryID }
            return PlaylistDetail.Entry(id: entryID, song: try collectionTrack(from: item))
        }
        return (entries, page.total)
    }

    /// Checks selected song IDs only after a playlist is chosen, stopping once all are found.
    public func playlistMembership(of songIDs: [String], inPlaylist id: String) async throws -> Set<String> {
        let wanted = Set(songIDs)
        guard !wanted.isEmpty else { return [] }
        var found: Set<String> = []
        var offset = 0
        while true {
            try Task.checkCancellation()
            var query = Operations.GetPlaylistItems.Input.Query()
            query.userId = connection.userId
            query.startIndex = Int32(exactly: offset)
            guard query.startIndex != nil else { throw LibraryPagingError.invalidOffset }
            query.limit = 200
            query.enableImages = false
            query.enableUserData = false
            let response = try await client.getPlaylistItems(.init(path: .init(playlistId: id), query: query))
            let page = try response.ok.body.json
            let items = page.items ?? []
            for item in items {
                if let songID = item.id, wanted.contains(songID) { found.insert(songID) }
            }
            offset += items.count
            if found == wanted || items.isEmpty { break }
            if let total = page.totalRecordCount {
                if offset >= Int(total) { break }
            } else if items.count < 200 {
                break
            }
        }
        return found
    }
}

extension JellyfinLibrary {
    func playlistEntryItems(
        id: String, startIndex: Int, limit: Int
    ) async throws -> (items: [Components.Schemas.BaseItemDto], total: Int) {
        let (start, count) = try collectionPage(startIndex: startIndex, limit: limit)
        var query = Operations.GetPlaylistItems.Input.Query()
        query.userId = connection.userId
        query.startIndex = start
        query.limit = count
        query.fields = [.mediaSources]
        query.enableUserData = true
        let response = try await client.getPlaylistItems(.init(path: .init(playlistId: id), query: query))
        let page = try response.ok.body.json
        let items = page.items ?? []
        return (items, pagingTotal(page.totalRecordCount, startIndex: startIndex, count: items.count, limit: limit))
    }
}

private func pagingTotal(_ total: Int32?, startIndex: Int, count: Int, limit: Int) -> Int {
    total.map(Int.init) ?? (startIndex + count + (count == limit ? 1 : 0))
}

private enum LibraryPagingError: Error {
    case invalidLetter, missingEntryID, invalidOffset
}
