import Foundation
import SongbirdModels
import Synchronization
import Testing

@testable import Persistence
@testable import Player
@testable import ServerKit

@Suite(.patientLimit)
struct DownloadResilienceTests {
    @Test func aDownloadWithoutANewByteForEveryCheckIsStalledOnce() {
        var watch = DownloadStallWatch(quietChecks: 4)
        #expect(watch.check([1: 100, 2: 0]).isEmpty)
        #expect(watch.check([1: 100, 2: 10]).isEmpty)
        #expect(watch.check([1: 100, 2: 20]).isEmpty)
        #expect(watch.check([1: 100, 2: 30]).isEmpty)
        #expect(watch.check([1: 100, 2: 40]) == [1])
        // Once reported, a stalled download is forgotten rather than reported again.
        #expect(watch.check([2: 50]).isEmpty)
    }

    @Test func aDownloadThatNeverGotAByteIsGivenTwiceAsLong() {
        var watch = DownloadStallWatch(quietChecks: 2)
        #expect(watch.idleChecks == 4)
        #expect(watch.check([1: 0]).isEmpty)
        #expect(watch.check([1: 0]).isEmpty)
        #expect(watch.check([1: 0]).isEmpty)
        #expect(watch.check([1: 0]).isEmpty)
        #expect(watch.check([1: 0]) == [1])
    }

    @Test func aStalledDownloadGoesAgainWithoutLosingATry() async throws {
        let fixture = try ResilienceDownloadFixture()
        defer { fixture.cleanUp() }
        await fixture.enqueue(quality: .original)
        var last = try #require(await fixture.transport.requests.first)
        // More stalls than a song has tries: each one is the line's doing, so the song is never given up on.
        for round in 1...5 {
            await fixture.transport.emit(.stalled(last.id, resumeData: nil))
            // The next try starts a moment later, from the queue's own timer.
            for _ in 0..<200 where await fixture.transport.requests.count < round + 1 {
                try await Task.sleep(for: .milliseconds(10))
            }
            last = try #require(await fixture.transport.requests.last)
        }
        #expect(await fixture.transport.requests.count == 6)
    }

    /// A long queue on a full phone used to fail song by song; it waits for room instead, and keeps every try.
    @Test func aFullPhoneHoldsTheQueueUntilThereIsRoom() async throws {
        let free = FreeSpace(50_000_000)
        let fixture = try ResilienceDownloadFixture(free: free)
        defer { fixture.cleanUp() }
        let snapshots = HeldSnapshots()
        await fixture.engine.observe { await snapshots.keep($0) }
        await fixture.enqueue(quality: .original)
        #expect(await fixture.transport.requests.isEmpty)
        #expect(await snapshots.latest?.hold == .needsSpace)
        let waiting = try #require(fixture.database.downloadRecords(accountId: fixture.accountId).first)
        #expect(waiting.state == "queued")
        #expect(waiting.attempts == 0)

        free.set(5_000_000_000)
        await fixture.engine.networkChanged(connected: true, cellular: false)
        #expect(await fixture.transport.requests.count == 1)
        #expect(await snapshots.latest?.hold == nil)
    }

    /// A volume that says nothing about its room holds nothing up.
    @Test func anUnknownAmountOfRoomDoesNotHoldTheQueue() async throws {
        let fixture = try ResilienceDownloadFixture(free: FreeSpace(nil))
        defer { fixture.cleanUp() }
        await fixture.enqueue(quality: .original)
        #expect(await fixture.transport.requests.count == 1)
    }

    @Test func downloadsKeptToWiFiSayWhatTheyWaitFor() async throws {
        let fixture = try ResilienceDownloadFixture()
        defer { fixture.cleanUp() }
        let snapshots = HeldSnapshots()
        await fixture.engine.observe { await snapshots.keep($0) }
        await fixture.engine.networkChanged(connected: true, cellular: true)
        await fixture.enqueue(quality: .original)
        #expect(await fixture.transport.requests.isEmpty)
        #expect(await snapshots.latest?.hold == .needsWiFi)
        // Without any connection it is the server that is out of reach, not Wi-Fi that is missing.
        await fixture.engine.networkChanged(connected: false, cellular: false)
        #expect(await snapshots.latest?.hold == nil)
    }

