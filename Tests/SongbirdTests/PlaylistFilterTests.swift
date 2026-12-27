import Foundation
import HTTPTypes
import JellyfinAPI
import OpenAPIRuntime
import SongbirdModels
import Testing

@testable import ServerKit

/// Whose a playlist is, as the server tells it.
struct PlaylistOwnerRuleTests {
    @Test func aPrivatePlaylistNotSharedWithTheListenerIsTheirs() {
        #expect(PlaylistFilterRules.owner(shares: [], isPublic: false, userId: "listener") == .yours)
        #expect(PlaylistFilterRules.owner(shares: ["friend"], isPublic: false, userId: "listener") == .yours)
    }

    @Test func aPlaylistSharedWithTheListenerIsSomeoneElses() {
        #expect(PlaylistFilterRules.owner(shares: ["listener"], isPublic: false, userId: "listener") == .someoneElses)
        #expect(PlaylistFilterRules.owner(shares: ["listener"], isPublic: true, userId: "listener") == .someoneElses)
        // Jellyfin writes ids with or without dashes, in either case.
        #expect(
            PlaylistFilterRules.owner(
                shares: ["4F1A2B3C-4D5E-6F70-8192-A3B4C5D6E7F8"], isPublic: false,
                userId: "4f1a2b3c4d5e6f708192a3b4c5d6e7f8"
            ) == .someoneElses)
    }

    @Test func onlyItsOwnerCanSayWhoseAPublicPlaylistIs() {
        #expect(PlaylistFilterRules.owner(shares: [], isPublic: true, userId: "listener") == .askServer)
        #expect(PlaylistFilterRules.isOwner(.init(userId: "listener", canEdit: true), listener: "listener"))
        #expect(PlaylistFilterRules.isOwner(.init(userId: nil, canEdit: true), listener: "listener"))
        #expect(!PlaylistFilterRules.isOwner(.init(userId: "listener", canEdit: false), listener: "listener"))
        #expect(!PlaylistFilterRules.isOwner(.init(userId: "friend", canEdit: true), listener: "listener"))
    }

    @Test func olderServersWithoutSharesMakeEveryPlaylistTheListeners() {
        #expect(PlaylistFilterRules.owner(shares: nil, isPublic: true, userId: "listener") == .yours)
    }

    @Test func allstarrSongsAndNoSongsKeepAPlaylistWithoutAsking() {
        let mixed = PlaylistFilterRules.songs([song(1), "ext-allstarr-song-1", song(1), "allstarr-unresolved-2"])
        #expect(mixed.library == [song(1)])
        #expect(mixed.holdsAllstarrSongs)
        #expect(PlaylistFilterRules.keepsSongs(mixed, holdsLibrarySong: nil) == true)
        #expect(PlaylistFilterRules.keepsSongs(PlaylistFilterRules.songs([]), holdsLibrarySong: nil) == true)
        let library = PlaylistFilterRules.songs([song(2)])
        #expect(PlaylistFilterRules.keepsSongs(library, holdsLibrarySong: nil) == nil)
        #expect(PlaylistFilterRules.keepsSongs(library, holdsLibrarySong: false) == false)
    }

    @Test func idsGoAHundredARequest() {
        let ids = (0..<250).map(song)
        #expect(PlaylistFilterRules.chunks(ids).map(\.count) == [100, 100, 50])
        #expect(PlaylistFilterRules.chunks([]).isEmpty)
        #expect(PlaylistFilterRules.isLibraryId(song(7)))
        #expect(PlaylistFilterRules.isLibraryId("4F1A2B3C-4D5E-6F70-8192-A3B4C5D6E7F8"))
        #expect(!PlaylistFilterRules.isLibraryId("ext-allstarr-song-1"))
    }
}

