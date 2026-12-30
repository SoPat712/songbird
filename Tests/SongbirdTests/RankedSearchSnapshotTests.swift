import AllstarrAPI
import Foundation
import ServerKit
import SongbirdModels
import Testing

@Suite(.patientLimit)
struct RankedSearchSnapshotTests {
    @Test func missingCollectionsDefaultToEmptyAndUnknownTypesAreSkipped() async throws {
        let probe = RankedSearchProbe()
        let body = #"""
            {"revision":1}
            {"revision":2,"top":{"id":"future-top","kind":"video","video":{"id":"v"}},"items":[{"id":"future","kind":"station","score":999},{"id":"bad","kind":"song","track":{"id":"trk_incomplete"}},{"artist":{"id":"art_known","name":"Moon","aliases":["ext-known"]}}],"sections":{"artists":[{"id":"unknown","kind":"newKind"},{"artist":{"id":"art_known","name":"Moon","aliases":["ext-known"]}}]}}
            {"revision":3,"done":true,"providers":null,"late":null,"top":null,"items":null,"sections":null}
            """# + "\n"
        let server = ServerTestSession { request in
            let responseBody = request.url?.path(percentEncoded: false) == "/Items" ? #"{"Items":[]}"# : body
            return (try rankedTestResponse(request), Data(responseBody.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        await AllstarrSearchStream(connection: rankedTestConnection(server), session: server.session)
            .search("moon", capabilities: Self.capabilities) { await probe.receive($0) }

        let snapshots = await probe.snapshots
        #expect(snapshots.count == 3)
        #expect(snapshots.first == RankedSearchSnapshot(revision: 1))
        let second = try #require(snapshots.dropFirst().first)
        #expect(second.top == nil)
        #expect(second.items.map(\.id) == ["artist-ext-known"])
        #expect(second.sections.artists.map(\.id) == ["artist-ext-known"])
        #expect(second.sections.songs.isEmpty)
        #expect(second.sections.albums.isEmpty)
        #expect(second.sections.playlists.isEmpty)
        #expect(snapshots.last == RankedSearchSnapshot(revision: 3, done: true))
    }

    @Test func theStreamRejectsStaleRevisionsAndEmitsDoneBeforeEnding() async {
        let probe = RankedSearchProbe()
        let body = """
            {"revision":2,"items":[\(Self.artist("first"))]}
            {"revision":1,"top":\(Self.artist("stale"))}
            {"revision":2,"items":[\(Self.artist("repeated"))]}
            {"revision":3,"done":true,"late":["slow"],"items":[\(Self.artist("final"))]}
            invalid after done
            """ + "\n"
        let server = ServerTestSession { request in
            let responseBody = request.url?.path(percentEncoded: false) == "/Items" ? #"{"Items":[]}"# : body
            return (try rankedTestResponse(request), Data(responseBody.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        await AllstarrSearchStream(connection: rankedTestConnection(server), session: server.session)
            .search("moon", capabilities: Self.capabilities) { await probe.receive($0) }

        #expect(await probe.snapshots.map(\.revision) == [2, 3])
        #expect(await probe.snapshots.last?.items.map(\.id) == ["artist-ext-final"])
        #expect(await probe.snapshots.last?.late == ["slow"])
        #expect(await probe.serviceEvents == ["snapshot-2", "snapshot-3", "finished"])
    }

    @Test func aDoneSnapshotEndsAnOpenStream() async {
        let chunks = AsyncThrowingStream<Data, any Error>.makeStream()
        let probe = RankedSearchProbe()
        let server = ServerTestSession.streaming { request in
            if request.url?.path(percentEncoded: false) == "/Items" {
                return try rankedTestReply(request, body: #"{"Items":[]}"#)
            }
            return (try rankedTestResponse(request), chunks.stream)
        }
        defer {
            chunks.continuation.finish()
            withExtendedLifetime(server) {}
        }
        chunks.continuation.yield(Data((#"{"revision":1,"done":true,"late":["slow"]}"# + "\n").utf8))
        await AllstarrSearchStream(connection: rankedTestConnection(server), session: server.session)
            .search("moon", capabilities: Self.capabilities) { await probe.receive($0) }

        #expect(await probe.snapshots == [RankedSearchSnapshot(revision: 1, done: true, late: ["slow"])])
        #expect(await probe.finished == 1)
    }

    @Test func replacementsPinTheFirstTopAndDeduplicateUnderlyingIDs() {
        let top = Self.song("shared")
        let replacementTop = Self.song("replacement")
        let first = Self.song("first")
        let second = Self.song("second")
        let sameServerID = SearchHit.album(AlbumSummary(id: "shared", title: "Moon", artist: "Artist"))
        var state = RankedSearchResults()
        #expect(state.snapshot == nil)
        #expect(state.results == SearchResults(top: nil, merged: []))
        let acceptedFirst = state.receive(
            RankedSearchSnapshot(revision: 1, top: top, items: [first, top, sameServerID, first, second]))
        #expect(acceptedFirst)
        #expect(state.results == SearchResults(top: top, merged: [top, first, second]))

        let replacement = RankedSearchSnapshot(
            revision: 2, done: true, top: replacementTop, items: [second, replacementTop, second],
            sections: RankedSearchSections(songs: [replacementTop, second])
        )
        let acceptedReplacement = state.receive(replacement)
        #expect(acceptedReplacement)
        #expect(state.snapshot == replacement)
        #expect(state.results == SearchResults(top: top, merged: [top, second, replacementTop]))
        #expect(state.snapshot?.sections.songs == [replacementTop, second])
        let acceptedEmpty = state.receive(RankedSearchSnapshot(revision: 3))
        #expect(acceptedEmpty)
        #expect(state.results == SearchResults(top: top, merged: [top]))
    }

    @Test func onlyANewerRevisionCanChooseTheFirstNonNilTop() {
        let first = Self.song("first")
        let other = Self.song("other")
        var state = RankedSearchResults()
        let acceptedInitial = state.receive(RankedSearchSnapshot(revision: 4, items: [first]))
        #expect(acceptedInitial)
        #expect(state.results.top == nil)
        let acceptedStale = state.receive(RankedSearchSnapshot(revision: 3, top: other))
        let acceptedRepeated = state.receive(RankedSearchSnapshot(revision: 4, top: other))
        #expect(!acceptedStale)
        #expect(!acceptedRepeated)
        #expect(state.snapshot == RankedSearchSnapshot(revision: 4, items: [first]))
        #expect(state.results == SearchResults(top: nil, merged: [first]))
        let acceptedFirstTop = state.receive(RankedSearchSnapshot(revision: 5, top: first))
        let acceptedLaterTop = state.receive(RankedSearchSnapshot(revision: 6, top: other, items: [other]))
        #expect(acceptedFirstTop)
        #expect(acceptedLaterTop)
        #expect(state.results == SearchResults(top: first, merged: [first, other]))
    }

    @Test func aTopThatCannotStandGivesWayToALaterOne() {
        let unsure = Self.song("unsure")
        let sure = Self.song("sure")
        let later = Self.song("later")
        var state = RankedSearchResults()
        let keepsTop: (SearchHit) -> Bool = { $0 != unsure }
        state.receive(RankedSearchSnapshot(revision: 1, top: unsure, items: [unsure]), keepsTop: keepsTop)
        #expect(state.results.top == unsure)
        // A revision without a top changes nothing.
        state.receive(RankedSearchSnapshot(revision: 2, items: [unsure]), keepsTop: keepsTop)
        #expect(state.results.top == unsure)
        state.receive(RankedSearchSnapshot(revision: 3, top: sure, items: [sure, unsure]), keepsTop: keepsTop)
        #expect(state.results == SearchResults(top: sure, merged: [sure, unsure]))
        state.receive(RankedSearchSnapshot(revision: 4, top: later, items: [later, sure]), keepsTop: keepsTop)
        #expect(state.results.top == sure)
    }

    /// A server that ranks its top match may correct itself, and its last word can be that nothing fits.
    @Test func aRankedTopIsTheNewestAndTheLastWordIsFinal() {
        let first = Self.song("first")
        let surer = Self.song("surer")
        var state = RankedSearchResults()
        let refuse: (SearchHit) -> Bool = { _ in false }
        state.receive(RankedSearchSnapshot(revision: 1, items: [first]), ranksTop: true, keepsTop: refuse)
        #expect(state.results.top == nil && !state.results.topIsRanked)
        state.receive(RankedSearchSnapshot(revision: 2, top: first, items: [first]), ranksTop: true, keepsTop: refuse)
        #expect(state.results.top == first && state.results.topIsRanked)
        state.receive(RankedSearchSnapshot(revision: 3, top: surer, items: [surer, first]), ranksTop: true)
        #expect(state.results.top == surer)
        // One without a top changes nothing before the end.
        state.receive(RankedSearchSnapshot(revision: 4, items: [surer, first]), ranksTop: true)
        #expect(state.results.top == surer)
        state.receive(RankedSearchSnapshot(revision: 5, done: true, items: [surer, first]), ranksTop: true)
        #expect(state.results == SearchResults(top: nil, merged: [surer, first]))
    }

    /// The library's own top, kept until the server names one, isn't the server's.
    @Test func aKeptLibraryTopIsNotRanked() {
        let library = Self.song("library")
        var state = RankedSearchResults()
        state.receive(RankedSearchSnapshot(revision: 1), ranksTop: true)
        let shown = state.results.keepingTop(of: SearchResults(top: library, merged: [library]))
        #expect(shown.top == library && !shown.topIsRanked)
    }

    @Test func theLibraryTopStaysUntilTheServerNamesOne() {
        let library = Self.song("library")
        let named = Self.song("named")
        let source = SearchResultSource(id: "library", name: "Library")
        let shown = SearchResults(top: library, merged: [library], sources: [library.id: source])
        var state = RankedSearchResults()
        state.receive(RankedSearchSnapshot(revision: 1, items: [named]))
        let early = state.results.keepingTop(of: shown)
        #expect(early.top == library)
        #expect(early.merged == [named])
        #expect(early.sources[library.id] == source)
        // It is kept over the next early answer too, and then the server's own takes its place.
        #expect(state.results.keepingTop(of: early).top == library)
        state.receive(RankedSearchSnapshot(revision: 2, top: named, items: [named]))
        #expect(state.results.keepingTop(of: early) == state.results)
        #expect(SearchResults(top: nil, merged: []).keepingTop(of: nil).top == nil)
    }

    @Test func theLibraryAccumulatorIgnoresRankedSnapshots() {
        let requestID = UUID()
        let library = Self.song("library")
        var legacy = SearchStreamResults(requestID: requestID)
        legacy.receive(.library(SearchResults(top: library, merged: [library])), requestID: requestID)
        let acceptedSnapshot = legacy.receive(
            .snapshot(RankedSearchSnapshot(revision: 1, top: Self.song("ranked"))), requestID: requestID)
        #expect(!acceptedSnapshot)
        #expect(legacy.results == SearchResults(top: library, merged: [library]))
    }

    @Test func theServersSearchRunsAlongsideTheScopedLibrary() async throws {
        let gate = RankedLibraryGate()
        let probe = RankedSearchProbe()
        let server = ServerTestSession.streaming { request in
            await probe.record(request)
            let url = try #require(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if url.path(percentEncoded: false) == "/Items" {
                #expect(query.contains(URLQueryItem(name: "allstarrScope", value: "library")))
                await gate.wait()
                return try rankedTestReply(request, body: #"{"Items":[]}"#)
            }
            #expect(request.httpMethod == "GET")
            #expect(url.path(percentEncoded: false) == "/allstarr/v1/search")
            #expect(query.contains(URLQueryItem(name: "q", value: "moon")))
            #expect(query.contains(URLQueryItem(name: "limit", value: "12")))
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/x-ndjson")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "search-token")
            return try rankedTestReply(request, body: #"{"revision":1,"done":true}"# + "\n")
        }
        let search = AllstarrSearchStream(connection: rankedTestConnection(server), session: server.session)
        let task = Task {
            await search.search("moon", limit: 12, capabilities: Self.capabilities) { await probe.receive($0) }
        }
        await probe.waitFor(snapshots: 1, requests: 2)
        #expect(await probe.libraries == 0)
        await gate.open()
        await task.value
        withExtendedLifetime(server) {}
        #expect(await probe.libraries == 1)
    }

    @Test func aChosenServiceIsAskedAlone() async throws {
        let probe = RankedSearchProbe()
        let body = """
            {"revision":1,"done":true,"items":[\(Self.artist("only"))],"matches":{"faint":{"artists":31}}}
            """ + "\n"
        let server = ServerTestSession.streaming { request in
            await probe.record(request)
            let url = try #require(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(url.path(percentEncoded: false) == "/allstarr/v1/search")
            #expect(query.contains(URLQueryItem(name: "sources", value: "faint,faint-relay")))
            #expect(query.contains(URLQueryItem(name: "limit", value: "100")))
            return try rankedTestReply(request, body: body)
        }
        defer { withExtendedLifetime(server) {} }
        let search = AllstarrSearchStream(connection: rankedTestConnection(server), session: server.session)
        let sources = ["faint", "faint-relay"]
        // A server that doesn't know the parameter would search everything and call it this service's.
        try await search.search("moon", sources: sources, limit: 100, capabilities: Self.capabilities) {
            await probe.receive(.snapshot($0))
        }
        #expect(await probe.snapshots.isEmpty)
        let newer = AllstarrCapabilities(
            serverVersion: "test", apiVersion: 2, features: ["search": true, "searchSources": true])
        try await search.search("moon", sources: sources, limit: 100, capabilities: newer) {
            await probe.receive(.snapshot($0))
        }
        #expect(await probe.snapshots.map { $0.items.map(\.id) } == [["artist-ext-only"]])
        #expect(await probe.snapshots.first?.matches == ["faint": RankedSearchMatches(artists: 31)])
    }

    /// Siri plays what Search shows on top, without waiting for the services that are still looking.
    @Test func theServersTopArrivesBeforeTheSearchEnds() async {
        let chunks = AsyncThrowingStream<Data, any Error>.makeStream()
        let server = ServerTestSession.streaming { (try rankedTestResponse($0), chunks.stream) }
        defer {
            chunks.continuation.finish()
            withExtendedLifetime(server) {}
        }
        let lines = #"{"revision":1,"items":[]}"# + "\n" + #"{"revision":2,"top":\#(Self.artist("best"))}"# + "\n"
        chunks.continuation.yield(Data(lines.utf8))
        let search = AllstarrSearchStream(connection: rankedTestConnection(server), session: server.session)
        let ranking = AllstarrCapabilities(
            serverVersion: "test", apiVersion: 2, features: ["search": true, "rankedSearch": true])
        let top = await search.rankedTop(for: "moon", capabilities: ranking, deadline: .seconds(60))
        #expect(top?.id == "artist-ext-best")
        // An older server's first guess is not a choice.
        #expect(await search.rankedTop(for: "moon", capabilities: Self.capabilities) == nil)
    }

    /// A service whose hits were all cut off has no row that would say its name.
    @Test func snapshotsCountAndNameTheServices() async throws {
        let probe = RankedSearchProbe()
        let body = #"""
            {"revision":1,"matches":{"quietgrid":{"songs":3},"faint":{"songs":120,"albums":14}},"sourceNames":{"quietgrid":"QuietGrid"}}
            {"revision":2,"matches":"many","sourceNames":7}
            {"revision":3,"done":true}
            """# + "\n"
        let server = ServerTestSession { request in
            let responseBody = request.url?.path(percentEncoded: false) == "/Items" ? #"{"Items":[]}"# : body
            return (try rankedTestResponse(request), Data(responseBody.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        await AllstarrSearchStream(connection: rankedTestConnection(server), session: server.session)
            .search("moon", capabilities: Self.capabilities) { await probe.receive($0) }
        let snapshots = await probe.snapshots
        #expect(
            snapshots.map(\.matches) == [
                ["quietgrid": RankedSearchMatches(songs: 3), "faint": RankedSearchMatches(songs: 120, albums: 14)],
                [:], [:],
            ])
        #expect(ServiceNames.shared.name(for: "quietgrid") == "QuietGrid")
    }

    /// The ids of a service's albums and artists can be spelled otherwise than the service's own id.
    @Test func hitsNameTheServiceTheirIdsAreSpelledBy() async throws {
        let body = #"""
            {"revision":1,"done":true,"sections":{"albums":[
            {"type":"album","source":"lantern-kit","sourceName":"Lantern","album":{"id":"alb_1","aliases":["ext-lantern-download-album-1"],"title":"Moon"}},
            {"type":"album","source":"orbit-kit","sourceName":"Orbit","album":{"id":"alb_2","aliases":["ext-orbit-download-album-2"],"title":"Sun"},
            "alsoOn":[{"source":"comet-kit","sourceName":"Comet","id":"alb_3","aliases":["ext-comet-download-album-3"]}]}]}}
            """#.replacingOccurrences(of: "\n", with: "") + "\n"
        let server = ServerTestSession { request in
            let responseBody = request.url?.path(percentEncoded: false) == "/Items" ? #"{"Items":[]}"# : body
            return (try rankedTestResponse(request), Data(responseBody.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        await AllstarrSearchStream(connection: rankedTestConnection(server), session: server.session)
            .search("moon", capabilities: Self.capabilities) { _ in }
        #expect(ServiceNames.shared.name(for: "lantern-download") == "Lantern")
        #expect(ServiceNames.shared.name(for: "comet-download") == "Comet")
        // Found in several places, only each copy's own id counts.
        #expect(ServiceNames.shared.name(for: "orbit-download") == nil)
    }

    private static let capabilities = AllstarrCapabilities(
        serverVersion: "test", apiVersion: 2, features: ["search": true])

    /// A service artist hit, opening by its older `ext-` id.
    private static func artist(_ name: String) -> String {
        #"{"artist":{"id":"art_\#(name)","name":"Moon","aliases":["ext-\#(name)"]}}"#
    }

    private static func song(_ id: String) -> SearchHit {
        .song(LibraryTrack(track: PlayableTrack(id: id, title: "Moon", artist: "Artist")))
    }
}

private actor RankedSearchProbe {
    private(set) var requests: [URLRequest] = []
    private(set) var snapshots: [RankedSearchSnapshot] = []
    private(set) var libraries = 0
    private(set) var finished = 0
    private(set) var serviceEvents: [String] = []
    private var waiters: [(snapshots: Int, requests: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func record(_ request: URLRequest) {
        requests.append(request)
        resumeWaiters()
    }

    func receive(_ update: AllstarrSearchStream.Update) {
        switch update {
        case .library: libraries += 1
        case .snapshot(let snapshot):
            snapshots.append(snapshot)
            serviceEvents.append("snapshot-\(snapshot.revision)")
        case .finished:
            finished += 1
            serviceEvents.append("finished")
        }
        resumeWaiters()
    }

    func waitFor(snapshots: Int = 0, requests: Int = 0) async {
        await withCheckedContinuation { continuation in
            waiters.append((snapshots, requests, continuation))
            resumeWaiters()
        }
    }

    private func resumeWaiters() {
        waiters.removeAll { waiter in
            guard snapshots.count >= waiter.snapshots, requests.count >= waiter.requests else { return false }
            waiter.continuation.resume()
            return true
        }
    }
}

private actor RankedLibraryGate {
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

private func rankedTestConnection(_ server: ServerTestSession, isAllstarr: Bool = true) -> JellyfinConnection {
    JellyfinConnection(
        baseURL: server.address, authorization: "search-token", deviceId: "device", userId: "user",
        isAllstarr: isAllstarr
    )
}

private func rankedTestResponse(_ request: URLRequest) throws -> HTTPURLResponse {
    let url = try #require(request.url)
    let contentType = url.path(percentEncoded: false) == "/Items" ? "application/json" : "application/x-ndjson"
    return try #require(
        HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": contentType])
    )
}

private func rankedTestReply(
    _ request: URLRequest, body: String
) throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>) {
    (
        try rankedTestResponse(request),
        AsyncThrowingStream { continuation in
            continuation.yield(Data(body.utf8))
            continuation.finish()
        }
    )
}