    @Test func songsGivenUpOnAreTriedAgainTogether() async throws {
        let fixture = try ResilienceDownloadFixture()
        defer { fixture.cleanUp() }
        await fixture.enqueue(quality: .original)
        let first = try #require(await fixture.transport.requests.first)
        await fixture.transport.emit(.failed(first.id, resumeData: nil, retryable: false))
        #expect(try fixture.database.downloadRecords(accountId: fixture.accountId).first?.state == "failed")

        await fixture.engine.retryFailed(accountId: fixture.accountId)
        #expect(await fixture.transport.requests.count == 2)
        let again = try #require(fixture.database.downloadRecords(accountId: fixture.accountId).first)
        #expect(again.state == "downloading")
        #expect(again.attempts == 1)
    }

    @Test func pausingStartsTheCountAgain() {
        var watch = DownloadStallWatch(quietChecks: 2)
        _ = watch.check([1: 5])
        _ = watch.check([1: 5])
        // Not running for one check, as while suspended: the count starts over.
        _ = watch.check([:])
        #expect(watch.check([1: 5]).isEmpty)
        #expect(watch.check([1: 5]).isEmpty)
        watch.reset()
        #expect(watch.check([1: 5]).isEmpty)
        #expect(watch.check([1: 5]).isEmpty)
        #expect(watch.check([1: 5]) == [1])
    }

