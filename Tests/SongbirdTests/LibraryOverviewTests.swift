import Foundation
import HTTPTypes
import OpenAPIRuntime
import ServerKit
import SongbirdModels
import Testing

struct LibraryOverviewTests {
    @Test func loadedFlagsIncludeEmptyCountsAndAlbums() {
        #expect(!LibraryCategoryCounts().hasLoadedCount)
        #expect(LibraryCategoryCounts(savedSongs: 0).hasLoadedCount)
        #expect(!LibraryOverviewSections().hasLoadedSection)
        #expect(LibraryOverviewSections(counts: .init(artists: 0)).hasLoadedSection)
        #expect(LibraryOverviewSections(recentlyAdded: []).hasLoadedSection)
    }

    @Test func categoryQueriesMatchCollectionsAndStayBounded() async throws {
        let transport = LibraryOverviewTransport { request in
            request.operationID == "GetLatestMedia" ? (.ok, "[]") : (.ok, #"{"Items":[],"TotalRecordCount":0}"#)
        }
        let result = await libraryOverviewLibrary(transport).libraryOverview()
        #expect(result.counts.hasLoadedCount)
        #expect(result.recentlyAdded?.isEmpty == true)

        let requests = await transport.requests
        #expect(requests.count == 6)
        let countRequests = try requests.filter { try libraryOverviewQuery($0.request)["limit"] == "0" }
        #expect(countRequests.count == 5)
        #expect(countRequests.filter { $0.operationID == "GetAlbumArtists" }.count == 1)
        #expect(
            try Set(countRequests.map(libraryOverviewSection)) == [
                "songs", "albums", "playlists", "artists", "savedSongs",
            ])
        for request in requests where request.operationID != "GetLatestMedia" {
            let query = try libraryOverviewQuery(request.request)
            #expect(query["userid"] == "listener")
            #expect(query["enabletotalrecordcount"] == "true")
            #expect(!(query["fields"] ?? "").split(separator: ",").contains { $0.lowercased() == "mediasources" })
            if request.operationID == "GetItems" {
                #expect(query["recursive"] == "true")
            } else {
                #expect(request.operationID == "GetAlbumArtists")
            }
        }
        for request in countRequests {
            let query = try libraryOverviewQuery(request.request)
            #expect(query["fields"] == nil)
            #expect(query["enableuserdata"] == nil)
            #expect(query["startindex"] == nil)
            switch try libraryOverviewSection(request) {
            case "songs":
                #expect(query["includeitemtypes"] == "Audio")
                #expect(query["isfavorite"] == nil)
            case "savedSongs":
                #expect(query["includeitemtypes"] == "Audio")
                #expect(query["isfavorite"] == "true")
            case "albums":
                #expect(query["includeitemtypes"] == "MusicAlbum")
            case "playlists":
                #expect(query["includeitemtypes"] == "Playlist")
            default:
                #expect(request.operationID == "GetAlbumArtists")
                #expect(query["includeitemtypes"] == nil)
            }
        }
    }

