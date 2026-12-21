import Foundation
import JellyfinAPI
import OpenAPIRuntime
import SongbirdModels

extension JellyfinLibrary {
    /// Names of the music genres matching `term`, from the server's own search, for "play some jazz".
    /// With several chosen music libraries, each one's genres come in turn, each name once.
    public func musicGenres(matching term: String, limit: Int = 20) async throws -> [String] {
        let (_, count) = try collectionPage(startIndex: 0, limit: limit)
        var query = Operations.GetMusicGenres.Input.Query()
        query.userId = connection.userId
        query.searchTerm = term
        query.limit = count
        query.enableImages = false
        query.enableTotalRecordCount = false
        let base = query
        let client = client
        let read: @Sendable (String?) async throws -> [String] = { parentId in
            var query = base
            query.parentId = parentId
            let response = try await client.musicGenres(.init(query: query))
            if case .undocumented(let status, _) = response { throw MissingRoute(status: status) }
            return Self.genreNames(try response.ok.body.json)
        }
        let scope = musicLibraryScope(parentId: nil, isPlaylists: false)
        do {
            switch scope {
            case .all:
                return try await read(nil)
            case .one(let id):
                return try await read(id)
            case .several(let ids):
                return try await genreNames(in: ids, limit: limit, read: read)
            }
        } catch {
            guard Self.isMissingRoute(error) else { throw error }
            // The route is retired and a later Jellyfin may drop it. /Genres takes its place, and lists music genres
            // when it is asked for one music library at a time.
            let libraries: [String] =
                switch scope {
                case .all: try await musicLibraries().map(\.id)
                case .one(let id): [id]
                case .several(let ids): ids
                }
            return try await genreNames(in: libraries, limit: limit) { parentId in
                let response = try await client.getGenres(
                    .init(
                        query: .init(
                            limit: count, searchTerm: term, parentId: parentId, userId: base.userId,
                            enableImages: false, enableTotalRecordCount: false)))
                return Self.genreNames(try response.ok.body.json)
            }
        }
    }

    /// Each library's genres in turn, each name once.
    private func genreNames(
        in libraries: [String], limit: Int, read: @escaping @Sendable (String?) async throws -> [String]
    ) async throws -> [String] {
        var seen: Set<String> = []
        let names = MusicLibraryMerge.interleaved(try await eachMusicLibrary(libraries) { try await read($0) })
        return Array(names.filter { seen.insert($0).inserted }.prefix(limit))
    }

    private static func genreNames(_ page: Components.Schemas.BaseItemDtoQueryResult) -> [String] {
        (page.items ?? []).compactMap { item in
            guard let name = item.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                return nil
            }
            return name
        }
    }

    /// Whether the server has no such route, as opposed to failing on it.
    private static func isMissingRoute(_ error: any Error) -> Bool {
        guard let status = (error as? ClientError)?.response?.status.code ?? (error as? MissingRoute)?.status else {
            return false
        }
        return [404, 405, 410, 501].contains(status)
    }

    private struct MissingRoute: Error { let status: Int }

    /// Up to `limit` songs in a genre, in random order, so one request starts a varied queue. With several
    /// chosen music libraries, each gives its share in proportion to its songs in the genre.
    ///
    /// The server's list of genres also holds those that only albums or artists carry: tags from the album's or the
    /// artist's own page that no song file has. Asked for its songs, such a genre gave none and its page was empty
    /// It gives its albums' songs, or else its artists'.
    public func genreSongs(named genre: String, limit: Int = 200) async throws -> [LibraryTrack] {
        let tagged = try await genreSongs(limit: limit) { $0.genres = [genre] }
        if !tagged.isEmpty {
            Self.traceGenre(genre, "\(tagged.count) songs carry it")
            return tagged
        }
        var albums = collectionQuery(type: .musicAlbum)
        albums.genres = [genre]
        albums.limit = 40
        albums.sortBy = [.random]
        albums.enableTotalRecordCount = false
        let albumIds = try await musicLibraryItemsInTurn(albums).compactMap(\.id).prefix(60)
        if !albumIds.isEmpty {
            let songs = try await genreSongs(limit: limit) { $0.albumIds = Array(albumIds) }
            Self.traceGenre(genre, "no song carries it; \(albumIds.count) albums do, with \(songs.count) songs")
            if !songs.isEmpty { return songs }
        }
        let artistIds = try await genreArtistIds(genre).prefix(60)
        guard !artistIds.isEmpty else {
            Self.traceGenre(genre, "no song, album or artist carries it")
            return []
        }
        let songs = try await genreSongs(limit: limit) { $0.artistIds = Array(artistIds) }
        Self.traceGenre(genre, "no song or album carries it; \(artistIds.count) artists do, with \(songs.count) songs")
        return songs
    }

    /// The artists a genre is on, whether or not they have albums of their own, from each chosen library.
    private func genreArtistIds(_ genre: String) async throws -> [String] {
        var query = Operations.GetArtists.Input.Query()
        query.userId = connection.userId
        query.genres = [genre]
        query.limit = 40
        query.enableImages = false
        query.enableTotalRecordCount = false
        let base = query
        let client = client
        let read: @Sendable (String?) async throws -> [String] = { parentId in
            var query = base
            query.parentId = parentId
            return (try await client.getArtists(.init(query: query)).ok.body.json.items ?? []).compactMap(\.id)
        }
        switch musicLibraryScope(parentId: nil, isPlaylists: false) {
        case .all: return try await read(nil)
        case .one(let id): return try await read(id)
        case .several(let ids):
            return MusicLibraryMerge.interleaved(try await eachMusicLibrary(ids) { try await read($0) })
        }
    }

    private func genreSongs(
        limit: Int, matching narrow: (inout Operations.GetItems.Input.Query) -> Void
    ) async throws -> [LibraryTrack] {
        let (_, count) = try collectionPage(startIndex: 0, limit: limit)
        var query = collectionQuery(type: .audio)
        narrow(&query)
        query.limit = count
        query.sortBy = [.random]
        query.fields = [.mediaSources]
        query.enableUserData = true
        query.enableTotalRecordCount = false
        if case .several(let ids) = musicLibraryScope(parentId: nil, isPlaylists: false) {
            return try await musicLibrarySample(query, libraries: ids).items.map { try collectionTrack(from: $0) }
        }
        return try (await musicLibraryItems(query).items ?? []).map { try collectionTrack(from: $0) }
    }

    /// `-SongbirdDebugGenreTrace`: says on stderr where a genre's songs came from.
    private static func traceGenre(_ genre: String, _ message: @autoclosure () -> String) {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugGenreTrace") else { return }
        FileHandle.standardError.write(Data("GENRE \(genre): \(message())\n".utf8))
        #endif
    }
}