    @Test func onlyAPropertyListCanBeResumeData() throws {
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["NSURLSessionResumeBytesReceived": 1_024], format: .binary, options: 0
        )
        #expect(BackgroundDownloadTransport.isResumeData(plist))
        #expect(!BackgroundDownloadTransport.isResumeData(Data("invalid opaque resume blob".utf8)))
        #expect(!BackgroundDownloadTransport.isResumeData(Data()))
    }

    @Test(arguments: [DownloadQuality.high, .normal, .original])
    func retriesKeepTheSameURLAndResumeData(quality: DownloadQuality) async throws {
        let fixture = try ResilienceDownloadFixture()
        defer { fixture.cleanUp() }
        await fixture.enqueue(quality: quality)
        let first = try #require(await fixture.transport.requests.first)
        let url = try #require(first.request.url)
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        if quality == .original {
            #expect(query.contains(URLQueryItem(name: "static", value: "true")))
            #expect(!query.contains { $0.name == "playSessionId" })
        } else {
            #expect(query.contains(URLQueryItem(name: "static", value: "false")))
            #expect(query.contains { $0.name == "playSessionId" && $0.value?.isEmpty == false })
        }
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["NSURLSessionResumeBytesReceived": 1_024], format: .binary, options: 0
        )
        await fixture.engine.networkChanged(connected: false, cellular: false)
        await fixture.transport.emit(.failed(first.id, resumeData: data, retryable: true))
        await fixture.engine.networkChanged(connected: true, cellular: false)

        let requests = await fixture.transport.requests
        #expect(requests.count == 2)
        let second = try #require(requests.last)
        #expect(first.id != second.id)
        #expect(second.request.url == url)
        #expect(second.resumeData == data)
        #expect(
            second.request.value(forHTTPHeaderField: "Authorization")
                == first.request.value(forHTTPHeaderField: "Authorization"))
        #expect(second.request.allowsCellularAccess == first.request.allowsCellularAccess)
        #expect(second.request.allowsExpensiveNetworkAccess == first.request.allowsExpensiveNetworkAccess)
        await fixture.engine.removeAll(accountId: fixture.accountId)
    }

    @Test(arguments: [false, true])
    func suppressedProgressBytesStillRefundTheAttempt(timeThrottled: Bool) async throws {
        let fixture = try ResilienceDownloadFixture(progressInterval: timeThrottled ? .seconds(3_600) : .zero)
        defer { fixture.cleanUp() }
        await fixture.enqueue(quality: .original)
        let first = try #require(await fixture.transport.requests.first)
        let refundBytes = DownloadEngine.progressRefundBytes
        let expected: Int64 = timeThrottled ? refundBytes : 128 * 1_048_576
        await fixture.transport.emit(.progress(first.id, bytes: 1, expected: expected))
        let published = try #require(fixture.database.downloadRecords(accountId: fixture.accountId).first)
        #expect(published.bytes == 1)
        // These callbacks bring enough new bytes for a refund, but neither is published or saved.
        await fixture.transport.emit(.progress(first.id, bytes: 1 + refundBytes / 2, expected: expected))
        await fixture.transport.emit(.progress(first.id, bytes: 1 + refundBytes, expected: expected))
        let throttled = try #require(fixture.database.downloadRecords(accountId: fixture.accountId).first)
        #expect(throttled.bytes == published.bytes)
        #expect(throttled.progress == published.progress)
        await fixture.engine.networkChanged(connected: false, cellular: false)
        await fixture.transport.emit(.failed(first.id, resumeData: Data([1]), retryable: true))

        let refunded = try #require(fixture.database.downloadRecords(accountId: fixture.accountId).first)
        #expect(refunded.state == "queued")
        #expect(refunded.attempts == 0)

        // A resumed try with no new bytes cannot earn another refund for the previous try's bytes.
        await fixture.engine.networkChanged(connected: true, cellular: false)
        let second = try #require(await fixture.transport.requests.last)
        #expect(second.id != first.id)
        await fixture.engine.networkChanged(connected: false, cellular: false)
        await fixture.transport.emit(.failed(second.id, resumeData: Data([2]), retryable: true))
        let unproductive = try #require(fixture.database.downloadRecords(accountId: fixture.accountId).first)
        #expect(unproductive.state == "queued")
        #expect(unproductive.attempts == 1)
        await fixture.engine.removeAll(accountId: fixture.accountId)
    }

    /// On a server that converts downloads into whole files, a try that was cut short fetches the link it already
    /// has: only the same link can continue the bytes on the phone.
    @Test func aRetryFetchesTheSameSignedLinkWithItsResumeData() async throws {
        let fixture = try ResolvedDownloadFixture { call in
            (200, playbackResolveAnswer(link: "https://media.example.test/allstarr/v1/stream/token-\(call)"))
        }
        defer { fixture.cleanUp() }
        await fixture.enqueue(quality: .small)
        let first = try #require(await fixture.transport.requests.first)
        #expect(first.request.url?.absoluteString == "https://media.example.test/allstarr/v1/stream/token-1")
        #expect(first.request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(fixture.asked.all == [PlaybackResolveBody(trackId: "song-1", tier: "low", purpose: "download")])
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["NSURLSessionResumeBytesReceived": 1_024], format: .binary, options: 0
        )
        await fixture.engine.networkChanged(connected: false, cellular: false)
        await fixture.transport.emit(.failed(first.id, resumeData: data, retryable: true))
        await fixture.engine.networkChanged(connected: true, cellular: false)

        let requests = await fixture.transport.requests
        #expect(requests.count == 2)
        let second = try #require(requests.last)
        #expect(second.request.url == first.request.url)
        #expect(second.resumeData == data)
        #expect(fixture.asked.all.count == 1)
        await fixture.engine.removeAll(accountId: fixture.accountId)
    }

    /// A link about to run out is asked for again. A song from a service can then come from another copy, which
    /// can't continue the bytes of the first; the same copy can.
    @Test(arguments: [true, false])
    func aNewLinkContinuesOnlyTheSameCopy(sameCopy: Bool) async throws {
        let fixture = try ResolvedDownloadFixture { call in
            (
                200,
                playbackResolveAnswer(
                    link: "https://media.example.test/allstarr/v1/stream/token-\(call)",
                    cacheKey: sameCopy ? "copy" : "copy-\(call)",
                    // Shorter than the margin a link is renewed with.
                    expiresIn: call == 1 ? 30 : 12 * 3_600
                )
            )
        }
        defer { fixture.cleanUp() }
        await fixture.enqueue(quality: .normal)
        let first = try #require(await fixture.transport.requests.first)
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["NSURLSessionResumeBytesReceived": 1_024], format: .binary, options: 0
        )
        await fixture.engine.networkChanged(connected: false, cellular: false)
        await fixture.transport.emit(.failed(first.id, resumeData: data, retryable: true))
        await fixture.engine.networkChanged(connected: true, cellular: false)

        let second = try #require(await fixture.transport.requests.last)
        #expect(await fixture.transport.requests.count == 2)
        #expect(second.request.url?.absoluteString == "https://media.example.test/allstarr/v1/stream/token-2")
        #expect(fixture.asked.all.count == 2)
        #expect(second.resumeData == (sameCopy ? data : nil))
        await fixture.engine.removeAll(accountId: fixture.accountId)
    }

    @Test func aLinkTheServerNoLongerAnswersIsAskedForAgain() async throws {
        let fixture = try ResolvedDownloadFixture { call in
            (200, playbackResolveAnswer(link: "https://media.example.test/allstarr/v1/stream/token-\(call)"))
        }
        defer { fixture.cleanUp() }
        await fixture.enqueue(quality: .original)
        let first = try #require(await fixture.transport.requests.first)
        #expect(fixture.asked.all.first?.tier == "original")
        await fixture.engine.networkChanged(connected: false, cellular: false)
        await fixture.transport.emit(.refused(first.id, status: 404, retryAfter: nil))
        let waiting = try #require(fixture.database.downloadRecords(accountId: fixture.accountId).first)
        #expect(waiting.state == "queued" && waiting.attempts == 1)
        await fixture.engine.networkChanged(connected: true, cellular: false)

        let second = try #require(await fixture.transport.requests.last)
        #expect(await fixture.transport.requests.count == 2)
        #expect(second.request.url?.absoluteString == "https://media.example.test/allstarr/v1/stream/token-2")
        #expect(second.resumeData == nil)
        #expect(fixture.asked.all.count == 2)
        await fixture.engine.removeAll(accountId: fixture.accountId)
    }

    /// The server converts two songs at a time and answers a third with a wait.
    @Test func aBusyConversionWaitsOnTheSameLinkWithoutCountingATry() async throws {
        let fixture = try ResolvedDownloadFixture { call in
            (200, playbackResolveAnswer(link: "https://media.example.test/allstarr/v1/stream/token-\(call)"))
        }
        defer { fixture.cleanUp() }
        await fixture.enqueue(quality: .smallest)
        let first = try #require(await fixture.transport.requests.first)
        #expect(fixture.asked.all.first?.tier == "lowest")
        let asked = Date()

        await fixture.transport.emit(.refused(first.id, status: 503, retryAfter: 20))

        let waiting = try #require(fixture.database.downloadRecords(accountId: fixture.accountId).first)
        #expect(waiting.state == "queued" && waiting.attempts == 0)
        let wait = try #require(waiting.retryAt).timeIntervalSince(asked)
        #expect(wait > 19 && wait < 22)
        #expect(await fixture.transport.requests.count == 1)
        #expect(fixture.asked.all.count == 1)
        await fixture.engine.removeAll(accountId: fixture.accountId)
    }

    /// A server that is restarting can't give a link. That says nothing about the songs, so none of them fails,
    /// and the rest of the queue isn't asked about one by one.
    @Test func aServerThatCannotGiveALinkLeavesTheQueueWaiting() async throws {
        let fixture = try ResolvedDownloadFixture(retryInterval: 60) { _ in
            (503, #"{"code":"unavailable","error":"Restarting"}"#)
        }
        defer { fixture.cleanUp() }
        await fixture.enqueue(quality: .small, songs: 3)

        #expect(await fixture.transport.requests.isEmpty)
        #expect(fixture.asked.all.count == 1)
        let records = try fixture.database.downloadRecords(accountId: fixture.accountId)
        #expect(records.count == 3)
        #expect(records.allSatisfy { $0.state == "queued" && $0.attempts == 0 })
        #expect(records.filter { $0.retryAt != nil }.count == 1)
        await fixture.engine.removeAll(accountId: fixture.accountId)
    }

    /// A song the server doesn't have fails at once, as it does on the stream route.
    @Test func aSongTheServerCannotResolveFails() async throws {
        let fixture = try ResolvedDownloadFixture { _ in (404, #"{"code":"not_found","error":"No such track"}"#) }
        defer { fixture.cleanUp() }
        await fixture.enqueue(quality: .small)

        #expect(await fixture.transport.requests.isEmpty)
        #expect(try fixture.database.downloadRecords(accountId: fixture.accountId).first?.state == "failed")
        await fixture.engine.removeAll(accountId: fixture.accountId)
    }

    /// The server's converted copies are AAC where the stream route's are MP3; the file is named by what arrived,
    /// since that name is how the player knows what it is opening.
    @Test func aFinishedFileIsNamedByWhatTheServerSent() async throws {
        #expect(DownloadEngine.container(forContentType: "audio/aac") == "aac")
        #expect(DownloadEngine.container(forContentType: "Audio/MPEG; charset=binary") == "mp3")
        #expect(DownloadEngine.container(forContentType: "audio/flac") == "flac")
        #expect(DownloadEngine.container(forContentType: "application/octet-stream") == nil)
        #expect(DownloadEngine.container(forContentType: nil) == nil)

        let fixture = try ResolvedDownloadFixture { call in
            (200, playbackResolveAnswer(link: "https://media.example.test/allstarr/v1/stream/token-\(call)"))
        }
        defer { fixture.cleanUp() }
        await fixture.enqueue(quality: .small, songs: 2)
        let requests = await fixture.transport.requests
        #expect(requests.count == 2)
        // One answer names its media type; the other leaves it out, and the link's promise stands in.
        for (request, contentType) in zip(requests, ["audio/aac", nil]) {
            let file = fixture.directory.appending(path: UUID().uuidString)
            try Data(repeating: 1, count: 32).write(to: file)
            await fixture.transport.emit(.completed(request.id, file: file, bytes: 32, contentType: contentType))
        }

        let records = try fixture.database.downloadRecords(accountId: fixture.accountId)
        #expect(records.count == 2)
        #expect(records.allSatisfy { $0.state == "downloaded" && $0.path?.hasSuffix(".aac") == true })
        await fixture.engine.removeAll(accountId: fixture.accountId)
    }

    /// A link's request can't be asked about by its song later, so the service it names is noted when the file is here.
    @Test func aFinishedFileFromALinkKeepsTheServiceItCameFrom() async throws {
        let fixture = try ResolvedDownloadFixture { call in
            (
                200,
                playbackResolveAnswer(
                    link: "https://media.example.test/allstarr/v1/stream/token-\(call)", provider: "chosen")
            )
        }
        defer { fixture.cleanUp() }
        let account = Account(
            id: fixture.accountId, serverId: "server", serverName: "Music", userId: "user", userName: "user",
            addresses: [fixture.server.address], isAllstarr: true)
        try await fixture.database.writer.write { db in try account.insert(db) }
        let facts = await ItemFactsStore(database: fixture.database, accountId: fixture.accountId)
        await facts.setCurrentItem("ext-one-song-1")
        await fixture.enqueue(quality: .small, ids: ["ext-one-song-1", "library-song"])
        let requests = await fixture.transport.requests
        #expect(requests.count == 2)
        for request in requests {
            let file = fixture.directory.appending(path: UUID().uuidString)
            try Data(repeating: 1, count: 32).write(to: file)
            await fixture.transport.emit(.completed(request.id, file: file, bytes: 32, contentType: "audio/aac"))
        }

        let noted = try await fixture.database.songOrigins(accountId: fixture.accountId)
        #expect(noted.mapValues(\.id) == ["ext-one-song-1": "chosen"])
        // The song that plays is not from that file. Its next play is.
        #expect(await facts.currentOrigin == nil)
        await facts.setCurrentItem("ext-one-song-1")
        #expect(await facts.currentOrigin?.id == "chosen")
        await fixture.engine.removeAll(accountId: fixture.accountId)
    }

    @Test func aDownloadThatStopsReceivingPartwayIsStoppedAndOfferedForAnotherTry() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "download stall \(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = try BackgroundDownloadTransport(
            directory: directory,
            configuration: {
                let configuration = URLSessionConfiguration.ephemeral
                configuration.protocolClasses = [StallingDownloadProtocol.self]
                return configuration
            },
            stallCheckInterval: .milliseconds(20), stallChecks: 2
        )
        let id = DownloadTaskID(accountId: UUID(), itemId: "song")
        await transport.setSecurityPolicy(TransportSecurityPolicy(), for: id.accountId)
        let (events, continuation) = AsyncStream.makeStream(of: DownloadTransportEvent.self)
        defer { continuation.finish() }
        await transport.setHandler { event in continuation.yield(event) }
        let url = try #require(URL(string: "https://music.example.test/Audio/song/stream"))
        await transport.start(URLRequest(url: url), id: id, resumeData: nil)

        var iterator = events.makeAsyncIterator()
        while let event = await iterator.next() {
            if case .progress = event { continue }
            guard case .stalled(let stalled, _) = event else {
                Issue.record("Expected the stalled download to be stopped so it can be tried again")
                return
            }
            #expect(stalled == id)
            return
        }
        Issue.record("Expected an event for the stalled download")
    }
}

