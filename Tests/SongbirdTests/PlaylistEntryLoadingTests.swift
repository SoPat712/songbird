import Foundation
import HTTPTypes
import JellyfinAPI
import OpenAPIRuntime
import ServerKit
import SongbirdModels
import Testing

struct PlaylistEntryLoadingTests {
    @Test func pageRequestsLibraryDatesAndPreservesRepeatedSongs() async throws {
        let transport = PlaylistPageTransport { _, _ in
            #"{"Items":[{"Id":"repeat","PlaylistItemId":"first","Name":"Song","Genres":["Jazz"],"DateCreated":"2026-10-01T12:00:00Z"},{"Id":"repeat","PlaylistItemId":"second","Name":"Song","DateCreated":"2026-10-01T12:00:00Z"}],"TotalRecordCount":7}"#
        }
        let page = try await makeLibrary(transport).playlistEntryPage(id: "playlist", startIndex: 3, limit: 2)
        #expect(page.entries.map(\.id) == ["first", "second"])
        #expect(page.entries.map(\.song.id) == ["repeat", "repeat"])
        #expect(page.entries.map(\.song.genres) == [["Jazz"], []])
        #expect(page.dateAddedByEntryID.count == 2)
        #expect(page.dateAddedByEntryID["first"] == page.dateAddedByEntryID["second"])
        #expect(page.nextStartIndex == 5)
        #expect(page.total == 7)
        let requests = await transport.requests
        let request = try #require(requests.first)
        #expect(request.operationID == "GetPlaylistItems")
        let path = try #require(request.request.path)
        #expect(path.hasPrefix("/Playlists/playlist/Items?"))
        let parameters = try playlistPageQuery(request.request)
        #expect(parameters["startIndex"] == ["3"])
        #expect(parameters["limit"] == ["2"])
        #expect(parameters["fields"] == ["MediaSources", "DateCreated", "Genres"])
        #expect(parameters["enableUserData"] == ["true"])
    }

    /// A synced playlist's rows say when each song joined it (allstarr's `AllstarrPlaylistAddedAt`); a row
    /// without it, such as a song added by hand, keeps the file's library date.
    @Test func aSongsJoiningDateIsUsedWhereTheServerGivesOne() async throws {
        let transport = PlaylistPageTransport { _, _ in
            #"{"Items":[{"Id":"a","PlaylistItemId":"joined","Name":"Song","DateCreated":"2026-10-01T12:00:00Z","AllstarrPlaylistAddedAt":"2026-02-16T05:00:00.0000000Z"},{"Id":"b","PlaylistItemId":"by-hand","Name":"Other","DateCreated":"2026-09-01T12:00:00Z"}],"TotalRecordCount":2}"#
        }
        let page = try await makeLibrary(transport).playlistEntryPage(id: "playlist", startIndex: 0, limit: 2)
        #expect(page.dateAddedByEntryID["joined"] == ISO8601DateFormatter().date(from: "2026-02-16T05:00:00Z"))
        #expect(page.dateAddedByEntryID["by-hand"] == ISO8601DateFormatter().date(from: "2026-09-01T12:00:00Z"))
    }

