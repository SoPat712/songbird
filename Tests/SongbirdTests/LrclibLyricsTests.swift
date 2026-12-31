import Foundation
import LyricsKit
import Persistence
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

/// LRCLIB's answers are recorded in its shape, with invented words. Nothing here reaches the network.
@MainActor
@Suite(.patientLimit)
struct LrclibLyricsTests {
    // MARK: What comes back

    @Test func wordTimesWinOverLineTimesAndTheWordsAlone() async throws {
        let world = try LrclibWorld(answers: [.record(wordTimed)])
        let lyrics = try await world.lrclib.lookUp(world.song, beside: nil)
        #expect(lyrics?.timing == .word)
        #expect(lyrics?.sourceName == "LRCLIB")
        #expect(lyrics?.lines.first?.words.map(\.text) == ["blue ", "kettle"])
    }

    @Test func aFileThatCannotBeReadFallsBackToTheLineTimes() async throws {
        var record = wordTimed
        record["lyricsfile"] = "version: '1.0'\nlines: &anchor\n- *anchor"
        let world = try LrclibWorld(answers: [.record(record)])
        let lyrics = try await world.lrclib.lookUp(world.song, beside: nil)
        #expect(lyrics?.timing == .line)
        #expect(lyrics?.lines.map(\.start) == [1, 4])
    }

    @Test func lineTimedAndPlainRecordsAreRead() async throws {
        let line = try LrclibWorld(answers: [.record(lineTimed)])
        #expect(try await line.lrclib.lookUp(line.song, beside: nil)?.timing == .line)
        let plain = try LrclibWorld(answers: [.record(["duration": 60, "plainLyrics": "blue kettle\ngreen spoon"])])
        let words = try await plain.lrclib.lookUp(plain.song, beside: nil)
        #expect(words?.timing == .plain)
        #expect(words?.lines.map(\.text) == ["blue kettle", "green spoon"])
    }

    /// Times of a live version or a longer edit run away from the song; its words are still right.
    @Test func aRecordOfAnotherLengthBringsNoTimes() async throws {
        var record = wordTimed
        record["duration"] = 66
        let world = try LrclibWorld(answers: [.record(record)])
        let lyrics = try await world.lrclib.lookUp(world.song, beside: nil)
        #expect(lyrics?.timing == .plain)
        #expect(lyrics?.lines.allSatisfy { $0.start == nil } == true)
    }

    @Test func timesPastTheSongsEndAreNotUsed() async throws {
        let world = try LrclibWorld(answers: [
            .record(["duration": 60, "syncedLyrics": "[00:01.00] blue kettle\n[01:30.00] green spoon"])
        ])
        #expect(try await world.lrclib.lookUp(world.song, beside: nil)?.timing == .plain)
    }

