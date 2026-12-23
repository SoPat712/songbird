import Foundation
import Persistence
import ServerKit
import SongbirdModels
import SubsonicAPI
import Synchronization
import Testing

@testable import Player

/// What a queue of downloads does when the server, the sign-in, the address or a song changes under it.
@Suite(.patientLimit)
struct DownloadTroubleTests {
    // MARK: The server

    /// One dropped connection used to fail a whole queue on a Subsonic server, song after song.
    @Test(arguments: [URLError.Code.networkConnectionLost, .timedOut, .cannotConnectToHost])
    func aSubsonicServerOutOfReachLeavesTheQueueWaiting(code: URLError.Code) async throws {
        let fixture = try TroubleFixture()
        defer { fixture.cleanUp() }
        await fixture.activate(subsonic: { _ in throw URLError(code) })
        await fixture.enqueue(songs: 3)

        let records = try fixture.records()
        #expect(await fixture.transport.requests.isEmpty)
        #expect(records.count == 3)
        #expect(records.allSatisfy { $0.state == "queued" && $0.attempts == 0 })
    }

    /// A restarting server is away for longer than three quick tries take.
    @Test(arguments: [502, 503, 504])
    func aRestartingServerIsGivenTime(status: Int) async throws {
        let fixture = try TroubleFixture(retryInterval: 2)
        defer { fixture.cleanUp() }
        await fixture.activateJellyfin()
        await fixture.enqueue()
        let first = try #require(await fixture.transport.requests.first)
        let asked = Date()
        await fixture.emit(.refused(first.id, status: status, retryAfter: nil))

        let waiting = try #require(fixture.records().first)
        #expect(waiting.state == "queued")
        #expect(try #require(waiting.retryAt).timeIntervalSince(asked) > 25)
    }

    // MARK: The sign-in

    @Test func aRefusedSignInKeepsEverySongAndGoesOnAfterSigningIn() async throws {
        let fixture = try TroubleFixture()
        defer { fixture.cleanUp() }
        await fixture.activateJellyfin()
        await fixture.enqueue(songs: 5)
        let running = await fixture.transport.requests
        #expect(running.count == DownloadEngine.transferLimit)
        for request in running { await fixture.emit(.refused(request.id, status: 401, retryAfter: nil)) }

        #expect(await fixture.transport.requests.count == running.count)
        #expect(await fixture.snapshots.latest?.hold == .needsSignIn)
        #expect(try fixture.records().allSatisfy { $0.state == "queued" && $0.attempts == 0 })

        await fixture.activateJellyfin(authorization: "new-authorization")
        #expect(await fixture.snapshots.latest?.hold == nil)
        #expect(await fixture.transport.requests.count == running.count + DownloadEngine.transferLimit)
    }

    @Test func aSubsonicSignInTurnedDownKeepsEverySong() async throws {
        let fixture = try TroubleFixture()
        defer { fixture.cleanUp() }
        await fixture.activate(subsonic: { _ in
            #"{"subsonic-response":{"status":"failed","version":"1.16.1","error":{"code":40,"message":"Wrong"}}}"#
        })
        await fixture.enqueue(songs: 3)
        #expect(await fixture.transport.requests.isEmpty)
        #expect(await fixture.snapshots.latest?.hold == .needsSignIn)
        #expect(try fixture.records().allSatisfy { $0.state == "queued" && $0.attempts == 0 })
    }

    // MARK: The song

    /// The bytes already here are the old recording's, so a correction starts the song over.
    @Test func aCorrectedRecordingStartsARunningDownloadOver() async throws {
        let fixture = try TroubleFixture()
        defer { fixture.cleanUp() }
        await fixture.activateJellyfin()
        await fixture.enqueue()
        let first = try #require(await fixture.transport.requests.first)

        await fixture.engine.replaceRecording(accountId: fixture.accountId, itemId: "song-1")
        #expect(await fixture.transport.cancelled == [first.id])
        let requests = await fixture.transport.requests
        #expect(requests.count == 2)
        #expect(requests.last?.resumeData == nil)
        #expect(try fixture.records().first?.state == "downloading")
    }

    /// Removing a song and downloading it at another quality while its link was being asked for used to bring the first
    /// quality back.
    @Test func aSongAddedAgainAtAnotherQualityComesAtThatQuality() async throws {
        let fixture = try TroubleFixture(resolvesDownloads: true)
        defer { fixture.cleanUp() }
        await fixture.server.holdNext()
        await fixture.activateAllstarr(at: fixture.home.address)
        async let first: Void = fixture.enqueue(quality: .small)
        await fixture.server.held()

        await fixture.engine.removeCollection(accountId: fixture.accountId, id: "songs", kind: "songs")
        await fixture.enqueue(quality: .original)
        await fixture.server.release()
        await first

        #expect(await fixture.server.tiers.last == "original")
        #expect(try fixture.records().map(\.quality) == ["original"])
        #expect(await fixture.transport.requests.count == 1)
    }

