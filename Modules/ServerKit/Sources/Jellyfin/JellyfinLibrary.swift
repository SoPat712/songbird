import Foundation
import JellyfinAPI
import OpenAPIRuntime
import OpenAPIURLSession
import SongbirdModels
import os

/// Reads Jellyfin albums and maps server metadata into library models.
public struct JellyfinLibrary: Sendable {
    let connection: JellyfinConnection
    let client: JellyfinAPI.Client
    let playlistTransport: any ClientTransport
    let readScope: JellyfinReadCache.Scope
    let reads: JellyfinReadCache
    private let albumGains = JellyfinAlbumGainCache()

    /// Creates an authenticated library with an injectable HTTP transport.
    public init(connection: JellyfinConnection, transport: (any ClientTransport)? = nil) {
        self.init(connection: connection, transport: transport, reads: .shared)
    }

    init(connection: JellyfinConnection, transport: (any ClientTransport)?, reads: JellyfinReadCache) {
        self.connection = connection
        let httpTransport = transport ?? URLSessionTransport.api
        self.client = connection.makeClient(transport: httpTransport)
        self.playlistTransport = TransportSecurityClientTransport(
            policy: connection.securityPolicy, transport: httpTransport, retries: .never
        )
        self.readScope = JellyfinReadCache.Scope(connection: connection, transport: transport)
        self.reads = reads
    }

    /// Reads item metadata once for screens appearing together, retaining successful results for three seconds.
    func jellyfinItem(id: String) async throws -> Components.Schemas.BaseItemDto {
        try await reads.value(scope: readScope, operation: "item", arguments: [id]) { [self] in
            try await client.getItem(.init(path: .init(itemId: id), query: .init(userId: connection.userId))).ok.body
                .json
        }
    }

    /// Discards this listener's brief metadata cache after a library edit.
    public func invalidateReads() {
        reads.invalidate(readScope.identity)
    }

    /// Returns one page of albums and the server's total matching record count.
    public func albums(
        sort: AlbumSort = .recentlyAdded, startIndex: Int, limit: Int
    ) async throws -> (albums: [AlbumSummary], total: Int) {
        guard startIndex >= 0, limit > 0,
            let start = Int32(exactly: startIndex), let count = Int32(exactly: limit)
        else {
            throw LibraryError.invalidPage
        }
        var query = albumQuery()
        query.startIndex = start
        query.limit = count
        switch sort {
        case .recentlyAdded:
            query.sortBy = [.dateCreated]
            query.sortOrder = [.descending]
        case .title:
            query.sortBy = [.sortName]
            query.sortOrder = [.ascending]
        case .artist:
            query.sortBy = [.albumArtist, .sortName]
            query.sortOrder = [.ascending]
        case .year:
            query.sortBy = [.productionYear]
            query.sortOrder = [.descending]
        case .mostPlayed:
            query.sortBy = [.playCount, .sortName]
            query.sortOrder = [.descending, .ascending]
        }
        let page = try await musicLibraryItems(query)
        let albums = try (page.items ?? []).map { try albumSummary(from: $0) }
        return (albums, page.totalRecordCount.map(Int.init) ?? albums.count)
    }

    /// Loads an album, all its songs and up to ten other albums by its album artist.
    /// An album with its songs. `includesMoreFromArtist: false` leaves the artist's other albums empty, for a
    /// page that loads that shelf apart (`moreFromArtist(ofAlbum:)`) so its songs don't wait for it.
    public func album(id: String, includesMoreFromArtist: Bool = true) async throws -> AlbumDetail {
        async let albumItem = jellyfinItem(id: id)
        async let songs = albumSongs(id: id)
        let item = try await albumItem
        await albumGains.store(item.normalizationGain, for: id)
        let summary = try albumSummary(from: item)
        let songItems = try await songs
        let tracks = try songItems.map { song in
            LibraryTrack(
                track: try playableTrack(from: song, albumGain: item.normalizationGain),
                playCount: song.userData?.value1.playCount.map(Int.init) ?? 0,
                isFavorite: song.userData?.value1.isFavorite ?? false,
                featuring: featuringArtists(from: song, album: item),
                hasLyrics: song.hasLyrics ?? false
            )
        }.sorted { lhs, rhs in
            let left = (lhs.track.discNumber ?? 1, lhs.track.trackNumber ?? 0, lhs.id)
            let right = (rhs.track.discNumber ?? 1, rhs.track.trackNumber ?? 0, rhs.id)
            return left < right
        }
        let quality = songItems.map { audioQuality(from: $0) }.max { lhs, rhs in
            (lhs.isLossless ? 1 : 0, lhs.bitDepth ?? 0, lhs.sampleRate ?? 0, lhs.bitrate ?? 0)
                < (rhs.isLossless ? 1 : 0, rhs.bitDepth ?? 0, rhs.sampleRate ?? 0, rhs.bitrate ?? 0)
        }
        return AlbumDetail(
            summary: summary,
            genres: item.genres ?? [],
            songCount: tracks.count,
            totalDuration: tracks.reduce(0) { $0 + ($1.track.duration ?? 0) },
            playCount: tracks.reduce(0) { $0 + $1.playCount },
            quality: quality,
            releaseDate: Self.releaseDate(item.premiereDate),
            label: item.studios?.first?.name,
            tracks: tracks,
            moreFromArtist: includesMoreFromArtist ? try await otherAlbums(from: item) : []
        )
    }

