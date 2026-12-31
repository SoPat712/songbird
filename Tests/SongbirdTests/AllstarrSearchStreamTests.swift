import AllstarrAPI
import Foundation
import ServerKit
import SongbirdModels
import Testing

@Suite(.patientLimit)
struct AllstarrSearchStreamTests {
    @Test func snapshotsArriveBeforeEOFAndPartialLinesWaitForTheirRemainingBytes() async throws {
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
            #expect(url.path(percentEncoded: false) == "/allstarr/v1/search")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(query.contains(URLQueryItem(name: "q", value: "moon")))
            #expect(query.contains(URLQueryItem(name: "limit", value: "40")))
            #expect(query.contains(URLQueryItem(name: "types", value: "songs,albums,artists,playlists")))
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
        let first = #"{"revision":1,"items":[\#(Self.artist("one"))],"future":{"ignored":true}}"# + "\n"
        let second = Data(
            (#"{"revision":2,"items":[{"album":{"id":"alb_2","title":"Møon","aliases":["ext-two"]}}]}"# + "\r\n").utf8)
        let split = try #require(second.firstIndex(of: 0xC3)) + 1
        chunks.continuation.yield(Data(first.utf8) + second.prefix(split))
        await probe.waitFor(snapshots: 1)
        #expect(await probe.snapshots.count == 1)

        chunks.continuation.yield(Data(second.dropFirst(split)))
        await probe.waitFor(snapshots: 2)
        // A done snapshot finishes immediately even if the socket is still open and has unread bytes.
        chunks.continuation.yield(
            Data("{\"revision\":3,\"done\":true,\"late\":[\"slow\"],\"future\":1}\ninvalid after done\n".utf8))
        await task.value

        let snapshots = await probe.snapshots
        #expect(snapshots.map { $0.items.map(\.id) } == [["artist-ext-one"], ["album-ext-two"], []])
        #expect(snapshots.last?.done == true && snapshots.last?.late == ["slow"])
        #expect(await probe.finished == 1)
    }

    /// A busy server ends its answer with one song while most services have yet to say anything.
    @Test func aThinAnswerIsFollowedByASecondOne() async {
        let second = """
            {"revision":1,"providers":["quick"],"items":[]}
            {"revision":2,"done":true,"providers":["quick","faint"],\(Self.songs("a", "b", "c", "d", "e", "f"))}
            """
        let (snapshots, asked) = await Self.answers([Self.thin, second])
        #expect(asked == 2)
        // The first song stays while the second answer has less, and the search isn't over before that one is.
        #expect(snapshots.map(\.items.count) == [1, 6])
        #expect(snapshots.map(\.done) == [false, true])
        #expect(snapshots.map(\.revision) == [4, 6])
    }

    @Test(arguments: [nil, #"{"revision":1,"done":true,"late":["faint","slow","slower"]}"#])
    func aSecondAnswerWithLessLeavesTheFirst(second: String?) async {
        let (snapshots, asked) = await Self.answers([Self.thin, second])
        #expect(asked == 2)
        #expect(snapshots.map { $0.items.map(\.id) } == [["song-ext-a"], ["song-ext-a"]])
        #expect(snapshots.map(\.done) == [false, true])
        #expect(snapshots.last?.late == ["faint", "slow", "slower"])
    }

    @Test func aFullAnswerIsTheOnlyOne() async {
        let full =
            #"{"revision":1,"done":true,"providers":["quick"],"late":["slow","slower"],"#
            + Self.songs("a", "b", "c", "d", "e") + "}"
        let few = #"{"revision":1,"done":true,"providers":["quick","faint"],"late":["slow"],"# + Self.songs("a") + "}"
        for only in [full, few] {
            let (snapshots, asked) = await Self.answers([only, Self.thin])
            #expect(asked == 1)
            #expect(snapshots.map(\.done) == [true])
        }
        // Who doesn't ask for a second look gets the thin answer as it is.
        let (snapshots, asked) = await Self.answers([Self.thin, full], looksTwice: false)
        #expect(asked == 1)
        #expect(snapshots.map(\.done) == [true])
    }

    @Test func oldServersAndPlainJellyfinLabelNothingWithoutADescribedLibrary() throws {
        let library = SearchHit.artist(ArtistSummary(id: "library", name: "Moon"))
        let streamed = SearchHit.artist(ArtistSummary(id: "ext-artist", name: "Moon"))
        let results = SearchResults(top: library, merged: [library, streamed])
        let address = try #require(URL(string: "https://music.example"))
        let allstarr = JellyfinConnection(
            baseURL: address, authorization: "token", deviceId: "device", userId: "user", isAllstarr: true)
        let plain = JellyfinConnection(
            baseURL: address, authorization: "token", deviceId: "device", userId: "user", isAllstarr: false)

        #expect(SearchResultSource.library(connection: plain, capabilities: Self.libraryCapabilities) == nil)
        #expect(SearchResultSource.library(connection: allstarr, capabilities: Self.capabilities) == nil)
        #expect(results.labelingLibrary(.library(connection: plain, capabilities: Self.libraryCapabilities)) == results)
        let labeled = results.labelingLibrary(.library(connection: allstarr, capabilities: Self.libraryCapabilities))
        #expect(labeled.merged == results.merged)
        #expect(labeled.sources == ["artist-library": SearchResultSource(id: "jellyfin", name: "Jellyfin")])
        // A source the server already gave is kept.
        let attributed = SearchResults(
            top: nil, merged: [library], sources: ["artist-library": SearchResultSource(id: "other")])
        #expect(
            attributed.labelingLibrary(SearchResultSource(id: "jellyfin")).sources == [
                "artist-library": SearchResultSource(id: "other")
            ])
    }

    /// The library's answer stands until the services' first snapshot replaces it: its rows once each, its own
    /// sources, and whether it failed.
    @Test(arguments: [true, false])
    func theAccumulatorKeepsTheLibrarysAnswer(librarySucceeded: Bool) {
        let request = UUID()
        var state = SearchStreamResults(requestID: request)
        let library = Self.song("library")
        let other = Self.song("other")
        let answer = SearchResults(
            top: library, merged: [library, other, library],
            sources: [
                library.id: SearchResultSource(id: "jellyfin")
            ])
        let accepted = state.receive(.library(librarySucceeded ? answer : nil), requestID: request)
        let acceptedStale = state.receive(.library(answer), requestID: UUID())
        #expect(accepted && !acceptedStale)

        #expect(state.libraryFailed == !librarySucceeded)
        #expect(state.results.top == (librarySucceeded ? library : nil))
        #expect(state.results.merged == (librarySucceeded ? [library, other] : []))
        #expect(state.results.sources == (librarySucceeded ? [library.id: SearchResultSource(id: "jellyfin")] : [:]))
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
        let query =
            requests.first?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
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
        await AllstarrSearchStream(
            connection: streamTestConnection(server, isAllstarr: isAllstarr), session: server.session
        )
        .search("moon", capabilities: nil) { await probe.receive($0) }

        let requests = await probe.requests
        #expect(requests.count == 1)
        #expect(requests.first?.url?.path(percentEncoded: false) == "/Items")
        #expect(requests.first?.url?.absoluteString.contains("allstarrScope") == false)
    }

    /// Search as you type streams only where announced: a server whose session doesn't announce it is searched as plain
    /// Jellyfin, whatever older names it gives, and nothing else is asked.
    @Test func serversWithoutSearchAskOnlyTheLibrary() async {
        let probe = SearchStreamProbe()
        let server = ServerTestSession { request in
            await probe.record(request)
            return (try streamTestHTTPResponse(request), Data(#"{"Items":[]}"#.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let older = AllstarrCapabilities(
            serverVersion: "test", apiVersion: 2,
            features: ["searchStream": true, "searchStreamRanked": true, "searchStreamRankedLibrary": true]
        )
        let search = AllstarrSearchStream(connection: streamTestConnection(server), session: server.session)
        #expect(!search.streamsServices(for: "moon", capabilities: older))
        await search.search("moon", capabilities: older) { await probe.receive($0) }

        let requests = await probe.requests
        #expect(requests.map { $0.url?.path(percentEncoded: false) } == ["/Items"])
        #expect(requests.first?.url?.absoluteString.contains("allstarrScope") == false)
        #expect(await probe.snapshots.isEmpty)
        #expect(await probe.finished == 0)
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
            baseURL: server.address.appending(path: "music"), authorization: "search-token", deviceId: "device",
            userId: "user",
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

    @Test func snapshotsArriveWhileTheLibraryRequestIsStillPending() async {
        let gate = SearchStreamGate()
        let probe = SearchStreamProbe()
        let server = ServerTestSession.streaming { request in
            await probe.record(request)
            if request.url?.path(percentEncoded: false) == "/Items" {
                await gate.wait()
                return try streamTestReply(request, body: #"{"Items":[]}"#)
            }
            return try streamTestReply(
                request, body: #"{"revision":1,"done":true,"items":[\#(Self.artist("one"))]}"# + "\n",
                contentType: "application/x-ndjson"
            )
        }
        let search = AllstarrSearchStream(connection: streamTestConnection(server), session: server.session)
        let task = Task { await search.search("moon", capabilities: Self.capabilities) { await probe.receive($0) } }
        await probe.waitFor(snapshots: 1, requests: 2)
        #expect(await probe.libraryResults.isEmpty)
        await gate.open()
        await task.value
        withExtendedLifetime(server) {}
    }

    @Test func aFailedStreamKeepsLibraryResults() async {
        let probe = SearchStreamProbe()
        let server = ServerTestSession { request in
            if request.url?.path(percentEncoded: false) == "/Items" {
                return (
                    try streamTestHTTPResponse(request),
                    Data(#"{"Items":[{"Id":"library","Type":"Audio","Name":"Moon"}]}"#.utf8)
                )
            }
            return (try streamTestHTTPResponse(request, contentType: "application/x-ndjson"), Data("invalid\n".utf8))
        }
        defer { withExtendedLifetime(server) {} }
        await AllstarrSearchStream(connection: streamTestConnection(server), session: server.session)
            .search("moon", capabilities: Self.capabilities) { await probe.receive($0) }

        #expect(await probe.libraryResults.first?.merged.map(\.id) == ["song-library"])
        #expect(await probe.finished == 1)
    }

    @Test func aFailedLibraryStillDeliversSnapshots() async {
        let probe = SearchStreamProbe()
        let server = ServerTestSession { request in
            if request.url?.path(percentEncoded: false) == "/Items" {
                return (try streamTestHTTPResponse(request, status: 401), Data())
            }
            let body = #"{"revision":1,"done":true,"items":[\#(Self.artist("one"))]}"# + "\n"
            return (try streamTestHTTPResponse(request, contentType: "application/x-ndjson"), Data(body.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        await AllstarrSearchStream(connection: streamTestConnection(server), session: server.session)
            .search("moon", capabilities: Self.capabilities) { await probe.receive($0) }

        #expect(await probe.libraryFailures == 1)
        #expect(await probe.snapshots.first?.items.map(\.id) == ["artist-ext-one"])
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
        await AllstarrSearchStream(
            connection: streamTestConnection(server), session: server.session, streamDuration: .milliseconds(50)
        )
        .search("moon", capabilities: Self.capabilities) { await probe.receive($0) }

        #expect(await probe.finished == 1)
        #expect(await probe.snapshots.isEmpty)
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
        #expect(await probe.snapshots.isEmpty)
        #expect(await probe.finished == 0)
    }

    @Test func aLateOldQueryAnswerCannotChangeTheNewQuery() async {
        let gate = SearchStreamGate()
        let probe = SearchStreamProbe()
        let server = ServerTestSession.streaming { request in
            await probe.record(request)
            let url = try #require(request.url)
            if url.path(percentEncoded: false) == "/Items" {
                let term = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .first { $0.name.lowercased() == "searchterm" }?.value
                if term == "old" { await gate.wait() }
                let id = term == "old" ? "old" : "new"
                return try streamTestReply(request, body: #"{"Items":[{"Id":"\#(id)","Type":"Audio","Name":"Moon"}]}"#)
            }
            return try streamTestReply(
                request, body: #"{"revision":1,"done":true}"# + "\n", contentType: "application/x-ndjson")
        }
        let search = AllstarrSearchStream(connection: streamTestConnection(server), session: server.session)
        let oldID = UUID()
        await probe.begin(oldID)
        let old = Task {
            await search.search("old", capabilities: Self.capabilities) { await probe.receive($0, requestID: oldID) }
        }
        defer {
            old.cancel()
            withExtendedLifetime(server) {}
        }
        await probe.waitFor(requests: 2)
        let newID = UUID()
        await probe.begin(newID)
        await search.search("new", capabilities: Self.capabilities) { await probe.receive($0, requestID: newID) }
        await gate.open()
        await old.value

        #expect(await probe.state?.results.merged.map(\.id) == ["song-new"])
        #expect(await probe.state?.results.top?.id == "song-new")
        #expect(await probe.rejected >= 1)
    }

    private static let capabilities = AllstarrCapabilities(
        serverVersion: "test", apiVersion: 2, features: ["search": true])
    private static let libraryCapabilities = AllstarrCapabilities(
        serverVersion: "test", apiVersion: 2, features: ["search": true],
        library: .init(id: "jellyfin", name: "Jellyfin", iconUrl: "/allstarr/v1/providers/jellyfin/icon", glyphUrl: nil)
    )

    private static let thin =
        #"{"revision":4,"done":true,"providers":["quick"],"late":["faint","slow","slower"],"# + songs("a") + "}"

    private static func songs(_ ids: String...) -> String {
        let hits = ids.map { id in
            #"{"track":{"id":"trk_\#(id)","aliases":["ext-\#(id)"],"isExternal":true,"title":"Moon","artists":[],"#
                + #""externalIds":{},"durationMs":60000,"saved":false,"playCount":0,"keep":{"state":"none"},"#
                + #""lyrics":{"available":false}}}"#
        }
        .joined(separator: ",")
        return #""items":[\#(hits)],"sections":{"songs":[\#(hits)]}"#
    }

    /// What a search delivers when the server answers with these in turn (nil: it fails), and how often it was asked.
    private static func answers(
        _ answers: [String?], looksTwice: Bool = true
    ) async -> (snapshots: [RankedSearchSnapshot], asked: Int) {
        let probe = SearchStreamProbe()
        let server = ServerTestSession { request in
            guard request.url?.path(percentEncoded: false) == "/allstarr/v1/search" else {
                return (try streamTestHTTPResponse(request), Data(#"{"Items":[]}"#.utf8))
            }
            await probe.record(request)
            guard let answer = answers[await probe.requests.count - 1] else {
                return (try streamTestHTTPResponse(request, status: 503), Data())
            }
            return (try streamTestHTTPResponse(request, contentType: "application/x-ndjson"), Data(answer.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        await AllstarrSearchStream(
            connection: streamTestConnection(server), session: server.session, secondLookPause: .zero
        )
        .search("moon", capabilities: capabilities, looksTwice: looksTwice) { await probe.receive($0) }
        return (await probe.snapshots, await probe.requests.count)
    }

    /// A service artist hit, opening by its older `ext-` id.
    private static func artist(_ name: String) -> String {
        #"{"artist":{"id":"art_\#(name)","name":"Moon","aliases":["ext-\#(name)"]}}"#
    }

    private static func song(_ id: String) -> SearchHit {
        .song(LibraryTrack(track: PlayableTrack(id: id, title: "Moon", artist: "Artist")))
    }
}

private actor SearchStreamProbe {
    private(set) var requests: [URLRequest] = []
    private(set) var snapshots: [RankedSearchSnapshot] = []
    private(set) var libraryResults: [SearchResults] = []
    private(set) var libraryFailures = 0
    private(set) var finished = 0
    private(set) var state: SearchStreamResults?
    private(set) var rejected = 0
    private var waiters:
        [(libraries: Int, snapshots: Int, requests: Int, continuation: CheckedContinuation<Void, Never>)] = []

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
        case .snapshot(let snapshot): snapshots.append(snapshot)
        case .finished: finished += 1
        }
        resumeWaiters()
    }

    func waitFor(libraries: Int = 0, snapshots: Int = 0, requests: Int = 0) async {
        await withCheckedContinuation { continuation in
            waiters.append((libraries, snapshots, requests, continuation))
            resumeWaiters()
        }
    }

    private func resumeWaiters() {
        waiters.removeAll { waiter in
            guard libraryResults.count + libraryFailures >= waiter.libraries,
                snapshots.count >= waiter.snapshots, requests.count >= waiter.requests
            else { return false }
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
        baseURL: server.address, authorization: "search-token", deviceId: "device", userId: "user",
        isAllstarr: isAllstarr
    )
}

private func streamTestHTTPResponse(
    _ request: URLRequest, status: Int = 200, contentType: String = "application/json"
) throws -> HTTPURLResponse {
    let url = try #require(request.url)
    return try #require(
        HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": contentType]))
}

private func streamTestReply(
    _ request: URLRequest, body: String, contentType: String = "application/json"
) throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>) {
    (
        try streamTestHTTPResponse(request, contentType: contentType),
        AsyncThrowingStream { continuation in
            continuation.yield(Data(body.utf8))
            continuation.finish()
        }
    )
}