    /// A smaller copy isn't always an MP3: a server may send an M4A that is small enough as it is.
    @Test func aConvertedDownloadIsNamedAfterWhatArrived() async throws {
        let fixture = try TroubleFixture()
        defer { fixture.cleanUp() }
        await fixture.activateJellyfin()
        await fixture.enqueue(quality: .high)
        let first = try #require(await fixture.transport.requests.first)
        let file = fixture.directory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 100).write(to: file)
        await fixture.emit(.completed(first.id, file: file, bytes: 100, contentType: "audio/mp4"))
        #expect(try fixture.records().first?.path?.hasSuffix(".m4a") == true)
    }

    // MARK: The address

    @Test func aLinkFromTheHomeAddressIsAskedForAgainAway() async throws {
        let fixture = try TroubleFixture(resolvesDownloads: true)
        defer { fixture.cleanUp() }
        await fixture.activateAllstarr(at: fixture.home.address)
        await fixture.enqueue()
        let first = try #require(await fixture.transport.requests.first)
        await fixture.engine.networkChanged(connected: false, cellular: false)
        await fixture.emit(.failed(first.id, resumeData: nil, retryable: true))

        await fixture.activateAllstarr(at: fixture.away.address)
        await fixture.engine.networkChanged(connected: true, cellular: false)
        await fixture.engine.setServerReachable(true, accountId: fixture.accountId)
        let second = try #require(await fixture.transport.requests.last)
        #expect(await fixture.transport.requests.count == 2)
        #expect(second.request.url?.host() == fixture.away.address.host())
    }

    // MARK: The app

    /// iOS cancels the transfers of an app that is swiped away. They were left as failed.
    @Test func aTransferCancelledByTheSystemGoesAgain() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "cancelled \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = try BackgroundDownloadTransport(directory: directory, configuration: { .ephemeral })
        let (events, continuation) = AsyncStream.makeStream(of: DownloadTransportEvent.self)
        await transport.setHandler { continuation.yield($0) }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let id = DownloadTaskID(accountId: UUID(), itemId: "song")
        await transport.setSecurityPolicy(TransportSecurityPolicy(), for: id.accountId)
        let task = session.downloadTask(with: try #require(URL(string: "https://music.example.com/audio")))
        task.taskDescription = id.description
        transport.urlSession(session, task: task, didCompleteWithError: URLError(.cancelled))

        var iterator = events.makeAsyncIterator()
        guard case .stalled(let stalled, _)? = await iterator.next() else {
            Issue.record("Expected the song to go again")
            return
        }
        #expect(stalled == id)
    }

    @Test func filesNobodyRecordedAreClearedAtTheNextStart() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "leftovers \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let incoming = directory.appending(path: ".incoming", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: incoming.appending(path: "left"))
        _ = try BackgroundDownloadTransport(directory: directory, configuration: { .ephemeral })
        #expect(try FileManager.default.contentsOfDirectory(atPath: incoming.path(percentEncoded: false)).isEmpty)
    }

    // MARK: The playlist

    /// A song that is in a playlist twice is downloaded once; the menu then offered the download for good.
    @Test func aPlaylistWithASongTwiceIsHeldWhole() {
        func collection(subtitle: String) -> DownloadCollection {
            DownloadCollection(
                itemId: "playlist", kind: .playlist, title: "Playlist", subtitle: subtitle, artworkURL: nil,
                tracks: ["a", "b"].map { PlayableTrack(id: $0, title: $0, artist: "Artist") }, bytes: 0)
        }
        let held = collection(subtitle: DownloadEngine.playlistSubtitle(songCount: 3))
        #expect(held.holdsPlaylist(songCount: 3))
        #expect(held.holdsPlaylist(songCount: 2))
        #expect(!held.holdsPlaylist(songCount: 4))
    }
}

private struct TroubleFixture: Sendable {
    let accountId = UUID()
    let database: AppDatabase
    let directory: URL
    let transport = TroubleTransport()
    let engine: DownloadEngine
    let snapshots = TroubleSnapshots()
    let server: LinkServer
    /// The same Allstarr server at its two addresses.
    let home: ServerTestSession
    let away: ServerTestSession

