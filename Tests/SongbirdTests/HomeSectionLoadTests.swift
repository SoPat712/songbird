import Foundation
import HTTPTypes
import OpenAPIRuntime
import ServerKit
import SongbirdModels
import Synchronization
import Testing

/// What a visit to Home asks a Jellyfin server for.
@MainActor
@Suite(.patientLimit)
struct HomeSectionLoadTests {
    /// The questions of the sections that are kept for an hour.
    private static let kept: Set<String> = ["most played", "count", "favorites", "not heard"]
    private static let shelves: Set<String> = ["recent", "jump back in", "album details", "newest"]

    @Test func aHiddenSectionAsksNothingUntilItIsSwitchedOn() async throws {
        let home = try HomeFixture()
        defer { home.remove() }
        var arrangement = HomeArrangement.normal
        for section in [HomeLoadingSection.playNow, .mostPlayed, .jumpBackIn] { arrangement.setShown(section, false) }
        home.arrangements.save(arrangement, for: home.accountID)
        let model = home.model()

        await model.load(connection: home.connection, source: home.source, now: home.now)
        #expect(home.requests.take() == ["recent", "newest"])
        #expect(!model.isLoading && !model.hasError)

        // Switched on, it loads at once and alone.
        arrangement.setShown(.mostPlayed, true)
        home.arrangements.save(arrangement, for: home.accountID)
        await model.load(connection: home.connection, source: home.source, now: home.now.addingTimeInterval(5))
        #expect(home.requests.take() == ["most played"])
        #expect(model.feed?.albums.mostPlayed.map(\.id) == ["album"])
        try await home.forget()
    }

    @Test func aHomeWithEverySectionHiddenAsksNothingAndIsNoError() async throws {
        let home = try HomeFixture()
        defer { home.remove() }
        var arrangement = HomeArrangement.normal
        for section in HomeLoadingSection.allCases { arrangement.setShown(section, false) }
        home.arrangements.save(arrangement, for: home.accountID)
        let model = home.model()

        await model.load(connection: home.connection, source: home.source, now: home.now)
        await model.refresh(now: home.now)
        #expect(home.requests.take().isEmpty)
        #expect(!model.isLoading && !model.hasError && model.loadingSections.isEmpty)
    }

    @Test func aVisitWithinTheHourAsksNothingForTheCardsAndTheMostPlayedAlbums() async throws {
        let home = try HomeFixture()
        defer { home.remove() }
        let model = home.model()
        await model.load(connection: home.connection, source: home.source, now: home.now)
        #expect(home.requests.take() == Self.kept.union(Self.shelves))

        await model.load(connection: home.connection, source: home.source, now: home.now.addingTimeInterval(120))
        #expect(home.requests.take() == Self.shelves)
        #expect(model.playNow != nil && model.feed?.madeForYou.isEmpty == false)

        await model.load(connection: home.connection, source: home.source, now: home.now.addingTimeInterval(3_601))
        #expect(home.requests.take() == Self.kept.union(Self.shelves))
        try await home.forget()
    }

    @Test func aLaunchWithinTheHourTakesTheCardsFromTheirSavedCopy() async throws {
        let home = try HomeFixture()
        defer { home.remove() }
        await home.model().load(connection: home.connection, source: home.source, now: home.now)
        _ = home.requests.take()

        let next = home.model()
        await next.load(connection: home.connection, source: home.source, now: home.now.addingTimeInterval(600))
        #expect(home.requests.take() == Self.shelves)
        #expect(next.playNow != nil && next.feed?.madeForYou.isEmpty == false)
        #expect(next.feed?.albums.mostPlayed.map(\.id) == ["album"])
        try await home.forget()
    }

    @Test func pullToRefreshAsksForTheCardsToo() async throws {
        let home = try HomeFixture()
        defer { home.remove() }
        let model = home.model()
        await model.load(connection: home.connection, source: home.source, now: home.now)
        _ = home.requests.take()

        await model.refresh(now: home.now.addingTimeInterval(30))
        // The library itself shares the most played list for some seconds, so that one may not come again here.
        #expect(home.requests.take().isSuperset(of: ["count", "favorites", "not heard", "newest", "recent"]))
        try await home.forget()
    }

    @Test func newsOfMixesOrReleasesAndAGapInTheEventsLeaveTheCards() async throws {
        let home = try HomeFixture()
        defer { home.remove() }
        let model = home.model()
        await model.load(connection: home.connection, source: home.source, now: home.now)
        _ = home.requests.take()

        // This server has neither of the two sections.
        await model.refreshNews(now: home.now.addingTimeInterval(120))
        #expect(home.requests.take().isEmpty)
        await model.refreshAfterMissedEvents(now: home.now.addingTimeInterval(120))
        #expect(home.requests.take() == Self.shelves)
        try await home.forget()
    }

    @Test func otherMusicLibrariesOrAnotherAccountCountAnew() async throws {
        let home = try HomeFixture()
        defer { home.remove() }
        let model = home.model()
        await model.load(connection: home.connection, source: home.source, now: home.now)
        _ = home.requests.take()

        let family = home.connection(libraries: ["family"])
        await model.load(
            connection: family, source: HomeSourceID(accountID: home.accountID, connection: family),
            now: home.now.addingTimeInterval(10))
        #expect(home.requests.take().isSuperset(of: Self.kept))

        let other = UUID()
        await model.load(
            connection: home.connection, source: HomeSourceID(accountID: other, connection: home.connection),
            now: home.now.addingTimeInterval(20))
        #expect(home.requests.take().isSuperset(of: Self.kept))
        try await home.forget()
        try await ResponseCache.shared.removeSnapshots(accountID: other)
    }

