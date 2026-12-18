import Foundation
import HTTPTypes
import OpenAPIRuntime
import ServerKit
import SongbirdModels
import Testing

struct LandingResilienceTests {
    @Test(arguments: ["mixes", "history", "summaries", "recent"])
    func homeKeepsSuccessfulSections(failure: String) async throws {
        let transport = LandingTransport { request in
            let query = try landingQuery(request)
            let section: String
            if query["includeitemtypes"] == "MusicAlbum,MusicArtist" {
                section = "summaries"
            } else if query["sortby"] == "PlayCount" {
                section = "mixes"
            } else {
                section = query["limit"] == "50" ? "history" : "recent"
            }
            if section == failure { return (.serviceUnavailable, "{}") }
            if section == "summaries" {
                return (.ok, #"{"Items":[{"Id":"album","Type":"MusicAlbum","Name":"Album"}]}"#)
            }
            let songs = (0..<8).map {
                #"{"Id":"song-\#($0)","Name":"Song","AlbumId":"album","UserData":{"PlayCount":10,"LastPlayedDate":"2026-11-02T12:00:00Z"}}"#
            }.joined(separator: ",")
            return (.ok, "{\"Items\":[\(songs)]}")
        }
        let now = try #require(ISO8601DateFormatter().date(from: "2026-11-03T12:00:00Z"))
        let result = await JellyfinLibrary(connection: landingConnection, transport: transport).homeSections(now: now)
        #expect(result.hasLoadedSection)
        if failure == "mixes" {
            #expect(result.madeForYou == nil)
        } else {
            #expect(result.madeForYou?.count == 1)
        }
        if failure == "history" || failure == "summaries" {
            #expect(result.jumpBackIn == nil)
        } else {
            #expect(result.jumpBackIn?.count == 1)
        }
        if failure == "recent" {
            #expect(result.recentlyPlayed == nil)
        } else {
            #expect(result.recentlyPlayed?.count == 8)
        }
    }

    @Test func libraryPlaylistFailurePreservesCountsAndNewestFavorites() async throws {
        let transport = LandingTransport { request in
            let query = try landingQuery(request)
            if query["includeitemtypes"] == "Playlist" {
                return (.unauthorized, #"{"subsonic-response":{"status":"failed"}}"#)
            }
            if query["limit"] == "0" { return (.ok, #"{"TotalRecordCount":42}"#) }
            switch query["includeitemtypes"] {
            case "Audio":
                return (
                    .ok, #"{"Items":[{"Id":"song","Type":"Audio","Name":"Song","DateCreated":"2026-10-01T12:00:00Z"}]}"#
                )
            case "MusicAlbum":
                return (
                    .ok,
                    #"{"Items":[{"Id":"album","Type":"MusicAlbum","Name":"Album","DateCreated":"2026-11-02T12:00:00Z"}]}"#
                )
            default:
                return (
                    .ok,
                    #"{"Items":[{"Id":"artist","Type":"MusicArtist","Name":"Artist","DateCreated":"2026-11-01T12:00:00Z"}]}"#
                )
            }
        }
        let result = await JellyfinLibrary(connection: landingConnection, transport: transport).libraryLanding()
        #expect(result.songs == 42)
        #expect(result.albums == 42)
        #expect(result.playlists == nil)
        #expect(result.saved?.map(\.id) == ["album-album", "artist-artist"])
        #expect(!result.hasSavedError)
        #expect(result.hasLoadedSection)
    }

    @Test func libraryPrimaryFailureKeepsOtherFavoritesAndOffersRetry() async {
        let transport = LandingTransport { request in
            let query = try landingQuery(request)
            if query["includeitemtypes"] == "Audio" { return (.serviceUnavailable, "{}") }
            if query["limit"] == "0" { return (.ok, #"{"TotalRecordCount":12}"#) }
            if query["includeitemtypes"] == "MusicAlbum" {
                return (.ok, #"{"Items":[{"Id":"album","Type":"MusicAlbum","Name":"Album"}]}"#)
            }
            return (.ok, #"{"Items":[]}"#)
        }
        let result = await JellyfinLibrary(connection: landingConnection, transport: transport).libraryLanding()
        #expect(result.songs == nil)
        #expect(result.albums == 12)
        #expect(result.saved?.map(\.id) == ["album-album"])
        #expect(result.hasSavedError)
        #expect(result.hasLoadedSection)
    }

    @Test(arguments: [false, true])
    func emptySuccessAndTotalFailureRemainDistinct(fails: Bool) async {
        let transport = LandingTransport { _ in
            fails ? (.serviceUnavailable, "{}") : (.ok, #"{"Items":[],"TotalRecordCount":0}"#)
        }
        let library = JellyfinLibrary(connection: landingConnection, transport: transport)
        let home = await library.homeSections()
        let landing = await library.libraryLanding()
        #expect(home.hasLoadedSection == !fails)
        #expect(landing.hasLoadedSection == !fails)
        #expect((landing.saved == nil) == fails)
    }

    @Test(arguments: ["{}", #"{"code":"not_found","error":"Synthetic listeners cannot read mixes"}"#, ""])
    func allstarrNotFoundMeansEmptyMixesAndReleases(body: String) async throws {
        let server = AllstarrTestServer { _ in .init(status: 404, body: body) }
        defer { withExtendedLifetime(server) {} }
        let service = landingService(server)
        #expect(try await service.mixes().isEmpty)
        let releases = try await service.releases()
        #expect(releases.releases.isEmpty)
        #expect(releases.followedArtists.isEmpty)
    }

    @Test(arguments: [401, 500, 503])
    func allstarrOtherFailuresStillThrow(status: Int) async {
        let server = AllstarrTestServer { _ in .init(status: status, body: "{}") }
        defer { withExtendedLifetime(server) {} }
        let service = landingService(server)
        await #expect(throws: (any Error).self) { _ = try await service.mixes() }
        await #expect(throws: (any Error).self) { _ = try await service.releases() }
    }
}

/// Mixes and releases, read from `server`.
private func landingService(_ server: AllstarrTestServer) -> AllstarrService {
    AllstarrService(
        connection: JellyfinConnection(
            baseURL: server.address, authorization: "test-authorization", deviceId: "device", userId: "listener",
            isAllstarr: true
        ),
        capabilities: AllstarrCapabilities(
            serverVersion: "2", apiVersion: 2, features: ["mixes": true, "mixRows": true, "releases": true]
        ),
        session: server.session
    )
}

private let landingConnection = JellyfinConnection(
    baseURL: URL(string: "https://music.example")!, authorization: "test-authorization",
    deviceId: "device", userId: "listener", isAllstarr: true
)

private func landingQuery(_ request: HTTPRequest) throws -> [String: String] {
    let path = try #require(request.path)
    let components = try #require(URLComponents(string: "https://music.example" + path))
    return Dictionary((components.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") }) { "\($0),\($1)" }
}

private actor LandingTransport: ClientTransport {
    private let reply: @Sendable (HTTPRequest) throws -> (HTTPResponse.Status, String)

    init(reply: @escaping @Sendable (HTTPRequest) throws -> (HTTPResponse.Status, String)) {
        self.reply = reply
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let (status, json) = try reply(request)
        var response = HTTPResponse(status: status)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(json.utf8)))
    }
}