    @Test(arguments: ["songs", "albums", "playlists", "artists", "savedSongs"])
    func countFailurePreservesOtherCountsAndRecentAlbums(failure: String) async {
        let transport = LibraryOverviewTransport { request in
            let section = try libraryOverviewSection(request)
            if section == failure { return (.serviceUnavailable, "{}") }
            if section == "recent" {
                return (.ok, #"[{"Id":"new-album","Name":"Newest"}]"#)
            }
            return (.ok, #"{"TotalRecordCount":42}"#)
        }
        let result = await libraryOverviewLibrary(transport).libraryOverview()
        #expect(result.counts.songs == (failure == "songs" ? nil : 42))
        #expect(result.counts.albums == (failure == "albums" ? nil : 42))
        #expect(result.counts.playlists == (failure == "playlists" ? nil : 42))
        #expect(result.counts.artists == (failure == "artists" ? nil : 42))
        #expect(result.counts.savedSongs == (failure == "savedSongs" ? nil : 42))
        #expect(result.recentlyAdded?.map(\.id) == ["new-album"])
        #expect(result.counts.hasLoadedCount)
        #expect(result.hasLoadedSection)
    }

    @Test(arguments: ["missing", "negative", "zero"])
    func unavailableTotalsRemainDistinctFromZero(total: String) async {
        let transport = LibraryOverviewTransport { request in
            if try libraryOverviewSection(request) == "recent" { return (.serviceUnavailable, "{}") }
            switch total {
            case "missing": return (.ok, #"{"Items":[]}"#)
            case "negative": return (.ok, #"{"Items":[],"TotalRecordCount":-1}"#)
            default: return (.ok, #"{"Items":[],"TotalRecordCount":0}"#)
            }
        }
        let result = await libraryOverviewLibrary(transport).libraryOverview()
        let expected: Int? = total == "zero" ? 0 : nil
        #expect(result.counts.songs == expected)
        #expect(result.counts.albums == expected)
        #expect(result.counts.playlists == expected)
        #expect(result.counts.artists == expected)
        #expect(result.counts.savedSongs == expected)
        #expect(result.counts.hasLoadedCount == (total == "zero"))
        #expect(result.hasLoadedSection == (total == "zero"))
        #expect(result.recentlyAdded == nil)
    }

    @Test func recentFailurePreservesAllCounts() async {
        let transport = LibraryOverviewTransport { request in
            if try libraryOverviewSection(request) == "recent" { return (.serviceUnavailable, "{}") }
            return (.ok, #"{"TotalRecordCount":17}"#)
        }
        let result = await libraryOverviewLibrary(transport).libraryOverview()
        #expect(result.counts.songs == 17)
        #expect(result.counts.albums == 17)
        #expect(result.counts.playlists == 17)
        #expect(result.counts.artists == 17)
        #expect(result.counts.savedSongs == 17)
        #expect(result.recentlyAdded == nil)
        #expect(result.hasLoadedSection)
    }

    @Test func recentAlbumsKeepServerOrderMapMetadataAndCapOverreturns() async throws {
        let transport = LibraryOverviewTransport { request in
            guard try libraryOverviewSection(request) == "recent" else {
                return (.ok, #"{"TotalRecordCount":0}"#)
            }
            return (
                .ok,
                #"""
                [
                    {"Id":"first","Name":"First Album","AlbumArtist":"Album Artist","AlbumArtists":[{"Name":"Ignored Artist"}],"Artists":["Ignored Song Artist"],"ProductionYear":2026,"DateCreated":"2026-11-04T12:30:00Z","ImageTags":{"Primary":"cover-1"}},
                    {"Id":"second","Name":"Second Album","AlbumArtists":[{"Name":"Album Artist Item"}],"Artists":["Ignored Song Artist"]},
                    {"Id":"third","Name":"Third Album","Artists":["Song Artist"]},
                    {"Id":"fourth"},
                    {"Id":"fifth","Name":"Fifth Album","ImageTags":{"Primary":""}},
                    {"Id":"sixth","Name":"Sixth Album","ImageTags":{"Backdrop":"backdrop"}},
                    {"Id":"seventh","Name":"Overreturned Album"}
                ]
                """#
            )
        }
        let result = await libraryOverviewLibrary(transport).libraryOverview()
        let albums = try #require(result.recentlyAdded)
        #expect(albums.map(\.id) == ["first", "second", "third", "fourth", "fifth", "sixth"])
        #expect(
            albums.map(\.title) == ["First Album", "Second Album", "Third Album", "", "Fifth Album", "Sixth Album"])
        #expect(albums.map(\.artist) == ["Album Artist", "Album Artist Item", "Song Artist", "", "", ""])
        #expect(albums[0].year == 2026)
        #expect(albums[0].dateAdded == ISO8601DateFormatter().date(from: "2026-11-04T12:30:00Z"))
        #expect(
            albums[0].artworkURL?.absoluteString
                == "https://music.example/jellyfin/Items/first/Images/Primary?fillWidth=600&quality=90&tag=cover-1")
        #expect(albums.dropFirst().allSatisfy { $0.year == nil && $0.dateAdded == nil && $0.artworkURL == nil })

        let requests = await transport.requests
        let recent = try #require(requests.first { try libraryOverviewSection($0) == "recent" })
        let query = try libraryOverviewQuery(recent.request)
        // Jellyfin's own latest items, which allstarr leaves alone.
        #expect(recent.operationID == "GetLatestMedia")
        #expect(query["userid"] == "listener")
        #expect(query["includeitemtypes"] == "MusicAlbum")
        #expect(query["parentid"] == nil)
        #expect(query["limit"] == "6")
        #expect(query["enableimagetypes"] == "Primary")
        #expect(!(query["fields"] ?? "").lowercased().contains("mediasources"))
    }

    @Test func totalFailureHasNoLoadedSections() async {
        let transport = LibraryOverviewTransport { _ in (.serviceUnavailable, "{}") }
        let result = await libraryOverviewLibrary(transport).libraryOverview()
        #expect(!result.counts.hasLoadedCount)
        #expect(result.recentlyAdded == nil)
        #expect(!result.hasLoadedSection)
    }
}

private func libraryOverviewLibrary(_ transport: LibraryOverviewTransport) -> JellyfinLibrary {
    JellyfinLibrary(
        connection: JellyfinConnection(
            baseURL: URL(string: "https://music.example/jellyfin")!, authorization: "test-authorization",
            deviceId: "device", userId: "listener", isAllstarr: false
        ), transport: transport)
}

private func libraryOverviewQuery(_ request: HTTPRequest) throws -> [String: String] {
    let path = try #require(request.path)
    let components = try #require(URLComponents(string: "https://music.example" + path))
    return Dictionary((components.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") }) {
        "\($0),\($1)"
    }
}

private func libraryOverviewSection(_ request: LibraryOverviewRequest) throws -> String {
    if request.operationID == "GetAlbumArtists" { return "artists" }
    if request.operationID == "GetLatestMedia" { return "recent" }
    let query = try libraryOverviewQuery(request.request)
    if query["limit"] == "6" { return "recent" }
    if query["isfavorite"] == "true" { return "savedSongs" }
    switch query["includeitemtypes"] {
    case "Audio": return "songs"
    case "MusicAlbum": return "albums"
    case "Playlist": return "playlists"
    default: throw LibraryOverviewTestError.unexpectedRequest
    }
}

private struct LibraryOverviewRequest: Sendable {
    let request: HTTPRequest
    let operationID: String
}

private actor LibraryOverviewTransport: ClientTransport {
    private(set) var requests: [LibraryOverviewRequest] = []
    private let reply: @Sendable (LibraryOverviewRequest) throws -> (HTTPResponse.Status, String)

    init(reply: @escaping @Sendable (LibraryOverviewRequest) throws -> (HTTPResponse.Status, String)) {
        self.reply = reply
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let captured = LibraryOverviewRequest(request: request, operationID: operationID)
        requests.append(captured)
        let (status, json) = try reply(captured)
        var response = HTTPResponse(status: status)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(json.utf8)))
    }
}

private enum LibraryOverviewTestError: Error {
    case unexpectedRequest
}
