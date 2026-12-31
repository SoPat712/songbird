import Foundation
import JellyfinAPI
import SongbirdModels

/// The ordering of album artists in the library.
public enum ArtistSort: String, CaseIterable, Codable, Sendable {
    case name, recentlyAdded
}

/// The ordering of songs in the library.
public enum SongSort: String, CaseIterable, Codable, Sendable {
    case title, artist, album, recentlyAdded, mostPlayed
}

/// A span of release years for Search's Decades chips ("90s" = 1990…1999).
public struct Decade: Hashable, Sendable, Identifiable {
    public let startYear: Int
    public var id: Int { startYear }
    public var title: String { startYear >= 2000 ? "\(startYear)s" : "\(startYear % 100)s" }

    /// Creates a decade beginning with the supplied release year.
    public init(startYear: Int) {
        self.startYear = startYear
    }
}

extension JellyfinLibrary {
    /// Album artists, A–Z (or newest first), with album and song counts.
    public func artists(
        sort: ArtistSort = .name, startIndex: Int, limit: Int
    ) async throws -> (artists: [ArtistSummary], total: Int) {
        let (start, count) = try collectionPage(startIndex: startIndex, limit: limit)
        var query = Operations.GetAlbumArtists.Input.Query()
        query.userId = connection.userId
        query.startIndex = start
        query.limit = count
        query.fields = [.childCount, .itemCounts]
        query.enableImageTypes = [.primary]
        query.enableTotalRecordCount = true
        switch sort {
        case .name:
            query.sortBy = [.sortName]
            query.sortOrder = [.ascending]
        case .recentlyAdded:
            query.sortBy = [.dateCreated]
            query.sortOrder = [.descending]
        }
        let page = try await musicLibraryAlbumArtists(query)
        let artists = try (page.items ?? []).map { try collectionArtistSummary(from: $0) }
        return (artists, page.totalRecordCount.map(Int.init) ?? artists.count)
    }

    /// Loads an artist's header and avatar without requesting songs or albums.
    public func artistSummary(id: String) async throws -> ArtistSummary {
        let response = try await client.getItem(.init(path: .init(itemId: id), query: .init(userId: connection.userId)))
        return try collectionArtistSummary(from: response.ok.body.json)
    }

    /// Loads an artist's releases, favorite state and the listener's most played songs.
    public func artist(id: String) async throws -> ArtistDetail {
        var albumQuery = collectionQuery(type: .musicAlbum)
        albumQuery.albumArtistIds = [id]
        albumQuery.fields = [.genres, .dateCreated]
        albumQuery.sortBy = [.premiereDate, .productionYear]
        albumQuery.sortOrder = [.descending]
        var songQuery = collectionQuery(type: .audio)
        songQuery.artistIds = [id]
        songQuery.fields = [.mediaSources]
        songQuery.enableUserData = true
        songQuery.sortBy = [.album, .parentIndexNumber, .indexNumber]
        songQuery.sortOrder = [.ascending]

        async let itemResponse = client.getItem(.init(path: .init(itemId: id), query: .init(userId: connection.userId)))
        async let albumResponse = collectionItems(query: albumQuery)
        async let songResponse = collectionItems(query: songQuery)
        let item = try await itemResponse.ok.body.json
        let albumItems = try await albumResponse
        let songItems = try await songResponse
        let albums = try albumItems.map { try collectionAlbumSummary(from: $0) }
        var albumOrder: [String: Int] = [:]
        for (index, album) in albums.enumerated() where albumOrder[album.id] == nil {
            albumOrder[album.id] = index
        }
        let orderedSongs = songItems.enumerated().sorted { lhs, rhs in
            let left = lhs.element
            let right = rhs.element
            let leftPlays = left.userData?.value1.playCount ?? 0
            let rightPlays = right.userData?.value1.playCount ?? 0
            if leftPlays != rightPlays { return leftPlays > rightPlays }
            let leftRating = left.communityRating ?? -.infinity
            let rightRating = right.communityRating ?? -.infinity
            if leftRating != rightRating { return leftRating > rightRating }
            let leftAlbum = left.albumId.flatMap { albumOrder[$0] } ?? Int.max
            let rightAlbum = right.albumId.flatMap { albumOrder[$0] } ?? Int.max
            if leftAlbum != rightAlbum { return leftAlbum < rightAlbum }
            if leftAlbum == Int.max, left.album != right.album {
                return (left.album ?? "") < (right.album ?? "")
            }
            let leftPosition = (left.parentIndexNumber ?? 1, left.indexNumber ?? 0, lhs.offset)
            let rightPosition = (right.parentIndexNumber ?? 1, right.indexNumber ?? 0, rhs.offset)
            return leftPosition < rightPosition
        }
        let topSongs = try orderedSongs.prefix(10).map { try collectionTrack(from: $0.element) }
        return ArtistDetail(
            summary: try collectionArtistSummary(from: item),
            genres: item.genres.flatMap { $0.isEmpty ? nil : $0 } ?? collectionGenres(from: albumItems),
            playCount: songItems.reduce(0) { $0 + Int($1.userData?.value1.playCount ?? 0) },
            latestRelease: albums.first,
            topSongs: topSongs,
            albums: albums,
            isFavorite: item.userData?.value1.isFavorite ?? false
        )
    }