/// How much room the phone has left, as a test sets it; nil is a volume that doesn't say.
private final class FreeSpace: Sendable {
    private let bytes: Mutex<Int64?>
    init(_ bytes: Int64?) { self.bytes = Mutex(bytes) }
    var value: Int64? { bytes.withLock { $0 } }
    func set(_ bytes: Int64?) { self.bytes.withLock { $0 = bytes } }
}

private actor HeldSnapshots {
    var latest: DownloadSnapshot?
    func keep(_ snapshot: DownloadSnapshot) { latest = snapshot }
}

private struct ResilienceDownloadFixture: Sendable {
    let accountId = UUID()
    let database: AppDatabase
    let directory: URL
    let transport: ResilienceDownloadTransport
    let engine: DownloadEngine

    init(progressInterval: Duration = .zero, free: FreeSpace = FreeSpace(5_000_000_000)) throws {
        let database = try AppDatabase.makeInMemory()
        self.database = database
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "download resilience \(UUID().uuidString)", directoryHint: .isDirectory)
        self.directory = directory
        let transport = ResilienceDownloadTransport()
        self.transport = transport
        engine = DownloadEngine(
            directory: directory, database: { database }, transport: transport,
            retryInterval: 0, progressInterval: progressInterval,
            capacity: { _ in free.value.map { DownloadCapacity(total: 128_000_000_000, free: $0) } }
        )
    }

    func enqueue(quality: DownloadQuality) async {
        let connection = JellyfinConnection(
            baseURL: URL(string: "https://music.example.test")!, authorization: "test-authorization",
            deviceId: "device", userId: "user", isAllstarr: false
        )
        await engine.activate(accountId: accountId, connection: connection)
        let track = PlayableTrack(id: "song", title: "Song", artist: "Artist", container: "flac")
        let collection = DownloadCollectionRecord(
            accountId: accountId, id: "songs", kind: "songs", title: "Songs", subtitle: "Artist", itemIds: [track.id]
        )
        await engine.enqueue([track], collection: collection, quality: quality)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: directory) }
}