    @Test func presentationGetsUpdatedDateFromTheSameMetadataRequest() async throws {
        let transport = PlaylistPageTransport { _, operation in
            if operation == "GetItem" {
                return
                    #"{"Id":"playlist","Name":"Favorites","Type":"Playlist","ChildCount":2,"CanDelete":true,"DateCreated":"2026-01-01T12:00:00Z","DateLastMediaAdded":"2026-10-01T12:00:00Z"}"#
            }
            return
                #"{"Items":[{"Id":"song","PlaylistItemId":"entry","Name":"Song","DateCreated":"2026-09-01T12:00:00Z"}],"TotalRecordCount":2}"#
        }
        let presentation = try await makeLibrary(transport).playlistPresentation(id: "playlist")
        #expect(presentation.detail.summary.name == "Favorites")
        #expect(presentation.detail.canEdit)
        #expect(presentation.detail.summary.songCount == 2)
        #expect(presentation.detail.entries.map(\.id) == ["entry"])
        #expect(presentation.updatedDate == ISO8601DateFormatter().date(from: "2026-10-01T12:00:00Z"))
        #expect(
            presentation.page.dateAddedByEntryID["entry"] == ISO8601DateFormatter().date(from: "2026-09-01T12:00:00Z"))
        let requests = await transport.requests
        #expect(requests.count == 3)
        #expect(requests.filter { $0.operationID == "GetPlaylistUser" }.count == 1)
        #expect(requests.filter { $0.operationID == "GetItem" }.count == 1)
        #expect(requests.filter { $0.operationID == "GetPlaylistItems" }.count == 1)
    }

    /// Jellyfin sends year 1 as a playlist's last addition once it was renamed.
    @Test func anEmptyDateIsNotShownAsTheYearOne() async throws {
        let transport = PlaylistPageTransport { _, operation in
            if operation == "GetItem" {
                return
                    #"{"Id":"playlist","Name":"Favorites","Type":"Playlist","ChildCount":1,"DateCreated":"2026-01-01T12:00:00Z","DateLastMediaAdded":"0001-01-01T00:00:00.0000000Z"}"#
            }
            return
                #"{"Items":[{"Id":"song","PlaylistItemId":"entry","Name":"Song","DateCreated":"0001-01-01T00:00:00Z"}],"TotalRecordCount":1}"#
        }
        let library = makeLibrary(transport)
        let created = ISO8601DateFormatter().date(from: "2026-01-01T12:00:00Z")
        let presentation = try await library.playlistPresentation(id: "playlist")
        #expect(presentation.updatedDate == created)
        #expect(presentation.page.dateAddedByEntryID["entry"] == nil)
        #expect(try await library.playlistUpdatedDate(id: "playlist") == created)
    }

    /// A list the server makes itself can come with zero seconds for both of its dates.
    @Test func aDateOfZeroSecondsIsNotShown() async throws {
        let transport = PlaylistPageTransport { _, operation in
            if operation == "GetItem" {
                return
                    #"{"Id":"playlist","Name":"Blend","Type":"Playlist","ChildCount":1,"DateCreated":"1970-01-01T00:00:00.0000000Z","DateLastMediaAdded":"1970-01-01T00:00:00Z"}"#
            }
            return #"{"Items":[{"Id":"song","PlaylistItemId":"entry","Name":"Song"}],"TotalRecordCount":1}"#
        }
        let presentation = try await makeLibrary(transport).playlistPresentation(id: "playlist")
        #expect(presentation.updatedDate == nil)
    }

    @Test func overlappingPagesAdvanceByRawCountAndKeepExistingOccurrences() async throws {
        let transport = PlaylistPageTransport { request, _ in
            if try playlistPageQuery(request)["startIndex"] == ["0"] {
                return
                    #"{"Items":[{"Id":"repeat","PlaylistItemId":"first","Name":"Original"},{"Id":"other","PlaylistItemId":"second"}],"TotalRecordCount":4}"#
            }
            return
                #"{"Items":[{"Id":"other","PlaylistItemId":"second"},{"Id":"repeat","PlaylistItemId":"third"}],"TotalRecordCount":4}"#
        }
        let library = makeLibrary(transport)
        let first = try await library.playlistEntryPage(id: "playlist", startIndex: 0, limit: 2)
        let next = try await library.playlistEntryPage(id: "playlist", startIndex: first.nextStartIndex, limit: 2)
        var collection = PlaylistEntryCollection(entries: first.entries, dateAddedByEntryID: first.dateAddedByEntryID)
        collection.append(contentsOf: next.entries, dateAddedByEntryID: next.dateAddedByEntryID)
        collection.append(contentsOf: next.entries, dateAddedByEntryID: next.dateAddedByEntryID)
        #expect(collection.entries.map(\.id) == ["first", "second", "third"])
        #expect(collection.entries.map(\.song.id) == ["repeat", "other", "repeat"])
        #expect(collection.entries.prefix(2).map(\.id) == first.entries.map(\.id))
        #expect(next.nextStartIndex == 4)
        #expect(next.total == 4)
    }

    @Test func fullPageWithoutATotalContinuesAndAnEmptyPageStops() async throws {
        let transport = PlaylistPageTransport { request, _ in
            if try playlistPageQuery(request)["startIndex"] == ["0"] {
                return #"{"Items":[{"Id":"song","PlaylistItemId":"entry"}]}"#
            }
            return #"{"Items":[],"TotalRecordCount":99}"#
        }
        let library = makeLibrary(transport)
        let first = try await library.playlistEntryPage(id: "playlist", startIndex: 0, limit: 1)
        #expect(first.nextStartIndex == 1)
        #expect(first.total == 2)
        let last = try await library.playlistEntryPage(id: "playlist", startIndex: first.nextStartIndex, limit: 1)
        #expect(last.entries.isEmpty)
        #expect(last.nextStartIndex == 1)
        #expect(last.total == 1)
    }

    @Test(arguments: [#"{"Items":[{"Id":"song"}]}"#, #"{"Items":[{"Id":"song","PlaylistItemId":""}]}"#])
    func missingOccurrenceIdentityIsRejected(json: String) async throws {
        let transport = PlaylistPageTransport { _, _ in json }
        await #expect(throws: (any Error).self) {
            _ = try await makeLibrary(transport).playlistEntryPage(id: "playlist", startIndex: 0, limit: 200)
        }
    }

    @Test func invalidPagingDoesNotSendARequest() async {
        let transport = PlaylistPageTransport { _, _ in #"{"Items":[]}"# }
        await #expect(throws: (any Error).self) {
            _ = try await makeLibrary(transport).playlistEntryPage(id: "playlist", startIndex: -1, limit: 200)
        }
        await #expect(throws: (any Error).self) {
            _ = try await makeLibrary(transport).playlistEntryPage(id: "playlist", startIndex: 0, limit: 0)
        }
        #expect(await transport.requests.isEmpty)
    }

    @Test func remainingPagesLoadAFewAtATimeInPlaylistOrder() async throws {
        let transport = PlaylistPageTransport { request, _ in try playlistPageJSON(request, total: 9) }
        let pages = try await makeLibrary(transport).playlistEntryPages(
            id: "playlist", from: 2, through: .max, total: 9, limit: 2, concurrency: 3
        )
        #expect(pages.flatMap(\.entries).map(\.id) == (2..<9).map { "entry-\($0)" })
        #expect(pages.last?.nextStartIndex == 9)
        let starts = try await transport.requests.map { try playlistPageQuery($0.request)["startIndex"] ?? [] }
        #expect(starts.sorted { $0.first ?? "" < $1.first ?? "" } == [["2"], ["4"], ["6"], ["8"]])
    }

    @Test func aShortPageContinuesFromItsOwnCursor() async throws {
        // The page at 2 answers with one song, so the next one must start at 3, not 4.
        let transport = PlaylistPageTransport { request, _ in
            try playlistPageJSON(request, total: 8, shortPageAt: 2)
        }
        let pages = try await makeLibrary(transport).playlistEntryPages(
            id: "playlist", from: 2, through: .max, total: 8, limit: 2, concurrency: 3
        )
        #expect(pages.flatMap(\.entries).map(\.id) == (2..<8).map { "entry-\($0)" })
        #expect(pages.last?.nextStartIndex == 8)
    }

    @Test func pagesStopAtTheRequestedEnd() async throws {
        let transport = PlaylistPageTransport { request, _ in try playlistPageJSON(request, total: 20) }
        let pages = try await makeLibrary(transport).playlistEntryPages(
            id: "playlist", from: 2, through: 6, total: 20, limit: 2, concurrency: 4
        )
        #expect(pages.flatMap(\.entries).map(\.id) == (2..<6).map { "entry-\($0)" })
        #expect(await transport.requests.count == 2)
    }

    private func makeLibrary(_ transport: PlaylistPageTransport) -> JellyfinLibrary {
        JellyfinLibrary(
            connection: JellyfinConnection(
                baseURL: URL(string: "https://music.example")!, authorization: "test-token",
                deviceId: "device", userId: "user", isAllstarr: false
            ), transport: transport)
    }
}