    @Test func garbageAndHugeRecordsAreNoLyrics() async throws {
        for answer: LrclibServer.Answer in [
            .json("not json"), .json("[]"), .json("{}"), .json(#"{"duration":"x","syncedLyrics":7}"#),
            .record(["duration": 60, "syncedLyrics": String(repeating: "[00:01.00] a\n", count: 100_000)]),
            .record(["duration": 60, "plainLyrics": "  \n\n "]), .failure(URLError(.dataLengthExceedsMaximum)),
        ] {
            let world = try LrclibWorld(answers: [answer, .notFound])
            #expect(try await world.lrclib.lookUp(world.song, beside: nil) == nil)
        }
    }

    // MARK: How it asks

    @Test func asksWithTheAlbumThenOnceWithoutIt() async throws {
        let world = try LrclibWorld(answers: [.notFound, .record(lineTimed)])
        #expect(try await world.lrclib.lookUp(world.song, beside: nil) != nil)
        let requests = world.server.requests
        #expect(requests.count == 2)
        #expect(
            requests.first?.url?.absoluteString
                == "https://lrclib.net/api/get?track_name=Kettle%20%2B%20Spoon%20%26%20Co&artist_name=Nobody"
                + "&album_name=Kitchen&duration=60")
        #expect(
            requests.last?.url?.query()
                == "track_name=Kettle%20%2B%20Spoon%20%26%20Co&artist_name=Nobody&duration=60")
        let headers = try #require(requests.first?.allHTTPHeaderFields)
        #expect(headers["User-Agent"]?.hasPrefix("Songbird/") == true)
        #expect(headers["User-Agent"]?.hasSuffix(" (https://projects.joshpatra.me/songbird/)") == true)
        #expect(Set(headers.keys) == ["User-Agent", "Accept", "Accept-Language"])
    }

    @Test func aRegisteredAppSaysWhichOneItIs() async throws {
        let world = try LrclibWorld(answers: [.record(lineTimed)], appID: "example-app")
        _ = try await world.lrclib.lookUp(world.song, beside: nil)
        #expect(world.server.requests.first?.value(forHTTPHeaderField: "Lrclib-App-Id") == "example-app")
    }

    @Test func requestsKeepADistance() async throws {
        let world = try LrclibWorld(answers: [.notFound, .notFound])
        await world.play(own: nil)
        #expect(world.server.sleeps == [0.5])
    }

    /// 429 with Retry-After: the playing song comes back once, no sooner than it was told.
    @Test func retryAfterIsHonoredOnce() async throws {
        let world = try LrclibWorld(answers: [.status(429, retryAfter: "20"), .record(lineTimed)])
        #expect(await world.play(own: nil).map(\.?.timing) == [nil, .line])
        #expect(world.server.sleeps.first == 26)

        let refused = try LrclibWorld(answers: [.status(429, retryAfter: "20"), .status(429, retryAfter: "20")])
        #expect(await refused.play(own: nil) == [nil])
        #expect(refused.server.requests.count == 2)
    }

    @Test func aLongRestIsWaitedOutByNobody() async throws {
        let world = try LrclibWorld(answers: [.status(503, retryAfter: "3600"), .record(lineTimed)])
        #expect(await world.play(own: nil) == [nil])
        #expect(await world.play(own: nil) == [nil])
        #expect(world.server.requests.count == 1)
        world.server.clock.advance(by: 3_600 * 1.3 + 1)
        #expect(await world.play(own: nil).map(\.?.timing) == [nil, .line])
    }

    @Test func aDeadServerIsLeftAloneLongerEachTime() async throws {
        let world = try LrclibWorld(answers: Array(repeating: .failure(URLError(.timedOut)), count: 9))
        #expect(await world.play(own: nil) == [nil])
        #expect(world.server.requests.count == 2)
        #expect(await world.play(own: nil) == [nil])
        #expect(world.server.requests.count == 3)
        for _ in 0..<5 { #expect(await world.play(own: nil) == [nil]) }
        #expect(world.server.requests.count == 3)
    }

    @Test func aPageFromSomethingInBetweenIsNotAnAnswer() async throws {
        let world = try LrclibWorld(answers: [.page(404), .page(200), .record(lineTimed)])
        #expect(await world.play(own: nil) == [nil])
        world.server.clock.advance(by: 3_600)
        #expect(await world.play(own: nil).map(\.?.timing) == [nil, .line])
    }

    // MARK: What is kept

    @Test func aSongPlayedAgainAsksNobody() async throws {
        let world = try LrclibWorld(answers: [.record(wordTimed)])
        await world.play(own: nil)
        #expect(await world.play(own: nil).map(\.?.timing) == [.word])
        // After a relaunch too.
        #expect(await world.play(own: nil, with: world.relaunched()).map(\.?.timing) == [.word])
        #expect(world.server.requests.count == 1)
    }

    @Test(arguments: [LrclibServer.Answer.notFound, .record(["duration": 60, "instrumental": true])])
    func whatWasNotFoundIsRememberedToo(_ answer: LrclibServer.Answer) async throws {
        let world = try LrclibWorld(answers: [answer, .notFound])
        await world.play(own: nil)
        let asked = world.server.requests.count
        #expect(await world.play(own: nil, with: world.relaunched()) == [nil])
        #expect(world.server.requests.count == asked)
    }

    @Test func anAnswerIsAskedForAgainOnlyWhenItCanHaveChanged() {
        func answer(_ lyrics: Lyrics?, isInstrumental: Bool = false, days: Double) -> Bool {
            LrclibAnswer(
                lyrics: lyrics, isInstrumental: isInstrumental, askedAt: Date.now.addingTimeInterval(-days * 86_400)
            ).isDue(at: .now)
        }
        let line = LyricsParser.lrc("[00:01.00] blue kettle")
        #expect(!answer(nil, days: 6))
        #expect(answer(nil, days: 8))
        #expect(!answer(nil, isInstrumental: true, days: 8))
        #expect(!answer(line, days: 29))
        #expect(answer(line, days: 31))
        #expect(!answer(Lyrics(timing: .word, lines: line.lines), days: 1_000))
    }

    @Test func switchedOffItForgetsAndAsksNothing() async throws {
        let world = try LrclibWorld(answers: [.record(wordTimed)])
        await world.play(own: nil)
        world.lrclib.switchOn(false)
        #expect(world.lrclib.song(for: world.track, accountID: world.accountID) == nil)
        #expect(!world.relaunched().isOn)
        var kept: Lyrics? = LyricsParser.lrc("[00:01.00] blue kettle")
        for _ in 0..<200 where kept != nil {
            try await Task.sleep(for: .milliseconds(10))
            kept = await world.relaunched().bestKept(for: world.song, beside: nil, isDownloaded: false)
        }
        #expect(kept == nil)
        #expect(await world.play(own: nil) == [nil])
        #expect(world.server.requests.count == 1)
    }

    // MARK: When it asks

    @Test func offByDefaultAndTheOfferIsAnsweredOnce() throws {
        let world = try LrclibWorld(answers: [], isOn: false)
        #expect(!world.lrclib.isOn)
        #expect(!world.lrclib.offerIsAnswered)
        #expect(world.lrclib.song(for: world.track, accountID: world.accountID) == nil)
        world.lrclib.declineOffer()
        #expect(!world.relaunched().isOn)
        #expect(world.relaunched().offerIsAnswered)
    }

    @Test func offlineItAsksNothingAndShowsWhatItHas() async throws {
        let world = try LrclibWorld(answers: [.record(wordTimed)])
        world.connection.isAllowed = false
        #expect(await world.play(own: nil) == [nil])
        #expect(world.server.requests.isEmpty)
        world.connection.isAllowed = true
        await world.play(own: nil)
        world.connection.isAllowed = false
        #expect(await world.lrclib.bestKept(for: world.song, beside: nil, isDownloaded: false)?.timing == .word)
    }

    @Test func theServersTimedLyricsAlwaysWin() async throws {
        let world = try LrclibWorld(answers: [])
        let own = LyricsParser.lrc("[00:01.00] tin kettle", sourceName: "your server")
        #expect(await world.play(own: own) == [own])
        #expect(world.server.requests.isEmpty)
    }

    @Test func timedLyricsStandBeforeTheServersUntimedOnes() async throws {
        let own = LyricsParser.lrc("tin kettle", sourceName: "your server")
        let timed = try LrclibWorld(answers: [.record(lineTimed)])
        #expect(await timed.play(own: own).map(\.?.timing) == [.plain, .line])
        let plain = try LrclibWorld(answers: [.record(["duration": 60, "plainLyrics": "blue kettle"])])
        #expect(await plain.play(own: own) == [own])
    }

    @Test func aSongSetAsideGoesBackToItsServer() async throws {
        let world = try LrclibWorld(answers: [.record(lineTimed)])
        await world.play(own: nil, isDownloaded: true)
        #expect(await world.downloadedLyrics()?.sourceName == "LRCLIB")
        await world.lrclib.setAside(true, itemID: world.track.id, accountID: world.accountID)
        #expect(world.lrclib.song(for: world.track, accountID: world.accountID) == nil)
        #expect(world.relaunched().isSetAside(itemID: world.track.id, accountID: world.accountID))
        #expect(await world.downloadedLyrics() == nil)
        await world.lrclib.setAside(false, itemID: world.track.id, accountID: world.accountID)
        #expect(world.lrclib.song(for: world.track, accountID: world.accountID) == world.song)
    }

    // MARK: Downloads and the songs ahead

    @Test func aDownloadGetsTheBetterLyricsAndKeepsThem() async throws {
        let world = try LrclibWorld(answers: [.record(lineTimed)])
        await DownloadedLyrics.keep(
            LyricsParser.lrc("tin kettle"), itemId: world.track.id, accountId: world.accountID, store: world.downloads)
        #expect(await world.lrclib.completeDownload(of: world.song))
        #expect(await world.downloadedLyrics()?.timing == .line)
        world.lrclib.switchOn(false)
        #expect(await world.downloadedLyrics()?.timing == .line)
    }

    @Test func aDownloadWithoutAnAnswerIsTriedAgain() async throws {
        let world = try LrclibWorld(answers: [.failure(URLError(.timedOut)), .failure(URLError(.timedOut)), .notFound])
        #expect(await !world.lrclib.completeDownload(of: world.song))
        world.connection.isAllowed = false
        #expect(await !world.lrclib.completeDownload(of: world.song))
        #expect(world.server.requests.count == 2)
    }

    @Test func theNextTwoSongsAreLookedUpWhereTheServerHasNone() async throws {
        let world = try LrclibWorld(answers: [.record(lineTimed)])
        let songs = try ["one", "two", "three"].map { id in
            var track = world.track
            track.id = id
            track.title = id
            return try #require(LrclibSong(track, accountID: world.accountID))
        }
        let prefetcher = LrclibPrefetcher(lrclib: world.lrclib, delay: .zero)
        var asked: [String] = []
        prefetcher.update(songs: songs) { id in
            asked.append(id)
            return id == "one" ? LyricsParser.lrc("[00:01.00] tin kettle") : nil
        }
        await prefetcher.task?.value
        #expect(asked == ["one", "two"])
        #expect(world.server.requests.map { $0.url?.query()?.contains("track_name=two") } == [true])
        #expect(world.lrclib.bestRemembered(for: songs[1], beside: nil)?.timing == .line)

        // A pause empties the list. Playing on asks nobody again.
        prefetcher.update(songs: []) { _ in nil }
        prefetcher.update(songs: songs) { id in
            asked.append(id)
            return nil
        }
        await prefetcher.task?.value
        #expect(asked == ["one", "two"])
    }

    @Test func aSongWithoutATitleOrLongerThanAnHourIsNotAskedAbout() throws {
        let world = try LrclibWorld(answers: [])
        var track = world.track
        track.duration = 4_000
        #expect(LrclibSong(track, accountID: world.accountID) == nil)
        track.duration = nil
        #expect(LrclibSong(track, accountID: world.accountID) != nil)
        track.title = " "
        #expect(LrclibSong(track, accountID: world.accountID) == nil)
    }

    /// allstarr asks LRCLIB and others by itself.
    @Test(arguments: [false, true])
    func onlyServersWithoutAllstarrUseIt(isAllstarr: Bool) async throws {
        let world = try LrclibWorld(answers: [])
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(
            Account(
                serverId: "server", serverName: "Music", userId: "listener", userName: "Listener",
                addresses: [#require(URL(string: "https://music.example.test"))], isAllstarr: isAllstarr))
        try database.setCurrentAccountId(account.id)
        let identity = ClientIdentity(version: "test", deviceName: "Tests", deviceId: "device")
        let tokens = InMemoryTokenStore()
        try tokens.setToken("saved-token", for: account.id)
        let accounts = AccountManager(
            database: database, tokens: tokens, identity: identity, auth: JellyfinAuthClient(identity: identity))
        await accounts.load(waitForCapabilityRefresh: false)
        #expect(accounts.currentAccountId != nil)
        #expect(accounts.canUseLrclib == !isAllstarr)
        #expect((accounts.lrclibSong(for: world.track, lrclib: world.lrclib) == nil) == isAllstarr)
    }

    // MARK: In the lyrics' own loaders

    /// The page says at its usual time that there are none, and LRCLIB's come in after that.
    @Test func theJellyfinLoaderDoesNotWaitForIt() async throws {
        let world = try LrclibWorld(answers: [.record(wordTimed)])
        let loader = NowPlayingLyricsLoader(loader: { _, _, _ in nil }, lrclib: world.lrclib)
        var meanwhile: NowPlayingLyricsLoader.State?
        world.server.onRequest = { meanwhile = loader.state }
        loader.update(try request(world, lrclib: world.song), connection: connection)
        await loader.loadTask?.value
        #expect(meanwhile == NowPlayingLyricsLoader.State.none)
        #expect(loader.lyrics?.timing == .word)

        // The listener goes back to what the server has, which is nothing.
        loader.update(try request(world, lrclib: nil), connection: connection)
        await loader.loadTask?.value
        #expect(loader.state == .none)
        #expect(world.server.requests.count == 1)
    }

    /// A song looked up ahead has its lyrics from the first moment, with no "No lyrics" and no dots before them.
    @Test func lyricsLookedUpAheadAreThereAtOnce() async throws {
        let world = try LrclibWorld(answers: [.record(lineTimed)])
        try await world.lrclib.lookUp(world.song, beside: nil)
        let loader = NowPlayingLyricsLoader(
            cached: { _, _ in LyricsCacheEntry(lyrics: nil, fetchedAt: .now) }, loader: { _, _, _ in nil },
            lrclib: world.lrclib)
        loader.update(try request(world, lrclib: world.song), connection: connection)
        #expect(loader.lyrics?.timing == .line)
    }

    @Test func offlineTheJellyfinLoaderShowsWhatWasFound() async throws {
        let world = try LrclibWorld(answers: [.record(lineTimed)])
        await world.play(own: nil)
        world.connection.isAllowed = false
        let loader = NowPlayingLyricsLoader(loader: { _, _, _ in nil }, lrclib: world.relaunched())
        loader.update(try request(world, lrclib: world.song, isOffline: true), connection: nil)
        await loader.loadTask?.value
        #expect(loader.lyrics?.timing == .line)
        #expect(world.server.requests.count == 1)
    }

    @Test func theSubsonicLoaderDoesNotWaitForIt() async throws {
        let world = try LrclibWorld(answers: [.record(wordTimed)])
        let loader = SubsonicLyricsLoader(fetch: { _, _ in nil }, lrclib: world.lrclib)
        var meanwhile: NowPlayingLyricsLoader.State?
        world.server.onRequest = { meanwhile = loader.state }
        let subsonic = MusicAccountConnection(
            SubsonicConnection(
                baseURL: try #require(URL(string: "https://music.example.test")), username: "listener",
                credentials: .password("fixture")), deviceId: "device")
        func request(_ song: LrclibSong?) -> SubsonicLyricsRequest {
            SubsonicLyricsRequest(
                itemID: world.track.id, source: LibrarySourceID(accountID: world.accountID, musicConnection: subsonic),
                isEnabled: true, isOffline: false, networkRevision: 0, lrclib: song)
        }
        await loader.load(request(try world.song), connection: subsonic)
        #expect(meanwhile == NowPlayingLyricsLoader.State.none)
        #expect(loader.lyrics?.timing == .word)
        await loader.load(request(nil), connection: subsonic)
        #expect(loader.state == .none)
        #expect(world.server.requests.count == 1)
    }

    private var connection: JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "https://music.example.test")!, authorization: "test-token", deviceId: "device",
            userId: "user", isAllstarr: false)
    }

    private func request(
        _ world: LrclibWorld, lrclib: LrclibSong?, isOffline: Bool = false
    ) -> NowPlayingLyricsRequest {
        NowPlayingLyricsRequest(
            itemId: world.track.id,
            source: ItemFactsConnectionID(accountId: world.accountID, connection: connection, capabilities: nil),
            allstarrRich: false, isOffline: isOffline, lrclib: lrclib)
    }

    // MARK: Records

    private let lineTimed: [String: any Sendable] = [
        "duration": 60, "instrumental": false, "hasWordSync": false, "plainLyrics": "blue kettle\ngreen spoon",
        "syncedLyrics": "[00:01.00] blue kettle\n[00:04.00] green spoon",
    ]

    private var wordTimed: [String: any Sendable] {
        var record = lineTimed
        record["hasWordSync"] = true
        record["lyricsfile"] = """
            version: '1.0'
            lines:
            - text: blue kettle
              start_ms: 1000
              words:
              - text: 'blue '
                start_ms: 1000
              - text: kettle
                start_ms: 1500
            - text: green spoon
              start_ms: 4000
              words:
              - text: 'green '
                start_ms: 4000
              - text: spoon
                start_ms: 4500
            """
        return record
    }
}