    init(retryInterval: TimeInterval = 0, resolvesDownloads: Bool = false) throws {
        let database = try AppDatabase.makeInMemory()
        self.database = database
        if resolvesDownloads {
            try database.setSetting(
                AllstarrCapabilities(serverVersion: "2", apiVersion: 2, features: ["resumableDownloads": true]),
                forKey: "allstarrCapabilities.\(accountId.uuidString)")
        }
        directory = FileManager.default.temporaryDirectory
            .appending(path: "download trouble \(UUID().uuidString)", directoryHint: .isDirectory)
        let server = LinkServer()
        self.server = server
        let reply: @Sendable (URLRequest) async throws -> (HTTPURLResponse, Data) = { request in
            let tier = try playbackResolveBody(request).tier
            await server.asked(tier: tier)
            let host = request.url?.host() ?? ""
            let answer = playbackResolveAnswer(link: "https://\(host)/allstarr/v1/stream/\(tier)")
            return try playbackResolveResponse(request, body: answer, status: 200)
        }
        home = ServerTestSession(reply: reply)
        away = ServerTestSession(reply: reply)
        engine = DownloadEngine(
            directory: directory, database: { database }, transport: transport, retryInterval: retryInterval,
            progressInterval: .zero, resolveSession: home.session)
    }

    func activateJellyfin(authorization: String = "test-authorization") async {
        let snapshots = snapshots
        await engine.observe { await snapshots.keep($0) }
        await engine.activate(
            accountId: accountId,
            connection: JellyfinConnection(
                baseURL: URL(string: "https://music.example.test")!, authorization: authorization,
                deviceId: "device", userId: "user", isAllstarr: false))
    }

    func activateAllstarr(at address: URL) async {
        await engine.activate(
            accountId: accountId,
            connection: JellyfinConnection(
                baseURL: address, authorization: "test-authorization", deviceId: "device", userId: "user",
                isAllstarr: true))
    }

    func activate(subsonic answer: @escaping @Sendable (URLRequest) throws -> String) async {
        let snapshots = snapshots
        await engine.observe { await snapshots.keep($0) }
        let connection = SubsonicConnection(
            baseURL: URL(string: "https://music.example.test")!, username: "listener",
            credentials: .password("fixture"),
            transport: ScriptedSubsonicTransport(answer: answer))
        await engine.activate(
            accountId: accountId, musicConnection: MusicAccountConnection(connection, deviceId: "device"))
    }

    func enqueue(quality: DownloadQuality = .original, songs: Int = 1) async {
        let tracks = (1...songs).map {
            PlayableTrack(id: "song-\($0)", title: "Song", artist: "Artist", container: "flac")
        }
        let collection = DownloadCollectionRecord(
            accountId: accountId, id: "songs", kind: "songs", title: "Songs", subtitle: "Artist",
            itemIds: tracks.map(\.id))
        await engine.enqueue(tracks, collection: collection, quality: quality)
    }

    func emit(_ event: DownloadTransportEvent) async { await transport.emit(event) }

    func records() throws -> [DownloadRecord] { try database.downloadRecords(accountId: accountId) }
    func cleanUp() { try? FileManager.default.removeItem(at: directory) }
}

/// Counts what is asked for and can keep one question waiting.
private actor LinkServer {
    private(set) var tiers: [String] = []
    private var holds = false
    private var isHolding = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var question: CheckedContinuation<Void, Never>?

    func holdNext() { holds = true }

    func asked(tier: String) async {
        tiers.append(tier)
        guard holds else { return }
        holds = false
        isHolding = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
        await withCheckedContinuation { question = $0 }
    }

    func held() async {
        if !isHolding { await withCheckedContinuation { waiters.append($0) } }
    }

    func release() {
        question?.resume()
        question = nil
    }
}

private actor TroubleSnapshots {
    private(set) var latest: DownloadSnapshot?
    func keep(_ snapshot: DownloadSnapshot) { latest = snapshot }
}

private struct ScriptedSubsonicTransport: HTTPTransport {
    let answer: @Sendable (URLRequest) throws -> String

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let body = try answer(request)
        guard let url = request.url,
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { throw URLError(.badServerResponse) }
        return (Data(body.utf8), response)
    }
}

private actor TroubleTransport: DownloadTransport {
    struct Request: Sendable {
        let request: URLRequest
        let id: DownloadTaskID
        let resumeData: Data?
    }

    private var handler: (@Sendable (DownloadTransportEvent) async -> Void)?
    private(set) var requests: [Request] = []
    private(set) var cancelled: [DownloadTaskID] = []

    func setHandler(_ handler: @escaping @Sendable (DownloadTransportEvent) async -> Void) async {
        self.handler = handler
    }
    func restore() async -> [DownloadTaskID] { [] }
    func start(_ request: URLRequest, id: DownloadTaskID, resumeData: Data?) async {
        requests.append(Request(request: request, id: id, resumeData: resumeData))
    }
    func cancel(_ id: DownloadTaskID) async -> Data? {
        cancelled.append(id)
        return Data([1])
    }
    func setSuspended(_ suspended: Bool) async {}
    /// Ends like a batch from iOS, which the engine answers once the next songs have started.
    func emit(_ event: DownloadTransportEvent) async {
        await handler?(event)
        if case .progress = event { return }
        await handler?(.finishedBackgroundEvents)
    }
}