private func playlistPageJSON(_ request: HTTPRequest, total: Int, shortPageAt short: Int? = nil) throws -> String {
    let query = try playlistPageQuery(request)
    let start = Int(query["startIndex"]?.first ?? "") ?? 0
    let limit = Int(query["limit"]?.first ?? "") ?? 0
    let end = start == short ? start + 1 : min(start + limit, total)
    let items = (start..<max(start, end)).map { #"{"Id":"song-\#($0)","PlaylistItemId":"entry-\#($0)"}"# }
    return #"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":\#(total)}"#
}

private func playlistPageQuery(_ request: HTTPRequest) throws -> [String: [String]] {
    let path = try #require(request.path)
    let url = try #require(URL(string: "https://music.example" + path))
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    var values: [String: [String]] = [:]
    for item in items { values[item.name, default: []].append(item.value ?? "") }
    return values
}

private actor PlaylistPageTransport: ClientTransport {
    struct RecordedRequest: Sendable {
        let request: HTTPRequest
        let operationID: String
    }

    private(set) var requests: [RecordedRequest] = []
    private let response: @Sendable (HTTPRequest, String) throws -> String

    init(response: @escaping @Sendable (HTTPRequest, String) throws -> String) {
        self.response = response
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        requests.append(RecordedRequest(request: request, operationID: operationID))
        var reply = HTTPResponse(status: .ok)
        reply.headerFields[.contentType] = "application/json"
        return (reply, HTTPBody(Data(try response(request, operationID).utf8)))
    }
}