/// LRCLIB's server, with recorded answers and a clock that only moves when told.
@MainActor
final class LrclibServer {
    enum Answer: Sendable, CustomTestStringConvertible {
        case record([String: any Sendable])
        case json(String)
        case notFound
        case status(Int, retryAfter: String?)
        case page(Int)
        case failure(URLError)

        var testDescription: String {
            switch self {
            case .notFound: "not found"
            case .record: "record"
            default: "other"
            }
        }
    }

    var onRequest: @MainActor () -> Void = {}
    fileprivate let clock = LrclibClock()
    private(set) var requests: [URLRequest] = []
    private(set) var sleeps: [Double] = []
    private var answers: [Answer]

    init(answers: [Answer]) { self.answers = answers }

    func client(appID: String) -> LrclibClient {
        LrclibClient(
            transport: { try await self.answer($0) }, appID: appID, now: { [clock] in clock.now },
            sleep: { await self.sleep($0) }, random: { $0.upperBound })
    }

    func sleep(_ seconds: Double) {
        sleeps.append(seconds)
        clock.advance(by: seconds)
    }

    private func answer(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        onRequest()
        guard !answers.isEmpty else { throw URLError(.badServerResponse) }
        switch answers.removeFirst() {
        case .record(let record): return try response(200, JSONSerialization.data(withJSONObject: record), to: request)
        case .json(let text): return try response(200, Data(text.utf8), to: request)
        case .notFound:
            return try response(404, Data(#"{"statusCode":404,"name":"TrackNotFound"}"#.utf8), to: request)
        case .status(let status, let retryAfter):
            return try response(
                status, Data("{}".utf8), headers: retryAfter.map { ["Retry-After": $0] } ?? [:], to: request)
        case .page(let status):
            return try response(
                status, Data("<html></html>".utf8), headers: ["Content-Type": "text/html"], to: request)
        case .failure(let error): throw error
        }
    }

    private func response(
        _ status: Int, _ body: Data, headers: [String: String] = [:], to request: URLRequest
    ) throws -> (Data, HTTPURLResponse) {
        let all = ["Content-Type": "application/json"].merging(headers) { $1 }
        let url = try #require(request.url)
        return (
            body, try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: all))
        )
    }
}