    /// The listener's playlists as every playlist list shows them, most recently created first: the music library
    /// filter applied and those hidden on this device left out. See `libraryPlaylists(progress:)`.
    public func playlists(
        progress: (@Sendable ([PlaylistSummary]) async -> Void)? = nil
    ) async throws -> [PlaylistSummary] {
        let report: (@Sendable (LibraryPlaylists) async -> Void)? = progress.map { progress in
            { @Sendable playlists in await progress(playlists.shown.map(\.summary)) }
        }
        return try await libraryPlaylists(progress: report).shown.map(\.summary)
    }

    /// Loads playlist entries in server order; an entry limit returns only the first page.
    /// Editing requires the server's CanDelete flag, and never applies to allstarr's read-only playlists.
    public func playlist(id: String, entryLimit: Int? = nil) async throws -> PlaylistDetail {
        if let entryLimit { _ = try collectionPage(startIndex: 0, limit: entryLimit) }
        async let itemResponse = client.getItem(.init(path: .init(itemId: id), query: .init(userId: connection.userId)))
        async let entryResponse = collectionPlaylistItems(id: id, limit: entryLimit)
        async let rights = playlistEditRights(id)
        let item = try await itemResponse.ok.body.json
        let entryPage = try await entryResponse
        let entries = try entryPage.items.map { song in
            guard let entryId = song.playlistItemId, !entryId.isEmpty else {
                throw JellyfinCollectionsError.missingPlaylistEntryId
            }
            return PlaylistDetail.Entry(id: entryId, song: try collectionTrack(from: song))
        }.numberingCopies()
        var summary = try collectionPlaylistSummary(from: item)
        if entryLimit != nil { summary.songCount = max(summary.songCount, entryPage.total) }
        let canEdit = Self.canEditPlaylist(item, rights: await rights)
        return PlaylistDetail(
            summary: summary,
            entries: entries,
            canEdit: canEdit, canDelete: item.canDelete ?? canEdit
        )
    }

    /// Returns one page of songs with listener metadata and the requested ordering.
    public func songs(
        sort: SongSort = .title, startIndex: Int, limit: Int
    ) async throws -> (songs: [LibraryTrack], total: Int) {
        let (start, count) = try collectionPage(startIndex: startIndex, limit: limit)
        var query = songsQuery(sort: sort)
        query.startIndex = start
        query.limit = count
        let page = try await musicLibraryItems(query)
        if sort == .title { await noteTitlePage(page, startIndex: startIndex) }
        let songs = try (page.items ?? []).map { try collectionTrack(from: $0) }
        return (songs, page.totalRecordCount.map(Int.init) ?? songs.count)
    }