/// The music library filter end to end, against a server that answers like Jellyfin 10.10.
struct PlaylistFilterTests {
    @Test func otherPeoplesPlaylistsLeaveAndTheListenersStay() async throws {
        let server = FakePlaylistServer(
            playlists: [
                .init(id: "mine", songs: [song(1)]),
                .init(id: "shared-with-me", shares: ["listener"], songs: [song(1)]),
                .init(id: "public-mine", isPublic: true, songs: [song(1)]),
                .init(id: "public-theirs", owner: "friend", isPublic: true, songs: [song(1)]),
            ], libraries: ["music": [song(1)]])
        let result = try await server.library(["music"]).libraryPlaylists()
        #expect(result.shown.map(\.id) == ["mine", "public-mine"])
        #expect(result.shown.allSatisfy { $0.kind == .yours })
        #expect(result.all.count == 4)
        // Someone else's playlist is hidden whatever it holds, so its songs aren't counted.
        let counts = await server.requests.filter(\.isCount)
        #expect(counts.count == 3)
        let owners = await server.requests.filter { $0.operation == "GetPlaylistUser" }.map(\.path)
        #expect(Set(owners) == ["/Playlists/public-mine/Users/listener", "/Playlists/public-theirs/Users/listener"])
    }

    @Test func aPlaylistShowsWithOneSongFromAChosenLibrary() async throws {
        let server = FakePlaylistServer(
            playlists: [
                .init(id: "some", songs: [song(9), song(1)]),
                .init(id: "none", songs: [song(8), song(9)]),
                .init(id: "other-library", songs: [song(2)]),
                .init(id: "empty", songs: []),
                .init(id: "allstarr", songs: ["ext-spotify-song-1", song(9)]),
            ], libraries: ["music": [song(1)], "family": [song(2)], "kids": [song(3)]])
        let shown = try await server.library(["music", "kids"]).playlists()
        #expect(shown.map(\.id) == ["some", "empty", "allstarr"])
    }

    /// allstarr's playlist kinds come through on each playlist: feeds and followed playlists for their own
    /// sections, mixes for For You; "Yours", anything unknown and plain Jellyfin are the listener's own.
    @Test func allstarrPlaylistKindsBecomeEachPlaylistsSource() async throws {
        let server = FakePlaylistServer(
            playlists: [
                .init(id: "mine", songs: [song(1)]),
                .init(id: "synced-mine", songs: [song(1)], allstarrKind: "Yours"),
                .init(id: "discover", songs: [song(1)], allstarrKind: "Feed"),
                .init(id: "friend", songs: [song(1)], allstarrKind: "Followed"),
                .init(id: "daily", songs: [song(1)], allstarrKind: "Mix"),
                .init(id: "future", songs: [song(1)], allstarrKind: "SomethingNew"),
            ], libraries: ["music": [song(1)]])
        let shown = try await server.library([]).playlists()
        #expect(shown.map(\.source) == [nil, nil, .feed, .followed, .mix, nil])
        #expect(shown.map(\.isKeptByAllstarr) == [false, true, true, true, true, true])
    }

    @Test func playlistSourcesReadAllstarrsKindsInAnyCase() {
        #expect(PlaylistSource(allstarrKind: "feed") == .feed)
        #expect(PlaylistSource(allstarrKind: "FOLLOWED") == .followed)
        #expect(PlaylistSource(allstarrKind: "Mix") == .mix)
        #expect(PlaylistSource(allstarrKind: "Yours") == nil)
        #expect(PlaylistSource(allstarrKind: nil) == nil)
    }

