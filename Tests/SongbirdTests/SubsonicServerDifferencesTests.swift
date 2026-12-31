import Foundation
import SongbirdModels
import SubsonicAPI
import Synchronization
import Testing

@testable import Persistence
@testable import ServerKit

/// Subsonic servers differ in what they send, how much of it and what they refuse. Each of these once lost songs,
/// failed a screen or sent more than it had to.
struct SubsonicServerDifferencesTests {
    @Test(arguments: [
        ("2024-04-13T00:00:00Z", 1_712_966_400.0), ("2024-04-13T02:00:00+02:00", 1_712_966_400),
        ("2024-04-12T19:30:00-0430", 1_712_966_400), ("2024-04-13T00:00:00.500000000Z", 1_712_966_400.5),
        ("2024-04-13T00:00:00", 1_712_966_400), ("2024-04-13", 1_712_966_400), ("1970-01-01T00:00:00Z", 0),
        ("2024-02-29T23:59:59Z", 1_709_251_199),
    ])
    func datesReadInEveryFormServersWrite(text: String, seconds: TimeInterval) async throws {
        let server = StubSubsonicServer { _ in .payload(#""song":{"id":"1","title":"A","created":"\#(text)"}"#) }
        let created = try #require(try await server.library().client.getSong(id: "1").created)
        #expect(abs(created.timeIntervalSince1970 - seconds) < 0.001)
    }

    /// What Songs lists under "#" from the end of the list, which is none of the titles under Z.
    @Test(arguments: [
        ("夜に駆ける", true), ("Zoom", false), ("zebra", false), ("Žal", false), ("About", false), ("[Intro]", false),
        ("99 Problems", false), ("", false),
    ])
    func titlesAfterTheLetters(title: String, isAfter: Bool) {
        #expect(SubsonicLibrary.isAfterLetters(title) == isAfter)
    }

    @Test func numbersForTextAndMissingCountsDoNotFailTheAnswer() async throws {
        let server = StubSubsonicServer { _ in
            .payload(
                #""albumList2":{"album":[{"id":7,"name":1999,"year":"1999","created":"","starred":"soon"},{"name":"No id"}]}"#
            )
        }
        let page = try await server.library().client.getAlbumList2Page(type: .newest)
        #expect(page.received == 2)
        let album = try #require(page.items.first)
        #expect(page.items.count == 1)
        #expect(album.id == "7" && album.name == "1999" && album.year == 1999)
        #expect(album.songCount == 0 && album.created == nil && album.starred == nil)
    }

    /// OpenSubsonic servers list all of a song's genres; older ones name a single one, or none.
    @Test func aSongsGenresAreReadInEitherForm() async throws {
        let server = StubSubsonicServer { request in
            guard request.endpoint == "getPlaylist" else { return nil }
            return .payload(
                #""playlist":{"id":"p","name":"P","songCount":3,"duration":0,"entry":[{"id":"1","title":"A","genre":"Folk","genres":[{"name":"Folk"},{"name":"Dream Pop"}]},{"id":"2","title":"B","genre":"Jazz"},{"id":"3","title":"C"}]}"#
            )
        }
        let page = try await server.library().playlistEntryPage(id: "p", startIndex: 0, limit: 200)
        #expect(page.entries.map(\.song.genres) == [["Folk", "Dream Pop"], ["Jazz"], []])
    }

    /// `most` songs at a time from a server that has `total`, the one at `unreadable` without an id.
    private static func songPage(
        _ request: StubSubsonicRequest, total: Int, most: Int, unreadable: Int? = nil
    ) -> StubSubsonicServer.Answer? {
        guard request.endpoint == "search3" else { return nil }
        let start = request.offset ?? 0
        let end = max(start, min(total, start + most))
        let songs = (start..<end).map { $0 == unreadable ? #"{"title":"No id"}"# : #"{"id":"\#($0)","title":"T"}"# }
        return .payload(#""searchResult3":{"song":[\#(songs.joined(separator: ","))]}"#)
    }

    @Test(arguments: [(4_321, 500, 0), (2_000, 500, 700), (730, 100, 0), (1_100, 800, 0)])
    func aLongLibraryIsReadWholeAndInOrder(total: Int, most: Int, unreadable: Int) async throws {
        let server = StubSubsonicServer {
            Self.songPage($0, total: total, most: most, unreadable: unreadable == 0 ? nil : unreadable)
        }
        let songs = try await server.library().allSongs()
        #expect(songs.map(\.id) == (0..<total).filter { unreadable == 0 || $0 != unreadable }.map(String.init))
        // No more than the pages it has and a few past its end.
        #expect(server.requests(to: "search3").count <= total / min(most, 500) + 5)
    }

    @Test func aServerThatRefusesPagesPastTheEndStillGivesTheWholeLibrary() async throws {
        let server = StubSubsonicServer { request in
            guard (request.offset ?? 0) < 2_300 else { return .error(0) }
            return Self.songPage(request, total: 2_300, most: 500)
        }
        #expect(try await server.library().allSongs().count == 2_300)
    }

    @Test func aPlaylistWithAnUnreadableSongIsNotReorderedOrCutByPosition() async throws {
        let server = StubSubsonicServer { request in
            request.endpoint == "getPlaylist"
                ? .payload(
                    #""playlist":{"id":"p","name":"Mix","owner":"listener","entry":[{"title":"No id"},{"id":"a","title":"A"},{"id":"b","title":"B"}]}"#
                ) : nil
        }
        let library = server.library()
        let playlist = try await library.playlist(id: "p")
        let entry = try #require(playlist.entries.first)
        await #expect(throws: SubsonicLibraryError.unreadablePlaylistEntries) {
            try await library.remove(entryIds: [entry.id], fromPlaylist: "p")
        }
        #expect(server.requests(to: "updatePlaylist").isEmpty)
    }

    @Test func longPlaylistEditsGoInAFormWhereTheServerTakesOne() async throws {
        let server = StubSubsonicServer(extensions: ["formPost"]) { $0.playlistAnswer }
        let ids = (0..<900).map { "song+\($0)&x" }
        try await server.library().add(ids, toPlaylist: "p")

        let edits = server.requests(to: "updatePlaylist")
        let edit = try #require(edits.first)
        #expect(edits.count == 1 && edit.method == "POST" && edit.url.query == nil)
        #expect(edit.values["songIdToAdd"] == ids)
        #expect(edit.values["t"]?.count == 1 && edit.values["p"] == nil)
    }

    @Test func longPlaylistEditsAreSplitForAServerWithoutForms() async throws {
        let server = StubSubsonicServer { $0.playlistAnswer }
        let ids = (0..<900).map { "a-long-song-identity-\($0)" }
        try await server.library().add(ids, toPlaylist: "p")

        let edits = server.requests(to: "updatePlaylist")
        #expect(edits.count > 1)
        #expect(edits.allSatisfy { $0.method == "GET" && $0.url.absoluteString.utf8.count < 8_000 })
        #expect(edits.flatMap { $0.values["songIdToAdd"] ?? [] } == ids)
    }

    @Test func aNewPlaylistIsFoundWhenAnOldServerDoesNotReturnIt() async throws {
        let made = Mutex(false)
        let old = #"{"id":"old","name":"Mix","owner":"listener"}"#
        let server = StubSubsonicServer(version: "1.13.0") { request in
            switch request.endpoint {
            case "getPlaylists":
                let new = made.withLock { $0 } ? #",{"id":"new","name":"Mix","owner":"listener"}"# : ""
                return .payload(#""playlists":{"playlist":[\#(old)\#(new)]}"#)
            case "createPlaylist":
                made.withLock { $0 = true }
                return .payload("")
            case "getPlaylist": return .payload(#""playlist":{"id":"new","name":"Mix"}"#)
            default: return nil
            }
        }
        #expect(try await server.library().createPlaylist(named: "Mix", itemIds: ["a"]).id == "new")
    }

    /// What was chosen from another list may have a song twice.
    @MainActor @Test func aPlaylistIsMadeWithEachSongOnceInTheOrderGiven() async throws {
        let server = StubSubsonicServer { request in
            guard request.endpoint == "createPlaylist" else { return nil }
            return .payload(#""playlist":{"id":"new","name":"Night Drive · Jazz"}"#)
        }
        let made = try await PlaylistAdditions.create(
            named: "Night Drive · Jazz", songIDs: ["b", "a", "b", "c"], accountID: nil, known: [],
            library: server.library())
        #expect(made.id == "new")
        let request = try #require(server.requests(to: "createPlaylist").first)
        #expect(request.values["name"] == ["Night Drive · Jazz"])
        #expect(request.values["songId"] == ["b", "a", "c"])
    }

    @Test func pagesShorterThanAskedForDoNotEndTheCatalog() async throws {
        let server = StubSubsonicServer { request in
            guard request.endpoint == "getAlbumList2", let offset = request.offset else { return nil }
            // Three hundred at a time, and one in each page unreadable.
            let albums = (offset..<min(offset + 300, 700)).map {
                $0 % 300 == 5 ? #"{"name":"No id"}"# : #"{"id":"\#($0)","name":"Album","songCount":10}"#
            }
            return .payload(#""albumList2":{"album":[\#(albums.joined(separator: ","))]}"#)
        }
        #expect(try await server.library().allAlbums().count == 697)
        #expect(server.requests(to: "getAlbumList2").map(\.offset) == [0, 300, 600, 700])
    }

    @Test func mostPlayedAlbumsEndWhereTheUnplayedOnesBegin() async throws {
        let server = StubSubsonicServer { request in
            guard request.endpoint == "getAlbumList2", let offset = request.offset else { return nil }
            // Five played albums in pages of three, then the rest of the library.
            let albums = (offset..<min(offset + 3, 9)).map {
                #"{"id":"\#($0)","name":"Album \#($0)","songCount":10,"playCount":\#(max(0, 5 - $0))}"#
            }
            return .payload(#""albumList2":{"album":[\#(albums.joined(separator: ","))]}"#)
        }
        let library = server.library()
        let first = try await library.albums(sort: .mostPlayed, startIndex: 0, limit: 3)
        #expect(first.albums.map(\.id) == ["0", "1", "2"])
        // One more than has come says that others may follow.
        #expect(first.total == 4)
        let second = try await library.albums(sort: .mostPlayed, startIndex: 3, limit: 3)
        #expect(second.albums.map(\.id) == ["3", "4"])
        #expect(second.total == 5)
        #expect(Set(server.requests(to: "getAlbumList2").map { $0.values["type"] }) == [["frequent"]])
    }

    @Test func aDroppedConnectionIsNotTakenForTheEndOfTheCatalog() async throws {
        let server = StubSubsonicServer { request in
            guard request.endpoint == "getAlbumList2" else { return nil }
            return request.offset == 0
                ? .payload(#""albumList2":{"album":[{"id":"1","name":"Album"}]}"#) : .failure(.notConnectedToInternet)
        }
        await #expect(throws: (any Error).self) { try await server.library().allAlbums() }
    }

    @Test func songsAreCountedFromTheirAlbumsWithoutListingThem() async throws {
        let server = StubSubsonicServer { $0.twoAlbums }
        #expect(try await server.library().songTotal() == 30)
        #expect(server.requests(to: "search3").isEmpty)
    }

    @Test func aFavoriteChangesTheListAlreadyReadInsteadOfReadingItAgain() async throws {
        let server = StubSubsonicServer { $0.endpoint == "star" ? .payload("") : $0.twoAlbums }
        let library = server.library()
        #expect(try await library.allAlbums().allSatisfy { $0.starred == nil })
        let reads = server.requests(to: "getAlbumList2").count
        try await library.setFavorite(true, itemId: "2", kind: .album)
        #expect(try await library.allAlbums().filter { $0.starred != nil }.map(\.id) == ["2"])
        #expect(server.requests(to: "getAlbumList2").count == reads)
    }

    @Test func searchFindsPlaylistsByName() async throws {
        let server = StubSubsonicServer { request in
            switch request.endpoint {
            case "search3": .payload(#""searchResult3":{}"#)
            case "getPlaylists":
                .payload(#""playlists":{"playlist":[{"id":"1","name":"Café nights"},{"id":"2","name":"Gym"}]}"#)
            default: nil
            }
        }
        let results = try await server.library().search("cafe", limit: 10, libraryOnly: true, session: .api)
        #expect(results.merged.map(\.id) == ["playlist-1"])
    }

    /// The keyboard types a curly apostrophe; tags hold either kind, and some servers compare letter by letter.
    @Test(arguments: ["'", "\u{2019}"])
    func aSongIsFoundWithEitherApostrophe(tagged: String) async throws {
        let server = StubSubsonicServer { request in
            switch request.endpoint {
            case "search3":
                let songs =
                    request.values["query"] == ["Don\(tagged)t"]
                    ? #""song":[{"id":"1","title":"Don\#(tagged)t Look","artist":"A"}]"# : ""
                return .payload(#""searchResult3":{\#(songs)}"#)
            case "getPlaylists": return .payload(#""playlists":{}"#)
            default: return nil
            }
        }
        let results = try await server.library().search("Don\u{2019}t", limit: 5, libraryOnly: true, session: .api)
        #expect(results.merged.map(\.id) == ["song-1"])
    }

    /// The server finds a band's songs by its name too, and they filled the list before the band and its albums.
    @Test func aBandIsFoundBeforeItsSongs() async throws {
        let songs = (0..<5).map { #"{"id":"s\#($0)","title":"Song \#($0)","artist":"The Lanterns"}"# }
            .joined(separator: ",")
        let server = StubSubsonicServer { request in
            switch request.endpoint {
            case "search3":
                .payload(
                    #""searchResult3":{"artist":[{"id":"1","name":"The Lanterns"}],"album":[{"id":"2","name":"Lanterns at Sea","artist":"The Lanterns"}],"song":[\#(songs)]}"#
                )
            case "getPlaylists": .payload(#""playlists":{}"#)
            default: nil
            }
        }
        let results = try await server.library().search("lanterns", limit: 5, libraryOnly: true, session: .api)
        #expect(results.merged.map(\.id) == ["album-2", "artist-1"] + (0..<5).map { "song-s\($0)" })
    }

    @Test func aFailedTranscodeNegotiationFallsBackToThePlainStream() async throws {
        let server = StubSubsonicServer(extensions: ["transcoding"]) { request in
            request.endpoint == "getTranscodeDecision" ? .status(500) : nil
        }
        let source = try await server.resolver().source(for: Self.track)
        guard case .transcode(let url, _, _) = source else {
            Issue.record("Reduced quality should still resolve to a transcode")
            return
        }
        #expect(url.lastPathComponent.hasPrefix("stream"))
    }

    @Test func aRefusedSignInIsNotPlayedAsAStream() async throws {
        let server = StubSubsonicServer(extensions: ["transcoding"]) { request in
            request.endpoint == "getTranscodeDecision" ? .error(40) : nil
        }
        await #expect(throws: ServerError.wrongCredentials) { try await server.resolver().source(for: Self.track) }
    }

    @Test(arguments: [
        (40, ServerError.wrongCredentials), (41, .signInMethodRefused), (42, .signInMethodRefused),
        (44, .wrongAPIKey),
    ])
    func aRefusedSignInSaysWhatTheServerRefused(code: Int, expected: ServerError) async throws {
        let server = StubSubsonicServer { $0.endpoint == "ping" ? .error(code) : nil }
        let client = SubsonicAuthClient(transport: server, securityPolicy: TransportSecurityPolicy())
        await #expect(throws: expected) {
            try await client.authenticate(
                at: StubSubsonicServer.address, username: "listener", credentials: .password("fixture-password"))
        }
    }

    @Test func unansweredExtensionsAreNotTakenForNone() async throws {
        let server = StubSubsonicServer { $0.endpoint == "getOpenSubsonicExtensions" ? .status(503) : nil }
        let connection = server.connection()
        #expect(try await connection.loadCapabilities().lyrics)
        #expect(connection.serverCapabilities?.extensionsAreKnown == false)

        let without = StubSubsonicServer { $0.endpoint == "getOpenSubsonicExtensions" ? .status(404) : nil }
        #expect(try await without.connection().loadCapabilities().lyrics == false)
    }

    @Test func reportsSayWhetherTheServerHasThem() async throws {
        let answer = Mutex(StubSubsonicServer.Answer.failure(.notConnectedToInternet))
        let server = StubSubsonicServer { $0.endpoint == "scrobble" ? answer.withLock { $0 } : nil }
        let reporter = SubsonicPlaybackReporter(connection: server.connection())
        func deliver(_ session: String) async -> PlaybackReportDelivery {
            await reporter.deliver(
                .heardEarlier(positionSeconds: 200, startedAt: Date(timeIntervalSince1970: 1_000)),
                track: Self.track, playSessionId: session)
        }

        #expect(await deliver("one") == .notSent)
        answer.withLock { $0 = .payload("") }
        #expect(await deliver("one") == .sent)
        let sent = server.requests(to: "scrobble").count
        // Delivered once; a second time it has nothing left to say.
        #expect(await deliver("one") == .sent)
        #expect(server.requests(to: "scrobble").count == sent)
        answer.withLock { $0 = .failure(.timedOut) }
        #expect(await deliver("two") == .uncertain)
        answer.withLock { $0 = .error(70) }
        #expect(await deliver("three") == .refused)
        answer.withLock { $0 = .error(40) }
        #expect(await deliver("four") == .notSent)
    }

    @Test func aPlayThatCountedButWasNotSentCountsWithTheNextReport() async throws {
        let answer = Mutex(StubSubsonicServer.Answer.payload(""))
        let server = StubSubsonicServer { $0.endpoint == "scrobble" ? answer.withLock { $0 } : nil }
        let reporter = SubsonicPlaybackReporter(connection: server.connection())
        func deliver(_ event: PlaybackReportEvent) async -> PlaybackReportDelivery {
            await reporter.deliver(event, track: Self.track, playSessionId: "one")
        }
        #expect(await deliver(.started(positionSeconds: 0, isPaused: false)) == .sent)
        for position in [25.0, 50, 75, 100] {
            #expect(await deliver(.progress(positionSeconds: position, isPaused: false)) == .sent)
        }
        #expect(server.requests(to: "scrobble").count { $0.values["submission"] == ["true"] } == 0)
        answer.withLock { $0 = .failure(.notConnectedToInternet) }
        #expect(await deliver(.progress(positionSeconds: 110, isPaused: false)) == .notSent)
        answer.withLock { $0 = .payload("") }
        #expect(await deliver(.progress(positionSeconds: 120, isPaused: false)) == .sent)
        #expect(await deliver(.stopped(positionSeconds: 200)) == .sent)
        // The one that failed and the one that arrived, and no other for the stop.
        #expect(server.requests(to: "scrobble").count { $0.values["submission"] == ["true"] } == 2)
    }

    @Test func aReportAMinuteIsPlayingOnAndNotAJump() {
        #expect(SubsonicPlaybackReporter.longestStep(after: .seconds(10)) == 30)
        #expect(SubsonicPlaybackReporter.longestStep(after: .seconds(60)) == 65)
        // Moved past its middle after a long pause, a song hasn't been heard.
        #expect(SubsonicPlaybackReporter.longestStep(after: .seconds(600), wasPaused: true) == 30)
    }

    /// A song can also begin paused, as after a skip while paused: moved past its middle, it hasn't been heard either.
    @Test func aSongThatStartsPausedIsNotHeardWhileItWaits() async throws {
        let server = StubSubsonicServer { _ in nil }
        let clock = Mutex(ContinuousClock.now)
        let reporter = SubsonicPlaybackReporter(connection: server.connection()) { clock.withLock { $0 } }
        for (session, isPaused) in [("waiting", true), ("playing", false)] {
            _ = await reporter.deliver(
                .started(positionSeconds: 0, isPaused: isPaused), track: Self.track, playSessionId: session)
            clock.withLock { $0 += .seconds(300) }
            _ = await reporter.deliver(
                .progress(positionSeconds: 144, isPaused: isPaused), track: Self.track, playSessionId: session)
            #expect(await reporter.hasCounted(session) != isPaused)
        }
    }

    @Test func aStartThatWasNotSentKeepsThePlay() async throws {
        let answer = Mutex(StubSubsonicServer.Answer.failure(.notConnectedToInternet))
        let server = StubSubsonicServer { $0.endpoint == "scrobble" ? answer.withLock { $0 } : nil }
        let reporter = SubsonicPlaybackReporter(connection: server.connection())
        let start = PlaybackReportEvent.started(positionSeconds: 0, isPaused: false)
        #expect(await reporter.deliver(start, track: Self.track, playSessionId: "one") == .notSent)
        answer.withLock { $0 = .payload("") }
        let stop = PlaybackReportEvent.stopped(positionSeconds: 200)
        #expect(await reporter.deliver(stop, track: Self.track, playSessionId: "one") == .sent)
        #expect(server.requests(to: "scrobble").last?.values["submission"] == ["true"])
    }

    @Test func anotherAddressMustReachTheSameServer() async throws {
        let home = StubSubsonicServer { $0.twoAlbums }
        let same = try await check(server: home, product: "Navidrome")
        #expect(same.id == "saved-server" && same.address == StubSubsonicServer.otherAddress)

        // Another product is told apart before anything signed is sent to it.
        await #expect(throws: AccountManager.AddressError.differentServer) {
            _ = try await check(server: home, product: "Gonic")
        }
        let strangers = StubSubsonicServer { request in
            request.url.host() == StubSubsonicServer.otherAddress.host() && request.endpoint == "getAlbumList2"
                ? .payload(#""albumList2":{"album":[{"id":"9","name":"Other"}]}"#) : request.twoAlbums
        }
        await #expect(throws: AccountManager.AddressError.differentServer) {
            _ = try await check(server: strangers, product: "Navidrome")
        }
        let away = StubSubsonicServer { _ in .failure(.cannotConnectToHost) }
        await #expect(throws: AccountManager.AddressError.unreachable) {
            _ = try await check(server: away, product: "Navidrome")
        }
    }

    @Test func nothingSignedGoesToAnotherProduct() async throws {
        let server = StubSubsonicServer { _ in nil }
        _ = try? await check(server: server, product: "Gonic", current: false)
        #expect(!server.requests.isEmpty)
        #expect(server.requests.allSatisfy { $0.values["t"] == nil && $0.values["apiKey"] == nil })
    }

    @Test func eachSavedAddressAnswersAsTheAccountsServer() async throws {
        let server = StubSubsonicServer { _ in nil }
        let probe = SubsonicServerProbe(
            transport: server, serverId: "saved-server",
            addresses: [StubSubsonicServer.address, StubSubsonicServer.otherAddress])
        let known = try await probe.summary(at: StubSubsonicServer.otherAddress, timeout: 5)
        #expect(known.id == "saved-server")
        let elsewhere = try #require(URL(string: "https://elsewhere.example"))
        #expect(try await probe.summary(at: elsewhere, timeout: 5).id != "saved-server")
    }

    private static let track = PlayableTrack(
        id: "song-1", title: "Northbound", artist: "Juno Reyes", duration: 205, container: "flac")

    private func check(
        server: StubSubsonicServer, product: String, current: Bool = true
    ) async throws -> ServerSummary {
        let account = Account(
            serverId: "saved-server", serverName: "Music", userId: "listener", userName: "listener",
            addresses: [StubSubsonicServer.address])
        return try await SubsonicAddressCheck(
            account: account, credentials: .password("fixture-password"), productName: product,
            current: current ? server.connection() : nil, securityPolicy: TransportSecurityPolicy(), transport: server
        ).firstMatch(among: [StubSubsonicServer.otherAddress])
    }
}

private struct StubSubsonicRequest: Sendable {
    let endpoint: String
    let url: URL
    let method: String
    /// The parameters, from the address or the form in the body.
    let values: [String: [String]]

    var offset: Int? { (values["offset"] ?? values["songOffset"])?.first.flatMap { Int($0) } }

    /// A playlist of the listener's own that takes every edit.
    var playlistAnswer: StubSubsonicServer.Answer? {
        switch endpoint {
        case "getPlaylist": .payload(#""playlist":{"id":"p","name":"Mix","owner":"listener"}"#)
        case "updatePlaylist": .payload("")
        default: nil
        }
    }

    var twoAlbums: StubSubsonicServer.Answer? {
        guard endpoint == "getAlbumList2" else { return nil }
        return offset ?? 0 > 0
            ? .payload(#""albumList2":{}"#)
            : .payload(
                #""albumList2":{"album":[{"id":"1","name":"One","songCount":10},{"id":"2","name":"Two","songCount":20}]}"#
            )
    }
}

/// Answers each request as one server would; `answer` returns nil for the requests a test doesn't care about.
private final class StubSubsonicServer: HTTPTransport, Sendable {
    enum Answer: Sendable {
        /// What a successful response carries, as the inside of a JSON object.
        case payload(String)
        case error(Int)
        case status(Int)
        case failure(URLError.Code)
    }

    static let address = URL(string: "https://music.example/music")!
    static let otherAddress = URL(string: "https://away.example")!

    private let version: String
    private let extensions: [String]
    private let answer: @Sendable (StubSubsonicRequest) -> Answer?
    private let recorded = Mutex<[StubSubsonicRequest]>([])

    init(
        version: String = "1.16.1", extensions: [String] = [],
        answer: @escaping @Sendable (StubSubsonicRequest) -> Answer?
    ) {
        self.version = version
        self.extensions = extensions
        self.answer = answer
    }

    var requests: [StubSubsonicRequest] { recorded.withLock { $0 } }
    func requests(to endpoint: String) -> [StubSubsonicRequest] { requests.filter { $0.endpoint == endpoint } }

    func connection() -> SubsonicConnection {
        SubsonicConnection(
            baseURL: Self.address, username: "listener", credentials: .password("fixture-password"), transport: self)
    }

    func library() -> SubsonicLibrary { SubsonicLibrary(connection: connection()) }

    func resolver() -> SubsonicStreamResolver {
        SubsonicStreamResolver(
            connection: connection(), settings: StreamingQualitySettings(onCellular: .normal),
            networkKind: { .cellular })
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        var parameters = URLComponents()
        parameters.percentEncodedQuery =
            request.httpMethod == "POST" && request.value(forHTTPHeaderField: "Content-Type") != "application/json"
            ? request.httpBody.flatMap { String(bytes: $0, encoding: .utf8) } : url.query(percentEncoded: true)
        let received = StubSubsonicRequest(
            endpoint: url.lastPathComponent.replacing(".view", with: ""), url: url,
            method: request.httpMethod ?? "GET",
            values: Dictionary(grouping: parameters.queryItems ?? [], by: \.name)
                .mapValues { $0.map { $0.value ?? "" } })
        recorded.withLock { $0.append(received) }

        var status = 200
        var body = #""status":"ok""#
        switch answer(received) ?? standard(received.endpoint) {
        case .payload(let payload): if !payload.isEmpty { body += "," + payload }
        case .error(let code): body = #""status":"failed","error":{"code":\#(code)}"#
        case .status(let value): status = value
        case .failure(let code): throw URLError(code)
        }
        guard
            let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"])
        else { throw URLError(.badServerResponse) }
        let envelope =
            #"{"subsonic-response":{"version":"\#(version)","type":"navidrome","serverVersion":"0.54.4","openSubsonic":true,\#(body)}}"#
        return (Data(envelope.utf8), response)
    }

    private func standard(_ endpoint: String) -> Answer {
        switch endpoint {
        case "ping": .payload("")
        case "getOpenSubsonicExtensions":
            .payload(
                #""openSubsonicExtensions":["#
                    + extensions.map { #"{"name":"\#($0)","versions":[1]}"# }.joined(separator: ",") + "]")
        default: .status(404)
        }
    }
}