/// One device that uses LRCLIB, with folders of its own.
@MainActor
final class LrclibWorld {
    let accountID = UUID()
    let track = PlayableTrack(
        id: "song", title: "Kettle + Spoon & Co", artist: "Nobody", album: "Kitchen", duration: 60.2)
    let song: LrclibSong
    let server: LrclibServer
    let lrclib: LrclibLyrics
    let downloads: SavedPageStore
    let connection = LrclibConnection()
    private let client: LrclibClient
    private let cache: ResponseCache
    private let defaults: UserDefaults
    private let folder = FileManager.default.temporaryDirectory.appending(path: "lrclib-\(UUID().uuidString)")
    private let defaultsName = "lrclib-\(UUID().uuidString)"

    init(answers: [LrclibServer.Answer], isOn: Bool = true, appID: String = "") throws {
        song = try #require(LrclibSong(track, accountID: accountID))
        server = LrclibServer(answers: answers)
        client = server.client(appID: appID)
        cache = ResponseCache(directory: folder.appending(path: "cache"))
        downloads = SavedPageStore(directory: folder.appending(path: "pages"))
        defaults = try #require(UserDefaults(suiteName: defaultsName))
        if isOn { defaults.set(true, forKey: "lyrics.lrclib") }
        lrclib = Self.device(client, server, cache, downloads, defaults, connection)
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
        UserDefaults.standard.removePersistentDomain(forName: defaultsName)
    }