    @Test func allMusicLibrariesCheckNothing() async throws {
        let server = FakePlaylistServer(
            playlists: [
                .init(id: "theirs", shares: ["listener"], songs: [song(9)]),
                .init(id: "mine", songs: [song(9)]),
            ], libraries: ["music": [song(1)]])
        let shown = try await server.library([]).playlists()
        #expect(shown.map(\.id) == ["theirs", "mine"])
        let requests = await server.requests
        #expect(requests.map(\.operation) == ["GetItems"])
        #expect(
            requests.first?.values("fields") == ["ChildCount", "DateCreated", "CumulativeRunTimeTicks", "CanDelete"])
    }

    @Test func longPlaylistsAreCountedAHundredSongsAtATime() async throws {
        let songs = (100..<350).map(song)
        let server = FakePlaylistServer(
            playlists: [
                .init(id: "last-song", songs: songs),
                .init(id: "first-song", songs: Array(songs.reversed())),
            ], libraries: ["music": [songs.last!]])
        let shown = try await server.library(["music"]).playlists()
        #expect(shown.map(\.id) == ["last-song", "first-song"])
        let counts = await server.requests.filter(\.isCount)
        let excluding = counts.map { $0.values("excludeItemIds").count }
        // One total, then three chunks for the playlist whose song comes last and one for the other.
        #expect(excluding.filter { $0 == 0 }.count == 1)
        #expect(excluding.filter { $0 > 0 }.sorted() == [50, 100, 100, 100])
        #expect(
            counts.allSatisfy {
                $0.parentId == "music" && $0.values("includeItemTypes") == ["Audio"] && $0.values("limit") == ["0"]
            })
    }

    @Test func checksHoldUntilThePlaylistOrTheLibrariesChange() async throws {
        let server = FakePlaylistServer(
            playlists: [
                .init(id: "kept", songs: [song(1)]),
                .init(id: "dropped", songs: [song(2)]),
            ], libraries: ["music": [song(1)], "family": [song(2)]])
        _ = try await server.library(["music"]).playlists()
        await server.reset()

        let again = try await server.library(["music"]).playlists()
        #expect(again.map(\.id) == ["kept"])
        #expect(await server.requests.map(\.operation) == ["GetItems"])

        await server.edit("dropped", songs: [song(2), song(1)])
        await server.reset()
        #expect(try await server.library(["music"]).playlists().map(\.id) == ["kept", "dropped"])
        #expect(await server.requests.filter { $0.operation == "GetPlaylist" }.map(\.path) == ["/Playlists/dropped"])

        await server.reset()
        #expect(try await server.library(["family"]).playlists().map(\.id) == ["dropped"])
        #expect(await server.requests.filter { $0.operation == "GetPlaylist" }.count == 2)
    }

    @Test func withoutEtagsUnchangedSongsAreNotCountedAgain() async throws {
        let server = FakePlaylistServer(
            playlists: [.init(id: "plain", songs: [song(1)])], libraries: ["music": [song(1)]], sendsEtags: false)
        _ = try await server.library(["music"]).playlists()
        await server.reset()
        #expect(try await server.library(["music"]).playlists().map(\.id) == ["plain"])
        let requests = await server.requests
        #expect(requests.filter { $0.operation == "GetPlaylist" }.count == 1)
        #expect(requests.filter(\.isCount).isEmpty)
    }

    @Test func olderServersReadSongsFromThePlaylistAndCountEveryPlaylistAsTheListeners() async throws {
        let server = FakePlaylistServer(
            playlists: [
                .init(id: "shared", shares: ["listener"], songs: [song(1)]),
                .init(id: "elsewhere", songs: [song(2)]),
            ], libraries: ["music": [song(1)]], hasDefinitions: false)
        let result = try await server.library(["music"]).libraryPlaylists()
        #expect(result.shown.map(\.id) == ["shared"])
        #expect(await server.requests.filter { $0.operation == "GetPlaylistItems" }.count == 2)
    }

    @Test func aPlaylistThatCantBeCheckedShowsAndIsCheckedAgain() async throws {
        let server = FakePlaylistServer(
            playlists: [.init(id: "flaky", songs: [song(2)])], libraries: ["music": [song(1)]])
        await server.failDefinitions(true)
        #expect(try await server.library(["music"]).playlists().map(\.id) == ["flaky"])
        await server.failDefinitions(false)
        #expect(try await server.library(["music"]).playlists().isEmpty)
    }

    @Test func progressShowsUncheckedPlaylistsFirst() async throws {
        let server = FakePlaylistServer(
            playlists: [
                .init(id: "kept", songs: [song(1)]),
                .init(id: "dropped", songs: [song(2)]),
            ], libraries: ["music": [song(1)]])
        let seen = ProgressLog()
        let final = try await server.library(["music"]).playlists { await seen.append($0.map(\.id)) }
        #expect(await seen.lists == [["kept", "dropped"]])
        #expect(final.map(\.id) == ["kept"])
        // Once checked, nothing is left to report.
        _ = try await server.library(["music"]).playlists { await seen.append($0.map(\.id)) }
        #expect(await seen.lists.count == 1)
    }

    @Test func everyPlaylistListGetsTheSameList() async throws {
        let server = FakePlaylistServer(
            playlists: [
                .init(id: "kept", name: "North kept", songs: [song(1)]),
                .init(id: "theirs", name: "North theirs", shares: ["listener"], songs: [song(1)]),
                .init(id: "elsewhere", name: "North elsewhere", songs: [song(2)]),
            ], libraries: ["music": [song(1)]])
        let library = server.library(["music"])
        #expect(try await library.playlists().map(\.id) == ["kept"])
        #expect(try await library.libraryPlaylists().shown.map(\.id) == ["kept"])
        #expect(await library.libraryOverview().counts.playlists == 1)
        #expect(try await library.playlists(featuringAlbum: "album").map(\.id) == ["kept"])
        let hits = try await library.search("north").merged.compactMap { hit -> String? in
            if case .playlist(let playlist) = hit { return playlist.id }
            return nil
        }
        #expect(hits == ["kept"])
        // Add to Playlist offers every playlist, as the filter doesn't apply to it.
        #expect(try await library.playlistsForAdding().map(\.id) == ["kept", "theirs", "elsewhere"])
    }

    /// allstarr refuses new songs in its mixes and smart playlists (409), so Add to Playlist leaves them out:
    /// by the explicit flag, and by kind for mixes on servers from before it.
    @Test func addToPlaylistLeavesOutAllstarrsReadOnlyPlaylists() async throws {
        let server = FakePlaylistServer(
            playlists: [
                .init(id: "mine", songs: [song(1)]),
                .init(id: "feed", songs: [song(1)], allstarrKind: "Feed"),
                .init(id: "smart", songs: [song(1)], allstarrKind: "Smart", readOnly: true),
                .init(id: "flagged", songs: [song(1)], readOnly: true),
                .init(id: "older-mix", songs: [song(1)], allstarrKind: "Mix"),
            ], libraries: ["music": [song(1)]])
        for libraries in [[], ["music"]] {
            let library = server.library(libraries)
            #expect(try await library.playlistsForAdding().map(\.id) == ["mine", "feed"])
            // They still play and Siri still finds them.
            #expect(try await library.allPlaylists().count == 5)
        }
    }

    @Test func allstarrsReadOnlyPlaylistsCantBeEditedWhateverCanDeleteSays() throws {
        func item(_ fields: [String: Any]) throws -> Components.Schemas.BaseItemDto {
            try JSONDecoder().decode(
                Components.Schemas.BaseItemDto.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        #expect(JellyfinLibrary.canEditPlaylist(try item(["Id": "a", "CanDelete": true])))
        #expect(!JellyfinLibrary.canEditPlaylist(try item(["Id": "a"])))
        #expect(!JellyfinLibrary.canEditPlaylist(try item(["Id": "a", "CanDelete": true, "AllstarrReadOnly": true])))
        #expect(
            !JellyfinLibrary.canEditPlaylist(try item(["Id": "a", "CanDelete": true, "AllstarrPlaylistKind": "Mix"])))
        #expect(
            !JellyfinLibrary.canEditPlaylist(try item(["Id": "a", "CanDelete": true, "AllstarrPlaylistKind": "smart"])))
        #expect(
            JellyfinLibrary.canEditPlaylist(try item(["Id": "a", "CanDelete": true, "AllstarrPlaylistKind": "Yours"])))
    }
}

