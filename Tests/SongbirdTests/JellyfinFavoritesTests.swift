import Foundation
import HTTPTypes
import OpenAPIRuntime
import ServerKit
import SongbirdModels
import Testing

@testable import Persistence
@testable import Player

struct JellyfinFavoritesTests {
    private func connection() -> JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "https://music.example/jellyfin")!,
            authorization: #"MediaBrowser Client="Songbird", Token="test-token""#,
            deviceId: "device-1",
            userId: "user-1",
            isAllstarr: false
        )
    }

    @Test func favoriteSongsRequestFilteredPageAndMapListenerMetadata() async throws {
        let transport = JellyfinFavoritesTransport(
            json:
                #"{"Items":[{"Id":"song-1","Name":"Northbound","Artists":["Juno Reyes","Ada Mirren"],"ArtistItems":[{"Id":"artist-1","Name":"Juno Reyes"},{"Id":"artist-2","Name":"Ada Mirren"}],"AlbumArtists":[{"Id":"album-artist","Name":"Juno Reyes"}],"AlbumArtist":"Juno Reyes","Album":"Open Roads","AlbumId":"album-1","AlbumPrimaryImageTag":"cover","ParentIndexNumber":2,"IndexNumber":3,"RunTimeTicks":2052500000,"NormalizationGain":-3.25,"HasLyrics":true,"Genres":["Folk","Dream Pop"],"UserData":{"PlayCount":14,"IsFavorite":true},"MediaSources":[{"Container":"flac","Bitrate":2304000}]}],"TotalRecordCount":98}"#
        )
        let result = try await JellyfinLibrary(connection: connection(), transport: transport).favoriteSongs(
            startIndex: 20, limit: 40)
        #expect(result.total == 98)
        #expect(result.songs.count == 1)
        let song = try #require(result.songs.first)
        #expect(song.id == "song-1")
        #expect(song.track.title == "Northbound")
        #expect(song.track.artist == "Juno Reyes & Ada Mirren")
        #expect(song.track.artistId == "artist-1")
        #expect(song.track.artists?.map(\.id) == ["artist-1", "artist-2"])
        #expect(song.track.artists?.map(\.name) == ["Juno Reyes", "Ada Mirren"])
        #expect(song.track.album == "Open Roads")
        #expect(song.track.albumId == "album-1")
        #expect(song.track.discNumber == 2)
        #expect(song.track.trackNumber == 3)
        #expect(song.track.duration == 205.25)
        #expect(song.track.container == "flac")
        #expect(song.track.bitrate == 2_304_000)
        #expect(song.track.trackGain == -3.25)
        #expect(song.track.artworkURL?.path == "/jellyfin/Items/album-1/Images/Primary")
        #expect(song.playCount == 14)
        #expect(song.isFavorite)
        #expect(song.featuring == ["Ada Mirren"])
        #expect(song.hasLyrics)
        #expect(song.genres == ["Folk", "Dream Pop"])
        let requests = await transport.requests
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.operationID == "GetItems")
        #expect(request.request.method == .get)
        let path = try #require(request.request.path)
        let url = try #require(URL(string: "https://music.example" + path))
        #expect(url.path == "/Items")
        var query: [String: [String]] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            query[item.name, default: []].append(item.value ?? "")
        }
        #expect(query["userId"] == ["user-1"])
        #expect(query["isFavorite"] == ["true"])
        #expect(query["includeItemTypes"] == ["Audio"])
        #expect(query["recursive"] == ["true"])
        #expect(query["enableUserData"] == ["true"])
        #expect(query["enableTotalRecordCount"] == ["true"])
        #expect(query["enableImageTypes"] == ["Primary"])
        // The file's library date rides along: "Recently favorited" falls back to it. The genres are for the chips.
        #expect(
            query["fields"]?.joined(separator: ",").split(separator: ",") == ["MediaSources", "DateCreated", "Genres"])
        #expect(query["startIndex"] == ["20"])
        #expect(query["limit"] == ["40"])
        // The order allstarr pages exactly; a list on screen is ordered on the phone.
        #expect(
            query["sortBy"] == ["AlbumArtist,Album,SortName"]
                || query["sortBy"] == ["AlbumArtist", "Album", "SortName"])
        #expect(query["sortOrder"] == ["Ascending"])
    }

    /// allstarr says when a star was set through it (`AllstarrFavoritedAt`); a star older than that record
    /// has only the file's library date, and a plain Jellyfin server sends that alone.
    @Test func aFavoriteCarriesTheDayItWasStarredWhereTheServerSaysAndTheFilesLibraryDate() async throws {
        let transport = JellyfinFavoritesTransport(
            json:
                #"{"Items":[{"Id":"dated","Name":"New","DateCreated":"2025-01-02T03:04:05Z","AllstarrFavoritedAt":"2026-03-04T03:06:07.0000000Z","UserData":{"IsFavorite":true}},{"Id":"older","Name":"Old","DateCreated":"2024-05-06T07:08:09.1234567Z","UserData":{"IsFavorite":true}}],"TotalRecordCount":2}"#
        )
        let songs = try await JellyfinLibrary(connection: connection(), transport: transport).favoriteSongs(
            startIndex: 0, limit: 10
        ).songs
        let dates = ISO8601DateFormatter()
        #expect(songs.map(\.id) == ["dated", "older"])
        #expect(songs.first?.favoritedAt == dates.date(from: "2026-03-04T03:06:07Z"))
        #expect(songs.first?.dateAdded == dates.date(from: "2025-01-02T03:04:05Z"))
        #expect(songs.last?.favoritedAt == nil)
        #expect(songs.last?.dateAdded != nil)
    }

    @Test func missingFavoriteTotalFallsBackToPageSize() async throws {
        let transport = JellyfinFavoritesTransport(json: #"{"Items":[{"Id":"song-1","UserData":{"IsFavorite":true}}]}"#)
        let result = try await JellyfinLibrary(connection: connection(), transport: transport).favoriteSongs(
            startIndex: 0, limit: 10)
        #expect(result.total == 1)
        let song = try #require(result.songs.first)
        #expect(song.playCount == 0)
        #expect(song.isFavorite)
        #expect(song.featuring.isEmpty)
    }

    @Test func emptyFavoritePagePreservesServerTotal() async throws {
        let transport = JellyfinFavoritesTransport(json: #"{"TotalRecordCount":3}"#)
        let result = try await JellyfinLibrary(connection: connection(), transport: transport).favoriteSongs(
            startIndex: 3, limit: 10)
        #expect(result.songs.isEmpty)
        #expect(result.total == 3)
    }

    @Test func invalidFavoritePagesNeverSendRequests() async throws {
        let transport = JellyfinFavoritesTransport(json: #"{"Items":[]}"#)
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        for (startIndex, limit) in [(-1, 10), (0, 0), (0, -1), (Int.max, 10), (0, Int.max)] {
            await #expect(throws: (any Error).self) {
                _ = try await library.favoriteSongs(startIndex: startIndex, limit: limit)
            }
        }
        let requests = await transport.requests
        #expect(requests.isEmpty)
    }

    @Test func savedSongRefreshPagesOnlyThroughFavorites() async throws {
        let database = try AppDatabase.makeInMemory()
        let directory = FileManager.default.temporaryDirectory.appending(path: "saved-downloads-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = SavedSongRefreshTransport()
        let engine = DownloadEngine(
            directory: directory, database: { database }, transport: SavedSongDownloadTransport(),
            library: { JellyfinLibrary(connection: $0, transport: transport) }
        )
        let accountId = UUID()
        let connection = connection()
        await engine.activate(accountId: accountId, connection: connection)
        var settings = DownloadSettings()
        settings.automaticallyDownloadSavedSongs = true
        await engine.update(settings: settings, for: accountId)

        await engine.refreshCollections(accountId: accountId, connection: connection, settings: settings)

        let requests = await transport.requests
        #expect(requests.count == 2)
        let queries = try requests.map { request in
            let path = try #require(request.path)
            let url = try #require(URL(string: "https://music.example" + path))
            #expect(url.path == "/Items")
            // The order is asked with three keys under one name; the first of a repeated name is enough here.
            return Dictionary(
                (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map {
                    ($0.name, $0.value ?? "")
                }, uniquingKeysWith: { first, _ in first })
        }
        #expect(queries.map { $0["startIndex"] } == ["0", "200"])
        for query in queries {
            #expect(query["isFavorite"] == "true")
            #expect(query["includeItemTypes"] == "Audio")
            #expect(query["recursive"] == "true")
            #expect(query["limit"] == "200")
            #expect(query["userId"] == connection.userId)
        }
        #expect(try database.downloadRecords(accountId: accountId).count == 201)
        let saved = try #require(database.downloadCollections(accountId: accountId).first)
        #expect(saved.kind == "savedSongs")
        #expect(saved.itemIds == (0..<201).map { "favorite-\($0)" })
        await engine.removeAll(accountId: accountId)
    }
}

private actor SavedSongRefreshTransport: ClientTransport {
    var requests: [HTTPRequest] = []

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        requests.append(request)
        #expect(operationID == "GetItems")
        let url = try #require(URL(string: "https://music.example" + (request.path ?? "")))
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let index = query.first { $0.name == "startIndex" }?.value.flatMap(Int.init) ?? 0
        let items = (index..<min(index + 200, 201)).map { ["Id": "favorite-\($0)", "Name": "Song \($0)"] }
        let data = try JSONSerialization.data(withJSONObject: ["Items": items, "TotalRecordCount": 201])
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(data))
    }
}

private actor SavedSongDownloadTransport: DownloadTransport {
    func setHandler(_ handler: @escaping @Sendable (DownloadTransportEvent) async -> Void) async {}
    func restore() async -> [DownloadTaskID] { [] }
    func start(_ request: URLRequest, id: DownloadTaskID, resumeData: Data?) async {}
    func cancel(_ id: DownloadTaskID) async -> Data? { nil }
    func setSuspended(_ suspended: Bool) async {}
}

private actor JellyfinFavoritesTransport: ClientTransport {
    struct RecordedRequest: Sendable {
        let request: HTTPRequest
        let operationID: String
    }

    private(set) var requests: [RecordedRequest] = []
    private let json: String

    init(json: String) {
        self.json = json
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        requests.append(RecordedRequest(request: request, operationID: operationID))
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(json.utf8)))
    }
}
