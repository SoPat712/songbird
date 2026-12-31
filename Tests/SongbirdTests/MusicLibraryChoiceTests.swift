import Foundation
import HTTPTypes
import OpenAPIRuntime
import SongbirdModels
import Testing

@testable import Persistence
@testable import ServerKit

@Suite(.serialized)
struct MusicLibraryScopeTests {
    private func library(_ transport: MusicLibraryTestTransport, musicLibraryIds: [String]) throws -> JellyfinLibrary {
        JellyfinLibrary(
            connection: JellyfinConnection(
                // What is known of a list of titles is kept per address, so each test has its own.
                baseURL: try #require(URL(string: "https://\(UUID().uuidString.lowercased()).example/jellyfin")),
                authorization: "test-authorization",
                deviceId: "device", userId: "listener", isAllstarr: false, musicLibraryIds: musicLibraryIds
            ), transport: transport)
    }

    /// Library, Home, Search, shuffle-all and an artist page's lists.
    private func browse(_ library: JellyfinLibrary) async throws {
        _ = try await library.albums(startIndex: 0, limit: 10)
        _ = try await library.artists(startIndex: 0, limit: 10)
        _ = try await library.songs(sort: .recentlyAdded, startIndex: 0, limit: 10)
        _ = try await library.albums(in: Decade(startYear: 1990), startIndex: 0, limit: 10)
        _ = try await library.favoriteSongs(startIndex: 0, limit: 10)
        _ = try await library.savedItemsPage(startIndex: 0, limit: 10)
        _ = try await library.songOffset(before: "M")
        _ = try await library.artistSongs(id: "artist", startIndex: 0, limit: 10)
        _ = try await library.artist(id: "artist")
        _ = await library.libraryOverview()
        _ = await library.homeSections()
        _ = try await library.homePlayNow(known: nil, now: .now)
        _ = try await library.homeNewestAlbums()
        _ = try await library.homeMostPlayedAlbums()
        _ = try await library.albumSongs(ids: ["album"])
        _ = try await library.search("north", limit: 10)
    }

    @Test func everyBrowseListComesFromTheChosenLibrary() async throws {
        let transport = MusicLibraryTestTransport()
        try await browse(library(transport, musicLibraryIds: ["family"]))
        let lists = await transport.requests.filter { $0.isList }
        #expect(lists.count == 26)
        for request in lists {
            if request.values("includeItemTypes") == ["Playlist"] {
                #expect(request.parentId == nil, "\(request.operation) \(request.values("includeItemTypes"))")
            } else {
                #expect(request.parentId == "family", "\(request.operation) \(request.values("includeItemTypes"))")
            }
        }
        // Search finds playlists apart from the chosen library's music.
        let searches = lists.filter { $0.values("searchTerm") == ["north"] }
        #expect(
            Set(searches.map { $0.values("includeItemTypes") }) == [
                ["Audio", "MusicAlbum", "MusicArtist"], ["Playlist"],
            ])
    }

    @Test func everyBrowseListReadsEachChosenLibrary() async throws {
        let transport = MusicLibraryTestTransport()
        try await browse(library(transport, musicLibraryIds: ["music", "family"]))
        let lists = await transport.requests.filter { $0.isList }
        for request in lists {
            if request.values("includeItemTypes") == ["Playlist"] {
                #expect(request.parentId == nil, "\(request.operation) \(request.values("includeItemTypes"))")
            } else {
                #expect(
                    ["music", "family"].contains(request.parentId),
                    "\(request.operation) \(request.values("includeItemTypes"))")
            }
        }
        let music = lists.filter { $0.parentId == "music" }
        #expect(!music.isEmpty)
        #expect(music.count == lists.filter { $0.parentId == "family" }.count)
        let searches = lists.filter { $0.values("searchTerm") == ["north"] }
        #expect(searches.map(\.parentId).sorted { ($0 ?? "") < ($1 ?? "") } == [nil, "family", "music"])
    }

    @Test func allMusicLibrariesSendNoParent() async throws {
        let transport = MusicLibraryTestTransport()
        try await browse(library(transport, musicLibraryIds: []))
        let requests = await transport.requests
        #expect(!requests.isEmpty)
        #expect(requests.allSatisfy { $0.parentId == nil })
        let searches = requests.filter { $0.values("searchTerm") == ["north"] }
        #expect(searches.map { $0.values("includeItemTypes") } == [["Audio", "MusicAlbum", "MusicArtist", "Playlist"]])
    }

    @Test func playlistsLookupsAndAutoplayKeepEveryLibrary() async throws {
        let transport = MusicLibraryTestTransport()
        let library = try library(transport, musicLibraryIds: ["family"])
        _ = try await library.playlists()
        _ = try await library.playlist(id: "road")
        _ = try await library.playlistEntries(id: "road", startIndex: 0, limit: 10)
        _ = try await library.playlists(featuringAlbum: "album")
        _ = try await library.songDetail(id: "song")
        _ = try await library.similarTracks(to: "song")
        let unscoped = await transport.requests
        #expect(unscoped.contains { $0.operation == "GetPlaylistItems" })
        #expect(unscoped.contains { $0.values("sortBy") == ["Random"] })
        #expect(unscoped.allSatisfy { $0.parentId == nil })

        await transport.reset()
        _ = try await library.album(id: "album")
        let albumRequests = await transport.requests.filter { $0.operation == "GetItems" }
        // The album's own songs come by its id; More from the artist is a browse list.
        #expect(albumRequests.first { $0.values("includeItemTypes") == ["Audio"] }?.parentId == "album")
        #expect(albumRequests.first { $0.values("albumArtistIds") == ["artist"] }?.parentId == "family")
    }

    @Test func listingMusicLibrariesKeepsOnlyMusic() async throws {
        let transport = MusicLibraryTestTransport()
        let libraries = try await library(transport, musicLibraryIds: []).musicLibraries()
        #expect(
            libraries == [
                MusicLibrary(id: "music", name: "Music"),
                MusicLibrary(id: "family", name: "Family music"),
            ])
        let request = try #require(await transport.requests.first)
        #expect(request.operation == "GetUserViews")
        #expect(request.values("includeHidden") == ["true"])
    }
}