/// Playlists hidden by hand.
@MainActor
struct HiddenPlaylistTests {
    @Test func hidingAndUnhidingKeepsEachAccountsListOnTheDevice() throws {
        let suite = "hidden-playlists.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = UUID()
        let second = UUID()
        let hidden = HiddenPlaylists(defaults: defaults)
        hidden.hide(PlaylistSummary(id: "gym", name: "Gym", songCount: 3, duration: 60), for: first)
        hidden.hide(PlaylistSummary(id: "road", name: "Road", songCount: 2, duration: 30), for: first)
        hidden.hide(PlaylistSummary(id: "gym", name: "Gym", songCount: 3, duration: 60), for: first)
        hidden.hide(PlaylistSummary(id: "kids", name: "Kids", songCount: 1, duration: 10), for: second)
        #expect(hidden.playlists(for: first).map(\.id) == ["gym", "road"])
        #expect(hidden.ids(for: second) == ["kids"])
        #expect(hidden.playlists(for: nil).isEmpty)

        let reopened = HiddenPlaylists(defaults: defaults)
        #expect(reopened.playlists(for: first).map(\.name) == ["Gym", "Road"])
        #expect(reopened.isHidden("kids", for: second))
        #expect(!reopened.isHidden("kids", for: first))

        reopened.unhide("gym", for: first)
        reopened.unhide("kids", for: second)
        #expect(HiddenPlaylists(defaults: defaults).ids(for: first) == ["road"])
        #expect(HiddenPlaylists(defaults: defaults).ids(for: second).isEmpty)
    }

