import Foundation
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

@MainActor
struct AllstarrNowPlayingBatchTests {
    @Test func newAutoplayGenerationsMakeFreshUnconditionalRequests() async throws {
        let requests = Mutex<[URLRequest]>([])
        let server = ServerTestSession { request in
            let generation = requests.withLock { values in
                values.append(request)
                return values.count
            }
            let fixture =
                try JSONSerialization.jsonObject(with: Data(trackBody(itemId: "seed", malformedLyrics: false).utf8))
                as! [String: Any]
            let views = fixture["views"] as! [String: Any]
            var page = views["autoplay"] as! [String: Any]
            var tracks = page["tracks"] as! [[String: Any]]
            tracks[0]["id"] = "fresh-\(generation)"
            tracks[0]["aliases"] = ["fresh-\(generation)"]
            page["tracks"] = tracks
            return (try response(for: request, status: 200), try JSONSerialization.data(withJSONObject: page))
        }
        defer { withExtendedLifetime(server) {} }
        let library = JellyfinLibrary(connection: nowPlayingConnection(server))
        let first = try await library.freshAllstarrAutoplay(to: "seed", limit: 20, session: server.session)
        let second = try await library.freshAllstarrAutoplay(to: "seed", limit: 20, session: server.session)
        #expect(first.map(\.id) == ["fresh-1"])
        #expect(second.map(\.id) == ["fresh-2"])
        let sent = requests.withLock { $0 }
        #expect(sent.count == 2)
        for request in sent {
            #expect(request.url?.path == "/music/allstarr/v1/tracks/seed/autoplay")
            #expect(request.value(forHTTPHeaderField: "If-None-Match") == nil)
            #expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-cache")
            #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
        }
    }

    @Test(arguments: ["2026-11-13T17:58:00Z", "2026-11-13T17:58:00.1234567+00:00"])
    func autoplayAcceptsPreviouslyPlayedRecommendations(lastPlayedAt: String) async throws {
        let server = ServerTestSession { request in
            let fixture =
                try JSONSerialization.jsonObject(with: Data(trackBody(itemId: "seed", malformedLyrics: false).utf8))
                as! [String: Any]
            let views = fixture["views"] as! [String: Any]
            var page = views["autoplay"] as! [String: Any]
            var tracks = page["tracks"] as! [[String: Any]]
            tracks[0]["lastPlayedAt"] = lastPlayedAt
            tracks[0]["playCount"] = 3
            var unplayed = tracks[0]
            unplayed["id"] = "trk-unplayed"
            unplayed["aliases"] = ["unplayed"]
            unplayed["lastPlayedAt"] = NSNull()
            page["tracks"] = [tracks[0], unplayed]
            return (try response(for: request, status: 200), try JSONSerialization.data(withJSONObject: page))
        }
        defer { withExtendedLifetime(server) {} }
        let library = JellyfinLibrary(connection: nowPlayingConnection(server))
        let tracks = try await library.freshAllstarrAutoplay(to: "seed", limit: 20, session: server.session)
        #expect(tracks.map(\.id) == ["autoplay", "unplayed"])
    }