struct MusicLibraryAccountTests {
    @Test func olderAccountsShowEveryLibraryAndHaveNotBeenAsked() throws {
        let payload = #"""
            {"id":"7B0F3D52-8C77-4E39-9C2A-2D9A2C1B5E10","serverId":"server","serverName":"Home","userId":"listener",
             "userName":"Listener","addresses":["https://music.example"],"isAllstarr":false,"createdAt":0}
            """#
        let account = try JSONDecoder().decode(Account.self, from: Data(payload.utf8))
        #expect(account.musicLibraries == [])
        #expect(!account.hasAskedForMusicLibrary)
    }

    @Test func chosenLibrariesRoundTrip() throws {
        for chosen in [
            [], [MusicLibrary(id: "family", name: "Family music")],
            [
                MusicLibrary(id: "music", name: "Music"), MusicLibrary(id: "family", name: "Family music"),
            ],
        ] {
            let account = Account(
                serverId: "server", serverName: "Home", userId: "listener", userName: "Listener",
                addresses: [URL(string: "https://music.example")!],
                musicLibraries: chosen, hasAskedForMusicLibrary: true
            )
            let decoded = try JSONDecoder().decode(Account.self, from: JSONEncoder().encode(account))
            #expect(decoded == account)
        }
    }

    @Test func aLibraryChosenBeforeMultiSelectIsReadAsTheOnlyOne() throws {
        let payload = #"""
            {"id":"7B0F3D52-8C77-4E39-9C2A-2D9A2C1B5E10","serverId":"server","serverName":"Home","userId":"listener",
             "userName":"Listener","addresses":["https://music.example"],"isAllstarr":false,"createdAt":0,
             "musicLibrary":{"id":"family","name":"Family music"},"hasAskedForMusicLibrary":true}
            """#
        let account = try JSONDecoder().decode(Account.self, from: Data(payload.utf8))
        #expect(account.musicLibraries == [MusicLibrary(id: "family", name: "Family music")])
        #expect(account.hasAskedForMusicLibrary)
    }

    @Test func everyLibraryIsStillSavedAsNoChoice() throws {
        let account = Account(
            serverId: "server", serverName: "Home", userId: "listener", userName: "Listener",
            addresses: [URL(string: "https://music.example")!]
        )
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(account)) as? [String: Any])
        #expect(object["musicLibrary"] == nil)
    }

    @Test func theDatabaseKeepsTheChoiceWhenSigningInAgain() throws {
        let database = try AppDatabase.makeInMemory()
        let draft = Account(
            serverId: "server", serverName: "Home", userId: "listener", userName: "Listener",
            addresses: [URL(string: "https://music.example")!]
        )
        let saved = try database.save(draft)
        let chosen = [MusicLibrary(id: "music", name: "Music"), MusicLibrary(id: "family", name: "Family music")]
        try database.saveMusicLibraries(chosen, asked: true, accountId: saved.id)
        try database.save(draft)
        let restored = try #require(try database.accounts().first)
        #expect(restored.musicLibraries == chosen)
        #expect(restored.hasAskedForMusicLibrary)
    }

    @Test func aStoredSingleLibraryStillReads() throws {
        let database = try AppDatabase.makeInMemory()
        let saved = try database.save(
            Account(
                serverId: "server", serverName: "Home", userId: "listener", userName: "Listener",
                addresses: [URL(string: "https://music.example")!]
            ))
        // The column as the single-library choice left it: one library's JSON object.
        try database.writer.write { db in
            try db.execute(
                sql:
                    #"UPDATE account SET musicLibrary = '{"id":"family","name":"Family music"}', hasAskedForMusicLibrary = 1 WHERE id = ?"#,
                arguments: [saved.id]
            )
        }
        let restored = try #require(try database.accounts().first)
        #expect(restored.musicLibraries == [MusicLibrary(id: "family", name: "Family music")])
        try database.saveMusicLibraries([], asked: true, accountId: saved.id)
        let cleared = try database.writer.read { db in
            try String.fetchOne(db, sql: "SELECT musicLibrary FROM account WHERE id = ?", arguments: [saved.id])
        }
        #expect(cleared == nil)
    }
}

@MainActor
@Suite(.serialized)
struct MusicLibraryPromptTests {
    private let libraries = [
        MusicLibrary(id: "music", name: "Music"),
        MusicLibrary(id: "family", name: "Family music"),
        MusicLibrary(id: "audiobooks", name: "Audiobooks"),
    ]

    @Test func asksOnlyOnce() async throws {
        let fixture = try await MusicLibraryAccountFixture()
        let id = fixture.account.id
        #expect(await fixture.manager.reconcileMusicLibraries(with: libraries, for: id, cache: fixture.cache))
        #expect(fixture.manager.currentAccount?.hasAskedForMusicLibrary == false)
        try await fixture.manager.setMusicLibraries([libraries[1]], for: id, cache: fixture.cache)
        #expect(fixture.manager.currentAccount?.hasAskedForMusicLibrary == true)
        #expect(fixture.manager.connection(for: id)?.musicLibraryIds == ["family"])
        #expect(try fixture.database.accounts().first?.musicLibraries == [libraries[1]])
        #expect(await !fixture.manager.reconcileMusicLibraries(with: libraries, for: id, cache: fixture.cache))
    }

    @Test func oneLibraryOrNoneMarksTheAccountAskedWithoutAsking() async throws {
        for found in [Array(libraries.prefix(1)), []] {
            let fixture = try await MusicLibraryAccountFixture()
            let id = fixture.account.id
            #expect(await !fixture.manager.reconcileMusicLibraries(with: found, for: id, cache: fixture.cache))
            #expect(fixture.manager.currentAccount?.hasAskedForMusicLibrary == true)
            #expect(fixture.manager.currentAccount?.musicLibraries == [])
            #expect(try fixture.database.accounts().first?.hasAskedForMusicLibrary == true)
        }
    }

    @Test func aLibraryThatIsGoneFallsBackToAll() async throws {
        let fixture = try await MusicLibraryAccountFixture(musicLibraries: [MusicLibrary(id: "old", name: "Old music")])
        let id = fixture.account.id
        #expect(fixture.manager.connection(for: id)?.musicLibraryIds == ["old"])
        #expect(await !fixture.manager.reconcileMusicLibraries(with: libraries, for: id, cache: fixture.cache))
        #expect(fixture.manager.currentAccount?.musicLibraries == [])
        #expect(fixture.manager.currentAccount?.hasAskedForMusicLibrary == true)
        #expect(fixture.manager.connection(for: id)?.musicLibraryIds == [])
        #expect(try fixture.database.accounts().first?.musicLibraries == [])
    }

    @Test func chosenLibrariesThatAreGoneDropOutAndTheRestStay() async throws {
        let fixture = try await MusicLibraryAccountFixture(musicLibraries: [
            MusicLibrary(id: "music", name: "Music"), MusicLibrary(id: "old", name: "Old music"), libraries[2],
        ])
        let id = fixture.account.id
        #expect(fixture.manager.connection(for: id)?.musicLibraryIds == ["music", "old", "audiobooks"])
        #expect(await !fixture.manager.reconcileMusicLibraries(with: libraries, for: id, cache: fixture.cache))
        #expect(fixture.manager.currentAccount?.musicLibraries == [libraries[0], libraries[2]])
        #expect(fixture.manager.connection(for: id)?.musicLibraryIds == ["music", "audiobooks"])
    }

    @Test func choosingTheSameLibrariesInAnotherOrderKeepsTheSnapshots() async throws {
        let fixture = try await MusicLibraryAccountFixture(musicLibraries: [libraries[0], libraries[1]])
        let id = fixture.account.id
        try await fixture.cache.save(["Music"], accountID: id, key: "albums")
        try await fixture.manager.setMusicLibraries([libraries[1], libraries[0]], for: id, cache: fixture.cache)
        #expect(await fixture.cache.load([String].self, accountID: id, key: "albums") == ["Music"])
    }

    @Test func changingTheLibraryRemovesTheAccountsSnapshots() async throws {
        let fixture = try await MusicLibraryAccountFixture()
        let id = fixture.account.id
        try await fixture.cache.save(["Old library"], accountID: id, key: "albums")
        try await fixture.manager.setMusicLibraries([libraries[0]], for: id, cache: fixture.cache)
        #expect(await fixture.cache.load([String].self, accountID: id, key: "albums") == nil)
        // Screens keep saving snapshots for the new choice.
        try await fixture.cache.save(["Music"], accountID: id, key: "albums")
        #expect(await fixture.cache.load([String].self, accountID: id, key: "albums") == ["Music"])
    }
}

@MainActor
private struct MusicLibraryAccountFixture {
    let manager: AccountManager
    let account: Account
    let database: AppDatabase
    let cache: ResponseCache
    private let server: ServerTestSession

    init(musicLibraries: [MusicLibrary] = []) async throws {
        let server = ServerTestSession { request in
            let url = try #require(request.url)
            let found = url.path(percentEncoded: false) == "/System/Info/Public"
            let response = try #require(
                HTTPURLResponse(
                    url: url, statusCode: found ? 200 : 404, httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                ))
            return (response, Data((found ? #"{"Id":"server"}"# : "").utf8))
        }
        let database = try AppDatabase.makeInMemory()
        var account = try database.save(
            Account(
                serverId: "server", serverName: "Home", userId: "listener", userName: "Listener",
                addresses: [server.address]
            ))
        if !musicLibraries.isEmpty {
            account = try #require(try database.saveMusicLibraries(musicLibraries, asked: true, accountId: account.id))
        }
        let identity = ClientIdentity(version: "test", deviceName: "Tests", deviceId: "device")
        let manager = AccountManager(
            database: database, tokens: InMemoryTokenStore(), identity: identity,
            auth: JellyfinAuthClient(identity: identity, session: server.session),
            probe: ServerProbe(session: server.session), detector: AllstarrDetector(session: server.session)
        )
        await manager.load()
        self.manager = manager
        self.account = account
        self.database = database
        self.server = server
        cache = ResponseCache(
            directory: FileManager.default.temporaryDirectory
                .appending(path: "Music Library \(UUID().uuidString)", directoryHint: .isDirectory))
    }
}

private struct RecordedRequest: Sendable {
    let operation: String
    let query: [(String, String)]

    var isList: Bool { ["GetItems", "GetAlbumArtists", "GetLatestMedia"].contains(operation) }
    var parentId: String? { values("parentId").first }

    func values(_ name: String) -> [String] {
        query.filter { $0.0 == name }.map(\.1)
    }
}

private actor MusicLibraryTestTransport: ClientTransport {
    private(set) var requests: [RecordedRequest] = []

    func reset() { requests = [] }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let items = URLComponents(string: request.path ?? "")?.queryItems ?? []
        requests.append(RecordedRequest(operation: operationID, query: items.map { ($0.name, $0.value ?? "") }))
        let json =
            switch operationID {
            case "GetUserViews":
                #"{"Items":[{"Id":"music","Name":"Music","CollectionType":"music"},{"Id":"films","Name":"Films","CollectionType":"movies"},{"Id":"lists","Name":"Playlists","CollectionType":"playlists"},{"Id":"family","Name":"Family music","CollectionType":"music"}],"TotalRecordCount":4}"#
            case "GetItem":
                #"{"Id":"album","Name":"Album","Type":"MusicAlbum","AlbumId":"album","AlbumArtist":"Artist","AlbumArtists":[{"Id":"artist","Name":"Artist"}]}"#
            default:
                #"{"Items":[],"TotalRecordCount":0}"#
            }
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(json.utf8)))
    }
}