    /// The artist's other albums for an album page's shelf, newest first.
    public func moreFromArtist(ofAlbum id: String) async throws -> [AlbumSummary] {
        let item = try await jellyfinItem(id: id)
        return try await otherAlbums(from: item)
    }

    /// Builds an album image URL. Missing image tags mean the item has no artwork.
    public func artworkURL(itemId: String, tag: String?, width: Int = 600) -> URL? {
        guard let tag, !tag.isEmpty, width > 0 else {
            // The answer names no cover for the item; one named later is a change (`CoverVersions`).
            if tag?.isEmpty != false { CoverVersions.shared.noteMissing(itemId: itemId) }
            return nil
        }
        let url = try? connection.url(
            path: ["Items", itemId, "Images", "Primary"],
            query: [
                URLQueryItem(name: "fillWidth", value: String(width)),
                URLQueryItem(name: "quality", value: "90"),
                URLQueryItem(name: "tag", value: tag),
            ])
        #if DEBUG
        if let url, DebugLateCovers.holds(itemId: itemId, tag: tag, url: url) { return nil }
        #endif
        // The server's answers name each cover's version here; whatever shows the cover follows it (`CoverVersions`).
        if let url { CoverVersions.shared.note(itemId: itemId, tag: tag, url: url) }
        return url
    }

    /// Maps a song into the shared playback contract, using its album's normalization gain.
    public func playableTrack(
        from item: Components.Schemas.BaseItemDto, albumGain: Float? = nil
    ) throws -> PlayableTrack {
        guard let id = item.id, !id.isEmpty else { throw LibraryError.missingItemId }
        let source = item.mediaSources?.first
        let ownCover = { self.artworkURL(itemId: id, tag: item.imageTags?.additionalProperties["Primary"]) }
        let albumCover = { item.albumId.flatMap { self.artworkURL(itemId: $0, tag: item.albumPrimaryImageTag) } }
        // allstarr's streamed songs (ext- ids) may name an album that has no image of its own,
        // so their own cover comes first; library songs keep the album's cover.
        let artwork = id.hasPrefix("ext-") ? ownCover() ?? albumCover() : albumCover() ?? ownCover()
        // A copy of this song loaded elsewhere without a cover finds this one by the song's id (`CoverVersions`).
        if let artwork { CoverVersions.shared.note(song: id, shows: artwork) }
        return PlayableTrack(
            id: id,
            title: item.name ?? "",
            // The song's own artists, so compilation tracks don't all read "Various Artists".
            artist: Self.artistLine(item.artists ?? []) ?? item.albumArtist ?? "",
            artistId: item.artistItems?.first?.id ?? item.albumArtists?.first?.id,
            artists: TrackArtist.several((item.artistItems ?? []).map { ($0.id, $0.name) }),
            album: item.album,
            albumId: item.albumId,
            discNumber: item.parentIndexNumber.map(Int.init),
            trackNumber: item.indexNumber.map(Int.init),
            duration: item.runTimeTicks.map { Double($0) / 10_000_000 },
            artworkURL: artwork,
            trackGain: item.normalizationGain,
            albumGain: albumGain,
            container: Self.container(source?.container) ?? Self.container(item.container),
            bitrate: source?.bitrate.map(Int.init)
        )
    }

    /// Resolves missing album loudness metadata, sharing requests and cached results per connection.
    /// `cachedOnly` avoids starting a server request while playback is offline.
    public func albumGain(for track: PlayableTrack, cachedOnly: Bool = false) async throws -> Float? {
        if let gain = track.albumGain { return gain }
        guard let albumId = track.albumId, !albumId.isEmpty else { return nil }
        return try await albumGains.gain(for: albumId, cachedOnly: cachedOnly) { [self] in
            try await jellyfinItem(id: albumId).normalizationGain
        }
    }

