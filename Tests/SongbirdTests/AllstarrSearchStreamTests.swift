import AllstarrAPI
import SongbirdModels
import Foundation
import OpenAPIURLSession
import ServerKit
import Testing

@Suite(.patientLimit)
struct AllstarrSearchStreamTests {
    @Test func batchesArriveBeforeEOFAndPartialLinesWaitForTheirRemainingBytes() async throws {
        let chunks = AsyncThrowingStream<Data, any Error>.makeStream()
        let probe = SearchStreamProbe()
        let server = ServerTestSession.streaming { request in
            await probe.record(request)
            if request.url?.path(percentEncoded: false) == "/Items" {
                return try streamTestReply(request, body: #"{"Items":[]}"#)
            }
            #expect(request.value(forHTTPHeaderField: "Authorization") == "search-token")
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/x-ndjson")
            #expect(request.value(forHTTPHeaderField: AllstarrHeaders.titleMarkers) == AllstarrHeaders.titleMarkersNone)
            let url = try #require(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(query.contains(URLQueryItem(name: "q", value: "moon")))
            #expect(query.contains(URLQueryItem(name: "limit", value: "40")))
            #expect(query.contains(URLQueryItem(name: "types", value: "Audio,MusicAlbum,MusicArtist,Playlist")))
            #expect(!query.contains(where: { $0.name == "shape" }))
            return (try streamTestHTTPResponse(request, contentType: "application/x-ndjson"), chunks.stream)
        }
        let search = AllstarrSearchStream(connection: streamTestConnection(server), session: server.session)
        let task = Task { await search.search("moon", capabilities: Self.capabilities) { await probe.receive($0) } }
        defer {
            task.cancel()
            chunks.continuation.finish()
            withExtendedLifetime(server) {}
        }
        await probe.waitFor(libraries: 1, requests: 2)
        let first = #"{"provider":"one","items":[{"Id":"ext-one","Type":"Audio","Name":"Moon","FutureItemField":12}],"future":{"ignored":true}}"# + "\n"
        let second = Data((#"{"provider":"two","items":[{"Id":"ext-two","Type":"MusicAlbum","Name":"Møon"}]}"# + "\r\n").utf8)
        let split = try #require(second.firstIndex(of: 0xC3)) + 1
        chunks.continuation.yield(Data(first.utf8) + second.prefix(split))
        await probe.waitFor(batches: 1)
        #expect(await probe.batches.count == 1)

        chunks.continuation.yield(Data(second.dropFirst(split)))
        await probe.waitFor(batches: 2)
        // A done line finishes immediately even if the socket is still open and has unread bytes.
        chunks.continuation.yield(Data("{\"done\":true,\"late\":[\"slow\"],\"future\":1}\ninvalid after done\n".utf8))
        await task.value

        let batches = await probe.batches
        #expect(batches.map { $0.merged.map(\.id) } == [["song-ext-one"], ["album-ext-two"]])
        #expect(await probe.finished == 1)
    }

    @Test func batchesUseThePassthroughSearchMappingAndRanking() async throws {
        let probe = SearchStreamProbe()
        let server = ServerTestSession { request in
            let body: String
            let contentType: String
            if request.url?.path(percentEncoded: false) == "/allstarr/v1/search" {
                body = "{\"provider\":\"one\",\"items\":\(Self.items.replacingOccurrences(of: "\n", with: ""))}\n{\"done\":true}\n"
                contentType = "application/x-ndjson"
            } else {
                body = "{\"Items\":\(Self.items)}"
                contentType = "application/json"
            }
            return (try streamTestHTTPResponse(request, contentType: contentType), Data(body.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let connection = streamTestConnection(server)
        let transport = URLSessionTransport(configuration: .init(session: server.session))
        let legacy = try await JellyfinLibrary(connection: connection, transport: transport).search("moon")
        await AllstarrSearchStream(connection: connection, session: server.session).search("moon", capabilities: Self.capabilities) {
            await probe.receive($0)
        }

        let batch = try #require(await probe.batches.first)
        #expect(batch.top == legacy.top)
        #expect(batch.merged == legacy.merged)
        // Without their own source, a line's items come from its provider.
        #expect(batch.sources == Dictionary(uniqueKeysWithValues: legacy.merged.map { ($0.id, SearchResultSource(id: "one")) }))
    }

    @Test func streamItemsCarryTheirOwnSourceElseTheirLinesProviderAndLibraryItemsTheLibrary() async throws {
        let probe = SearchStreamProbe()
        let server = ServerTestSession { request in
            if request.url?.path(percentEncoded: false) == "/allstarr/v1/search" {
                let body = #"""
                {"provider":"one","items":[{"Id":"ext-own","Type":"MusicArtist","Name":"Moon","source":"deezer","sourceName":"Deezer"},{"Id":"ext-line","Type":"MusicArtist","Name":"Moon"},{"Id":"ext-odd","Type":"MusicAlbum","Name":"Moon","source":7,"sourceName":""},{"Id":"ext-blank","Type":"Playlist","Name":"Moon","source":""}]}
                {"done":true}
                """# + "\n"
                return (try streamTestHTTPResponse(request, contentType: "application/x-ndjson"), Data(body.utf8))
            }
            let body = #"{"Items":[{"Id":"library","Type":"MusicArtist","Name":"Moon"},{"Id":"ext-unlabeled","Type":"MusicAlbum","Name":"Moon"}]}"#
            return (try streamTestHTTPResponse(request), Data(body.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        await AllstarrSearchStream(connection: streamTestConnection(server), session: server.session)
            .search("moon", capabilities: Self.libraryCapabilities) { await probe.receive($0) }

        let batch = try #require(await probe.batches.first)
        #expect(batch.sources["artist-ext-own"] == SearchResultSource(id: "deezer", name: "Deezer"))
        #expect(batch.sources["artist-ext-line"] == SearchResultSource(id: "one"))
        // A malformed or empty source is absent, so the line's provider stands in.
        #expect(batch.sources["album-ext-odd"] == SearchResultSource(id: "one"))
        #expect(batch.sources["playlist-ext-blank"] == SearchResultSource(id: "one"))
        let library = try #require(await probe.libraryResults.first)
        #expect(library.sources == ["artist-library": SearchResultSource(id: "jellyfin", name: "Jellyfin")])
    }

    @Test func oldServersAndPlainJellyfinLabelNothingWithoutADescribedLibrary() throws {
        let library = SearchHit.artist(ArtistSummary(id: "library", name: "Moon"))
        let streamed = SearchHit.artist(ArtistSummary(id: "ext-artist", name: "Moon"))
        let results = SearchResults(top: library, merged: [library, streamed])
        let address = try #require(URL(string: "https://music.example"))
        let allstarr = JellyfinConnection(baseURL: address, authorization: "token", deviceId: "device", userId: "user", isAllstarr: true)
        let plain = JellyfinConnection(baseURL: address, authorization: "token", deviceId: "device", userId: "user", isAllstarr: false)

        #expect(SearchResultSource.library(connection: plain, capabilities: Self.libraryCapabilities) == nil)
        #expect(SearchResultSource.library(connection: allstarr, capabilities: Self.capabilities) == nil)
        #expect(results.labelingLibrary(.library(connection: plain, capabilities: Self.libraryCapabilities)) == results)
        let labeled = results.labelingLibrary(.library(connection: allstarr, capabilities: Self.libraryCapabilities))
        #expect(labeled.merged == results.merged)
        #expect(labeled.sources == ["artist-library": SearchResultSource(id: "jellyfin", name: "Jellyfin")])
        // A source the server already gave is kept.
        let attributed = SearchResults(top: nil, merged: [library], sources: ["artist-library": SearchResultSource(id: "other")])
        #expect(attributed.labelingLibrary(SearchResultSource(id: "jellyfin")).sources == ["artist-library": SearchResultSource(id: "other")])
    }

    @Test func theAccumulatorKeepsEachRowsSourceAcrossBatchesAndTheLibrary() {
        let request = UUID()
        var state = SearchStreamResults(requestID: request)
        let shared = Self.song("shared")
        let external = Self.song("ext-one")
        let later = Self.song("ext-two")
        state.receive(.batch(SearchResults(top: external, merged: [external, shared], sources: [
            external.id: SearchResultSource(id: "one"), shared.id: SearchResultSource(id: "one"),
        ])), requestID: request)
        state.receive(.library(SearchResults(top: shared, merged: [shared], sources: [
            shared.id: SearchResultSource(id: "jellyfin"),
        ])), requestID: request)
        state.receive(.batch(SearchResults(top: later, merged: [later, external], sources: [
            later.id: SearchResultSource(id: "two"), external.id: SearchResultSource(id: "two"),
        ])), requestID: request)

        #expect(state.results.merged == [shared, external, later])
        #expect(state.results.sources == [
            shared.id: SearchResultSource(id: "jellyfin"), external.id: SearchResultSource(id: "one"),
            later.id: SearchResultSource(id: "two"),
        ])
    }

    @Test func batchesInsertWithinEachKindWithoutReplacingTheLibraryTopOrRepeatingIDs() {
        let request = UUID()
        var state = SearchStreamResults(requestID: request)
        let song = Self.song("library")
        let album = SearchHit.album(AlbumSummary(id: "album", title: "Moon", artist: "Artist"))
        let artist = SearchHit.artist(ArtistSummary(id: "artist", name: "Moon"))
        let playlist = SearchHit.playlist(PlaylistSummary(id: "playlist", name: "Moon", songCount: 1, duration: 10))
        let library = SearchResults(top: album, merged: [song, album, artist, playlist])
        state.receive(.library(library), requestID: request)
        let newSong = Self.song("external")
        let newAlbum = SearchHit.album(AlbumSummary(id: "external", title: "Moon", artist: "Artist"))
        let newArtist = SearchHit.artist(ArtistSummary(id: "external", name: "Moon"))
        let newPlaylist = SearchHit.playlist(PlaylistSummary(id: "external", name: "Moon", songCount: 1, duration: 10))
        let batch = SearchResults(top: newArtist, merged: [newArtist, newSong, album, newAlbum, newSong, newPlaylist])
        state.receive(.batch(batch), requestID: request)
        state.receive(.batch(batch), requestID: request)

        #expect(state.results.top == album)
        #expect(state.results.merged == [song, newSong, album, newAlbum, artist, newArtist, playlist, newPlaylist])
    }

    @Test func theLibraryChoosesTheTopEvenWhenABatchArrivesFirst() {
        let request = UUID()
        var state = SearchStreamResults(requestID: request)
        let external = Self.song("external")
        state.receive(.batch(SearchResults(top: external, merged: [external])), requestID: request)
        #expect(state.results.top == nil)

        let library = Self.song("library")
        state.receive(.library(SearchResults(top: library, merged: [library, external])), requestID: request)
        state.receive(.batch(SearchResults(top: external, merged: [external])), requestID: request)

        #expect(state.results.top == library)
        #expect(state.results.merged == [library, external])
    }

    @Test(arguments: [true, false])
    func theFirstBatchChoosesAStableTopWhenTheLibraryIsEmptyOrFailed(librarySucceeded: Bool) {
        let request = UUID()
        var state = SearchStreamResults(requestID: request)
        let first = Self.song("first")
        let next = Self.song("next")
        state.receive(.batch(SearchResults(top: first, merged: [first])), requestID: request)
        state.receive(.library(librarySucceeded ? SearchResults(top: nil, merged: []) : nil), requestID: request)
        state.receive(.batch(SearchResults(top: next, merged: [next])), requestID: request)

        #expect(state.results.top == first)
        #expect(state.results.merged == [first, next])
        #expect(state.libraryFailed == !librarySucceeded)
    }

    @Test(arguments: ["m", "é", " 🎶 "])
    func singleCharactersSendOnlyTheScopedLibraryRequest(term: String) async {
        let probe = SearchStreamProbe()
        let server = ServerTestSession { request in
            await probe.record(request)
            return (try streamTestHTTPResponse(request), Data(#"{"Items":[]}"#.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let search = AllstarrSearchStream(connection: streamTestConnection(server), session: server.session)
        await search.search(term, capabilities: Self.capabilities) { await probe.receive($0) }

        let requests = await probe.requests
        #expect(requests.count == 1)
        #expect(requests.first?.url?.path(percentEncoded: false) == "/Items")
        let query = requests.first?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        #expect(query.contains(URLQueryItem(name: "allstarrScope", value: "library")))
        #expect(await probe.finished == 0)
    }

    @Test(arguments: [false, true])
    func serversWithoutTheFeatureKeepTheSingleMergedRequest(isAllstarr: Bool) async {
        let probe = SearchStreamProbe()
        let server = ServerTestSession { request in
            await probe.record(request)
            return (try streamTestHTTPResponse(request), Data(#"{"Items":[]}"#.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        await AllstarrSearchStream(connection: streamTestConnection(server, isAllstarr: isAllstarr), session: server.session)
            .search("moon", capabilities: nil) { await probe.receive($0) }

        let requests = await probe.requests
        #expect(requests.count == 1)
        #expect(requests.first?.url?.path(percentEncoded: false) == "/Items")
        #expect(requests.first?.url?.absoluteString.contains("allstarrScope") == false)
    }

    @Test func plainJellyfinIgnoresAnAdvertisedStreamFeature() async {
        let probe = SearchStreamProbe()
        let server = ServerTestSession { request in
            await probe.record(request)
            return (try streamTestHTTPResponse(request), Data(#"{"Items":[]}"#.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        await AllstarrSearchStream(connection: streamTestConnection(server, isAllstarr: false), session: server.session)
            .search("moon", capabilities: Self.capabilities) { await probe.receive($0) }

        #expect(await probe.requests.count == 1)
        #expect(await probe.requests.first?.url?.absoluteString.contains("allstarrScope") == false)
    }

    @Test func libraryScopeCoversQuoteVariantsAndEverySelectedLibrary() async throws {
        let probe = SearchStreamProbe()
        let server = ServerTestSession { request in
            await probe.record(request)
            return (try streamTestHTTPResponse(request), Data(#"{"Items":[]}"#.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let connection = JellyfinConnection(
            baseURL: server.address.appending(path: "music"), authorization: "search-token", deviceId: "device", userId: "user",
            isAllstarr: true, musicLibraryIds: ["first", "second"]
        )
        let library = JellyfinLibrary(connection: connection)
        _ = try await library.search("That’s", libraryOnly: true, session: server.session)

        let requests = await probe.requests
        #expect(requests.count == 6)
        var variants: Set<String> = []
        for request in requests {
            let url = try #require(request.url)
            #expect(url.path(percentEncoded: false) == "/music/Items")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(query.contains(URLQueryItem(name: "allstarrScope", value: "library")))
            if let term = query.first(where: { $0.name.lowercased() == "searchterm" })?.value { variants.insert(term) }
        }
        #expect(variants == ["That's", "Thats"])
    }

    @Test func batchesArriveWhileTheLibraryRequestIsStillPending() async {
        let gate = SearchStreamGate()
        let probe = SearchStreamProbe()
        let server = ServerTestSession.streaming { request in
            await probe.record(request)
            if request.url?.path(percentEncoded: false) == "/Items" {
                await gate.wait()
                return try streamTestReply(request, body: #"{"Items":[]}"#)
            }
            return try streamTestReply(
                request, body: #"{"provider":"one","items":[{"Id":"ext-one","Type":"Audio","Name":"Moon"}]}"# + "\n{\"done\":true}\n",
                contentType: "application/x-ndjson"
            )
        }
        let search = AllstarrSearchStream(connection: streamTestConnection(server), session: server.session)
        let task = Task { await search.search("moon", capabilities: Self.capabilities) { await probe.receive($0) } }
        await probe.waitFor(batches: 1, requests: 2)
        #expect(await probe.libraryResults.isEmpty)
        await gate.open()
        await task.value
        withExtendedLifetime(server) {}
    }

    @Test func aFailedStreamKeepsLibraryResults() async {
        let probe = SearchStreamProbe()
        let server = ServerTestSession { request in
            if request.url?.path(percentEncoded: false) == "/Items" {
                return (try streamTestHTTPResponse(request), Data(#"{"Items":[{"Id":"library","Type":"Audio","Name":"Moon"}]}"#.utf8))
            }
            return (try streamTestHTTPResponse(request, contentType: "application/x-ndjson"), Data("invalid\n".utf8))
        }
        defer { withExtendedLifetime(server) {} }
        await AllstarrSearchStream(connection: streamTestConnection(server), session: server.session)
            .search("moon", capabilities: Self.capabilities) { await probe.receive($0) }

        #expect(await probe.libraryResults.first?.merged.map(\.id) == ["song-library"])
        #expect(await probe.finished == 1)
    }

    @Test func aFailedLibraryStillDeliversBatches() async {
        let probe = SearchStreamProbe()
        let server = ServerTestSession { request in
            if request.url?.path(percentEncoded: false) == "/Items" {
                return (try streamTestHTTPResponse(request, status: 401), Data())
            }
            let body = #"{"provider":"one","items":[{"Id":"ext-one","Type":"Audio","Name":"Moon"}]}"# + "\n{\"done\":true}\n"
            return (try streamTestHTTPResponse(request, contentType: "application/x-ndjson"), Data(body.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        await AllstarrSearchStream(connection: streamTestConnection(server), session: server.session)
            .search("moon", capabilities: Self.capabilities) { await probe.receive($0) }

        #expect(await probe.libraryFailures == 1)
        #expect(await probe.batches.first?.merged.map(\.id) == ["song-ext-one"])
    }

    @Test func anOpenStreamStopsAtTheClientDeadline() async {
        let chunks = AsyncThrowingStream<Data, any Error>.makeStream()
        let probe = SearchStreamProbe()
        let server = ServerTestSession.streaming { request in
            if request.url?.path(percentEncoded: false) == "/Items" {
                return try streamTestReply(request, body: #"{"Items":[]}"#)
            }
            return (try streamTestHTTPResponse(request, contentType: "application/x-ndjson"), chunks.stream)
        }
        defer {
            chunks.continuation.finish()
            withExtendedLifetime(server) {}
        }
        await AllstarrSearchStream(connection: streamTestConnection(server), session: server.session, streamDuration: .milliseconds(50))
            .search("moon", capabilities: Self.capabilities) { await probe.receive($0) }

        #expect(await probe.finished == 1)
        #expect(await probe.batches.isEmpty)
    }

    @Test func cancellingAQueryCancelsBothPendingRequests() async {
        let gate = SearchStreamGate()
        let probe = SearchStreamProbe()
        let chunks = AsyncThrowingStream<Data, any Error>.makeStream()
        let server = ServerTestSession.streaming { request in
            await probe.record(request)
            if request.url?.path(percentEncoded: false) == "/Items" {
                await gate.wait()
                return try streamTestReply(request, body: #"{"Items":[]}"#)
            }
            return (try streamTestHTTPResponse(request, contentType: "application/x-ndjson"), chunks.stream)
        }
        let search = AllstarrSearchStream(connection: streamTestConnection(server), session: server.session)
        let task = Task { await search.search("moon", capabilities: Self.capabilities) { await probe.receive($0) } }
        await probe.waitFor(requests: 2)
        task.cancel()
        await task.value
        await gate.open()
        chunks.continuation.finish()
        withExtendedLifetime(server) {}

        #expect(await probe.libraryResults.isEmpty)
        #expect(await probe.batches.isEmpty)
        #expect(await probe.finished == 0)
    }

    @Test func aLateOldQueryBatchCannotChangeTheNewQuery() async {
        let oldChunks = AsyncThrowingStream<Data, any Error>.makeStream()
        let probe = SearchStreamProbe()
        let server = ServerTestSession.streaming { request in
            await probe.record(request)
            if request.url?.path(percentEncoded: false) == "/Items" {
                return try streamTestReply(request, body: #"{"Items":[]}"#)
            }
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if query.contains(URLQueryItem(name: "q", value: "old")) {
                return (try streamTestHTTPResponse(request, contentType: "application/x-ndjson"), oldChunks.stream)
            }
            return try streamTestReply(
                request, body: #"{"provider":"one","items":[{"Id":"ext-new","Type":"Audio","Name":"New"}]}"# + "\n{\"done\":true}\n",
                contentType: "application/x-ndjson"
            )
        }
        let search = AllstarrSearchStream(connection: streamTestConnection(server), session: server.session)
        let oldID = UUID()
        await probe.begin(oldID)
        let old = Task { await search.search("old", capabilities: Self.capabilities) { await probe.receive($0, requestID: oldID) } }
        defer {
            old.cancel()
            oldChunks.continuation.finish()
            withExtendedLifetime(server) {}
        }
        await probe.waitFor(libraries: 1, requests: 2)
        let newID = UUID()
        await probe.begin(newID)
        await search.search("new", capabilities: Self.capabilities) { await probe.receive($0, requestID: newID) }
        oldChunks.continuation.yield(Data((#"{"provider":"old","items":[{"Id":"ext-old","Type":"Audio","Name":"Old"}]}"# + "\n{\"done\":true}\n").utf8))
        await old.value

        #expect(await probe.state?.results.merged.map(\.id) == ["song-ext-new"])
        #expect(await probe.state?.results.top?.id == "song-ext-new")
        #expect(await probe.rejected >= 1)
    }

    private static let capabilities = AllstarrCapabilities(serverVersion: "test", apiVersion: 1, features: ["searchStream": true])
    private static let libraryCapabilities = AllstarrCapabilities(
        serverVersion: "test", apiVersion: 1, features: ["searchStream": true],
        library: .init(id: "jellyfin", name: "Jellyfin", iconUrl: "/allstarr/v1/providers/jellyfin/icon", glyphUrl: nil)
    )

    private static func song(_ id: String) -> SearchHit {
        .song(LibraryTrack(track: PlayableTrack(id: id, title: "Moon", artist: "Artist")))
    }

    private static let items = #"""
    [
      {"Id":"ext-song","Type":"Audio","Name":"Moon","Artists":["Artist","Guest"],"AlbumArtist":"Artist","AlbumArtists":[{"Id":"ext-artist","Name":"Artist"}],"ArtistItems":[{"Id":"ext-artist","Name":"Artist"}],"Album":"Moon","AlbumId":"ext-album","ImageTags":{"Primary":"cover"},"AlbumPrimaryImageTag":"album-cover","RunTimeTicks":1200000000,"IndexNumber":2,"ParentIndexNumber":1,"NormalizationGain":-3.5,"Container":"flac","MediaSources":[{"Bitrate":900000}],"UserData":{"PlayCount":7,"IsFavorite":true}},
      {"Id":"ext-album","Type":"MusicAlbum","Name":"Moon","AlbumArtist":"Artist","ProductionYear":2024,"DateCreated":"2026-11-03T10:22:33.1234567Z","ImageTags":{"Primary":"album-cover"}},
      {"Id":"ext-artist","Type":"MusicArtist","Name":"Moon","AlbumCount":3,"SongCount":20,"ImageTags":{"Primary":"artist-cover"}},
      {"Id":"ext-playlist","Type":"Playlist","Name":"Moon","ChildCount":4,"CumulativeRunTimeTicks":4000000000,"DateCreated":"2026-01-01T00:00:00Z","ImageTags":{"Primary":"playlist-cover"}}
    ]
    """#
}

private actor SearchStreamProbe {
    private(set) var requests: [URLRequest] = []
    private(set) var batches: [SearchResults] = []
    private(set) var libraryResults: [SearchResults] = []
    private(set) var libraryFailures = 0
    private(set) var finished = 0
    private(set) var state: SearchStreamResults?
    private(set) var rejected = 0
    private var waiters: [(libraries: Int, batches: Int, requests: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func record(_ request: URLRequest) {
        requests.append(request)
        resumeWaiters()
    }

    func begin(_ requestID: UUID) { state = SearchStreamResults(requestID: requestID) }

    func receive(_ update: AllstarrSearchStream.Update, requestID: UUID? = nil) {
        if let requestID, state?.receive(update, requestID: requestID) == false { rejected += 1 }
        switch update {
        case .library(let results):
            if let results { libraryResults.append(results) } else { libraryFailures += 1 }
        case .batch(let results): batches.append(results)
        case .snapshot: break
        case .finished: finished += 1
        }
        resumeWaiters()
    }

    func waitFor(libraries: Int = 0, batches: Int = 0, requests: Int = 0) async {
        await withCheckedContinuation { continuation in
            waiters.append((libraries, batches, requests, continuation))
            resumeWaiters()
        }
    }

    private func resumeWaiters() {
        waiters.removeAll { waiter in
            guard libraryResults.count + libraryFailures >= waiter.libraries,
                  batches.count >= waiter.batches, requests.count >= waiter.requests else { return false }
            waiter.continuation.resume()
            return true
        }
    }
}

private actor SearchStreamGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume() }
    }
}

private func streamTestConnection(_ server: ServerTestSession, isAllstarr: Bool = true) -> JellyfinConnection {
    JellyfinConnection(
        baseURL: server.address, authorization: "search-token", deviceId: "device", userId: "user", isAllstarr: isAllstarr
    )
}

private func streamTestHTTPResponse(
    _ request: URLRequest, status: Int = 200, contentType: String = "application/json"
) throws -> HTTPURLResponse {
    let url = try #require(request.url)
    return try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": contentType]))
}

private func streamTestReply(
    _ request: URLRequest, body: String, contentType: String = "application/json"
) throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>) {
    (try streamTestHTTPResponse(request, contentType: contentType), AsyncThrowingStream { continuation in
        continuation.yield(Data(body.utf8))
        continuation.finish()
    })
}