    @Test func aChangedFavoriteIsCountedAtTheNextVisit() async throws {
        let home = try HomeFixture()
        defer { home.remove() }
        let model = home.model()
        await model.load(connection: home.connection, source: home.source, now: home.now)
        _ = home.requests.take()

        home.favorites.noteChange(true, songID: "song-1", accountID: home.accountID)
        await model.load(connection: home.connection, source: home.source, now: home.now.addingTimeInterval(120))
        #expect(home.requests.take().contains("favorites"))
        await model.load(connection: home.connection, source: home.source, now: home.now.addingTimeInterval(240))
        #expect(home.requests.take() == Self.shelves)
        try await home.forget()
    }

    @Test func cardsThatCameInPartAreAskedForAgainAtTheNextVisit() async throws {
        let home = try HomeFixture()
        defer { home.remove() }
        let model = home.model()
        home.requests.fail(["favorites"])
        await model.load(connection: home.connection, source: home.source, now: home.now)
        _ = home.requests.take()
        // The app's own mixes still make a row.
        #expect(model.playNow == nil && model.feed?.madeForYou.isEmpty == false)
        #expect(model.failedSections.isEmpty)

        home.requests.fail([])
        await model.load(connection: home.connection, source: home.source, now: home.now.addingTimeInterval(120))
        #expect(home.requests.take().isSuperset(of: ["count", "favorites", "not heard"]))
        #expect(model.playNow != nil)
        try await home.forget()
    }
}

/// One account on a plain Jellyfin server, with saved pages, an arrangement and favorites of its own.
@MainActor
private struct HomeFixture {
    let accountID = UUID()
    let now: Date
    let requests = HomeRequests()
    let arrangements: HomeArrangements
    let favorites = SongFavoriteMemory()
    private let suite = "home-sections-\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let directory: URL

    init() throws {
        now = try #require(ISO8601DateFormatter().date(from: "2026-11-03T12:00:00Z"))
        defaults = try #require(UserDefaults(suiteName: suite))
        arrangements = HomeArrangements(defaults: defaults)
        directory = FileManager.default.temporaryDirectory
            .appending(path: "Home Sections \(UUID().uuidString)", directoryHint: .isDirectory)
    }

    var connection: JellyfinConnection { connection(libraries: []) }
    var source: HomeSourceID { HomeSourceID(accountID: accountID, connection: connection) }

    func connection(libraries: [String]) -> JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "https://music.example/jellyfin")!, authorization: "test-authorization",
            deviceId: "device", userId: "listener", isAllstarr: false, musicLibraryIds: libraries)
    }

    /// A new one is a new launch.
    func model() -> HomeModel {
        let requests = requests
        return HomeModel(
            makeLibrary: { JellyfinLibrary(connection: $0, transport: HomeSectionTransport(requests: requests)) },
            firstLoad: HomeFirstLoad(), savedPages: SavedPageStore(directory: directory),
            offlineMode: OfflineModeMemory(defaults: defaults), arrangements: arrangements, favorites: favorites)
    }

    func remove() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }

    func forget() async throws { try await ResponseCache.shared.removeSnapshots(accountID: accountID) }
}

/// What the server was asked, by what each question is for.
private final class HomeRequests: Sendable {
    private let asked = Mutex<Set<String>>([])
    private let failing = Mutex<Set<String>>([])

    /// Notes the question and says whether it is answered.
    func note(_ question: String) -> Bool {
        asked.withLock { _ = $0.insert(question) }
        return !failing.withLock { $0.contains(question) }
    }

    /// What was asked since the last look.
    func take() -> Set<String> {
        asked.withLock { asked in
            defer { asked = [] }
            return asked
        }
    }

    func fail(_ questions: Set<String>) { failing.withLock { $0 = questions } }
}

/// A value, so every load's library is one of its own and nothing is shared between two visits a moment apart.
private struct HomeSectionTransport: ClientTransport {
    let requests: HomeRequests

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let components = try #require(URLComponents(string: "https://music.example" + (request.path ?? "")))
        let query = Dictionary(
            (components.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") }
        ) { "\($0),\($1)" }
        let question =
            if query["ids"] != nil {
                "album details"
            } else if query["isfavorite"] == "true" {
                "favorites"
            } else if query["sortby"] == "PlayCount" {
                "most played"
            } else if query["includeitemtypes"] == "MusicAlbum" {
                "newest"
            } else if query["limit"] == "0" {
                "count"
            } else if query["limit"] == "10" {
                "recent"
            } else {
                query["sortorder"] == "Ascending" ? "not heard" : "jump back in"
            }
        guard requests.note(question) else { return (HTTPResponse(status: .internalServerError), nil) }
        let json: String
        if question == "album details" || question == "newest" {
            json = #"{"Items":[{"Id":"album","Type":"MusicAlbum","Name":"Album"}]}"#
        } else {
            let songs = (0..<8).map {
                #"{"Id":"song-\#($0)","Type":"Audio","Name":"Song","Album":"Album","AlbumId":"album","UserData":{"PlayCount":10,"LastPlayedDate":"2026-11-02T12:00:00Z"}}"#
            }.joined(separator: ",")
            json = "{\"Items\":[\(songs)]}"
        }
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(json.utf8)))
    }
}