    @Test func hiddenPlaylistsLeaveEveryListButSearch() async throws {
        let server = FakePlaylistServer(
            playlists: [
                .init(id: "kept", name: "North kept", songs: [song(1)]),
                .init(id: "hidden", name: "North hidden", songs: [song(1)]),
            ], libraries: ["music": [song(1)]])
        for libraries in [[], ["music"]] {
            let library = server.library(libraries, hidden: ["hidden"])
            #expect(try await library.playlists().map(\.id) == ["kept"])
            #expect(try await library.playlistsForAdding().map(\.id) == ["kept"])
            #expect(try await library.allPlaylists().map(\.id) == ["kept", "hidden"])
            #expect(try await library.libraryPlaylists().findable.map(\.id) == ["kept", "hidden"])
            #expect(await library.libraryOverview().counts.playlists == 1)
            let hits = try await library.search("north").merged.compactMap { hit -> String? in
                if case .playlist(let playlist) = hit { return playlist.id }
                return nil
            }
            #expect(Set(hits) == ["kept", "hidden"])
        }
    }

    @Test func aHiddenPinIsUnpinnedWhileAFilteredOneStaysPinned() async throws {
        let suite = "hidden-pins.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = FakePlaylistServer(
            playlists: [
                .init(id: "kept", songs: [song(1)]),
                .init(id: "hidden", songs: [song(1)]),
                .init(id: "elsewhere", songs: [song(2)]),
            ], libraries: ["music": [song(1)]], pins: "elsewhere,hidden,kept")
        let store = PlaylistPinStore(defaults: defaults)
        store.use(accountID: UUID(), library: server.library(["music"], hidden: ["hidden"]))
        await store.refresh()
        #expect(store.playlists.map(\.id) == ["kept"])
        await store.flush()
        // The hidden one is unpinned on the server; the one the filter hides keeps its pin and its place.
        #expect(await server.pins == "elsewhere,kept")

