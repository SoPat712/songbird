import AllstarrAPI
import Foundation
import LyricsKit
import OpenAPIRuntime
import OpenAPIURLSession
import SongbirdModels

/// An account-scoped allstarr client. Create a new instance when its connection or capabilities change.
public actor AllstarrService {
    /// The immutable server and identity used for all requests, including events.
    public nonisolated let connection: JellyfinConnection
    /// The advertised feature snapshot; nil disables all optional requests.
    public nonisolated let capabilities: AllstarrCapabilities?
    let client: AllstarrAPI.Client

    private struct CachedDetails {
        let value: ItemFacts?
        let expiresAt: ContinuousClock.Instant
    }

    private struct DetailsWaiter {
        var remaining: Set<String>
        var values: [String: ItemFacts]
        let continuation: CheckedContinuation<[String: ItemFacts], Never>
    }

    private struct DetailsBatch: Sendable {
        let ids: [String]
        let versions: [String: UInt64]
    }

    private var cache: [String: CachedDetails] = [:]
    private var recency: ItemFactsRecency
    private var pending: Set<String> = []
    private var inFlight: Set<String> = []
    private var waiters: [UUID: DetailsWaiter] = [:]
    private var flushScheduled = false
    private var flushing = false
    private var generation: [String: UInt64] = [:]
    private let detailsCoalescing: Duration
    /// The session for allstarr's own track reads, which don't go through the generated client's transport.
    let tracksSession: URLSession
    nonisolated let flightScope: AllstarrRequestFlights.Scope

    /// Uses the connection's Jellyfin authentication and a snapshot of its advertised capabilities.
    /// Icon storage defaults to the application's Caches/AllstarrIcons directory.
    /// Song details retain at most `cacheLimit` entries, including known missing items, and wait
    /// `detailsCoalescing` for other callers' songs before asking.
    /// Services for the same server and listener share identical reads that are on their way; one given its
    /// own transport shares only with services given that same transport.
    public init(
        connection: JellyfinConnection, capabilities: AllstarrCapabilities?,
        transport: (any ClientTransport)? = nil, iconCacheDirectory: URL? = nil,
        cacheLimit: Int = 2_048, detailsCoalescing: Duration = .milliseconds(50), session: URLSession = .api
    ) {
        self.connection = connection
        self.capabilities = capabilities
        self.detailsCoalescing = detailsCoalescing
        tracksSession = session
        let sharing: AllstarrRequestFlights.Transport =
            if let transport {
                type(of: transport) is AnyObject.Type
                    ? .object(ObjectIdentifier(transport as AnyObject)) : .instance(UUID())
            } else {
                .shared
            }
        flightScope = AllstarrRequestFlights.Scope(
            baseURL: connection.baseURL, userId: connection.userId, deviceId: connection.deviceId,
            authorization: connection.authorization, transport: sharing
        )
        let transport = transport ?? URLSessionTransport.api
        recency = ItemFactsRecency(limit: cacheLimit)
        let icons = AllstarrIconCache(connection: connection, directory: iconCacheDirectory)
        var middlewares: [any ClientMiddleware] = [
            JellyfinAuthenticationMiddleware(connection: connection),
            AllstarrErrorMiddleware(),
            AllstarrIconMiddleware(cache: icons),
            AllstarrRetiredRouteMiddleware(capabilities: capabilities),
        ]
        #if DEBUG
        middlewares.append(NetworkLogMiddleware())
        #endif
        client = AllstarrAPI.Client(
            serverURL: connection.baseURL, configuration: ServerDateTranscoder.configuration,
            transport: TransportSecurityClientTransport(policy: connection.securityPolicy, transport: transport),
            middlewares: middlewares
        )
    }

    nonisolated func supports(_ feature: AllstarrCapabilities.Feature) -> Bool {
        connection.isAllstarr && capabilities?.supports(feature) == true
    }

    /// Mixes come from the current API as a whole (the list, a mix's songs, its cover) or not at all: the list's ids
    /// are allstarr's own, and the songs must be the light rows, so the server has to announce both.
    public nonisolated var readsMixes: Bool { supports(.mixes) && supports(.mixRows) }

    /// Reads model metadata without downloading the archive; unsupported or disabled servers return nil.
    public func karaokeModel(session: URLSession = .api) async throws -> KaraokeModelManifest? {
        guard supports(.karaokeModel) else { return nil }
        let url = try connection.url(path: ["allstarr", "v1", "models", "karaoke"], query: [])
        var request = URLRequest(url: url)
        for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await connection.securityPolicy.data(for: request, session: session)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if response.statusCode == 404 { return nil }
        guard response.statusCode == 200 else {
            throw AllstarrServiceError.response(status: response.statusCode, data: data)
        }
        let manifest = try JSONDecoder().decode(KaraokeModelManifest.self, from: data)
        try manifest.validate()
        _ = try karaokeModelURL(for: manifest)
        return manifest
    }

    /// Resolves the model file route under this server's base path without sending credentials elsewhere.
    public nonisolated func karaokeModelURL(for manifest: KaraokeModelManifest) throws -> URL {
        try manifest.validate()
        guard let components = URLComponents(string: manifest.url), components.scheme == nil,
            components.host == nil, components.query == nil, components.fragment == nil
        else {
            throw URLError(.badURL)
        }
        let parts = components.path.split(separator: "/").map(String.init)
        // The server's routes were "v2" until its first API was retired and they became "v1"; a file route a server
        // from before that gives still carries "v2".
        guard parts.count >= 6, parts[0] == "allstarr", ["v1", "v2"].contains(parts[1]),
            Array(parts[2..<4]) == ["models", "karaoke"],
            !parts.contains(".."), !parts.contains(".")
        else { throw URLError(.badURL) }
        return try connection.url(path: parts, query: [])
    }

    /// Makes the authenticated archive request after the listener opts in.
    public nonisolated func karaokeModelRequest(
        for manifest: KaraokeModelManifest, allowsCellular: Bool
    ) throws -> URLRequest {
        var request = URLRequest(url: try karaokeModelURL(for: manifest))
        for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.allowsCellularAccess = allowsCellular
        request.allowsExpensiveNetworkAccess = allowsCellular
        request.allowsConstrainedNetworkAccess = false
        return request
    }

    /// Returns stored facts, coalescing misses briefly and caching successful lookups for ten minutes.
    /// Missing items and failed batches are omitted. Known missing items share the same cache lifetime.
    public func details(for ids: [String]) async -> [String: ItemFacts] {
        guard readsFactsFromTracks, !Task.isCancelled else { return [:] }
        var values: [String: ItemFacts] = [:]
        var missing: Set<String> = []
        for id in ids where !id.isEmpty {
            if let entry = cache[id], entry.expiresAt > .now {
                recency.touch(id)
                values[id] = entry.value
            } else {
                cache[id] = nil
                recency.remove(id)
                missing.insert(id)
            }
        }
        guard !missing.isEmpty else { return values }
        let waiterId = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: values)
                    return
                }
                waiters[waiterId] = DetailsWaiter(remaining: missing, values: values, continuation: continuation)
                pending.formUnion(missing.subtracting(inFlight))
                scheduleDetails()
            }
        } onCancel: {
            Task { await self.cancelDetails(waiterId) }
        }
    }

    /// Invalidates all spellings supplied by item events. In-flight stale responses are fetched again.
    public func invalidateDetails(for ids: [String]) {
        for id in ids {
            cache[id] = nil
            recency.remove(id)
            if inFlight.contains(id) { generation[id, default: 0] &+= 1 }
        }
    }

    /// Drops cached facts after a reconnect that may have missed events, which have no replay history.
    /// Answers still on their way were asked for after the gap, so they stay.
    public func invalidateAllDetails() {
        cache.removeAll()
        recency.removeAll()
    }

    private func cancelDetails(_ id: UUID) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        waiter.continuation.resume(returning: waiter.values)
        let remaining = waiters.values.reduce(into: Set<String>()) { $0.formUnion($1.remaining) }
        pending.formIntersection(remaining)
    }

    private func scheduleDetails() {
        guard !pending.isEmpty, !flushScheduled, !flushing else { return }
        flushScheduled = true
        let delay = detailsCoalescing
        Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            await flushDetails()
        }
    }

    private func flushDetails() async {
        flushScheduled = false
        guard !flushing else { return }
        flushing = true
        await withTaskGroup(of: (DetailsBatch, [String: ItemFacts]?).self) { group in
            for _ in 0..<4 {
                guard let batch = nextDetailsBatch() else { break }
                group.addTask {
                    (batch, await self.fetchDetails(batch.ids))
                }
            }
            while let (batch, values) = await group.next() {
                finishDetails(batch.ids, values: values, versions: batch.versions)
                if let next = nextDetailsBatch() {
                    group.addTask {
                        (next, await self.fetchDetails(next.ids))
                    }
                }
            }
        }
        flushing = false
        scheduleDetails()
    }

    private func nextDetailsBatch() -> DetailsBatch? {
        let ids = Array(pending.prefix(100))
        guard !ids.isEmpty else { return nil }
        pending.subtract(ids)
        inFlight.formUnion(ids)
        let versions = Dictionary(uniqueKeysWithValues: ids.map { ($0, generation[$0, default: 0]) })
        return DetailsBatch(ids: ids, versions: versions)
    }

    private func fetchDetails(_ ids: [String]) async -> [String: ItemFacts]? {
        await trackFacts(for: ids, session: tracksSession)
    }

    private func finishDetails(_ ids: [String], values: [String: ItemFacts]?, versions: [String: UInt64]) {
        for id in ids {
            inFlight.remove(id)
            guard versions[id, default: 0] == generation[id, default: 0] else {
                generation[id] = nil
                if waiters.values.contains(where: { $0.remaining.contains(id) }) { pending.insert(id) }
                continue
            }
            generation[id] = nil
            if let values {
                let lifetime = values[id]?.isUnmatched == true ? ItemFacts.unmatchedLifetime : .seconds(600)
                cache[id] = CachedDetails(value: values[id], expiresAt: .now.advanced(by: lifetime))
                if let evicted = recency.touch(id) { cache[evicted] = nil }
            }
            for key in Array(waiters.keys) {
                guard var waiter = waiters[key], waiter.remaining.remove(id) != nil else { continue }
                waiter.values[id] = values?[id]
                if waiter.remaining.isEmpty {
                    waiters[key] = nil
                    waiter.continuation.resume(returning: waiter.values)
                } else {
                    waiters[key] = waiter
                }
            }
        }
    }

    /// Fetches authenticated image bytes, revalidating the account's disk cache with its ETag.
    /// - Parameters:
    ///   - glyph: Requests the one-color mark as a PNG alpha mask instead of the full-color icon.
    ///   - pixelSize: The PNG's edge length in pixels (16…256); the server's default when nil.
    public func providerIcon(id: String, glyph: Bool = false, pixelSize: Int? = nil) async throws -> Data? {
        guard supports(.providerIcons) else { return nil }
        let size = glyph ? pixelSize.map { min(256, max(16, $0)) } : nil
        let query =
            glyph
            ? Operations.GetProviderIcon.Input.Query(variant: .glyph, format: .png, size: size)
            : Operations.GetProviderIcon.Input.Query()
        return try await shared("providerIcon", id, glyph ? "glyph" : "icon", size.map(String.init) ?? "") { service in
            guard
                let response = try await service.request({
                    try await service.client.getProviderIcon(.init(path: .init(providerId: id), query: query)).ok
                })
            else { return nil }
            let body: HTTPBody
            switch response.body {
            case .imageSvgXml(let value), .png(let value):
                body = value
            }
            return try await Data(collecting: body, upTo: AllstarrIconCache.maximumBytes)
        }
    }

    /// The serving route recorded for a stream's playback request identifier, kept from the playback's start.
    public func playback(requestId: String, session: URLSession = .api) async throws -> PlaybackFacts? {
        guard supports(.playbackRequestStatus) else { return nil }
        return try await playbackStatus(requestId: requestId, session: session)
    }

    /// Fetches one lyrics version without changing the listener's selection.
    /// Returns nil when version browsing is unsupported or the requested version has no lyrics.
    public func lyrics(itemId: String, sourceId: String) async throws -> Lyrics? {
        guard supports(.lyricsVersions), supports(.trackLyrics) else { return nil }
        return try await shared("lyrics", itemId, sourceId) { service in
            guard
                let response = try await service.request({
                    try await service.client.getItemLyrics(
                        .init(
                            path: .init(itemId: itemId), query: .init(sourceId: sourceId)
                        )
                    ).ok.body.json
                })
            else { return nil }
            return service.richLyrics(response)
        }
    }

    /// Candidate sources, the effective choice, and both revision layers.
    public func lyricsSources(itemId: String) async throws -> AllstarrLyricsSources? {
        guard supports(.lyricsSources) else { return nil }
        return try await shared("lyricsSources", itemId) { service in
            try await service.request {
                service.lyricsSources(
                    try await service.client.getLyricsSources(.init(path: .init(itemId: itemId))).ok.body.json)
            }
        }
    }

    /// Version candidates with recording metadata and, from newer servers, each ready version's lyrics,
    /// or nil when version browsing is unsupported.
    public func lyricsVersionSources(itemId: String) async throws -> AllstarrLyricsVersionSources? {
        guard supports(.lyricsSources), supports(.lyricsVersions) else { return nil }
        return try await shared("lyricsVersionSources", itemId) { service in
            try await service.request {
                service.lyricsVersionSources(
                    try await service.client.getLyricsSources(
                        .init(
                            path: .init(itemId: itemId), query: .init(includeLyrics: true)
                        )
                    ).ok.body.json)
            }
        }
    }

    /// Pins a personal source. A stale or changed source throws `AllstarrServiceError.conflict`.
    @discardableResult
    public func pinLyricsSource(
        itemId: String, sourceId: String, revision: AllstarrLyricsRevision
    ) async throws -> AllstarrLyricsSources? {
        guard supports(.lyricsSources) else { return nil }
        let result = try await request {
            lyricsSelection(
                try await client.setLyricsSource(
                    .init(
                        path: .init(itemId: itemId),
                        body: .json(.init(sourceId: sourceId, expectedRevision: lyricsRevision(revision)))
                    )
                ).ok.body.json)
        }
        invalidateDetails(for: [itemId])
        return result
    }

    /// Clears only the caller's pin, restoring household or automatic selection.
    @discardableResult
    public func clearLyricsSource(
        itemId: String, revision: AllstarrLyricsRevision
    ) async throws -> AllstarrLyricsSources? {
        guard supports(.lyricsSources) else { return nil }
        let result = try await request {
            lyricsSelection(
                try await client.clearLyricsSource(
                    .init(
                        path: .init(itemId: itemId), body: .json(.init(expectedRevision: lyricsRevision(revision)))
                    )
                ).ok.body.json)
        }
        invalidateDetails(for: [itemId])
        return result
    }

    /// The effective match, saved candidates, and opaque revision.
    public func match(itemId: String) async throws -> AllstarrMatch? {
        guard supports(.trackMatch) else { return nil }
        return try await shared("match", itemId) { service in
            try await service.request {
                service.matchFacts(
                    try await service.client.getItemMatch(.init(path: .init(itemId: itemId))).ok.body.json)
            }
        }
    }

    /// Chooses a returned candidate for this listener; stale revisions throw `.conflict`.
    @discardableResult
    public func setMatch(itemId: String, candidateId: String, revision: String) async throws -> AllstarrMatch? {
        guard supports(.trackMatch) else { return nil }
        let result = try await request {
            matchFacts(
                try await client.setItemMatch(
                    .init(
                        path: .init(itemId: itemId),
                        body: .json(.init(candidateId: candidateId, expectedRevision: revision))
                    )
                ).ok.body.json)
        }
        invalidateDetails(for: [itemId])
        return result
    }

    /// Rejects the current match for this listener.
    @discardableResult
    public func rejectMatch(itemId: String, revision: String) async throws -> AllstarrMatch? {
        guard supports(.trackMatch) else { return nil }
        let result = try await request {
            matchFacts(
                try await client.rejectItemMatch(
                    .init(
                        path: .init(itemId: itemId), body: .json(.init(expectedRevision: revision))
                    )
                ).ok.body.json)
        }
        invalidateDetails(for: [itemId])
        return result
    }

    /// Clears a personal choice or rejection, restoring the effective inherited match.
    @discardableResult
    public func clearMatch(itemId: String, revision: String) async throws -> AllstarrMatch? {
        guard supports(.trackMatch) else { return nil }
        let result = try await request {
            matchFacts(
                try await client.clearItemMatch(
                    .init(
                        path: .init(itemId: itemId), query: .init(expectedRevision: revision)
                    )
                ).ok.body.json)
        }
        invalidateDetails(for: [itemId])
        return result
    }

    /// Submits a personal problem report and returns its receipt identifier.
    @discardableResult
    public func report(
        itemId: String? = nil, kind: AllstarrReportKind, note: String, playbackRequestId: String? = nil
    ) async throws -> String? {
        guard supports(.reports) else { return nil }
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...2_000).contains(note.count) else {
            throw AllstarrServiceError.invalidRequest("Notes must contain 1–2,000 characters.")
        }
        return try await request {
            try await client.createReport(
                .init(
                    body: .json(
                        .init(
                            kind: kind.rawValue, note: note, itemId: itemId, playbackRequestId: playbackRequestId
                        )))
            ).created.body.json.id
        }
    }

    /// Stored mixes in the listener's For you order, using the requested time zone when supplied.
    public func mixes(timeZoneId: String? = nil) async throws -> [AllstarrMix] {
        guard readsMixes else { return [] }
        return try await shared("mixes", timeZoneId ?? "") { service in
            try await service.request {
                let request = try AllstarrMixes.listRequest(timeZoneId: timeZoneId, connection: service.connection)
                let data = try await service.readData(for: request, session: service.tracksSession)
                return try AllstarrMixes.mixes(from: data, connection: service.connection)
            } ?? []
        }
    }

    /// Playable songs in stored mix order, with Jellyfin album artwork URLs.
    public func mixItems(mixId: String) async throws -> [PlayableTrack] {
        guard readsMixes else { return [] }
        return try await shared("mixItems", mixId) { service in
            try await service.request {
                let request = try AllstarrMixes.rowsRequest(mixId: mixId, connection: service.connection)
                let data = try await service.readData(for: request, session: service.tracksSession)
                return try AllstarrMixes.rows(from: data, connection: service.connection)
            } ?? []
        }
    }

    /// The authenticated generated-cover resource, or nil when mixes are unsupported.
    public func mixCoverURL(mixId: String) -> URL? {
        guard readsMixes else { return nil }
        return try? connection.url(path: ["allstarr", "v1", "mixes", mixId, "cover"], query: [])
    }

    /// The listener's mixes and the playlists allstarr syncs that hold an album's songs, most songs first and mixes
    /// before playlists. Playlists made in Jellyfin itself aren't included. An album allstarr doesn't know (404)
    /// appears nowhere, so it's an empty list rather than an error.
    public func albumAppearances(of albumId: String) async throws -> [AllstarrAppearance] {
        guard supports(.albumAppearances) else { return [] }
        return try await shared("albumAppearances", albumId) { service in
            try await service.request {
                let request = try AllstarrDiscovery.albumAppearancesRequest(
                    albumId: albumId, connection: service.connection)
                let data = try await service.readData(for: request, session: service.tracksSession)
                return try AllstarrDiscovery.appearances(from: data, connection: service.connection)
            } ?? []
        }
    }

    /// Whether the server can say which of its own playlists hold a song.
    public nonisolated var answersAppearances: Bool { supports(.appearances) }

    /// The same for one song. A song allstarr doesn't know (404) appears nowhere: an empty list, not an error.
    public func appearances(of itemId: String) async throws -> [AllstarrAppearance] {
        guard supports(.appearances) else { return [] }
        return try await shared("appearances", itemId) { service in
            try await service.request {
                let request = try AllstarrDiscovery.appearancesRequest(itemId: itemId, connection: service.connection)
                let data = try await service.readData(for: request, session: service.tracksSession)
                return try AllstarrDiscovery.appearances(from: data, connection: service.connection)
            } ?? []
        }
    }

    /// Albums like this one by related artists, from the library when it has one and otherwise from a service.
    public func similarAlbums(to albumId: String, limit: Int = 12) async throws -> [AllstarrSimilarAlbum] {
        guard supports(.similarAlbums), limit > 0 else { return [] }
        let limit = min(24, limit)
        return try await shared("similarAlbums", albumId, String(limit)) { service in
            try await service.request {
                let request = try AllstarrDiscovery.similarAlbumsRequest(
                    albumId: albumId, limit: limit, connection: service.connection
                )
                let data = try await service.readData(for: request, session: service.tracksSession)
                return try AllstarrDiscovery.similarAlbums(from: data, connection: service.connection)
            } ?? []
        }
    }

    /// The stored release inbox and current follows, without polling music providers.
    public func releases() async throws -> (releases: [AllstarrRelease], followedArtists: [AllstarrReleaseArtist]) {
        guard supports(.releases) else { return ([], []) }
        let inbox = try await shared("releases") { service in
            try await service.request {
                let request = try AllstarrDiscovery.releasesRequest(connection: service.connection)
                let data = try await service.readData(for: request, session: service.tracksSession)
                let inbox = try AllstarrDiscovery.releases(from: data, connection: service.connection)
                return ReleaseInbox(releases: inbox.releases, followedArtists: inbox.followedArtists)
            }
        }
        return (inbox?.releases ?? [], inbox?.followedArtists ?? [])
    }

    private struct ReleaseInbox: Sendable {
        let releases: [AllstarrRelease]
        let followedArtists: [AllstarrReleaseArtist]
    }

    /// Follows a resolvable Jellyfin artist for this listener and returns its canonical display metadata.
    @discardableResult
    public func follow(artistId: String) async throws -> AllstarrReleaseArtist? {
        guard supports(.artistFollow) else { return nil }
        return try await setFollow(true, artistId: artistId)
    }

    /// Removes this listener's follow; repeated requests are idempotent.
    @discardableResult
    public func unfollow(artistId: String) async throws -> AllstarrReleaseArtist? {
        guard supports(.artistFollow) else { return nil }
        return try await setFollow(false, artistId: artistId)
    }

    private func setFollow(_ follows: Bool, artistId: String) async throws -> AllstarrReleaseArtist? {
        try await request {
            let request = try AllstarrDiscovery.followRequest(follows, artistId: artistId, connection: connection)
            let data = try await readData(for: request, session: tracksSession)
            return try AllstarrDiscovery.followedArtist(from: data, connection: connection)
        }
    }

    /// Searches only lyrics already held by the server; highlights retain UTF-16 offsets.
    public func searchLyrics(_ q: String, limit: Int = 20) async throws -> [LyricSearchHit] {
        guard supports(.lyricsSearch) else { return [] }
        let q = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        guard (2...200).contains(q.count), (1...50).contains(limit) else {
            throw AllstarrServiceError.invalidRequest("Lyrics queries require 2–200 characters and a limit of 1–50.")
        }
        return try await shared("searchLyrics", q, String(limit)) { service in
            try await service.requestLyricsHits(q, limit: limit)
        }
    }

    /// `searchLyrics`'s request (`AllstarrLyricsSearch`); a 404 is no hits.
    private func requestLyricsHits(_ q: String, limit: Int) async throws -> [LyricSearchHit] {
        let request = try AllstarrLyricsSearch.request(q: q, limit: limit, connection: connection)
        let (data, response) = try await connection.securityPolicy.data(for: request, session: .api)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if response.statusCode == 404 { return [] }
        guard response.statusCode == 200 else {
            throw AllstarrServiceError.response(status: response.statusCode, data: data)
        }
        return try AllstarrLyricsSearch.hits(from: data, connection: connection)
    }

    /// Reads go through the shared flights, so an identical read already on its way is asked for only once.
    private func shared<Value: Sendable>(
        _ operation: String, _ arguments: String...,
        load: @escaping @Sendable (isolated AllstarrService) async throws -> Value
    ) async throws -> Value {
        let key = AllstarrRequestFlights.Key(
            scope: flightScope, operation: operation, arguments: arguments, type: ObjectIdentifier(Value.self)
        )
        return try await AllstarrRequestFlights.shared.value(for: key) { [self] in try await load(self) }
    }

    private func request<Value: Sendable>(_ operation: () async throws -> Value) async throws -> Value? {
        do {
            return try await operation()
        } catch {
            var underlying = error
            while let clientError = underlying as? ClientError { underlying = clientError.underlyingError }
            if let error = underlying as? AllstarrServiceError, error == .notFound { return nil }
            throw underlying
        }
    }
}
