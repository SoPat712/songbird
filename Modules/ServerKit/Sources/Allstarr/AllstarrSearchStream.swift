import SongbirdModels
import Foundation
import HTTPTypes
import JellyfinAPI
import OpenAPIRuntime
import OpenAPIURLSession

/// Loads the library independently of each arriving service search batch.
public struct AllstarrSearchStream: Sendable {
    /// One independently completed part of a search.
    public enum Update: Sendable {
        /// The ranked library answer, or nil if its request failed.
        case library(SearchResults?)
        /// One provider's ranked items, ready to insert without waiting for other providers.
        case batch(SearchResults)
        /// A full replacement in the server's relevance order.
        case snapshot(RankedSearchSnapshot)
        /// The services finished, failed or reached the deadline.
        case finished
    }

    private let connection: JellyfinConnection
    private let session: URLSession
    private let streamDuration: Duration

    /// Uses the account's authorization and URL permissions; legacy streams have a twenty-second deadline. Some service
    /// searches send their first results after about 9 s, so ten seconds cut them off; leaving the results or
    /// changing the term cancels the stream sooner. Ranked snapshots have a ten-second deadline.
    public init(connection: JellyfinConnection, session: URLSession = .api, streamDuration: Duration = .seconds(20)) {
        self.connection = connection
        self.session = session
        self.streamDuration = min(streamDuration, .seconds(20))
    }

    /// Whether this term can search services independently. Single characters search only the library.
    public func streamsServices(for term: String, capabilities: AllstarrCapabilities?) -> Bool {
        supportsStream(capabilities) && JellyfinLibrary.searchableTerm(term).count > 1
    }

    /// Keeps legacy search unchanged without the feature, otherwise delivers both requests independently.
    public func search(
        _ term: String, limit: Int = 40, capabilities: AllstarrCapabilities?,
        receive: @escaping @Sendable (Update) async -> Void
    ) async {
        let scoped = supportsStream(capabilities)
        let streaming = streamsServices(for: term, capabilities: capabilities)
        let ranked = capabilities?.usesRankedSearch == true
        // v2's stream is ranked snapshots only, so it stands in for v1's ranked stream and nothing older.
        let onV2 = ranked && capabilities?.liveRoute(.v2Search, v2: "v2", v1: "v1") == "v2"
        let librarySource = SearchResultSource.library(connection: connection, capabilities: capabilities)
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                let library = JellyfinLibrary(
                    connection: connection, transport: URLSessionTransport(configuration: .init(session: session))
                )
                let results = try? await library.search(term, limit: limit, libraryOnly: scoped, session: session)
                guard !Task.isCancelled else { return }
                await receive(.library(results?.labelingLibrary(librarySource)))
            }
            if streaming {
                group.addTask {
                    try? await read(term, limit: limit, ranked: ranked, onV2: onV2, library: librarySource, receive: receive)
                    guard !Task.isCancelled else { return }
                    await receive(.finished)
                }
            }
        }
    }

    private func supportsStream(_ capabilities: AllstarrCapabilities?) -> Bool {
        connection.isAllstarr && (capabilities?.supports(.searchStream) == true || capabilities?.usesRankedSearch == true)
    }

    private func read(
        _ term: String, limit: Int, ranked: Bool, onV2: Bool, library: SearchResultSource?,
        receive: @escaping @Sendable (Update) async -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await readLines(term, limit: limit, ranked: ranked, onV2: onV2, librarySource: library, receive: receive)
            }
            group.addTask {
                try await Task.sleep(for: ranked ? min(streamDuration, .seconds(10)) : streamDuration)
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            try await group.next()
        }
    }

    private func readLines(
        _ term: String, limit: Int, ranked: Bool, onV2: Bool, librarySource: SearchResultSource?,
        receive: @escaping @Sendable (Update) async -> Void
    ) async throws {
        var query = [
            URLQueryItem(name: "q", value: term),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "types", value: "Audio,MusicAlbum,MusicArtist,Playlist"),
        ]
        if ranked { query.append(URLQueryItem(name: "shape", value: "ranked")) }
        var request: URLRequest
        if onV2 {
            request = try AllstarrSearchV2.request(term: term, limit: limit, connection: connection)
        } else {
            let url = try connection.url(path: ["allstarr", "v1", "search"], query: query)
            request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
            request.setValue("application/x-ndjson", forHTTPHeaderField: "Accept")
        }
        let (bytes, response) = try await connection.securityPolicy.bytes(for: request, session: session)
        defer { bytes.task.cancel() }
        // The policy's task delegate records API metrics when this stream completes or is cancelled.
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("application/x-ndjson") == true else {
            throw URLError(.badServerResponse)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            try ServerDateTranscoder().decode(decoder.singleValueContainer().decode(String.self))
        }
        let library = JellyfinLibrary(connection: connection)
        let task = bytes.task
        try await withTaskCancellationHandler {
            var lastRevision: Int?
            for try await line in bytes.lines {
                try Task.checkCancellation()
                guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                if onV2 {
                    let snapshot = try AllstarrSearchV2.snapshot(
                        from: Data(line.utf8), connection: connection, library: librarySource
                    )
                    if let lastRevision, snapshot.revision <= lastRevision { continue }
                    try Task.checkCancellation()
                    lastRevision = snapshot.revision
                    await receive(.snapshot(snapshot))
                    if snapshot.done { return }
                    continue
                }
                if ranked {
                    let replacement = try decoder.decode(AllstarrRankedSearchLine.self, from: Data(line.utf8))
                    if let lastRevision, replacement.revision <= lastRevision { continue }
                    let snapshot = try library.streamSearchSnapshot(replacement, library: librarySource)
                    try Task.checkCancellation()
                    lastRevision = snapshot.revision
                    await receive(.snapshot(snapshot))
                    if snapshot.done { return }
                    continue
                }
                let batch = try decoder.decode(AllstarrSearchLine.self, from: Data(line.utf8))
                if batch.done == true { return }
                guard let provider = batch.provider, let items = batch.items else { continue }
                let results = try library.streamSearchResults(
                    items, term: term, limit: limit, provider: provider, library: librarySource
                )
                try Task.checkCancellation()
                await receive(.batch(results))
            }
        } onCancel: {
            task.cancel()
        }
    }
}

