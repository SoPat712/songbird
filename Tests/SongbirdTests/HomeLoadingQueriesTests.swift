import Foundation
import HTTPTypes
import OpenAPIRuntime
import ServerKit
import Testing

struct HomeLoadingQueriesTests {
    @Test(arguments: [false, true])
    func combinedHomeQueriesAreBoundedAndOmitMediaSources(loadsSections: Bool) async throws {
        let songs = (0..<8).map {
            #"{"Id":"song-\#($0)","Type":"Audio","Name":"Song","AlbumId":"album","UserData":{"PlayCount":10,"LastPlayedDate":"2026-11-02T12:00:00Z"}}"#
        }.joined(separator: ",")
        let songPage = "{\"Items\":[\(songs)]}"
        let transport = HomeLoadingTransport { request in
            if try homeLoadingQuery(request)["ids"] != nil {
                return #"{"Items":[{"Id":"album","Type":"MusicAlbum","Name":"Album"}]}"#
            }
            return songPage
        }
        let library = homeLoadingLibrary(transport)
        let now = try #require(ISO8601DateFormatter().date(from: "2026-11-03T12:00:00Z"))
        if loadsSections {
            let sections = await library.homeSections(now: now)
            #expect(sections.madeForYou?.count == 1)
            #expect(sections.jumpBackIn?.count == 1)
            #expect(sections.recentlyPlayed?.count == 8)
        } else {
            let feed = try await library.home(now: now)
            #expect(feed.madeForYou.count == 1)
            #expect(feed.jumpBackIn.count == 1)
            #expect(feed.recentlyPlayed.count == 8)
        }

        let requests = await transport.requests
        #expect(requests.count == 4)
        let queries = try requests.map(homeLoadingQuery)
        let audioQueries = queries.filter { $0["includeitemtypes"] == "Audio" }
        #expect(audioQueries.count == 3)
        #expect(Set(audioQueries.compactMap { $0["limit"] }) == ["10", "50", "200"])
        for limit in ["10", "50", "200"] {
            let query = try #require(audioQueries.first { $0["limit"] == limit })
            #expect(query["sortby"] == (limit == "200" ? "PlayCount" : "DatePlayed"))
            #expect(query["sortorder"] == "Descending")
            #expect(query["filters"] == "IsPlayed")
            #expect(query["enableuserdata"] == "true")
            #expect(query["enabletotalrecordcount"] == "false")
        }
        for query in queries {
            #expect(query["userid"] == "listener")
            #expect(query["recursive"] == "true")
            #expect(!homeLoadingHasMediaSources(query))
        }
    }

    @Test(arguments: ["mixes", "jump", "recent"])
    func homeSectionsCanBeAwaitedSeparately(section: String) async throws {
        let transport = HomeLoadingTransport { _ in #"{"Items":[]}"# }
        let library = homeLoadingLibrary(transport)
        switch section {
        case "mixes":
            #expect(try await library.homeMixes().isEmpty)
        case "jump":
            #expect(try await library.homeJumpBackIn().isEmpty)
        default:
            #expect(try await library.homeRecentPlays().isEmpty)
        }

        let requests = await transport.requests
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        let query = try homeLoadingQuery(request)
        #expect(query["limit"] == ["mixes": "200", "jump": "50", "recent": "10"][section])
        #expect(!homeLoadingHasMediaSources(query))
    }

    @Test func libraryLandingFavoritesOmitMediaSources() async throws {
        let transport = HomeLoadingTransport { _ in #"{"Items":[],"TotalRecordCount":0}"# }
        let sections = await homeLoadingLibrary(transport).libraryLanding()
        #expect(sections.hasLoadedSection)
        let requests = await transport.requests
        let queries = try requests.map(homeLoadingQuery)
        let favorites = queries.filter { $0["isfavorite"] == "true" }
        #expect(favorites.count == 4)
        #expect(favorites.allSatisfy { $0["limit"] == "2" })
        #expect(queries.allSatisfy { !homeLoadingHasMediaSources($0) })
    }

    @Test func widgetRefreshOnlyLoadsTheShelvesItWrites() async throws {
        let transport = HomeLoadingTransport { request in
            if try homeLoadingQuery(request)["ids"] != nil {
                return #"{"Items":[{"Id":"album","Type":"MusicAlbum","Name":"Album"}]}"#
            }
            return
                #"{"Items":[{"Id":"song","Type":"Audio","Name":"Song","AlbumId":"album","UserData":{"LastPlayedDate":"2026-11-02T12:00:00Z"}}]}"#
        }
        let sections = try await homeLoadingLibrary(transport).widgetRecentSections()
        #expect(sections.jumpBackIn.map(\.id) == ["album-album"])
        #expect(sections.recentlyPlayed.map(\.id) == ["song"])
        let queries = try await transport.requests.map(homeLoadingQuery)
        let audio = queries.filter { $0["includeitemtypes"] == "Audio" }
        #expect(audio.count == 2)
        #expect(Set(audio.compactMap { $0["limit"] }) == ["10", "50"])
        #expect(audio.allSatisfy { $0["sortby"] == "DatePlayed" })
        #expect(queries.allSatisfy { $0["sortby"] != "PlayCount" && !homeLoadingHasMediaSources($0) })
    }
}

private func homeLoadingLibrary(_ transport: HomeLoadingTransport) -> JellyfinLibrary {
    JellyfinLibrary(
        connection: JellyfinConnection(
            baseURL: URL(string: "https://music.example/jellyfin")!,
            authorization: "test-authorization", deviceId: "device", userId: "listener", isAllstarr: false
        ), transport: transport)
}

private func homeLoadingQuery(_ request: HTTPRequest) throws -> [String: String] {
    let path = try #require(request.path)
    let components = try #require(URLComponents(string: "https://music.example" + path))
    return Dictionary((components.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") }) {
        "\($0),\($1)"
    }
}

private func homeLoadingHasMediaSources(_ query: [String: String]) -> Bool {
    (query["fields"] ?? "").split(separator: ",").contains { $0.lowercased() == "mediasources" }
}

private actor HomeLoadingTransport: ClientTransport {
    private(set) var requests: [HTTPRequest] = []
    private let reply: @Sendable (HTTPRequest) throws -> String

    init(reply: @escaping @Sendable (HTTPRequest) throws -> String) {
        self.reply = reply
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        #expect(operationID == "GetItems")
        requests.append(request)
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(try reply(request).utf8)))
    }
}