    /// The first songs to shuffle the whole library with, and where loading the rest of `sort` carries on.
    /// With several music libraries they're a random sample from each in proportion to its songs, so the
    /// first songs come from all of them, and the rest load from the start, skipping the sample.
    /// Otherwise they're the first page, as before.
    public func shuffleStart(
        sort: SongSort = .title, limit: Int = 200
    ) async throws -> (songs: [LibraryTrack], total: Int, nextStartIndex: Int) {
        guard case .several(let ids) = musicLibraryScope(parentId: nil, isPlaylists: false) else {
            let page = try await songs(sort: sort, startIndex: 0, limit: limit)
            return (page.songs, page.total, page.songs.count)
        }
        let (_, count) = try collectionPage(startIndex: 0, limit: limit)
        var query = collectionQuery(type: .audio)
        query.limit = count
        query.sortBy = [.random]
        query.fields = [.mediaSources]
        query.enableUserData = true
        let sample = try await musicLibrarySample(query, libraries: ids)
        return (try sample.items.map { try collectionTrack(from: $0) }, sample.total, 0)
    }

    /// Albums released in a decade, newest first.
    public func albums(
        in decade: Decade, startIndex: Int, limit: Int
    ) async throws -> (albums: [AlbumSummary], total: Int) {
        let (start, count) = try collectionPage(startIndex: startIndex, limit: limit)
        guard let firstYear = Int32(exactly: decade.startYear), firstYear <= Int32.max - 9 else {
            throw JellyfinCollectionsError.invalidPage
        }
        var query = collectionQuery(type: .musicAlbum)
        query.startIndex = start
        query.limit = count
        query.years = (0..<10).map { firstYear + Int32($0) }
        query.fields = [.dateCreated]
        query.sortBy = [.productionYear, .sortName]
        query.sortOrder = [.descending, .ascending]
        let page = try await musicLibraryItems(query)
        let albums = try (page.items ?? []).map { try collectionAlbumSummary(from: $0) }
        return (albums, page.totalRecordCount.map(Int.init) ?? albums.count)
    }

    /// Saves (true) or unsaves a song, album, artist or playlist (Jellyfin favorites).
    public func setFavorite(_ isFavorite: Bool, itemId: String) async throws {
        invalidateReads()
        defer { invalidateReads() }
        if isFavorite {
            let response = try await client.markFavoriteItem(
                .init(
                    path: .init(itemId: itemId), query: .init(userId: connection.userId)
                ))
            switch response {
            case .ok: break
            case .unauthorized: if let notReady = ServerNotReady(status: 401) { throw notReady }
            case .serviceUnavailable: if let notReady = ServerNotReady(status: 503) { throw notReady }
            case .undocumented(let status, _): if let notReady = ServerNotReady(status: status) { throw notReady }
            default: break
            }
            _ = try response.ok
        } else {
            let response = try await client.unmarkFavoriteItem(
                .init(
                    path: .init(itemId: itemId), query: .init(userId: connection.userId)
                ))
            switch response {
            case .ok: break
            case .unauthorized: if let notReady = ServerNotReady(status: 401) { throw notReady }
            case .serviceUnavailable: if let notReady = ServerNotReady(status: 503) { throw notReady }
            case .undocumented(let status, _): if let notReady = ServerNotReady(status: status) { throw notReady }
            default: break
            }
            _ = try response.ok
        }
        // A song that is playing loses this change when it stops; its stop report sends it again.
        await JellyfinPlayingFavorites.shared.favoriteChanged(
            isFavorite, for: .init(userId: connection.userId, itemId: itemId)
        )
    }

    /// Appends songs to the playlist for the current listener.
    public func add(_ itemIds: [String], toPlaylist playlistId: String) async throws {
        invalidateReads()
        defer { invalidateReads() }
        // The ids go in the request's address, so a long list takes several requests, in order.
        for ids in PlaylistFilterRules.chunks(itemIds) {
            let response = try await client.addItemToPlaylist(
                .init(
                    path: .init(playlistId: playlistId), query: .init(ids: ids, userId: connection.userId)
                ))
            _ = try response.noContent
        }
    }

