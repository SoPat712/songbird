import Foundation
import HTTPTypes
import OpenAPIRuntime
import ServerKit
import SongbirdModels
import Testing

struct JellyfinGenreTests {
    private func connection(musicLibraryIds: [String] = []) -> JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "https://music.example/jellyfin")!,
            authorization: #"MediaBrowser Client="Songbird", Token="test-token""#,
            deviceId: "device-1",
            userId: "user-1",
            isAllstarr: false,
            musicLibraryIds: musicLibraryIds
        )
    }

    @Test func genreLookupUsesTheServersSearchInTheChosenLibrary() async throws {
        let transport = GenreTestTransport(
            json: #"{"Items":[{"Id":"g1","Name":"Jazz"},{"Id":"g2","Name":" "},{"Id":"g3","Name":"Acid Jazz"}]}"#)
        let library = JellyfinLibrary(connection: connection(musicLibraryIds: ["music"]), transport: transport)
        let names = try await library.musicGenres(matching: "jazz")
        #expect(names == ["Jazz", "Acid Jazz"])
        let request = try #require(await transport.requests.first)
        #expect(request.operationID == "GetMusicGenres")
        let (path, query) = try parts(of: request.request)
        #expect(path == "/MusicGenres")
        #expect(query["searchTerm"] == ["jazz"])
        #expect(query["userId"] == ["user-1"])
        #expect(query["parentId"] == ["music"])
        #expect(query["limit"] == ["20"])
    }

    @Test func genreSongsAreOneRandomPageOfThatGenre() async throws {
        let transport = GenreTestTransport(
            json: #"{"Items":[{"Id":"song-1","Name":"Blue in Green","Artists":["Juno Reyes"]}]}"#)
        let library = JellyfinLibrary(connection: connection(musicLibraryIds: ["music"]), transport: transport)
        let songs = try await library.genreSongs(named: "Jazz")
        #expect(songs.map(\.id) == ["song-1"])
        let requests = await transport.requests
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.operationID == "GetItems")
        let (path, query) = try parts(of: request.request)
        #expect(path == "/Items")
        #expect(query["genres"] == ["Jazz"])
        #expect(query["includeItemTypes"] == ["Audio"])
        #expect(query["sortBy"] == ["Random"])
        #expect(query["limit"] == ["200"])
        #expect(query["parentId"] == ["music"])
        #expect(query["recursive"] == ["true"])
    }

    /// The server lists genres that only albums or
    /// artists carry; such a genre gives its albums' songs, or else its artists'.
    @Test func aGenreNoSongCarriesGivesItsAlbumsSongsOrItsArtists() async throws {
        let song = #"{"Items":[{"Id":"song-1","Name":"Blue in Green","Artists":["Juno Reyes"]}]}"#
        // Only albums carry it.
        let albums = GenreTestTransport(json: #"{"Items":[]}"#) { query in
            if query["includeItemTypes"] == ["MusicAlbum"] { return #"{"Items":[{"Id":"album-1"},{"Id":"album-2"}]}"# }
            return query["albumIds"] == nil ? nil : song
        }
        var library = JellyfinLibrary(connection: connection(musicLibraryIds: ["music"]), transport: albums)
        #expect(try await library.genreSongs(named: "bhangra").map(\.id) == ["song-1"])
        var requests = await albums.requests
        #expect(requests.map(\.operationID) == ["GetItems", "GetItems", "GetItems"])
        var last = try parts(of: try #require(requests.last).request).query
        #expect(
            last["albumIds"]?.joined(separator: ",") == "album-1,album-2" && last["genres"] == nil
                && last["includeItemTypes"] == ["Audio"])
        #expect(try parts(of: requests[1].request).query["genres"] == ["bhangra"])

        // Only artists carry it.
        let artists = GenreTestTransport(json: #"{"Items":[]}"#) { query in
            if query["artistIds"] != nil { return song }
            return query["includeItemTypes"] == nil ? #"{"Items":[{"Id":"artist-1"}]}"# : nil
        }
        library = JellyfinLibrary(connection: connection(musicLibraryIds: ["music"]), transport: artists)
        #expect(try await library.genreSongs(named: "breaks").map(\.id) == ["song-1"])
        requests = await artists.requests
        #expect(requests.map(\.operationID) == ["GetItems", "GetItems", "GetArtists", "GetItems"])
        last = try parts(of: try #require(requests.last).request).query
        #expect(last["artistIds"] == ["artist-1"] && last["genres"] == nil)

        // Nothing carries it: an empty page, after asking each once.
        let nothing = GenreTestTransport(json: #"{"Items":[]}"#)
        library = JellyfinLibrary(connection: connection(musicLibraryIds: ["music"]), transport: nothing)
        #expect(try await library.genreSongs(named: "none").isEmpty)
        #expect(await nothing.requests.count == 3)
    }

    @Test func invalidLimitsNeverSendRequests() async throws {
        let transport = GenreTestTransport(json: #"{"Items":[]}"#)
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        await #expect(throws: (any Error).self) { _ = try await library.musicGenres(matching: "jazz", limit: 0) }
        await #expect(throws: (any Error).self) { _ = try await library.genreSongs(named: "Jazz", limit: -1) }
        #expect(await transport.requests.isEmpty)
    }

    private func parts(of request: HTTPRequest) throws -> (path: String, query: [String: [String]]) {
        let path = try #require(request.path)
        let url = try #require(URL(string: "https://music.example" + path))
        var query: [String: [String]] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            query[item.name, default: []].append(item.value ?? "")
        }
        return (url.path, query)
    }
}

private actor GenreTestTransport: ClientTransport {
    struct RecordedRequest: Sendable {
        let request: HTTPRequest
        let operationID: String
    }

    private(set) var requests: [RecordedRequest] = []
    private let json: String
    /// An answer for a request by its query; nil gives `json`.
    private let answer: @Sendable ([String: [String]]) -> String?

    init(json: String, answer: @escaping @Sendable ([String: [String]]) -> String? = { _ in nil }) {
        self.json = json
        self.answer = answer
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        requests.append(RecordedRequest(request: request, operationID: operationID))
        var query: [String: [String]] = [:]
        let url = URL(string: "https://music.example" + (request.path ?? ""))
        for item in url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) })?.queryItems ?? [] {
            query[item.name, default: []].append(item.value ?? "")
        }
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data((answer(query) ?? json).utf8)))
    }
}
