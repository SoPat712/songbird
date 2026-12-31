import Foundation
import HTTPTypes
import OpenAPIRuntime
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

struct AllstarrHistoryTests {
    /// The light rows: each play carries the ids its song plays by and its pages open by.
    @Test func rowsNameASongByTheIdsItPlaysAndOpensBy() throws {
        let answer = try JSONDecoder().decode(AllstarrHistoryRowsAnswer.self, from: Data(Self.historyJSON.utf8))
        let plays = answer.plays.map { $0.play(connection: historyConnection()) }

        // A play this build can't read is left out; the rest keep their order.
        #expect(plays.count == 3 && answer.next == "next cursor")
        #expect(plays[0].itemId == "library-song" && plays[0].artist == "Stonefox, Guest" && !plays[0].isExternal)
        #expect(
            plays[0].artistId == "library-artist" && plays[0].albumId == "library-album"
                && plays[0].album == "Dreamstate")
        #expect(plays[0].duration == 180.5 && plays[0].playedAt == Date(timeIntervalSince1970: 1_794_225_600.25))
        #expect(plays[0].artworkURL?.absoluteString == "https://music.example/jellyfin/allstarr/v1/artwork/one")
        #expect(plays[1].itemId == "ext-deezer-song-2" && plays[1].isExternal && plays[1].provider == "deezer")
        #expect(plays[1].artistId == "ext-deezer-artist-7" && plays[1].albumId == "ext-deezer-album-9")
        // A song that can't be found any more has names only, and nothing to play or open.
        #expect(plays[2].itemId == nil && plays[2].artistId == nil && plays[2].albumId == nil)
        #expect(plays[2].artist == "Someone" && plays[2].album == "Somewhere" && plays[2].context == nil)
    }

    @Test(arguments: [nil, false, true] as [Bool?], [false, true])
    func clientRequiresHistoryOnAnAllstarrConnection(feature: Bool?, isAllstarr: Bool) {
        let capabilities = feature.map {
            AllstarrCapabilities(serverVersion: "2", apiVersion: 2, features: ["historyRows": $0])
        }
        let client = AllstarrHistory(connection: historyConnection(isAllstarr: isAllstarr), capabilities: capabilities)

        #expect((client != nil) == (isAllstarr && feature == true))
    }

    /// History is read only as light rows: a server that announces history without them has none to read.
    @Test(arguments: [["stats": true], ["history": true]])
    func anUnadvertisedHistoryFeatureIsUnavailable(features: [String: Bool]) {
        let client = AllstarrHistory(
            connection: historyConnection(), capabilities: .init(serverVersion: "2", apiVersion: 2, features: features)
        )
        #expect(client == nil)
    }

    @Test @MainActor func homeSourceChangesWhenHistoryBecomesAvailable() {
        let connection = historyConnection()
        let withoutHistory = HomeSourceID(accountID: nil, connection: connection)
        let withHistory = HomeSourceID(accountID: nil, connection: connection, capabilities: historyCapabilities)
        let plainJellyfin = HomeSourceID(
            accountID: nil, connection: historyConnection(isAllstarr: false), capabilities: historyCapabilities
        )

        #expect(withHistory != withoutHistory)
        #expect(withHistory.supportsHistory && !withoutHistory.supportsHistory && !plainJellyfin.supportsHistory)
    }

    @Test func requestUsesAuthorizationLimitAndOpaqueCursor() async throws {
        let server = ServerTestSession { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path(percentEncoded: false) == "/jellyfin/allstarr/v1/me/history/rows")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "test-authorization")
            let url = try #require(request.url)
            let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
            #expect(components.queryItems?.first { $0.name == "limit" }?.value == "200")
            #expect(components.queryItems?.first { $0.name == "before" }?.value == "cursor +/=&")
            return try historyResponse(request, body: Self.historyJSON)
        }
        defer { withExtendedLifetime(server) {} }
        let client = try #require(
            AllstarrHistory(
                connection: historyConnection(baseURL: server.address.appending(path: "jellyfin")),
                capabilities: historyCapabilities, session: server.session
            ))

        let result = try await client.recentPlays(limit: 200, before: "cursor +/=&")

        #expect(result.plays.count == 3 && result.next == "next cursor")
    }

    @Test(arguments: [0, 201])
    func invalidLimitsDoNotRequestHistory(limit: Int) async throws {
        let server = ServerTestSession { request in
            Issue.record("Invalid limits must not request history")
            return try historyResponse(request, body: #"{"plays":[]}"#)
        }
        defer { withExtendedLifetime(server) {} }
        let client = try #require(
            AllstarrHistory(
                connection: historyConnection(baseURL: server.address), capabilities: historyCapabilities,
                session: server.session
            ))

        await #expect(throws: AllstarrServiceError.self) { try await client.recentPlays(limit: limit) }
    }

    @Test func recentSongsDropUnplayableEntriesAndKeepEachLatestIdentity() async throws {
        let plays = [
            historyPlay(id: "library", at: 10), historyPlay(id: nil, at: 40),
            historyPlay(id: "ext-stream", at: 20), historyPlay(id: "library", at: 30),
        ]
        let recent = try await JellyfinLibrary(connection: historyConnection()).homeRecentPlays(history: plays)

        #expect(recent.map(\.id) == ["library", "ext-stream"])
        #expect(recent.map(\.playedAt) == [30, 20].map { Date(timeIntervalSince1970: Double($0)) })
        #expect(recent.last?.song.track.id == "ext-stream")
        #expect(recent.first?.song.track.artistId == "artist")
        #expect(recent.first?.song.track.duration == 180)
    }

    /// Recently played's own page lists every play, where Home lists each song once.
    @Test func aPageOfPlaysKeepsRepeatsAndSaysWhereTheNextStarts() async throws {
        let asked = Mutex<[String?]>([])
        let server = ServerTestSession { request in
            let url = try #require(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            asked.withLock { $0.append(query?.first { $0.name == "before" }?.value) }
            return try historyResponse(request, body: Self.historyJSON)
        }
        defer { withExtendedLifetime(server) {} }
        let connection = historyConnection(baseURL: server.address)
        let history = try #require(
            AllstarrHistory(connection: connection, capabilities: historyCapabilities, session: server.session))
        let library = JellyfinLibrary(connection: connection)

        let page = try await library.recentPlaysPage(history: history, after: nil)
        // The play whose song can't be found any more has nothing to play.
        #expect(page.plays.map(\.id) == ["library-song", "ext-deezer-song-2"])
        #expect(page.next == .history("next cursor") && page.kind == .history)
        _ = try await library.recentPlaysPage(history: history, after: page.next)
        // The mark of a list from before the history was known: the history starts at its top.
        _ = try await library.recentPlaysPage(history: history, after: .songs(100))
        #expect(asked.withLock { $0 } == [nil, "next cursor", nil])
    }

    /// A server that keeps no history knows when each song was last played.
    @Test func withoutAHistoryThePageListsSongsByTheirLastPlay() async throws {
        let transport = HistoryDiscoverTransport()
        let library = JellyfinLibrary(connection: historyConnection(isAllstarr: false), transport: transport)

        let page = try await library.recentPlaysPage(history: nil, after: .songs(100))
        #expect(page.plays.map(\.id) == ["jellyfin-song"] && page.next == nil && page.kind == .songs)
        let path = try #require(await transport.requests.first?.path)
        let query = URLComponents(string: "https://music.example" + path)?.queryItems
        #expect(query?.first { $0.name == "startIndex" }?.value == "100")
        #expect(query?.first { $0.name == "limit" }?.value == "100")
        #expect(query?.first { $0.name == "sortBy" }?.value == "DatePlayed")
    }

    /// "The Line" showed the placeholder on Home while its own page had the right cover. A
    /// play's address is found by name, for songs from a service; a library song's cover comes from the library.
    @Test func aLibrarySongsCoverComesFromTheLibraryAndAStreamedSongsFromItsPlay() async throws {
        var library = historyPlay(id: "library", at: 20)
        library.artworkURL = URL(string: "https://music.example/jellyfin/allstarr/v1/me/stats/art?artist=A&title=Song")
        var streamed = historyPlay(id: "ext-stream", at: 10)
        streamed.artworkURL = URL(
            string: "https://music.example/jellyfin/allstarr/v1/me/stats/art?artist=A&title=Other")
        let recent = try await JellyfinLibrary(connection: historyConnection()).homeRecentPlays(history: [
            library, streamed,
        ])

        #expect(
            recent.first?.song.track.artworkURL?.path(percentEncoded: false) == "/jellyfin/Items/library/Images/Primary"
        )
        #expect(recent.last?.song.track.artworkURL == streamed.artworkURL)
    }

    @Test func recentSongsKeepTheTenNewestDistinctSongs() async throws {
        let plays = (0..<15).map { historyPlay(id: "song-\($0)", at: Double($0)) }
        let recent = try await JellyfinLibrary(connection: historyConnection()).homeRecentPlays(history: plays)

        #expect(recent.map(\.id) == (5..<15).reversed().map { "song-\($0)" })
    }

    @Test func contextlessHistoryUsesJellyfinCollectionsAndKeepsAllstarrRecentSongs() async throws {
        let server = ServerTestSession { request in
            try historyResponse(
                request,
                body: #"""
                    {"plays":[
                      {"trackId":"trk_1","aliases":["ext-stream"],"title":"Streaming song","artists":[{"id":null,"name":"Artist"}],
                       "playedAt":"2026-11-09T12:00:00Z","isExternal":true},
                      {"trackId":null,"aliases":[],"title":"Imported song","artists":[{"id":null,"name":"Artist"}],
                       "playedAt":"2026-11-09T11:00:00Z"}
                    ]}
                    """#)
        }
        defer { withExtendedLifetime(server) {} }
        let connection = historyConnection(baseURL: server.address)
        let history = try #require(
            AllstarrHistory(
                connection: connection, capabilities: historyCapabilities, session: server.session
            ))
        let transport = HistoryDiscoverTransport()
        let library = JellyfinLibrary(connection: connection, transport: transport)

        let result = await library.homeListeningHistory(history)
        let seeAll = try await library.homeJumpBackIn(history: [historyPlay(id: "ext-stream", at: 10)])

        #expect(result.recentlyPlayed?.map(\.id) == ["ext-stream"])
        #expect(result.jumpBackIn?.map(\.id) == ["album-album"])
        #expect(seeAll.map(\.id) == ["album-album"])
    }

    @Test func recentPlaysMapMatchedAndUnmatchedItemsWithoutContext() throws {
        let answer = try JSONDecoder().decode(
            AllstarrHistoryRowsAnswer.self,
            from: Data(
                #"""
                {"plays":[
                  {"trackId":"trk_1","aliases":[],"libraryItemId":"song","title":"Song","artists":[{"id":null,"name":"Artist"}],
                   "album":{"id":null,"name":"Album"},"durationMs":180500,"artwork":{"url":"/cover"},"playedAt":"2026-11-09T12:00:00Z"},
                  {"trackId":null,"aliases":[],"title":"Imported song","artists":[{"id":null,"name":"Artist"}],
                   "playedAt":"2026-11-09T11:00:00Z"},
                  {"trackId":null,"aliases":[],"libraryItemId":"","title":"Unmatched song","artists":[{"id":null,"name":"Artist"}],
                   "playedAt":"2026-11-09T10:00:00Z"}
                ]}
                """#.utf8))
        let plays = answer.plays.map { $0.play(connection: historyConnection()) }
        let track = try #require(plays.first?.playableTrack)

        #expect(plays.count == 3)
        #expect(track.id == "song" && track.title == "Song" && track.artist == "Artist")
        #expect(track.album == "Album" && track.duration == 180.5)
        #expect(track.artworkURL?.absoluteString == "https://music.example/jellyfin/cover")
        #expect(track.artistId == nil && track.albumId == nil)
        #expect(plays.allSatisfy { $0.context == nil })
        #expect(plays[1].title == "Imported song" && plays[1].playableTrack == nil)
        #expect(plays[2].playableTrack == nil)
    }

    @Test func jumpBackInUsesDistinctContextsNewestFirstAndPublishedMixIdentities() async throws {
        let album = AllstarrPlayContext(kind: .album, id: "album", name: "Album")
        let playlist = AllstarrPlayContext(kind: .playlist, id: "playlist", name: "Playlist")
        let mix = AllstarrPlayContext(kind: .mix, id: "mix", name: "Mix")
        let plays = [
            historyPlay(id: "old", at: 10, context: album),
            historyPlay(id: "playlist-song", at: 20, context: playlist),
            historyPlay(id: nil, at: 40, context: album),
            historyPlay(id: "mix-song", at: 30, context: mix),
            historyPlay(id: "repeat", at: 25, context: mix),
            historyPlay(id: "no-context", at: 50),
        ]
        let transport = HistoryDiscoverTransport()
        let publishedMix = AllstarrMix(
            id: "mix", kind: "daily", name: "Mix", description: "", state: .ready,
            itemCount: 8, duration: 1_440, updatedAt: nil, coverURL: nil, inApps: true, playlistId: "published-mix"
        )

        let tiles = try await JellyfinLibrary(connection: historyConnection(), transport: transport)
            .homeJumpBackIn(history: plays, mixes: [publishedMix])

        #expect(tiles.map(\.id) == ["album-album", "playlist-published-mix", "playlist-playlist"])
        #expect(tiles.map(\.playedAt) == [40, 30, 20].map { Date(timeIntervalSince1970: Double($0)) })
        guard case .album(let summary, _) = tiles[0], case .playlist(let mixSummary, _) = tiles[1],
            case .playlist(let playlistSummary, _) = tiles[2]
        else {
            Issue.record("Expected album, mix playlist and playlist tiles")
            return
        }
        #expect(summary.id == "album" && summary.title == "Album from server")
        #expect(summary.artworkURL?.path(percentEncoded: false) == "/jellyfin/Items/album/Images/Primary")
        #expect(mixSummary.id == "published-mix" && mixSummary.source == .mix)
        #expect(playlistSummary.songCount == 12 && playlistSummary.duration == 360)
        #expect(playlistSummary.artworkURL?.path(percentEncoded: false) == "/jellyfin/Items/playlist/Images/Primary")
        #expect(await transport.requests.count == 1)
    }

    @Test func jumpBackInKeepsTwentyFourDistinctContexts() async throws {
        let plays = (0..<30).map { index in
            historyPlay(id: nil, at: Double(index), context: .init(kind: .album, id: "album-\(index)", name: "Album"))
        }
        let transport = HistoryDiscoverTransport()
        let tiles = try await JellyfinLibrary(connection: historyConnection(), transport: transport)
            .homeJumpBackIn(history: plays)

        #expect(tiles.map(\.id) == (6..<30).reversed().map { "album-album-\($0)" })
        #expect(Set(tiles.map(\.id)).count == 24)
    }

    @Test(arguments: [404, 200])
    func failedOrUnreadableHistoryFallsBackToJellyfin(status: Int) async throws {
        let historyRequests = Mutex(0)
        let server = ServerTestSession { request in
            historyRequests.withLock { $0 += 1 }
            return try historyResponse(request, status: status, body: #"{"unexpected":true}"#)
        }
        defer { withExtendedLifetime(server) {} }
        let connection = historyConnection(baseURL: server.address)
        let history = try #require(
            AllstarrHistory(
                connection: connection, capabilities: historyCapabilities, session: server.session
            ))
        let transport = HistoryDiscoverTransport()
        let library = JellyfinLibrary(connection: connection, transport: transport)

        let result = await library.homeListeningHistory(history)

        #expect(result.recentlyPlayed?.map(\.id) == ["jellyfin-song"])
        #expect(result.jumpBackIn?.map(\.id) == ["album-album"])
        #expect(result.recentlyPlayed?.first?.playedAt == Date(timeIntervalSince1970: 1_794_225_600))
        let requests = historyRequests.withLock { $0 }
        #expect(requests == 1)
        #expect(await transport.requests.count == 3)
    }

    @Test func emptyHistoryKeepsRecentEmptyAndFallsBackForCollections() async throws {
        let historyRequests = Mutex(0)
        let server = ServerTestSession { request in
            historyRequests.withLock { $0 += 1 }
            return try historyResponse(request, body: #"{"plays":[]}"#)
        }
        defer { withExtendedLifetime(server) {} }
        let connection = historyConnection(baseURL: server.address)
        let history = try #require(
            AllstarrHistory(
                connection: connection, capabilities: historyCapabilities, session: server.session
            ))
        let transport = HistoryDiscoverTransport()

        let result = await JellyfinLibrary(connection: connection, transport: transport).homeListeningHistory(history)

        #expect(result.recentlyPlayed == [])
        #expect(result.jumpBackIn?.map(\.id) == ["album-album"])
        let requests = historyRequests.withLock { $0 }
        #expect(requests == 1)
        #expect(await transport.requests.count == 2)

        // Without Jump back in, the history is all that is asked for.
        let recentOnly = await JellyfinLibrary(connection: connection, transport: transport)
            .homeListeningHistory(history, includesJumpBackIn: false)
        #expect(recentOnly.recentlyPlayed == [])
        #expect(recentOnly.jumpBackIn == nil)
        #expect(await transport.requests.count == 2)
    }

    private static let historyJSON = #"""
        {"plays":[
          {"trackId":"trk_1","aliases":["library-song","ext-allstarr-song-1"],"libraryItemId":"library-song","title":"In the Library",
           "artists":[{"id":"art_1","name":"Stonefox","libraryId":"library-artist"},{"id":null,"name":"Guest"}],
           "album":{"id":"alb_1","name":"Dreamstate","libraryId":"library-album"},"durationMs":180500,
           "artwork":{"url":"/allstarr/v1/artwork/one"},"playedAt":"2026-11-09T12:00:00.2500000+00:00","isExternal":false,"provider":null},
          {"trackId":"trk_2","aliases":["ext-deezer-song-2"],"libraryItemId":null,"title":"On a Service",
           "artists":[{"id":"art_2","name":"Orbit","aliases":["ext-deezer-artist-7"]}],
           "album":{"id":"alb_2","name":"Far","aliases":["ext-deezer-album-9"]},"durationMs":null,"artwork":null,
           "playedAt":"2026-11-09T11:00:00Z","isExternal":true,"provider":"deezer"},
          {"trackId":null,"aliases":[],"libraryItemId":null,"title":"Imported and gone",
           "artists":[{"id":null,"name":"Someone"}],"album":{"id":null,"name":"Somewhere"},"durationMs":null,"artwork":null,
           "playedAt":"2026-11-09T10:00:00Z","isExternal":false,"provider":null},
          {"trackId":"trk_bad","title":"Bad date","artists":[],"playedAt":"invalid"},
          null
        ],"next":"next cursor"}
        """#
}

private let historyCapabilities = AllstarrCapabilities(
    serverVersion: "2", apiVersion: 2, features: ["history": true, "historyRows": true]
)

private func historyConnection(
    baseURL: URL = URL(string: "https://music.example/jellyfin")!, isAllstarr: Bool = true
) -> JellyfinConnection {
    JellyfinConnection(
        baseURL: baseURL, authorization: "test-authorization", deviceId: "device", userId: "listener",
        isAllstarr: isAllstarr
    )
}

private func historyPlay(id: String?, at time: TimeInterval, context: AllstarrPlayContext? = nil) -> AllstarrPlay {
    AllstarrPlay(
        itemId: id, title: "Song", artist: "Artist", artistId: "artist", duration: 180,
        playedAt: Date(timeIntervalSince1970: time), isExternal: id?.hasPrefix("ext-") == true, context: context
    )
}

private func historyResponse(_ request: URLRequest, status: Int = 200, body: String) throws -> (HTTPURLResponse, Data) {
    let url = try #require(request.url)
    let response = try #require(
        HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
        ))
    return (response, Data(body.utf8))
}

private actor HistoryDiscoverTransport: ClientTransport {
    private(set) var requests: [HTTPRequest] = []

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        #expect(operationID == "GetItems")
        requests.append(request)
        let path = try #require(request.path)
        let components = try #require(URLComponents(string: "https://music.example" + path))
        let isSummary = components.queryItems?.contains { $0.name == "ids" } == true
        let json =
            isSummary
            ? #"""
            {"Items":[
              {"Id":"album","Type":"MusicAlbum","Name":"Album from server","AlbumArtist":"Artist","ImageTags":{"Primary":"album-cover"}},
              {"Id":"playlist","Type":"Playlist","Name":"Playlist from server","ChildCount":12,"RunTimeTicks":3600000000,"ImageTags":{"Primary":"playlist-cover"}},
              {"Id":"published-mix","Type":"Playlist","Name":"Mix","ChildCount":8,"ImageTags":{"Primary":"mix-cover"}}
            ]}
            """#
            : #"""
            {"Items":[{"Id":"jellyfin-song","Type":"Audio","Name":"Jellyfin song","Artists":["Artist"],
              "AlbumId":"album","UserData":{"PlayCount":1,"LastPlayedDate":"2026-11-09T12:00:00Z"}}]}
            """#
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(json.utf8)))
    }
}