    /// Creates a playlist containing `itemIds` and returns it.
    public func createPlaylist(named name: String, itemIds: [String]) async throws -> PlaylistSummary {
        invalidateReads()
        defer { invalidateReads() }
        let response = try await client.createPlaylist(
            .init(
                body: .json(
                    .init(
                        value1: .init(
                            name: name, ids: itemIds, userId: connection.userId, mediaType: .init(value1: .audio)
                        )))))
        let result = try response.ok.body.json
        guard let id = result.id, !id.isEmpty else { throw JellyfinCollectionsError.missingItemId }
        let itemResponse = try await client.getItem(
            .init(path: .init(itemId: id), query: .init(userId: connection.userId)))
        return try collectionPlaylistSummary(from: itemResponse.ok.body.json)
    }

    /// Removes playlist entries by entry id, preserving any other copies of their songs. Where the server can only
    /// remove every copy of a song at once, asking for some of them throws `PlaylistEditError.otherCopiesWouldGo`
    /// and removes nothing; asking for all of them removes them.
    public func remove(entryIds: [String], fromPlaylist playlistId: String) async throws {
        invalidateReads()
        defer { invalidateReads() }
        try await checkEveryCopyIsMeant(entryIds, inPlaylist: playlistId)
        var seen: Set<String> = []
        let serverIDs = entryIds.map { PlaylistCopies.split($0).serverID }.filter { seen.insert($0).inserted }
        for ids in PlaylistFilterRules.chunks(serverIDs) {
            let response = try await client.removeItemFromPlaylist(
                .init(
                    path: .init(playlistId: playlistId), query: .init(entryIds: ids)
                ))
            _ = try response.noContent
        }
    }

    /// Jellyfin from 10.10 removes by the song, whatever copy was meant, so the playlist's own list of songs is
    /// looked at first. A server without that list (10.9) has an id for every copy.
    private func checkEveryCopyIsMeant(_ entryIds: [String], inPlaylist playlistId: String) async throws {
        var meant: [String: Set<Int>] = [:]
        for id in entryIds {
            let (serverID, number) = PlaylistCopies.split(id)
            guard PlaylistFilterRules.isLibraryId(serverID) else { continue }
            meant[PlaylistFilterRules.normalized(serverID), default: []].insert(number)
        }
        guard !meant.isEmpty else { return }
        var held: [String: Int] = [:]
        for id in await playlistSongIds(playlistId) ?? [] { held[PlaylistFilterRules.normalized(id), default: 0] += 1 }
        // A second copy says there is a first, even when the list couldn't be read.
        if meant.contains(where: { max(held[$0.key, default: 0], $0.value.max() ?? 1) > $0.value.count }) {
            throw PlaylistEditError.otherCopiesWouldGo
        }
    }
}

extension JellyfinLibrary {
    func collectionPage(startIndex: Int, limit: Int) throws -> (Int32, Int32) {
        guard startIndex >= 0, limit > 0,
            let start = Int32(exactly: startIndex), let count = Int32(exactly: limit)
        else {
            throw JellyfinCollectionsError.invalidPage
        }
        return (start, count)
    }

    func collectionQuery(type: Components.Schemas.BaseItemKind) -> Operations.GetItems.Input.Query {
        var query = Operations.GetItems.Input.Query()
        query.userId = connection.userId
        query.recursive = true
        query.includeItemTypes = [type]
        query.enableTotalRecordCount = true
        query.enableImageTypes = [.primary]
        return query
    }

    /// Every playlist the server lists for the listener, most recently created first.
    func playlistItems() async throws -> [Components.Schemas.BaseItemDto] {
        try await reads.value(
            scope: readScope, operation: "playlists", arguments: [connection.musicLibraryIds.isEmpty ? "" : "etag"]
        ) { [self] in
            try await readPlaylistItems()
        }
    }