    /// One container name. Jellyfin gives an MP4 family file's own field as every name it could go by
    /// ("mov,mp4,m4a,3gp,3g2,mj2"), which matched no format Songbird plays, so M4A songs were converted to MP3.
    static func container(_ value: String?) -> String? {
        guard let names = value?.lowercased().split(separator: ",").map(String.init), let first = names.first else {
            return nil
        }
        guard names.count > 1 else { return value }
        return ["m4a", "mp4"].first(where: names.contains) ?? first
    }

    /// Reads the first audio stream's codec and resolution, falling back to the container.
    public func audioQuality(from item: Components.Schemas.BaseItemDto) -> AudioQuality {
        let source = item.mediaSources?.first
        let streams = source?.mediaStreams ?? item.mediaStreams ?? []
        let stream =
            streams.first { $0._type?.value1 == .audio }
            ?? streams.first { $0._type == nil && $0.codec != nil }
        let codec = stream?.codec ?? source?.container ?? item.container
        let normalized = codec?.lowercased() ?? ""
        let lossless =
            ["flac", "alac", "wav", "aiff", "aif", "ape", "wavpack", "wv", "tta", "dsd", "dsf", "dff"].contains(
                normalized)
            || normalized.hasPrefix("pcm_") || normalized.hasPrefix("dsd_")
        return AudioQuality(
            codec: codec,
            isLossless: lossless,
            bitDepth: stream?.bitDepth.map(Int.init),
            sampleRate: stream?.sampleRate.map(Int.init),
            bitrate: stream?.bitRate.map(Int.init) ?? source?.bitrate.map(Int.init)
        )
    }

    func albumSummary(from item: Components.Schemas.BaseItemDto) throws -> AlbumSummary {
        guard let id = item.id, !id.isEmpty else { throw LibraryError.missingItemId }
        return AlbumSummary(
            id: id,
            title: item.name ?? "",
            artist: item.albumArtist ?? item.albumArtists?.first?.name ?? item.artists?.first ?? "",
            year: item.productionYear.map(Int.init),
            artworkURL: artworkURL(itemId: id, tag: item.imageTags?.additionalProperties["Primary"]),
            dateAdded: item.dateCreated?.known,
            songCount: item.childCount.map(Int.init)
        )
    }

    /// Albums from the library like this one, from the server's Similar Items.
    public func similarAlbums(to albumId: String, limit: Int = 12) async throws -> [AlbumSummary] {
        guard limit > 0, let count = Int32(exactly: limit) else { return [] }
        let response = try await client.getSimilarItems(
            .init(
                path: .init(itemId: albumId),
                query: .init(userId: connection.userId, limit: count, fields: [.childCount, .dateCreated])
            ))
        return (try response.ok.body.json.items ?? []).compactMap { item in
            guard item._type?.value1 == .musicAlbum, item.id != albumId else { return nil }
            return try? albumSummary(from: item)
        }
    }

    /// With allstarr, Jellyfin's Similar Items answer with library and service albums together, each with where it
    /// comes from and its service's mark, so one request fills You may also like.
    public func similarAlbumPicks(to albumId: String, limit: Int = 12) async throws -> [AllstarrSimilarAlbum] {
        guard limit > 0, let count = Int32(exactly: limit) else { return [] }
        let response = try await client.getSimilarItems(
            .init(
                path: .init(itemId: albumId),
                query: .init(userId: connection.userId, limit: count, fields: [.childCount, .dateCreated])
            ))
        return (try response.ok.body.json.items ?? []).compactMap { item in
            guard item._type?.value1 == .musicAlbum, item.id != albumId, let album = try? albumSummary(from: item)
            else { return nil }
            let source = item.allstarrSource ?? "library"
            return AllstarrSimilarAlbum(
                album: album,
                artistId: item.albumArtists?.first?.id ?? item.artistItems?.first?.id,
                source: source,
                isExternal: album.id.hasPrefix("ext-"),
                provider: item.allstarrProvider.map { mark in
                    AllstarrProvider(
                        id: mark.id ?? source, name: mark.name ?? source,
                        iconURL: connection.allstarrResourceURL(mark.iconUrl),
                        glyphURL: connection.allstarrResourceURL(mark.glyphUrl)
                    )
                }
            )
        }
    }

    private func albumQuery() -> Operations.GetItems.Input.Query {
        var query = Operations.GetItems.Input.Query()
        query.userId = connection.userId
        query.recursive = true
        query.includeItemTypes = [.musicAlbum]
        // ProductionYear, album artists and image tags are returned without extra fields.
        query.fields = [.primaryImageAspectRatio, .dateCreated, .childCount]
        query.enableTotalRecordCount = true
        query.enableImageTypes = [.primary]
        return query
    }