/// Accumulates one query without moving existing rows or replacing its chosen top result.
public struct SearchStreamResults: Sendable {
    /// The result snapshot, including batches received before the library answers.
    public private(set) var results = SearchResults(top: nil, merged: [])
    /// Whether the library request failed, independently of the service stream.
    public private(set) var libraryFailed = false
    private let requestID: UUID
    private var libraryAnswered = false
    private var firstBatchTop: SearchHit?

    /// Starts an empty accumulator for one query generation.
    public init(requestID: UUID) {
        self.requestID = requestID
    }

    /// Rejects stale generations and drops repeated item identities, preserving arrival order within each type.
    @discardableResult
    public mutating func receive(_ update: AllstarrSearchStream.Update, requestID: UUID) -> Bool {
        guard self.requestID == requestID else { return false }
        switch update {
        case .library(let library):
            libraryAnswered = true
            libraryFailed = library == nil
            var seen: Set<String> = []
            let hits = (library?.merged ?? []).filter { seen.insert($0.id).inserted }
            results.merged = hits + results.merged.filter { seen.insert($0.id).inserted }
            results.top = library?.top ?? firstBatchTop
            // The library's row wins its identity, so its source does too.
            results.sources.merge(library?.sources ?? [:]) { _, new in new }
        case .batch(let batch):
            if firstBatchTop == nil { firstBatchTop = batch.top }
            var seen = Set(results.merged.map(\.id))
            for hit in batch.merged where seen.insert(hit.id).inserted {
                let index = results.merged.lastIndex { Self.sameKind($0, hit) }.map { $0 + 1 } ?? results.merged.endIndex
                results.merged.insert(hit, at: index)
                if results.sources[hit.id] == nil { results.sources[hit.id] = batch.sources[hit.id] }
            }
            if let top = batch.top, results.sources[top.id] == nil { results.sources[top.id] = batch.sources[top.id] }
            if libraryAnswered, results.top == nil { results.top = firstBatchTop }
        case .snapshot:
            return false
        case .finished:
            break
        }
        return true
    }