        store.move(fromOffsets: [0], toOffset: 1)
        // A new pin goes after the ones already pinned, the filtered one included.
        store.pin(PlaylistSummary(id: "new", name: "New", songCount: 0, duration: 0))
        #expect(store.playlists.map(\.id) == ["kept", "new"])
        await store.flush()
        #expect(await server.pins == "elsewhere,kept,new")
    }

    @Test func accountsCarryTheirHiddenPlaylistsInTheirConnection() async throws {
        let suite = "hidden-connection.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let hidden = HiddenPlaylists(defaults: defaults)
        let account = UUID()
        hidden.hide(PlaylistSummary(id: "gym", name: "Gym", songCount: 1, duration: 1), for: account)
        let connection = JellyfinConnection(
            baseURL: URL(string: "https://music.example")!, authorization: "a", deviceId: "d", userId: "listener",
            isAllstarr: false, musicLibraryIds: ["music"], hiddenPlaylistIds: hidden.ids(for: account)
        )
        #expect(connection.hiddenPlaylistIds == ["gym"])
        #expect(connection.acrossMusicLibraries.hiddenPlaylistIds == ["gym"])
        #expect(connection.acrossMusicLibraries.musicLibraryIds.isEmpty)
    }
}

private func song(_ number: Int) -> String {
    String(format: "%032lx", number)
}

private actor ProgressLog {
    private(set) var lists: [[String]] = []
    func append(_ list: [String]) { lists.append(list) }
}

private struct FakeRequest: Sendable {
    let operation: String
    let path: String
    let query: [(String, String)]

    var parentId: String? { values("parentId").first }
    var isCount: Bool { operation == "GetItems" && values("includeItemTypes") == ["Audio"] && parentId != nil }

    func values(_ name: String) -> [String] {
        query.filter { $0.0 == name }.map(\.1)
    }
}