    private func readPlaylistItems() async throws -> [Components.Schemas.BaseItemDto] {
        var query = collectionQuery(type: .playlist)
        // Playlists report their length as cumulative run time, only when asked.
        query.fields = [.childCount, .dateCreated, .cumulativeRunTimeTicks, .canDelete]
        // A playlist's Etag changes whenever it's saved, so the library filter's check holds until then.
        if !connection.musicLibraryIds.isEmpty { query.fields?.append(.etag) }
        query.sortBy = [.dateCreated]
        query.sortOrder = [.descending]
        return try await collectionItems(query: query)
    }

    /// The song list in one order, without its page. The letter index looks for its places in the title list.
    func songsQuery(sort: SongSort) -> Operations.GetItems.Input.Query {
        var query = collectionQuery(type: .audio)
        query.fields = [.mediaSources]
        query.enableUserData = true
        query.sortOrder = [.ascending]
        switch sort {
        case .title:
            // Not by sort name alone: a song's begins with its disc and track number. After the title, the album and the
            // sort name keep songs of the same title in one order, so that no page repeats one or leaves it out.
            query.sortBy = [.name, .album, .sortName]
        case .artist:
            // The album's artist: by a song's own the server takes whichever of them comes first in the alphabet, so
            // a guest's name would decide where a song stands.
            query.sortBy = [.albumArtist, .album, .parentIndexNumber, .indexNumber]
        case .album:
            query.sortBy = [.album, .parentIndexNumber, .indexNumber]
        case .recentlyAdded:
            query.sortBy = [.dateCreated]
            query.sortOrder = [.descending]
        case .mostPlayed:
            query.sortBy = [.playCount]
            query.sortOrder = [.descending]
        }
        return query
    }

    private func collectionItems(
        query: Operations.GetItems.Input.Query
    ) async throws -> [Components.Schemas.BaseItemDto] {
        var query = query
        query.limit = 200
        var items: [Components.Schemas.BaseItemDto] = []
        while true {
            query.startIndex = Int32(exactly: items.count)
            guard query.startIndex != nil else { throw JellyfinCollectionsError.invalidPage }
            let page = try await musicLibraryItems(query)
            let batch = page.items ?? []
            items += batch
            if batch.isEmpty { break }
            if let total = page.totalRecordCount {
                if items.count >= Int(total) { break }
            } else if batch.count < 200 {
                break
            }
        }
        return items
    }

    private func collectionPlaylistItems(
        id: String, limit: Int?
    ) async throws -> (items: [Components.Schemas.BaseItemDto], total: Int) {
        if let limit { return try await playlistEntryItems(id: id, startIndex: 0, limit: limit) }
        var query = Operations.GetPlaylistItems.Input.Query()
        query.userId = connection.userId
        query.limit = 200
        query.fields = [.mediaSources]
        query.enableUserData = true
        var items: [Components.Schemas.BaseItemDto] = []
        while true {
            try Task.checkCancellation()
            query.startIndex = Int32(exactly: items.count)
            guard query.startIndex != nil else { throw JellyfinCollectionsError.invalidPage }
            let response = try await client.getPlaylistItems(.init(path: .init(playlistId: id), query: query))
            let page = try response.ok.body.json
            let batch = page.items ?? []
            items += batch
            if batch.isEmpty { break }
            if let total = page.totalRecordCount {
                if items.count >= Int(total) { break }
            } else if batch.count < 200 {
                break
            }
        }
        return (items, items.count)
    }

    func collectionArtistSummary(from item: Components.Schemas.BaseItemDto) throws -> ArtistSummary {
        guard let id = item.id, !id.isEmpty else { throw JellyfinCollectionsError.missingItemId }
        return ArtistSummary(
            id: id,
            name: item.name ?? "",
            artworkURL: artworkURL(itemId: id, tag: item.imageTags?.additionalProperties["Primary"]),
            albumCount: (item.albumCount ?? item.childCount).map(Int.init),
            songCount: item.songCount.map(Int.init)
        )
    }