    private static func sameKind(_ left: SearchHit, _ right: SearchHit) -> Bool {
        switch (left, right) {
        case (.song, .song), (.album, .album), (.artist, .artist), (.playlist, .playlist): true
        default: false
        }
    }
}

/// Adds the ungenerated scope query item while retaining generated search serialization and ranking.
struct AllstarrLibrarySearchTransport: ClientTransport {
    private let transport: TransportSecurityClientTransport

    init(connection: JellyfinConnection, session: URLSession) {
        transport = TransportSecurityClientTransport(
            policy: connection.securityPolicy, transport: URLSessionTransport(configuration: .init(session: session))
        )
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        if operationID == Operations.GetItems.id {
            request.path = (request.path ?? "/Items") + (request.path?.contains("?") == true ? "&" : "?") + "allstarrScope=library"
        }
        return try await transport.send(request, body: body, baseURL: baseURL, operationID: operationID)
    }
}

public extension SearchResultSource {
    /// The connected library as a search source; nil on plain Jellyfin and on servers that don't describe it.
    static func library(connection: JellyfinConnection?, capabilities: AllstarrCapabilities?) -> SearchResultSource? {
        guard connection?.isAllstarr == true, let library = capabilities?.library else { return nil }
        return SearchResultSource(id: library.id, name: library.name)
    }
}

public extension SearchResults {
    /// Credits unattributed results outside allstarr's ext- range to the library; streamed ones stay unlabeled.
    func labelingLibrary(_ library: SearchResultSource?) -> SearchResults {
        guard let library else { return self }
        var labeled = self
        for hit in [top].compactMap({ $0 }) + merged {
            labeled.sources[hit.id] = SearchResultSource.resolved(sources[hit.id], for: hit, library: library)
        }
        return labeled
    }
}

extension SearchResultSource {
    /// The one search source fallback: the server's own, else the library's for a non-ext- item. Linked services
    /// stay with the item even when its own source falls back to the library's.
    static func resolved(
        _ source: SearchResultSource?, for hit: SearchHit, library: SearchResultSource?, alsoOn: [SearchResultSource] = [],
        namesakes: [SearchNamesake] = []
    ) -> SearchResultSource? {
        guard var result = source ?? (hit.rankedSearchID.hasPrefix("ext-") ? nil : library) else { return nil }
        if !alsoOn.isEmpty { result.alsoOn = alsoOn.filter { $0.id != result.id } }
        if !namesakes.isEmpty { result.namesakes = namesakes }
        return result
    }

    private enum SearchItemKeys: String, CodingKey {
        case source, sourceName, alsoOn, namesakes
    }

    /// One `alsoOn` entry; anything but an object with a source reads as empty instead of failing the list.
    private struct LinkedSource: Decodable {
        private enum Keys: String, CodingKey { case source, sourceName, id }
        let source: String?
        let sourceName: String?
        let id: String?

        init(from decoder: any Decoder) {
            let fields = try? decoder.container(keyedBy: Keys.self)
            source = (try? fields?.decodeIfPresent(String.self, forKey: .source)) ?? nil
            sourceName = (try? fields?.decodeIfPresent(String.self, forKey: .sourceName)) ?? nil
            id = (try? fields?.decodeIfPresent(String.self, forKey: .id)) ?? nil
        }
    }

    private struct Namesake: Decodable {
        private enum Keys: String, CodingKey { case id, name }
        let value: SearchNamesake?

        init(from decoder: any Decoder) {
            let fields = try? decoder.container(keyedBy: Keys.self)
            let id = (try? fields?.decodeIfPresent(String.self, forKey: .id)) ?? nil
            let name = (try? fields?.decodeIfPresent(String.self, forKey: .name)) ?? nil
            value = id.flatMap { id in id.isEmpty ? nil : SearchNamesake(id: id, name: name ?? "") }
        }
    }