    @Test func autoplayLeavesOutASongItCannotReadAndKeepsTheRest() async throws {
        let server = ServerTestSession { request in
            let fixture =
                try #require(
                    JSONSerialization.jsonObject(with: Data(trackBody(itemId: "seed", malformedLyrics: false).utf8))
                        as? [String: Any])
            let views = try #require(fixture["views"] as? [String: Any])
            var page = try #require(views["autoplay"] as? [String: Any])
            let tracks = try #require(page["tracks"] as? [[String: Any]])
            var broken = tracks[0]
            broken["id"] = "trk-broken"
            broken["aliases"] = ["broken"]
            broken["artists"] = [["id": "artist-2", "name": NSNull()]]
            var other = tracks[0]
            other["id"] = "trk-other"
            other["aliases"] = ["other"]
            page["tracks"] = [tracks[0], broken, other]
            return (try response(for: request, status: 200), try JSONSerialization.data(withJSONObject: page))
        }
        defer { withExtendedLifetime(server) {} }
        let library = JellyfinLibrary(connection: nowPlayingConnection(server))
        let tracks = try await library.freshAllstarrAutoplay(to: "seed", limit: 20, session: server.session)
        #expect(tracks.map(\.id) == ["autoplay", "other"])
    }

    @Test func autoplaySendsTheSameSeedsAndExclusionsWithEveryPage() async throws {
        let queries = Mutex<[[URLQueryItem]]>([])
        let server = ServerTestSession { request in
            let url = try #require(request.url)
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            queries.withLock { $0.append(items) }
            if !items.contains(where: { $0.name == "cursor" }) {
                return (try response(for: request, status: 200), Data(#"{"tracks":[],"next":"page-two"}"#.utf8))
            }
            let fixture =
                try JSONSerialization.jsonObject(with: Data(trackBody(itemId: "seed", malformedLyrics: false).utf8))
                as! [String: Any]
            let views = fixture["views"] as! [String: Any]
            return (
                try response(for: request, status: 200), try JSONSerialization.data(withJSONObject: views["autoplay"]!)
            )
        }
        defer { withExtendedLifetime(server) {} }
        let library = JellyfinLibrary(connection: nowPlayingConnection(server))
        // The main song is never sent again as a seed, empty ids never go, and at most 3 seeds go.
        _ = try await library.freshAllstarrAutoplay(
            to: "seed", limit: 20, seeds: ["seed", "a", "", "b", "c", "d"], exclude: ["x", "", "y"],
            session: server.session
        )
        let sent = queries.withLock { $0 }
        #expect(sent.count == 2)
        for items in sent {
            #expect(items.filter { $0.name == "seed" }.map(\.value) == ["a", "b", "c"])
            #expect(items.filter { $0.name == "exclude" }.map(\.value) == ["x", "y"])
        }
    }

    @Test func autoplayFollowsAnEmptyPartialPageWithoutChangingItsSeed() async throws {
        let cursors = Mutex<[String?]>([])
        let server = ServerTestSession { request in
            let url = try #require(request.url)
            let cursor = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first {
                $0.name == "cursor"
            }?.value
            cursors.withLock { $0.append(cursor) }
            #expect(url.path == "/music/allstarr/v1/tracks/seed/autoplay")
            if cursor == nil {
                return (try response(for: request, status: 200), Data(#"{"tracks":[],"next":"page-two"}"#.utf8))
            }
            let fixture =
                try JSONSerialization.jsonObject(with: Data(trackBody(itemId: "seed", malformedLyrics: false).utf8))
                as! [String: Any]
            let views = fixture["views"] as! [String: Any]
            return (
                try response(for: request, status: 200), try JSONSerialization.data(withJSONObject: views["autoplay"]!)
            )
        }
        defer { withExtendedLifetime(server) {} }
        let library = JellyfinLibrary(connection: nowPlayingConnection(server))
        let tracks = try await library.freshAllstarrAutoplay(to: "seed", limit: 20, session: server.session)
        #expect(tracks.map(\.id) == ["autoplay"])
        #expect(cursors.withLock { $0 } == [nil, "page-two"])
    }

    /// The playing song is asked alone and first; the two after it follow in a batch of their own, so Now Playing
    /// waits for one song's lyrics, not three.
    @Test func batchRequestsCurrentAndNextTwoAndMapsAliasesToOriginalIds() async throws {
        let requests = Mutex<[URLRequest]>([])
        let server = ServerTestSession { request in
            var recorded = request
            recorded.httpBody = batchRequestBody(request)
            requests.withLock { $0.append(recorded) }
            return try nowPlayingResponse(request, statuses: [200, 200, 200])
        }
        defer { withExtendedLifetime(server) {} }

        let connection = nowPlayingConnection(server)
        let loader = AllstarrNowPlayingLoader()
        loader.prepare(
            track: track("current"), next: [track("next-1"), track("next-2")], occurrenceId: UUID(),
            accountId: UUID(), connection: connection, capabilities: nowPlayingCapabilities(), isOffline: false,
            session: server.session
        )

        let current = try #require(await loader.snapshot(for: "current", connection: connection))
        let next = try #require(await loader.snapshot(for: "next-1", connection: connection))
        _ = try #require(await loader.snapshot(for: "next-2", connection: connection))

        let recorded = requests.withLock { $0 }
        #expect(recorded.count == 2)
        let request = try #require(recorded.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path(percentEncoded: false) == "/music/allstarr/v1/batch")
        #expect(
            request.value(forHTTPHeaderField: "Authorization") == #"MediaBrowser Client="Songbird", Token="test-token""#
        )
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")

        let envelope = try #require(request.httpBody).decoded(BatchEnvelope.self)
        #expect(envelope.requests.map(\.id) == ["track-0"])
        #expect(
            envelope.requests.map(\.path) == [
                "/allstarr/v1/tracks/current?include=album&views=lyrics,lyricsSources,match"
            ])
        let following = try #require(recorded.last?.httpBody).decoded(BatchEnvelope.self)
        #expect(following.requests.map(\.id) == ["track-1", "track-2"])
        #expect(
            following.requests.map(\.path) == [
                "/allstarr/v1/tracks/next-1?include=album&views=lyrics",
                "/allstarr/v1/tracks/next-2?include=album&views=lyrics",
            ])

        #expect(current.facts?.id == "current")
        #expect(current.lyrics?.lines.first?.text == "Current line")
        #expect(current.sources?.chosen?.sourceId == "source-current")
        #expect(current.match?.state == "matched")
        #expect(current.autoplay?.count == 1)
        #expect(next.facts?.id == "next-1")
        #expect(next.lyrics?.lines.first?.text == "Next line")
    }

    @Test func aFailedPartDoesNotDiscardTheCurrentSongsGoodViews() async throws {
        let server = ServerTestSession { request in
            try nowPlayingResponse(request, statuses: [200, 503, 404])
        }
        defer { withExtendedLifetime(server) {} }

        let connection = nowPlayingConnection(server)
        let loader = AllstarrNowPlayingLoader()
        loader.prepare(
            track: track("current"), next: [track("failed"), track("missing")], occurrenceId: UUID(),
            accountId: UUID(), connection: connection, capabilities: nowPlayingCapabilities(), isOffline: false,
            session: server.session
        )

        let current = try #require(await loader.snapshot(for: "current", connection: connection))
        #expect(current.facts?.id == "current")
        #expect(current.lyrics?.lines.first?.text == "Current line")
        #expect(current.sources != nil)
        #expect(current.match?.state == "matched")
        #expect(current.autoplay?.count == 1)
        #expect(await loader.snapshot(for: "failed", connection: connection) == nil)
        #expect(await loader.snapshot(for: "missing", connection: connection) == nil)
    }

    @Test func callerIdsAreEncodedOnceAndKeptAsTheCacheIdentity() async throws {
        let id = "ext-service-song/a b+?"
        let paths = Mutex<[String]>([])
        let server = ServerTestSession { request in
            let body = try #require(batchRequestBody(request))
            let envelope = try body.decoded(BatchEnvelope.self)
            paths.withLock { $0 = envelope.requests.map(\.path) }
            let responseBody =
                #"{"responses":{"track-0":{"status":200,"body":\#(trackBody(itemId: id, malformedLyrics: false))}}}"#
            return (try response(for: request, status: 200), Data(responseBody.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let connection = nowPlayingConnection(server)
        let loader = AllstarrNowPlayingLoader()
        loader.prepare(
            track: track(id), next: [], accountId: nil, connection: connection, capabilities: nowPlayingCapabilities(),
            isOffline: false, session: server.session
        )

        let snapshot = try #require(await loader.snapshot(for: id, connection: connection))
        #expect(snapshot.facts?.id == id)
        #expect(paths.withLock { $0.first?.hasPrefix("/allstarr/v1/tracks/ext-service-song%2Fa%20b%2B%3F?") } == true)
    }

    @Test func aMalformedViewLeavesFactsAndOtherViewsUsable() async throws {
        let server = ServerTestSession { request in
            try nowPlayingResponse(request, statuses: [200], malformedLyrics: true)
        }
        defer { withExtendedLifetime(server) {} }

        let connection = nowPlayingConnection(server)
        let loader = AllstarrNowPlayingLoader()
        loader.prepare(
            track: track("current"), next: [], occurrenceId: UUID(), accountId: UUID(), connection: connection,
            capabilities: nowPlayingCapabilities(), isOffline: false, session: server.session
        )

        let current = try #require(await loader.snapshot(for: "current", connection: connection))
        #expect(current.facts?.id == "current")
        #expect(current.lyrics == nil)
        #expect(current.sources?.chosen?.sourceId == "source-current")
        #expect(current.match?.state == "matched")
        #expect(current.autoplay?.count == 1)
    }

    @Test func aBatch404ReturnsNilAndMalformedTopLevelResponseThrows() async throws {
        let missingServer = ServerTestSession { request in
            (try response(for: request, status: 404), Data(#"{"code":"not_found","error":"Batch unavailable"}"#.utf8))
        }
        defer { withExtendedLifetime(missingServer) {} }
        let missingConnection = nowPlayingConnection(missingServer)
        let missingLoader = AllstarrNowPlayingLoader()
        missingLoader.prepare(
            track: track("current"), next: [], occurrenceId: UUID(), accountId: UUID(), connection: missingConnection,
            capabilities: nowPlayingCapabilities(), isOffline: false, session: missingServer.session
        )
        #expect(await missingLoader.snapshot(for: "current", connection: missingConnection) == nil)

        let malformedServer = ServerTestSession { request in
            (try response(for: request, status: 200), Data(#"{"responses":{"track-0":{"status":200}"#.utf8))
        }
        defer { withExtendedLifetime(malformedServer) {} }
        let malformedConnection = nowPlayingConnection(malformedServer)
        let service = AllstarrService(connection: malformedConnection, capabilities: nowPlayingCapabilities())
        let request = NowPlayingBatchRequest(
            itemId: "current",
            request: AllstarrBatchRequest(
                id: "track-0", path: "/allstarr/v1/tracks/current?include=album&views=lyrics"
            )
        )
        await #expect(throws: DecodingError.self) {
            _ = try await service.nowPlayingBatch([request], previous: [:], session: malformedServer.session)
        }
    }

    @Test func plainJellyfinMissingCapabilitiesAndOfflineNeverSendBatch() async throws {
        let requests = Mutex(0)
        let server = ServerTestSession { request in
            requests.withLock { $0 += 1 }
            return try nowPlayingResponse(request, statuses: [200])
        }
        defer { withExtendedLifetime(server) {} }

        let cases: [(Bool, AllstarrCapabilities?, Bool)] = [
            (false, nowPlayingCapabilities(), false),
            (true, AllstarrCapabilities(serverVersion: "1", apiVersion: 2, features: ["tracks": true]), false),
            (true, AllstarrCapabilities(serverVersion: "1", apiVersion: 2, features: ["batch": true]), false),
            (true, nowPlayingCapabilities(), true),
        ]
        for (isAllstarr, capabilities, offline) in cases {
            let loader = AllstarrNowPlayingLoader()
            let connection = nowPlayingConnection(server, isAllstarr: isAllstarr)
            loader.prepare(
                track: track("current"), next: [track("next")], occurrenceId: UUID(), accountId: UUID(),
                connection: connection, capabilities: capabilities, isOffline: offline, session: server.session
            )
            #expect(await loader.snapshot(for: "current", connection: connection) == nil)
        }
        #expect(requests.withLock { $0 } == 0)
    }

    @Test func perPart304ReusesThePreviousBodyForNowPlayingBatch() async throws {
        let call = Mutex(0)
        let server = ServerTestSession { request in
            let number = call.withLock { value -> Int in
                value += 1
                return value
            }
            if number == 1 {
                return try nowPlayingResponse(request, statuses: [200], etags: ["etag-current"])
            }
            return try nowPlayingResponse(request, statuses: [304], etags: [nil])
        }
        defer { withExtendedLifetime(server) {} }

        let connection = nowPlayingConnection(server)
        let service = AllstarrService(connection: connection, capabilities: nowPlayingCapabilities())
        let request = NowPlayingBatchRequest(
            itemId: "current",
            request: AllstarrBatchRequest(
                id: "track-0", path: "/allstarr/v1/tracks/current?include=album&views=lyrics,lyricsSources,match"
            )
        )
        let first = try #require(
            try await service.nowPlayingBatch([request], previous: [:], session: server.session)
        )
        let second = try #require(
            try await service.nowPlayingBatch([request], previous: first.parts, session: server.session)
        )

        #expect(first.parts[request.request.path]?.etag == "etag-current")
        #expect(second.parts[request.request.path]?.etag == "etag-current")
        #expect(second.snapshots["current"]?.facts?.id == "current")
        #expect(second.snapshots["current"]?.lyrics?.lines.first?.text == "Current line")
        #expect(second.snapshots["current"]?.sources?.chosen?.sourceId == "source-current")
    }

    @Test func anUnusable200BodyIsNotKeptForETagReuse() async throws {
        let server = ServerTestSession { request in
            (
                try response(for: request, status: 200),
                Data(#"{"responses":{"track-0":{"status":200,"etag":"bad","body":{}}}}"#.utf8)
            )
        }
        defer { withExtendedLifetime(server) {} }
        let service = AllstarrService(connection: nowPlayingConnection(server), capabilities: nowPlayingCapabilities())
        let request = NowPlayingBatchRequest(
            itemId: "current",
            request: AllstarrBatchRequest(id: "track-0", path: "/allstarr/v1/tracks/current?views=lyrics")
        )
        let result = try #require(try await service.nowPlayingBatch([request], previous: [:], session: server.session))
        #expect(result.parts.isEmpty)
        #expect(result.snapshots.isEmpty)
    }

    @Test func onlyThePreparedAccountCanResetItsBatch() async throws {
        let server = ServerTestSession { request in try nowPlayingResponse(request, statuses: [200]) }
        defer { withExtendedLifetime(server) {} }
        let connection = nowPlayingConnection(server)
        let accountId = UUID()
        let loader = AllstarrNowPlayingLoader()
        loader.prepare(
            track: track("current"), next: [], accountId: accountId, connection: connection,
            capabilities: nowPlayingCapabilities(), isOffline: false, session: server.session
        )
        _ = try #require(await loader.snapshot(for: "current", connection: connection))
        loader.reset(accountId: UUID(), connection: connection)
        #expect(await loader.snapshot(for: "current", connection: connection) != nil)
        loader.reset(accountId: accountId, connection: connection)
        #expect(await loader.snapshot(for: "current", connection: connection) == nil)
    }
}

private struct BatchEnvelope: Decodable {
    let requests: [BatchWireRequest]
}

private struct BatchWireRequest: Decodable {
    let id: String
    let path: String
}

private func batchRequestBody(_ request: URLRequest) -> Data? {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return nil }
    stream.open()
    defer { stream.close() }
    var body = Data()
    var buffer = [UInt8](repeating: 0, count: 1_024)
    while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        guard count > 0 else { break }
        body.append(buffer, count: count)
    }
    return body
}

private func track(_ id: String) -> PlayableTrack {
    PlayableTrack(
        id: id, title: "Song \(id)", artist: "Artist", artistId: "artist-1", album: "Album", albumId: "album-1",
        duration: 180, container: "flac"
    )
}

private func nowPlayingCapabilities() -> AllstarrCapabilities {
    AllstarrCapabilities(serverVersion: "1", apiVersion: 2, features: ["tracks": true, "batch": true])
}

private func nowPlayingConnection(_ server: ServerTestSession, isAllstarr: Bool = true) -> JellyfinConnection {
    JellyfinConnection(
        baseURL: server.address.appending(path: "music"),
        authorization: #"MediaBrowser Client="Songbird", Token="test-token""#,
        deviceId: "device", userId: "user", isAllstarr: isAllstarr
    )
}

private func nowPlayingResponse(
    _ request: URLRequest, statuses: [Int], etags: [String?] = ["etag-current", "etag-next-1", "etag-next-2"],
    malformedLyrics: Bool = false
) throws -> (HTTPURLResponse, Data) {
    let parts: String = statuses.enumerated().map { index, status in
        let itemId = ["current", "next-1", "next-2"][index]
        let body =
            status == 200
            ? trackBody(itemId: itemId, malformedLyrics: malformedLyrics && index == 0)
            : #"{"code":"not_found","error":"Unavailable"}"#
        let etag: String
        if index < etags.count, let value = etags[index] {
            etag = #""\#(value)""#
        } else {
            etag = "null"
        }
        return #""track-\#(index)":{"status":\#(status),"etag":\#(etag),"body":\#(body)}"#
    }.joined(separator: ",")
    let data = Data(#"{"responses":{\#(parts)}}"#.utf8)
    return (try response(for: request, status: 200), data)
}

private func trackBody(itemId: String, malformedLyrics: Bool) -> String {
    let canonical = "trk_\(itemId)"
    let line = itemId == "current" ? "Current line" : "Next line"
    let aliases = #"["\#(itemId)","\#(canonical)-alias"]"#
    let lyrics =
        malformedLyrics
        ? #"{"lines":"not-an-array"}"#
        : #"{"source":{"id":"lyrics-provider","name":"Lyrics Provider"},"format":"line","lines":[{"startMs":0,"endMs":1000,"text":"\#(line)","part":"lead","words":[]}]}"#
    return
        #"{"track":{"id":"\#(canonical)","aliases":\#(aliases),"isExternal":true,"libraryItemId":null,"provider":{"id":"provider-1","name":"Provider","iconUrl":null,"glyphUrl":null},"externalIds":{"isrc":"US-TEST-0001"},"title":"Song \#(itemId)","artists":[{"id":"artist-1","name":"Artist"}],"albumArtists":[{"id":"artist-1","name":"Artist"}],"featuring":[],"album":{"id":"album-1","name":"Album"},"disc":1,"track":1,"durationMs":180000,"year":2026,"explicit":false,"artwork":{"url":"/artwork/\#(canonical)"},"format":{"container":"flac","codec":"flac","bitrate":null,"sampleRate":96000,"bitDepth":24,"channels":2,"isLossless":true},"trackGainDb":null,"albumGainDb":null,"saved":false,"playCount":1,"lastPlayedAt":null,"keep":{"state":"none","progress":null},"match":{"state":"matched","confidence":0.98,"authority":"server"},"lyrics":{"available":true,"format":"line","source":"lyrics-provider"}},"views":{"lyrics":\#(lyrics),"lyricsSources":{"sources":[{"sourceId":"source-\#(itemId)","format":"line","preview":"\#(line)","providerId":"provider-1","providerName":"Provider","title":"Song \#(itemId)","artist":"Artist","album":"Album","durationMs":180000,"state":"ready","score":0.99,"rank":1,"reasons":[],"lyrics":null}],"chosen":{"sourceId":"source-\#(itemId)","layer":"personal"},"revision":{"personal":{"id":"00000000-0000-0000-0000-000000000001","revision":1},"household":null}},"match":{"state":"matched","confidence":0.98,"authority":"server","current":null,"candidates":[],"revision":"match-1"},"autoplay":{"tracks":[{"id":"trk-autoplay","aliases":["autoplay"],"isExternal":true,"libraryItemId":null,"provider":null,"externalIds":{},"title":"Autoplay","artists":[{"id":"artist-1","name":"Artist"}],"albumArtists":[{"id":"artist-1","name":"Artist"}],"featuring":[],"album":null,"disc":null,"track":null,"durationMs":1000,"year":null,"explicit":false,"artwork":null,"format":null,"trackGainDb":null,"albumGainDb":null,"saved":false,"playCount":null,"lastPlayedAt":null,"keep":{"state":"none","progress":null},"match":null,"lyrics":{"available":false,"format":null,"source":null}}],"next":null},"playback":null},"viewStatus":{"lyrics":"ok","lyricsSources":"ok","match":"ok","autoplay":"ok","playback":"unavailable"},"albums":{}}"#
}

private func response(for request: URLRequest, status: Int) throws -> HTTPURLResponse {
    let url = try #require(request.url)
    return try #require(
        HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
        ))
}

extension Data {
    fileprivate func decoded<Value: Decodable>(_ type: Value.Type) throws -> Value {
        try JSONDecoder().decode(type, from: self)
    }
}