/// A Jellyfin server's playlists, libraries and pins, answering as 10.10's controllers do.
private actor FakePlaylistServer: ClientTransport {
    struct Playlist: Sendable {
        var id: String
        var name: String
        var owner: String
        var shares: [String]
        var isPublic: Bool
        var songs: [String]
        var revision = 0
        /// allstarr's AllstarrPlaylistKind on the item; nil, as plain Jellyfin sends none.
        var allstarrKind: String?
        /// allstarr's AllstarrReadOnly on the item.
        var readOnly: Bool

        init(
            id: String, name: String? = nil, owner: String = "listener", shares: [String] = [], isPublic: Bool = false,
            songs: [String], allstarrKind: String? = nil, readOnly: Bool = false
        ) {
            self.allstarrKind = allstarrKind
            self.readOnly = readOnly
            self.id = id
            self.name = name ?? id
            self.owner = owner
            self.shares = shares
            self.isPublic = isPublic
            self.songs = songs
        }
    }

    nonisolated let baseURL = URL(string: "https://music-\(UUID().uuidString).example")!
    private var playlists: [Playlist]
    private let libraries: [String: Set<String>]
    private let hasDefinitions: Bool
    private let sendsEtags: Bool
    private var failsDefinitions = false
    private(set) var pins: String
    private(set) var requests: [FakeRequest] = []

    init(
        playlists: [Playlist], libraries: [String: Set<String>], hasDefinitions: Bool = true,
        sendsEtags: Bool = true, pins: String = ""
    ) {
        self.playlists = playlists
        self.libraries = libraries
        self.hasDefinitions = hasDefinitions
        self.sendsEtags = sendsEtags
        self.pins = pins
    }

    nonisolated func library(_ musicLibraryIds: [String], hidden: Set<String> = []) -> JellyfinLibrary {
        JellyfinLibrary(
            connection: JellyfinConnection(
                baseURL: baseURL, authorization: "test-authorization", deviceId: "device", userId: "listener",
                isAllstarr: false, musicLibraryIds: musicLibraryIds, hiddenPlaylistIds: hidden
                    // Each call stands for a visit after the shared few-second reuse window, so it reads the server again.
            ), transport: self, reads: JellyfinReadCache())
    }

    func reset() { requests = [] }

    func failDefinitions(_ fails: Bool) { failsDefinitions = fails }

    func edit(_ id: String, songs: [String]) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].songs = songs
        playlists[index].revision += 1
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let components = URLComponents(string: request.path ?? "")
        let path = components?.path ?? ""
        let query = (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        let recorded = FakeRequest(operation: operationID, path: path, query: query)
        requests.append(recorded)
        let segments = path.split(separator: "/").map(String.init)
        switch operationID {
        case "GetItems":
            if recorded.values("includeItemTypes").contains("Playlist") {
                let term = recorded.values("searchTerm").first?.lowercased()
                let listed = playlists.filter { term == nil || $0.name.lowercased().contains(term!) }
                let items = listed.map { playlist in
                    var item: [String: Any] = [
                        "Id": playlist.id, "Name": playlist.name, "Type": "Playlist",
                        "ChildCount": playlist.songs.count,
                    ]
                    if sendsEtags, recorded.values("fields").contains("Etag") {
                        item["Etag"] = "\(playlist.id)-\(playlist.revision)"
                    }
                    if let kind = playlist.allstarrKind { item["AllstarrPlaylistKind"] = kind }
                    if playlist.readOnly { item["AllstarrReadOnly"] = true }
                    return item
                }
                return try json(["Items": items, "TotalRecordCount": items.count])
            }
            if recorded.isCount, let parent = recorded.parentId {
                let excluded = Set(recorded.values("excludeItemIds"))
                let songs = libraries[parent] ?? []
                return try json(["Items": [Any](), "TotalRecordCount": songs.subtracting(excluded).count])
            }
            return try json(["Items": [Any](), "TotalRecordCount": 0])
        case "GetPlaylist":
            guard hasDefinitions else { return (HTTPResponse(status: .methodNotAllowed), nil) }
            guard !failsDefinitions else { return (HTTPResponse(status: .serviceUnavailable), nil) }
            guard let playlist = playlist(segments[safe: 1]) else { return notFound() }
            return try json([
                "OpenAccess": playlist.isPublic,
                "Shares": playlist.shares.map { ["UserId": $0, "CanEdit": false] },
                "ItemIds": playlist.songs,
            ])
        case "GetPlaylistUser":
            guard let playlist = playlist(segments[safe: 1]), let user = segments[safe: 3] else {
                return notFound()
            }
            if playlist.owner == user { return try json(["UserId": user, "CanEdit": true]) }
            if playlist.shares.contains(user) { return try json(["UserId": user, "CanEdit": false]) }
            return notFound()
        case "GetPlaylistItems":
            guard let playlist = playlist(segments[safe: 1]) else { return notFound() }
            let items = playlist.songs.map { ["Id": $0, "AlbumId": "album"] }
            return try json(["Items": items, "TotalRecordCount": items.count])
        case "GetDisplayPreferences":
            return try json(["CustomPrefs": ["pinnedPlaylists": pins]])
        case "UpdateDisplayPreferences":
            guard let body else { throw URLError(.badServerResponse) }
            let data = try await Data(collecting: body, upTo: 1_000_000)
            let preferences = try JSONDecoder().decode(Components.Schemas.DisplayPreferencesDto.self, from: data)
            pins = (preferences.customPrefs?.additionalProperties["pinnedPlaylists"] ?? nil) ?? ""
            return (HTTPResponse(status: .noContent), nil)
        default:
            return try json(["Items": [Any](), "TotalRecordCount": 0])
        }
    }

    private func playlist(_ id: String?) -> Playlist? {
        playlists.first { $0.id == id }
    }

    private func json(_ object: Any) throws -> (HTTPResponse, HTTPBody?) {
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(try JSONSerialization.data(withJSONObject: object)))
    }

    /// Jellyfin's `NotFound("…")`: a bare JSON string, not the problem details the spec promises.
    private func notFound() -> (HTTPResponse, HTTPBody?) {
        var response = HTTPResponse(status: .notFound)
        response.headerFields[.contentType] = "application/json; charset=utf-8"
        return (response, HTTPBody(Data(#""User permissions not found""#.utf8)))
    }
}

extension Array {
    fileprivate subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