/// An Allstarr account whose server converts downloads into whole files, with a stand-in for its resolver.
private struct ResolvedDownloadFixture: Sendable {
    let accountId: UUID
    let database: AppDatabase
    let directory: URL
    let transport: ResilienceDownloadTransport
    let engine: DownloadEngine
    let server: ServerTestSession
    let asked: ResolveRequests

    /// - Parameter answer: The resolver's status and body for its nth request, counted from one.
    init(retryInterval: TimeInterval = 0, answer: @escaping @Sendable (Int) -> (Int, String)) throws {
        let accountId = UUID()
        self.accountId = accountId
        let database = try AppDatabase.makeInMemory()
        self.database = database
        // Where the account manager keeps what the server last announced.
        try database.setSetting(
            AllstarrCapabilities(serverVersion: "2", apiVersion: 2, features: ["resumableDownloads": true]),
            forKey: "allstarrCapabilities.\(accountId.uuidString)"
        )
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "resolved downloads \(UUID().uuidString)", directoryHint: .isDirectory)
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let transport = ResilienceDownloadTransport()
        self.transport = transport
        let asked = ResolveRequests()
        self.asked = asked
        let server = ServerTestSession { request in
            #expect(request.url?.path(percentEncoded: false).hasSuffix("/allstarr/v1/playback/resolve") == true)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "test-authorization")
            let sent = try playbackResolveBody(request)
            let (status, body) = answer(asked.record(sent))
            return try playbackResolveResponse(request, body: body, status: status)
        }
        self.server = server
        engine = DownloadEngine(
            directory: directory, database: { database }, transport: transport,
            retryInterval: retryInterval, progressInterval: .zero, resolveSession: server.session
        )
    }

    func enqueue(quality: DownloadQuality, songs: Int = 1, ids: [String]? = nil) async {
        let connection = JellyfinConnection(
            baseURL: server.address, authorization: "test-authorization",
            deviceId: "device", userId: "user", isAllstarr: true
        )
        await engine.activate(accountId: accountId, connection: connection)
        let tracks = (ids ?? (1...songs).map { "song-\($0)" }).map {
            PlayableTrack(id: $0, title: "Song", artist: "Artist", container: "flac")
        }
        let collection = DownloadCollectionRecord(
            accountId: accountId, id: "songs", kind: "songs", title: "Songs", subtitle: "Artist",
            itemIds: tracks.map(\.id)
        )
        await engine.enqueue(tracks, collection: collection, quality: quality)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: directory) }
}