    /// Reads `namesakes` beside a service artist's fields; older servers omit it.
    static func namesakes(searchItem decoder: any Decoder) -> [SearchNamesake] {
        guard let fields = try? decoder.container(keyedBy: SearchItemKeys.self),
              let entries = (try? fields.decodeIfPresent([Namesake].self, forKey: .namesakes)) ?? nil else { return [] }
        return entries.compactMap(\.value)
    }

    /// Reads `alsoOn` beside an item's fields: the services linked to it, each once, in the server's order. Older
    /// servers omit it, and a malformed list or entry is treated as absent.
    static func alsoOn(searchItem decoder: any Decoder) -> [SearchResultSource] {
        guard let fields = try? decoder.container(keyedBy: SearchItemKeys.self),
              let linked = (try? fields.decodeIfPresent([LinkedSource].self, forKey: .alsoOn)) ?? nil else { return [] }
        var seen: Set<String> = []
        return linked.compactMap { entry in
            guard let id = entry.source, !id.isEmpty, seen.insert(id).inserted else { return nil }
            let name = entry.sourceName
            return SearchResultSource(
                id: id, name: name?.isEmpty == false ? name : nil, itemID: entry.id?.isEmpty == false ? entry.id : nil
            )
        }
    }

    /// Reads `source` and `sourceName` beside an item's fields; older servers send neither, and a malformed
    /// value is treated as absent rather than failing the item.
    init?(searchItem decoder: any Decoder) {
        guard let fields = try? decoder.container(keyedBy: SearchItemKeys.self),
              let id = (try? fields.decodeIfPresent(String.self, forKey: .source)) ?? nil, !id.isEmpty else { return nil }
        let name = (try? fields.decodeIfPresent(String.self, forKey: .sourceName)) ?? nil
        self.init(id: id, name: name?.isEmpty == false ? name : nil)
    }
}

private struct AllstarrSearchLine: Decodable {
    let provider: String?
    let items: [AllstarrSearchItem]?
    let done: Bool?
}

private struct AllstarrSearchItem: Decodable {
    let item: Components.Schemas.BaseItemDto
    let source: SearchResultSource?
    let alsoOn: [SearchResultSource]

    init(from decoder: any Decoder) throws {
        item = try Components.Schemas.BaseItemDto(from: decoder)
        source = SearchResultSource(searchItem: decoder)
        alsoOn = SearchResultSource.alsoOn(searchItem: decoder)
    }
}

private struct AllstarrRankedSearchLine: Decodable {
    let revision: Int
    let done: Bool
    let providers: [String]
    let late: [String]
    let top: AllstarrRankedSearchItem?
    let items: [AllstarrRankedSearchItem]
    let sections: AllstarrRankedSearchSections

    private enum CodingKeys: String, CodingKey {
        case revision, done, providers, late, top, items, sections
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        revision = try fields.decode(Int.self, forKey: .revision)
        done = try fields.decodeIfPresent(Bool.self, forKey: .done) ?? false
        providers = try fields.decodeIfPresent([String].self, forKey: .providers) ?? []
        late = try fields.decodeIfPresent([String].self, forKey: .late) ?? []
        top = try fields.decodeIfPresent(AllstarrRankedSearchItem.self, forKey: .top)
        items = try fields.decodeIfPresent([AllstarrRankedSearchItem].self, forKey: .items) ?? []
        sections = try fields.decodeIfPresent(AllstarrRankedSearchSections.self, forKey: .sections) ?? .init()
    }
}

private struct AllstarrRankedSearchSections: Decodable {
    var songs: [AllstarrRankedSearchItem] = []
    var albums: [AllstarrRankedSearchItem] = []
    var artists: [AllstarrRankedSearchItem] = []
    var playlists: [AllstarrRankedSearchItem] = []

    private enum CodingKeys: String, CodingKey {
        case songs, albums, artists, playlists
    }

