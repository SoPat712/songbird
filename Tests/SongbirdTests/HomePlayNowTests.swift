import Foundation
import HTTPTypes
import OpenAPIRuntime
import ServerKit
import SongbirdModels
import SubsonicAPI
import Testing

/// What Home's Play now cards ask a Jellyfin server.
struct JellyfinHomePlayNowTests {
    @Test func countsAreAskedForWithoutTheSongsAndTheSongsPlayedLongestAgoComeFirst() async throws {
        let transport = PlayNowTransport { query in
            if query["limit"] == "0" { return #"{"Items":[],"TotalRecordCount":151}"# }
            if query["isfavorite"] == "true" {
                return #"{"Items":[{"Id":"star","Type":"Audio","Name":"Song"}],"TotalRecordCount":28}"#
            }
            // The first was only marked as played, and the last one played ten days ago.
            return """
                {"Items":[
                {"Id":"marked","Type":"Audio","Name":"Song","UserData":{"PlayCount":1}},
                {"Id":"oldest","Type":"Audio","Name":"Song","UserData":{"PlayCount":2,"LastPlayedDate":"2026-03-01T12:00:00Z"}},
                {"Id":"older","Type":"Audio","Name":"Song","UserData":{"PlayCount":2,"LastPlayedDate":"2026-09-20T12:00:00Z"}},
                {"Id":"lately","Type":"Audio","Name":"Song","UserData":{"PlayCount":9,"LastPlayedDate":"2026-10-24T12:00:00Z"}}
                ]}
                """
        }

        let found = try await library(transport).homePlayNow(known: nil, now: now)

        #expect(found.songTotal == 151)
        #expect(found.favorites?.count == 28)
        #expect(found.notHeardLately?.songs.map(\.id) == ["oldest", "older"])
        let queries = await transport.queries
        #expect(queries.count == 3)
        let played = try #require(queries.first { $0["filters"] == "IsPlayed" })
        #expect(played["sortby"] == "DatePlayed")
        #expect(played["sortorder"] == "Ascending")
        #expect(played["limit"] == "50")
    }

    @Test func aLibraryPlayedOnlyLatelyHasNoCardForSongsNotHeard() async throws {
        let transport = PlayNowTransport { query in
            if query["limit"] == "0" { return #"{"Items":[],"TotalRecordCount":3}"# }
            if query["isfavorite"] == "true" { return #"{"Items":[],"TotalRecordCount":0}"# }
            return
                #"{"Items":[{"Id":"song","Type":"Audio","Name":"Song","UserData":{"LastPlayedDate":"2026-11-01T12:00:00Z"}}]}"#
        }
        let found = try await library(transport).homePlayNow(known: nil, now: now)
        #expect(found == HomePlayNow(songTotal: 3))
    }

    /// An answer is kept for an hour, so a missing part would leave the card out that long.
    @Test func aQuestionThatFailsIsNotTakenForNoFavorites() async throws {
        let transport = PlayNowTransport { query in
            query["isfavorite"] == "true" ? "not json" : #"{"Items":[],"TotalRecordCount":3}"#
        }
        await #expect(throws: (any Error).self) {
            try await library(transport).homePlayNow(known: nil, now: now)
        }
    }

    /// Jellyfin counts plays by song.
    @Test func mostPlayedAlbumsAddUpTheirSongsPlays() async throws {
        let transport = PlayNowTransport { query in
            if query["includeitemtypes"] == "MusicAlbum" {
                return #"{"Items":[{"Id":"new","Type":"MusicAlbum","Name":"New"}],"TotalRecordCount":1}"#
            }
            func song(_ id: String, _ album: String, _ plays: Int) -> String {
                #"{"Id":"\#(id)","Type":"Audio","Name":"Song","Album":"\#(album)","AlbumId":"\#(album)","UserData":{"PlayCount":\#(plays)}}"#
            }
            return "{\"Items\":[\(song("a", "single", 9)),\(song("b", "whole", 6)),\(song("c", "whole", 5))]}"
        }
        let library = library(transport)

        #expect(try await library.homeMostPlayedAlbums().map(\.id) == ["whole", "single"])
        #expect(try await library.homeNewestAlbums().map(\.id) == ["new"])
    }

    @Test func theSongsOfSeveralAlbumsComeFromOneRequestInTheAlbumsOrder() async throws {
        let transport = PlayNowTransport { _ in
            #"{"Items":[{"Id":"a1","Type":"Audio","Name":"Song","AlbumId":"a"},{"Id":"b1","Type":"Audio","Name":"Song","AlbumId":"b"},{"Id":"a2","Type":"Audio","Name":"Song","AlbumId":"a"}]}"#
        }
        let songs = try await library(transport).albumSongs(ids: ["b", "a"])
        #expect(songs.map(\.id) == ["b1", "a1", "a2"])
        let queries = await transport.queries
        #expect(queries.map { $0["albumids"] } == ["b,a"])
    }

    private var now: Date { get throws { try playNowDate("2026-11-03T12:00:00Z") } }

    private func library(_ transport: PlayNowTransport) -> JellyfinLibrary {
        JellyfinLibrary(
            connection: JellyfinConnection(
                baseURL: URL(string: "https://music.example/jellyfin")!, authorization: "test-authorization",
                deviceId: "device", userId: "listener", isAllstarr: false),
            transport: transport)
    }
}

/// The same from a Subsonic server, which lists albums only.
struct SubsonicHomePlayNowTests {
    @Test func theAlbumListGivesTheCountAndTheAlbumsPlayedLongestAgo() async throws {
        let transport = PlayNowSubsonicTransport()
        let found = try await library(transport).homePlayNow(known: nil, now: now)

        #expect(found.songTotal == 30)
        #expect(found.favorites?.count == 1)
        #expect(found.notHeardLately?.albumIDs == ["oldest", "older"])
        #expect(found.notHeardLately?.songs.isEmpty == true)
    }

    @Test func theAlbumListIsReadAgainOnlyAfterTheServerScanned() async throws {
        let transport = PlayNowSubsonicTransport()
        let first = try await library(transport).homePlayNow(known: nil, now: now)
        // A short page is followed by one more request, since some servers give fewer albums than asked for.
        let oneRead = await transport.count(of: "getAlbumList2")

        // Another launch, with what the first one saved.
        let second = try await library(transport).homePlayNow(known: first, now: now.addingTimeInterval(3_600))
        #expect(second == first)
        #expect(await transport.count(of: "getAlbumList2") == oneRead)

        await transport.scan()
        let third = try await library(transport).homePlayNow(known: first, now: now.addingTimeInterval(7_200))
        #expect(third.songTotal == 30)
        #expect(await transport.count(of: "getAlbumList2") == 2 * oneRead)
    }

    /// An album played long ago can have a song that was played yesterday from a playlist.
    @Test func onlyTheAlbumsSongsNotHeardLatelyPlay() async throws {
        let transport = PlayNowSubsonicTransport()
        let songs = try await library(transport).songsNotHeardLately(.init(albumIDs: ["oldest"]), now: now)
        #expect(songs.map(\.id) == ["oldest-2", "oldest-1"])
    }

    private var now: Date { get throws { try playNowDate("2026-11-03T12:00:00Z") } }

    /// Every library is a new one, as after a launch.
    private func library(_ transport: PlayNowSubsonicTransport) throws -> SubsonicLibrary {
        SubsonicLibrary(
            connection: SubsonicConnection(
                baseURL: try #require(URL(string: "https://music.example/\(UUID().uuidString)")), username: "listener",
                credentials: .password("fixture-password"), transport: transport))
    }
}

private func playNowDate(_ text: String) throws -> Date { try #require(ISO8601DateFormatter().date(from: text)) }

private actor PlayNowTransport: ClientTransport {
    private(set) var queries: [[String: String]] = []
    private let reply: @Sendable ([String: String]) -> String

    init(reply: @escaping @Sendable ([String: String]) -> String) { self.reply = reply }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let components = try #require(URLComponents(string: "https://music.example" + (request.path ?? "")))
        let query = Dictionary(
            (components.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") }
        ) { "\($0),\($1)" }
        queries.append(query)
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(reply(query).utf8)))
    }
}

private actor PlayNowSubsonicTransport: HTTPTransport {
    private var endpoints: [String] = []
    private var lastScan = "2026-11-01T12:00:00Z"

    func scan() { lastScan = "2026-11-03T12:30:00Z" }
    func count(of endpoint: String) -> Int { endpoints.filter { $0 == endpoint }.count }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try #require(request.url)
        let endpoint = url.lastPathComponent.replacingOccurrences(of: ".view", with: "")
        endpoints.append(endpoint)
        let body: String
        switch endpoint {
        case "ping": body = #""type":"navidrome","serverVersion":"0.61.0","openSubsonic":true"#
        case "getOpenSubsonicExtensions": body = #""openSubsonicExtensions":[]"#
        case "getScanStatus":
            body = #""scanStatus":{"scanning":false,"count":30,"lastScan":"\#(lastScan)"}"#
        case "getStarred2":
            body = #""starred2":{"song":[{"id":"star","title":"Song","starred":"2026-10-01T12:00:00Z"}]}"#
        case "getAlbumList2":
            body = """
                "albumList2":{"album":[
                {"id":"lately","name":"A","songCount":10,"duration":1,"played":"2026-11-02T12:00:00Z"},
                {"id":"older","name":"B","songCount":8,"duration":1,"played":"2026-09-20T12:00:00Z"},
                {"id":"never","name":"C","songCount":7,"duration":1},
                {"id":"oldest","name":"D","songCount":5,"duration":1,"played":"2026-03-01T12:00:00Z"}
                ]}
                """
        case "getAlbum":
            body = """
                "album":{"id":"oldest","name":"D","songCount":4,"duration":1,"song":[
                {"id":"oldest-1","title":"One","albumId":"oldest","played":"2026-03-01T12:00:00Z"},
                {"id":"oldest-2","title":"Two","albumId":"oldest","played":"2026-02-01T12:00:00Z"},
                {"id":"oldest-3","title":"Three","albumId":"oldest","played":"2026-11-02T12:00:00Z"},
                {"id":"oldest-4","title":"Four","albumId":"oldest"}
                ]}
                """
        default: throw URLError(.unsupportedURL)
        }
        let json = #"{"subsonic-response":{"status":"ok","version":"1.16.1",\#(body)}}"#
        let response = try #require(
            HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]))
        return (Data(json.utf8), response)
    }
}