    func collectionAlbumSummary(from item: Components.Schemas.BaseItemDto) throws -> AlbumSummary {
        guard let id = item.id, !id.isEmpty else { throw JellyfinCollectionsError.missingItemId }
        return AlbumSummary(
            id: id,
            title: item.name ?? "",
            artist: item.albumArtist ?? item.albumArtists?.first?.name ?? item.artists?.first ?? "",
            year: item.productionYear.map(Int.init),
            artworkURL: artworkURL(itemId: id, tag: item.imageTags?.additionalProperties["Primary"]),
            dateAdded: item.dateCreated?.known
        )
    }

    /// Whether allstarr builds this playlist itself, a mix or a smart playlist, and answers any change to its songs
    /// with 409 "Playlist is read-only". Servers from before the explicit flag mark their mixes by kind alone.
    static func isReadOnlyPlaylist(_ item: Components.Schemas.BaseItemDto) -> Bool {
        if item.allstarrReadOnly == true { return true }
        switch item.allstarrPlaylistKind?.lowercased() {
        case "mix", "smart": return true
        default: return false
        }
    }

    /// Whether the listener can change the playlist's songs. The server's word on their rights decides: CanDelete is
    /// also true for an administrator, who can't edit someone else's playlist, and false for someone it is shared
    /// with who can. It stands in where the server doesn't say. allstarr's read-only playlists are the listener's to
    /// play but not to edit.
    static func canEditPlaylist(
        _ item: Components.Schemas.BaseItemDto, rights: PlaylistEditRights = .unknown
    ) -> Bool {
        if isReadOnlyPlaylist(item) { return false }
        switch rights {
        case .editor: return true
        case .reader: return false
        // allstarr may list a playlist of its own that the Jellyfin behind it doesn't know.
        case .notListed: return item.canDelete == true && item.allstarrPlaylistKind != nil
        case .unknown: return item.canDelete == true
        }
    }

    func collectionPlaylistSummary(from item: Components.Schemas.BaseItemDto) throws -> PlaylistSummary {
        guard let id = item.id, !id.isEmpty else { throw JellyfinCollectionsError.missingItemId }
        return PlaylistSummary(
            id: id,
            name: item.name ?? "",
            songCount: item.childCount.map(Int.init) ?? 0,
            // Either field can be present and 0 while the other has the length.
            duration: [item.runTimeTicks, item.cumulativeRunTimeTicks].compactMap { $0 }.max().map {
                Double($0) / 10_000_000
            } ?? 0,
            artworkURL: artworkURL(itemId: id, tag: item.imageTags?.additionalProperties["Primary"]),
            dateCreated: item.dateCreated?.known,
            source: PlaylistSource(allstarrKind: item.allstarrPlaylistKind),
            isKeptByAllstarr: item.allstarrPlaylistKind != nil
        )
    }

    func collectionTrack(from item: Components.Schemas.BaseItemDto) throws -> LibraryTrack {
        let albumArtists = (item.albumArtists ?? []).compactMap(\.name) + [item.albumArtist].compactMap { $0 }
        let primaryArtists = albumArtists.isEmpty ? Array((item.artists ?? []).prefix(1)) : albumArtists
        var seen = Set(primaryArtists.map { $0.lowercased() })
        let featuring = (item.artists ?? []).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        return LibraryTrack(
            track: try playableTrack(from: item),
            playCount: item.userData?.value1.playCount.map(Int.init) ?? 0,
            isFavorite: item.userData?.value1.isFavorite ?? false,
            featuring: featuring, hasLyrics: item.hasLyrics ?? false, genres: item.genres ?? []
        )
    }

    private func collectionGenres(from albums: [Components.Schemas.BaseItemDto]) -> [String] {
        var counts: [String: Int] = [:]
        for album in albums {
            for genre in Set(album.genres ?? []) where !genre.isEmpty {
                counts[genre, default: 0] += 1
            }
        }
        return counts.keys.sorted {
            let left = counts[$0, default: 0]
            let right = counts[$1, default: 0]
            return left == right ? $0 < $1 : left > right
        }
    }
}

private enum JellyfinCollectionsError: Error {
    case invalidPage
    case missingItemId
    case missingPlaylistEntryId
}