    init() {}

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        songs = try fields.decodeIfPresent([AllstarrRankedSearchItem].self, forKey: .songs) ?? []
        albums = try fields.decodeIfPresent([AllstarrRankedSearchItem].self, forKey: .albums) ?? []
        artists = try fields.decodeIfPresent([AllstarrRankedSearchItem].self, forKey: .artists) ?? []
        playlists = try fields.decodeIfPresent([AllstarrRankedSearchItem].self, forKey: .playlists) ?? []
    }
}

private struct AllstarrRankedSearchItem: Decodable {
    let item: Components.Schemas.BaseItemDto?
    let source: SearchResultSource?
    let alsoOn: [SearchResultSource]
    let namesakes: [SearchNamesake]

    private enum CodingKeys: String, CodingKey {
        case type = "Type"
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        switch try fields.decodeIfPresent(String.self, forKey: .type) {
        case "Audio", "MusicAlbum", "MusicArtist", "Playlist":
            item = try Components.Schemas.BaseItemDto(from: decoder)
        default:
            item = nil
        }
        source = SearchResultSource(searchItem: decoder)
        alsoOn = SearchResultSource.alsoOn(searchItem: decoder)
        namesakes = SearchResultSource.namesakes(searchItem: decoder)
    }
}

private extension SearchResultSource {
    /// This source with the fields it lacks taken from another copy of the same item's source.
    func filled(from other: SearchResultSource) -> SearchResultSource {
        guard other.id == id else { return self }
        var filled = self
        if filled.name == nil { filled.name = other.name }
        if filled.alsoOn.isEmpty { filled.alsoOn = other.alsoOn }
        if filled.namesakes.isEmpty { filled.namesakes = other.namesakes }
        return filled
    }
}

private extension JellyfinLibrary {
    // Discover's mapping helpers are file-private; keep these batch projections in step with passthrough search.
    /// Items without their own source come from the line's provider.
    func streamSearchResults(
        _ items: [AllstarrSearchItem], term: String, limit: Int, provider: String, library: SearchResultSource?
    ) throws -> SearchResults {
        let variants = Self.searchVariants(of: Self.searchableTerm(term))
        let lineSource = provider.isEmpty ? nil : SearchResultSource(id: provider)
        typealias Ranked = (hit: SearchHit, tier: Int, kind: Int, plays: Int32, index: Int, source: SearchResultSource?)
        let ranked = try items.enumerated().compactMap { index, entry -> Ranked? in
            let item = entry.item
            guard let mapped = try streamSearchItem(item) else { return nil }
            let name = Self.streamSearchFolded(item.name ?? "")
            let tier = variants.map { variant in
                let term = Self.streamSearchFolded(variant)
                return name == term ? 0 : name.hasPrefix(term) ? 1 : name.contains(term) ? 2 : 3
            }.min() ?? Int.max
            let source = SearchResultSource.resolved(
                entry.source ?? lineSource, for: mapped.hit, library: library, alsoOn: entry.alsoOn
            )
            return (mapped.hit, tier, mapped.kind, item.userData?.value1.playCount ?? 0, index, source)
        }.sorted {
            if $0.tier != $1.tier { return $0.tier < $1.tier }
            if $0.kind != $1.kind { return $0.kind < $1.kind }
            if $0.plays != $1.plays { return $0.plays > $1.plays }
            return $0.index < $1.index
        }
        let kept = ranked.prefix(limit)
        var sources: [String: SearchResultSource] = [:]
        for entry in kept where sources[entry.hit.id] == nil { sources[entry.hit.id] = entry.source }
        let merged = kept.map(\.hit)
        return SearchResults(top: merged.first, merged: merged, sources: sources)
    }

