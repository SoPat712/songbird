import Foundation
import JellyfinAPI
import SongbirdModels

extension JellyfinLibrary {
    /// The music libraries the server shares with the listener, in the server's order.
    /// Hidden ones count too: their songs still show up in "All music libraries".
    public func musicLibraries() async throws -> [MusicLibrary] {
        let response = try await client.getUserViews(
            .init(
                query: .init(
                    userId: connection.userId, includeExternalContent: false, includeHidden: true
                )))
        return (try response.ok.body.json.items ?? []).compactMap { item in
            guard item.collectionType?.value1 == .music, let id = item.id, !id.isEmpty else { return nil }
            return MusicLibrary(id: id, name: item.name ?? "")
        }
    }

    /// Every list a person browses comes straight from the chosen music libraries. "All music
    /// libraries" and a single library take one request, as they always have; several are read side by side
    /// and merged in the list's own order. A query with its own parent, and playlists, which live outside
    /// music libraries, keep every song.
    public func musicLibraryItems(
        _ query: Operations.GetItems.Input.Query
    ) async throws -> Components.Schemas.BaseItemDtoQueryResult {
        let client = client
        switch musicLibraryScope(parentId: query.parentId, isPlaylists: query.includeItemTypes == [.playlist]) {
        case .all:
            return try await client.getItems(.init(query: query)).ok.body.json
        case .one(let id):
            var query = query
            query.parentId = id
            return try await client.getItems(.init(query: query)).ok.body.json
        case .several(let ids):
            return try await mergedList(query, libraries: ids) {
                try await client.getItems(.init(query: $0)).ok.body.json
            }
        }
    }

    /// Counts the songs a count-only query matches in the chosen music libraries.
    /// Throws `SongOffsetError.unavailable` when the server can't count them.
    public func musicLibrarySongCount(_ query: Operations.GetItems.Input.Query) async throws -> Int {
        try await musicLibrarySongCounts(query).reduce(0, +)
    }
}

extension JellyfinLibrary {
    /// The same rule for album artists, which come from their own endpoint.
    func musicLibraryAlbumArtists(
        _ query: Operations.GetAlbumArtists.Input.Query
    ) async throws -> Components.Schemas.BaseItemDtoQueryResult {
        let client = client
        switch musicLibraryScope(parentId: query.parentId, isPlaylists: false) {
        case .all:
            return try await client.getAlbumArtists(.init(query: query)).ok.body.json
        case .one(let id):
            var query = query
            query.parentId = id
            return try await client.getAlbumArtists(.init(query: query)).ok.body.json
        case .several(let ids):
            return try await mergedList(query, libraries: ids) {
                try await client.getAlbumArtists(.init(query: $0)).ok.body.json
            }
        }
    }

    /// A list in the server's own order, such as search results, from each chosen library in turn: each one's
    /// first item, then each one's second, and so on, rather than one library's before the next.
    func musicLibraryItemsInTurn(
        _ query: Operations.GetItems.Input.Query
    ) async throws -> [Components.Schemas.BaseItemDto] {
        guard case .several(let ids) = musicLibraryScope(parentId: query.parentId, isPlaylists: false) else {
            return try await musicLibraryItems(query).items ?? []
        }
        let client = client
        let lists = try await eachMusicLibrary(ids) { id in
            var query = query
            query.parentId = id
            return try await client.getItems(.init(query: query)).ok.body.json.items ?? []
        }
        return MusicLibraryMerge.interleaved(lists)
    }

    /// A random sample from several chosen libraries: each gives its share of the query's limit in
    /// proportion to how many items it has, so a large library doesn't crowd out the rest. The total is
    /// every library's added up.
    func musicLibrarySample(
        _ query: Operations.GetItems.Input.Query, libraries ids: [String]
    ) async throws -> (items: [Components.Schemas.BaseItemDto], total: Int) {
        var sample = query
        sample.enableTotalRecordCount = true
        let request = sample
        let client = client
        let samples = try await eachMusicLibrary(ids) { id in
            var query = request
            query.parentId = id
            let page = try await client.getItems(.init(query: query)).ok.body.json
            let items = page.items ?? []
            return (items: items, total: page.totalRecordCount.map(Int.init) ?? items.count)
        }
        let shares = MusicLibraryMerge.sampleShares(of: Int(query.limit ?? 0), counts: samples.map { $0.total })
        let picked = zip(samples, shares).map { Array($0.items.prefix($1)) }
        return (MusicLibraryMerge.interleaved(picked), samples.reduce(0) { $0 + $1.total })
    }

    /// Counts a count-only song query once for every music library, or once per chosen library.
    func musicLibrarySongCounts(_ query: Operations.GetItems.Input.Query) async throws -> [Int] {
        let client = client
        let count: @Sendable (Operations.GetItems.Input.Query) async throws -> Int = { query in
            let response = try await client.getItems(.init(query: query))
            if case .undocumented(let status, _) = response, [400, 404, 422, 501].contains(status) {
                throw SongOffsetError.unavailable
            }
            guard let total = try response.ok.body.json.totalRecordCount, total >= 0 else {
                throw SongOffsetError.unavailable
            }
            return Int(total)
        }
        switch musicLibraryScope(parentId: query.parentId, isPlaylists: false) {
        case .all:
            return [try await count(query)]
        case .one(let id):
            var query = query
            query.parentId = id
            return [try await count(query)]
        case .several(let ids):
            return try await eachMusicLibrary(ids) { id in
                var query = query
                query.parentId = id
                return try await count(query)
            }
        }
    }
}