    /// The same device with nothing in memory.
    func relaunched() -> LrclibLyrics { Self.device(client, server, cache, downloads, defaults, connection) }

    private static func device(
        _ client: LrclibClient, _ server: LrclibServer, _ cache: ResponseCache, _ downloads: SavedPageStore,
        _ defaults: UserDefaults, _ connection: LrclibConnection
    ) -> LrclibLyrics {
        LrclibLyrics(
            client: client, cache: cache, downloads: downloads, defaults: defaults,
            mayAsk: { connection.isAllowed }, sleep: { await server.sleep($0) })
    }

    /// What the page shows, one after the other.
    @discardableResult
    func play(own: Lyrics?, isDownloaded: Bool = false, with lrclib: LrclibLyrics? = nil) async -> [Lyrics?] {
        var shown: [Lyrics?] = []
        await (lrclib ?? self.lrclib).complete(own, for: song, isDownloaded: isDownloaded) { shown.append($0) }
        return shown
    }

    func downloadedLyrics() async -> Lyrics? {
        await DownloadedLyrics.lyrics(itemId: track.id, accountId: accountID, store: downloads)
    }
}

@MainActor
final class LrclibConnection {
    var isAllowed = true
}

private final class LrclibClock: Sendable {
    private let time = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
    var now: Date { time.withLock { $0 } }
    func advance(by seconds: Double) { time.withLock { $0 += seconds } }
}