    func streamSearchSnapshot(_ line: AllstarrRankedSearchLine, library: SearchResultSource?) throws -> RankedSearchSnapshot {
        var sources: [String: SearchResultSource] = [:]
        // Items whose source is only the library fallback; a later copy with the server's own source replaces it.
        var fallbacks: Set<String> = []
        func hit(_ entry: AllstarrRankedSearchItem) throws -> SearchHit? {
            guard let item = entry.item, let hit = try streamSearchItem(item)?.hit else { return nil }
            guard let source = SearchResultSource.resolved(
                entry.source, for: hit, library: library, alsoOn: entry.alsoOn, namesakes: entry.namesakes
            ) else { return hit }
            // An item can come twice (the top match and its place in the list), each copy with some of its fields
            // (2026-11-11: the top artist lost its Allstarr label and linked services); the copies are combined.
            if let existing = sources[hit.id], !(fallbacks.contains(hit.id) && entry.source != nil) {
                sources[hit.id] = existing.filled(from: source)
            } else {
                // The server's own source replaces a library fallback, keeping the links and namesakes only the
                // fallback copy carried.
                var replacement = source
                if let existing = sources[hit.id] {
                    if replacement.alsoOn.isEmpty { replacement.alsoOn = existing.alsoOn }
                    if replacement.namesakes.isEmpty { replacement.namesakes = existing.namesakes }
                }
                sources[hit.id] = replacement
                if entry.source == nil { fallbacks.insert(hit.id) } else { fallbacks.remove(hit.id) }
            }
            return hit
        }
        // Mapping keeps every list in the server's order; sources are only collected beside it.
        let top = try line.top.flatMap(hit)
        let items = try line.items.compactMap(hit)
        let sections = try RankedSearchSections(
            songs: line.sections.songs.compactMap(hit), albums: line.sections.albums.compactMap(hit),
            artists: line.sections.artists.compactMap(hit), playlists: line.sections.playlists.compactMap(hit)
        )
        return RankedSearchSnapshot(
            revision: line.revision, done: line.done, providers: line.providers, late: line.late,
            top: top, items: items, sections: sections, sources: sources
        )
    }

    func streamSearchItem(_ item: Components.Schemas.BaseItemDto) throws -> (hit: SearchHit, kind: Int)? {
        guard let id = item.id, !id.isEmpty else { return nil }
        switch item._type?.value1 {
        case .audio:
            let albumArtists = (item.albumArtists ?? []).compactMap(\.name) + [item.albumArtist].compactMap { $0 }
            var seen = Set(albumArtists.map(Self.streamSearchFolded))
            return (.song(LibraryTrack(
                track: try playableTrack(from: item),
                playCount: item.userData?.value1.playCount.map(Int.init) ?? 0,
                isFavorite: item.userData?.value1.isFavorite ?? false,
                featuring: (item.artists ?? []).filter { !$0.isEmpty && seen.insert(Self.streamSearchFolded($0)).inserted }
            )), 2)
        case .musicAlbum:
            return (.album(AlbumSummary(
                id: id, title: item.name ?? "",
                artist: item.albumArtist ?? item.albumArtists?.first?.name ?? item.artists?.first ?? "",
                year: item.productionYear.map(Int.init),
                artworkURL: artworkURL(itemId: id, tag: item.imageTags?.additionalProperties["Primary"]), dateAdded: item.dateCreated
            )), 1)
        case .musicArtist:
            return (.artist(ArtistSummary(
                id: id, name: item.name ?? "",
                artworkURL: artworkURL(itemId: id, tag: item.imageTags?.additionalProperties["Primary"]),
                albumCount: item.albumCount.map(Int.init), songCount: item.songCount.map(Int.init)
            )), 0)
        case .playlist:
            return (.playlist(PlaylistSummary(
                id: id, name: item.name ?? "", songCount: item.childCount.map(Int.init) ?? item.songCount.map(Int.init) ?? 0,
                duration: (item.runTimeTicks ?? item.cumulativeRunTimeTicks).map { Double($0) / 10_000_000 } ?? 0,
                artworkURL: artworkURL(itemId: id, tag: item.imageTags?.additionalProperties["Primary"]), dateCreated: item.dateCreated
            )), 3)
        default:
            return nil
        }
    }

    static func streamSearchFolded(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}