    private func albumSongs(id: String) async throws -> [Components.Schemas.BaseItemDto] {
        var query = Operations.GetItems.Input.Query()
        query.userId = connection.userId
        query.parentId = id
        query.recursive = true
        query.includeItemTypes = [.audio]
        query.fields = [.mediaSources, .mediaStreams]
        query.enableUserData = true
        query.enableTotalRecordCount = true
        query.limit = 200
        var items: [Components.Schemas.BaseItemDto] = []
        while true {
            query.startIndex = Int32(exactly: items.count)
            guard query.startIndex != nil else { throw LibraryError.invalidPage }
            let response = try await client.getItems(.init(query: query))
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
        return items
    }

    private func featuringArtists(
        from song: Components.Schemas.BaseItemDto, album: Components.Schemas.BaseItemDto
    ) -> [String] {
        let names =
            (album.albumArtists ?? []).compactMap(\.name)
            + [album.albumArtist, song.albumArtist, album.artists?.first].compactMap { $0 }
        let albumArtists = Set(names.map { $0.lowercased() })
        var seen = albumArtists
        return (song.artists ?? []).filter { artist in
            !artist.isEmpty && seen.insert(artist.lowercased()).inserted
        }
    }

    private func otherAlbums(from album: Components.Schemas.BaseItemDto) async throws -> [AlbumSummary] {
        var query = albumQuery()
        let artistId = album.albumArtists?.first?.id
        let artistName = album.albumArtist ?? album.albumArtists?.first?.name ?? album.artists?.first
        if let artistId {
            query.albumArtistIds = [artistId]
        } else if let artistName, !artistName.isEmpty {
            query.artists = [artistName]
        } else {
            return []
        }
        query.excludeItemIds = album.id.map { [$0] }
        query.limit = 10
        query.sortBy = [.premiereDate, .productionYear]
        query.sortOrder = [.descending]
        let items = try await musicLibraryItems(query).items ?? []
        return try items.filter { item in
            guard item.id != album.id else { return false }
            guard artistId == nil, let artistName else { return true }
            let names =
                (item.albumArtists ?? []).compactMap(\.name)
                + [item.albumArtist, item.artists?.first].compactMap { $0 }
            return names.contains { $0.caseInsensitiveCompare(artistName) == .orderedSame }
        }.prefix(10).map { try albumSummary(from: $0) }
    }

    /// "Juno Reyes & Ada Mirren", "A, B & C", as the queue and Now Playing designs show.
    static func artistLine(_ names: [String]) -> String? {
        let names = names.filter { !$0.isEmpty }
        guard let last = names.last else { return nil }
        guard names.count > 1 else { return last }
        return names.dropLast().joined(separator: ", ") + " & " + last
    }

    private enum LibraryError: Error {
        case invalidPage
        case missingItemId
    }
}

private actor JellyfinAlbumGainCache {
    private var tasks: [String: Task<Float?, any Error>] = [:]

    func store(_ gain: Float?, for albumId: String) {
        guard tasks[albumId] == nil else { return }
        tasks[albumId] = Task { gain }
    }

    func gain(
        for albumId: String, cachedOnly: Bool, load: @escaping @Sendable () async throws -> Float?
    ) async throws -> Float? {
        if let task = tasks[albumId] { return try await task.value }
        guard !cachedOnly else { return nil }
        let task = Task { try await load() }
        tasks[albumId] = task
        do {
            return try await task.value
        } catch {
            tasks[albumId] = nil
            throw error
        }
    }
}

#if DEBUG
/// `-SongbirdDebugCoversLate 30`: for that many seconds after launch the library's answers come without covers, as
/// for albums that have none; then all of them are named at once, as when their pictures are added on the server.
/// It shows on the simulator that every page and the player get a cover they loaded without (`CoverVersions`).
enum DebugLateCovers {
    private static let seconds = UserDefaults.standard.double(forKey: "SongbirdDebugCoversLate")
    private static let launched = Date()
    private static let held = OSAllocatedUnfairLock(initialState: [(itemId: String, tag: String, url: URL)]())

    static func holds(itemId: String, tag: String, url: URL) -> Bool {
        let remaining = seconds - Date().timeIntervalSince(launched)
        guard seconds > 0, remaining > 0 else { return false }
        CoverVersions.shared.noteMissing(itemId: itemId)
        let isFirst = held.withLock { list -> Bool in
            list.append((itemId, tag, url))
            return list.count == 1
        }
        if isFirst {
            DispatchQueue.global().asyncAfter(deadline: .now() + remaining) {
                let covers = held.withLock { list in
                    defer { list = [] }
                    return list
                }
                for cover in covers { CoverVersions.shared.note(itemId: cover.itemId, tag: cover.tag, url: cover.url) }
                FileHandle.standardError.write(Data("LATECOVERS named \(covers.count) covers\n".utf8))
            }
        }
        return true
    }
}
#endif