/// What the stand-in resolver was asked, in order.
private final class ResolveRequests: Sendable {
    private let bodies = Mutex<[PlaybackResolveBody]>([])

    var all: [PlaybackResolveBody] { bodies.withLock { $0 } }

    /// Keeps a request and says how many there have been.
    func record(_ body: PlaybackResolveBody) -> Int {
        bodies.withLock {
            $0.append(body)
            return $0.count
        }
    }
}

private actor ResilienceDownloadTransport: DownloadTransport {
    struct Request: Sendable {
        let request: URLRequest
        let id: DownloadTaskID
        let resumeData: Data?
    }

    private var handler: (@Sendable (DownloadTransportEvent) async -> Void)?
    var requests: [Request] = []

    func setHandler(_ handler: @escaping @Sendable (DownloadTransportEvent) async -> Void) async {
        self.handler = handler
    }
    func restore() async -> [DownloadTaskID] { [] }
    func start(_ request: URLRequest, id: DownloadTaskID, resumeData: Data?) async {
        requests.append(Request(request: request, id: id, resumeData: resumeData))
    }
    func cancel(_ id: DownloadTaskID) async -> Data? { nil }
    func setSuspended(_ suspended: Bool) async {}
    /// Ends like a batch from iOS, which the engine answers once the next songs have started.
    func emit(_ event: DownloadTransportEvent) async {
        await handler?(event)
        if case .progress = event { return }
        await handler?(.finishedBackgroundEvents)
    }
}

/// Answers with the start of a file and then sends nothing more, like a server that stopped partway.
private final class StallingDownloadProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
            let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "1048576", "Content-Type": "audio/flac"]
            )
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(repeating: 1, count: 4_096))
    }

    override func stopLoading() {}
}
