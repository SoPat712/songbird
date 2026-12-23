import CryptoKit
import Foundation
import ServerKit
import SongbirdModels
import SubsonicAPI
import Synchronization
import Testing

@testable import Casting
@testable import Persistence
@testable import PlaybackEngine
@testable import Player

@Suite(.patientLimit)
struct NativePlayerBackendTests {
    @MainActor
    @Test func queuedSongsResolveSignedStreamsWithoutPasswords() async throws {
        let transport = NativePlaybackHTTPTransport()
        let connection = nativePlaybackConnection(transport: transport)
        let songs = ["first", "second", "third"].map { nativePlaybackTrack($0) }
        var queue = PlayQueue()
        queue.start(songs)
        let resolver = PlayerStreamResolver(networkKind: { .wifi })
        resolver.configure(musicConnection: connection, settings: .init(onWiFi: .original))
        resolver.prepare(songs[0], next: queue.peekNext())
        var salts: Set<String> = []

        for song in songs {
            let current = try #require(queue.current)
            #expect(current.track == song)
            let source = try await resolver.source(for: current.track)
            guard case .file(let url, let headers, let container) = source else {
                Issue.record("Expected a native original stream")
                return
            }
            #expect(url.path(percentEncoded: false) == "/music/rest/stream.view")
            #expect(nativePlaybackQuery(url)["id"] == song.id)
            #expect(nativePlaybackQuery(url)["format"] == "raw")
            #expect(headers.isEmpty)
            #expect(container == "flac")
            try expectNativePlaybackSignature(url)
            salts.insert(try #require(nativePlaybackQuery(url)["s"]))
            let following = queue.advance()
            if let following {
                resolver.advance(to: following)
                resolver.setNext(queue.peekNext())
            }
        }

        #expect(queue.current == nil)
        #expect(salts.count == songs.count)
        #expect(await transport.requests.filter { $0.url?.lastPathComponent == "ping.view" }.count == 1)
    }

    @MainActor
    @Test func aNativeTranscodeResumesThroughTheDecoderWithTimeOffset() async throws {
        let audioURL = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "PlaybackEngineTests/Fixtures/tone-320.mp3")
        let audio = try Data(contentsOf: audioURL)
        let requests = Mutex<[URLRequest]>([])
        let server = ServerTestSession { request in
            requests.withLock { $0.append(request) }
            let url = try #require(request.url)
            let response = try #require(
                HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil,
                    headerFields: ["Content-Type": "audio/mpeg", "Content-Length": String(audio.count)]
                ))
            return (response, audio)
        }
        defer { withExtendedLifetime(server) {} }
        let connection = nativePlaybackConnection(
            transport: NativePlaybackHTTPTransport(), baseURL: server.address.appending(path: "music")
        )
        let resolver = PlayerStreamResolver(networkKind: { .cellular })
        resolver.configure(musicConnection: connection, settings: .init(onCellular: .normal))
        let song = nativePlaybackTrack("resumed")
        resolver.prepare(song, next: nil)
        let source = try await resolver.source(for: song)
        guard case .transcode(let url, let headers, let container) = source else {
            Issue.record("Expected a native transcode")
            return
        }
        #expect(nativePlaybackQuery(url)["maxBitRate"] == "192")
        #expect(headers.isEmpty)
        #expect(container == "mp3")
        let configuration = server.session.configuration
        let frames = try await Task.detached {
            let decoder = try ProgressiveDecoder(
                url: url, headers: headers, container: container, startTime: 37.75,
                configuration: configuration, timeout: 2
            )
            return try decoder.read(maxFrames: 1_024)?.frameLength ?? 0
        }.value

        #expect(frames > 0)
        let request = try #require(requests.withLock { $0.first })
        let resumedURL = try #require(request.url)
        let query = nativePlaybackQuery(resumedURL)
        #expect(query["timeOffset"] == "37")
        #expect(query["startTimeTicks"] == nil)
        #expect(query["maxBitRate"] == "192")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        try expectNativePlaybackSignature(resumedURL)
    }

    @Test func nativeCacheVariantsIgnoreSignaturesAndSeparateQualities() async throws {
        let connection = nativePlaybackConnection(transport: NativePlaybackHTTPTransport())
        let song = nativePlaybackTrack("cached")
        let high = connection.musicStreamResolver(settings: .init(onWiFi: .high), networkKind: { .wifi })
        let normal = connection.musicStreamResolver(settings: .init(onWiFi: .normal), networkKind: { .wifi })
        let first = try await high.source(for: song)
        let repeated = try await high.source(for: song)
        let lower = try await normal.source(for: song)

        #expect(SongCacheVariant(source: first) == SongCacheVariant(source: repeated))
        #expect(SongCacheVariant(source: first) == .transcode(container: "mp3", bitrate: 320_000))
        #expect(SongCacheVariant(source: lower) == .transcode(container: "mp3", bitrate: 192_000))
        #expect(SongCacheVariant(source: first) != SongCacheVariant(source: lower))
    }

    @MainActor
    @Test func aNativeDownloadRestoresAndPlaysOfflineForItsAccount() async throws {
        let database = try AppDatabase.makeInMemory()
        let transport = NativePlaybackHTTPTransport()
        let connection = nativePlaybackConnection(transport: transport)
        let account = Account(
            serverId: "subsonic-fixture", serverName: "Music", userId: connection.userId, userName: "Listener",
            addresses: [connection.baseURL]
        )
        try await database.writer.write { db in
            try account.insert(db)
            try db.execute(
                sql: "INSERT INTO setting (key, value) VALUES ('currentAccountId', ?)",
                arguments: [account.id.uuidString]
            )
        }
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "native downloads \(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let downloads = NativePlaybackDownloadTransport()
        let manager = DownloadManager(
            directory: directory, database: { database }, transport: downloads, observesNetwork: false
        )
        await manager.activate(accountId: account.id, musicConnection: connection)
        let song = nativePlaybackTrack("downloaded")
        await manager.download(song)
        let request = try #require(await downloads.requests.first)
        try expectNativePlaybackSignature(try #require(request.request.url))
        let file = try WholeSongFixture.write(in: directory)
        await downloads.complete(request.id, file: file, bytes: Int64(WholeSongFixture.flac.count))

        let restored = DownloadManager(
            directory: directory, database: { database },
            transport: NativePlaybackDownloadTransport(), observesNetwork: false
        )
        await restored.activate(accountId: account.id, musicConnection: connection)
        var settings = restored.settings
        settings.offlineMode = true
        await restored.update(settings: settings)
        #expect(restored.isDownloaded(song.id))
        #expect(restored.isOffline)
        let requestsBeforePlayback = await transport.requests.count
        let resolver = PlayerStreamResolver(networkKind: { .wifi }, downloads: restored)
        resolver.configure(musicConnection: connection, settings: .init(onWiFi: .high))
        resolver.prepare(song, next: nil)
        let source = try await resolver.source(for: song)
        guard case .file(let url, let headers, let container) = source else {
            Issue.record("Expected the restored local file")
            return
        }
        #expect(url.isFileURL)
        #expect(url.path(percentEncoded: false).contains("native downloads "))
        #expect(url.path(percentEncoded: false).contains(account.id.uuidString))
        #expect(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
        #expect(headers.isEmpty)
        #expect(container == "flac")
        #expect(await transport.requests.count == requestsBeforePlayback)
        #expect(await restored.localSource(accountId: UUID(), itemId: song.id) == nil)
    }

    @Test(arguments: [false, true])
    func offlineReportsReplayThroughTheNativeReporter(stopOnly: Bool) async throws {
        let database = try AppDatabase.makeInMemory()
        let transport = NativePlaybackHTTPTransport()
        let connection = nativePlaybackConnection(transport: transport)
        let accountID = UUID()
        let queue = PendingReportQueue(database: { database })
        await queue.configure(accountId: accountID, musicConnection: connection, online: false)
        let reporter = DownloadPlaybackReporter(accountId: accountID, musicConnection: connection, queue: queue)
        let song = nativePlaybackTrack("reported")
        if !stopOnly {
            await reporter.started(
                track: song, playSessionId: "offline-session", positionSeconds: 0,
                isPaused: false, method: .directPlay
            )
            await reporter.progress(
                track: song, playSessionId: "offline-session", positionSeconds: 37.75,
                isPaused: true, method: .directPlay
            )
        }
        await reporter.stopped(track: song, playSessionId: "offline-session", positionSeconds: 180)
        #expect(try database.pendingReports(accountId: accountID).count == (stopOnly ? 1 : 3))
        #expect(await transport.requests.isEmpty)

        let restored = PendingReportQueue(database: { database })
        await restored.configure(accountId: accountID, musicConnection: connection, online: true)
        try await playerEventually {
            await transport.requests.contains {
                $0.url?.lastPathComponent == "scrobble.view"
                    && nativePlaybackQuery($0.url)["submission"] == "true"
            }
        }
        let requests = await transport.requests
        let scrobbles = requests.filter { $0.url?.lastPathComponent == "scrobble.view" }
        #expect(scrobbles.map { nativePlaybackQuery($0.url)["submission"] } == ["false", "true"])
        #expect(scrobbles.allSatisfy { nativePlaybackQuery($0.url)["id"] == song.id })
        let reports = requests.filter { $0.url?.lastPathComponent == "reportPlayback.view" }
        #expect(nativePlaybackQuery(reports.last?.url)["state"] == "stopped")
        #expect(nativePlaybackQuery(reports.last?.url)["positionMs"] == "180000")
        if !stopOnly {
            #expect(reports.map { nativePlaybackQuery($0.url)["state"] } == ["playing", "paused", "stopped"])
        }
        for request in requests {
            try expectNativePlaybackSignature(try #require(request.url))
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        }
        #expect(try database.pendingReports(accountId: accountID).isEmpty)
    }

    /// A play heard offline hours ago is one scrobble dated when it was heard: not "playing now", and not filed
    /// under the minute the phone came back online.
    @Test(arguments: [false, true])
    func aPlayHeardEarlierIsDatedWhenItWasHeard(stopOnly: Bool) async throws {
        let database = try AppDatabase.makeInMemory()
        let transport = NativePlaybackHTTPTransport()
        let connection = nativePlaybackConnection(transport: transport)
        let accountID = UUID()
        let queue = PendingReportQueue(database: { database })
        await queue.configure(accountId: accountID, musicConnection: connection, online: false)
        let song = nativePlaybackTrack("heard-earlier")
        let began = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 - 3 * 3_600).rounded())
        func record(_ kind: String, position: Double, after seconds: TimeInterval) -> PendingReportRecord {
            PendingReportRecord(
                accountId: accountID, sessionId: "morning-session", itemId: song.id, kind: kind, position: position,
                isPaused: kind == "stopped", method: "DirectPlay", createdAt: began.addingTimeInterval(seconds),
                duration: song.duration
            )
        }
        if !stopOnly {
            try await queue.enqueue(record("started", position: 0, after: 0), musicConnection: connection)
            try await queue.enqueue(record("progress", position: 90, after: 95), musicConnection: connection)
        }
        // Paused for a while on the way: the stop's own time minus its position would be five minutes late.
        try await queue.enqueue(
            record("stopped", position: 180, after: stopOnly ? 180 : 480), musicConnection: connection)
        #expect(await transport.requests.isEmpty)

        await queue.setOnline(true)
        try await playerEventually {
            await transport.requests.contains { $0.url?.lastPathComponent == "scrobble.view" }
        }
        try await playerEventually { (try? database.pendingReports(accountId: accountID).isEmpty) == true }
        let requests = await transport.requests
        let scrobbles = requests.filter { $0.url?.lastPathComponent == "scrobble.view" }
        #expect(scrobbles.map { nativePlaybackQuery($0.url)["submission"] } == ["true"])
        #expect(scrobbles.map { nativePlaybackQuery($0.url)["id"] } == [song.id])
        #expect(
            scrobbles.map { nativePlaybackQuery($0.url)["time"] } == [String(Int64(began.timeIntervalSince1970 * 1000))]
        )
        #expect(!requests.contains { $0.url?.lastPathComponent == "reportPlayback.view" })
    }

    /// iOS closes a paused app without a word, so a play heard without a connection may never say that it stopped.
    @Test(arguments: [(150.0, 1), (40.0, 0)])
    func aPlayWithoutAStopCountsOnceEnoughOfItWasHeard(position: Double, plays: Int) async throws {
        let database = try AppDatabase.makeInMemory()
        let transport = NativePlaybackHTTPTransport()
        let connection = nativePlaybackConnection(transport: transport)
        let accountID = UUID()
        let queue = PendingReportQueue(database: { database })
        await queue.configure(accountId: accountID, musicConnection: connection, online: false)
        let song = nativePlaybackTrack("paused-for-good")
        let began = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 - 3_600).rounded())
        for (kind, reached) in [("started", 0), ("progress", position)] {
            try await queue.enqueue(
                PendingReportRecord(
                    accountId: accountID, sessionId: "session", itemId: song.id, kind: kind, position: reached,
                    isPaused: kind == "progress", method: "DirectPlay", createdAt: began.addingTimeInterval(reached),
                    duration: song.duration), musicConnection: connection)
        }

        await queue.setOnline(true)
        try await playerEventually { (try? database.pendingReports(accountId: accountID).isEmpty) == true }
        let scrobbles = await transport.requests.filter { $0.url?.lastPathComponent == "scrobble.view" }
        #expect(scrobbles.count == plays)
        #expect(scrobbles.allSatisfy { nativePlaybackQuery($0.url)["submission"] == "true" })
        let time = String(Int64(began.timeIntervalSince1970 * 1000))
        #expect(scrobbles.allSatisfy { nativePlaybackQuery($0.url)["time"] == time })
    }

    /// The play counted while it was heard. What the closed app hadn't sent of it goes out with the next start and
    /// must not count it again, whether that is a minute later or a day.
    @Test(arguments: [-20.0, -90_000])
    func aPlayThatCountedDoesNotCountAgainAfterARestart(left: TimeInterval) async throws {
        let database = try AppDatabase.makeInMemory()
        let transport = NativePlaybackHTTPTransport()
        let connection = nativePlaybackConnection(transport: transport)
        let accountID = UUID()
        let song = nativePlaybackTrack("closed-midway")
        func submissions() async -> Int {
            await transport.requests.count { nativePlaybackQuery($0.url)["submission"] == "true" }
        }
        func isEmpty() -> Bool { (try? database.pendingReports(accountId: accountID).isEmpty) == true }
        let before = PendingReportQueue(database: { database })
        await before.configure(accountId: accountID, musicConnection: connection, online: true)
        let reporter = DownloadPlaybackReporter(accountId: accountID, musicConnection: connection, queue: before)
        await reporter.started(
            track: song, playSessionId: "one", positionSeconds: 0, isPaused: false, method: .directPlay)
        for position in stride(from: 20.0, through: 100, by: 20) {
            await reporter.progress(
                track: song, playSessionId: "one", positionSeconds: position, isPaused: false, method: .directPlay)
            try await playerEventually { isEmpty() }
        }
        #expect(await submissions() == 1)

        await before.setOnline(false)
        for (kind, position) in [("progress", 140.0), ("stopped", 150)] {
            try await before.enqueue(
                PendingReportRecord(
                    accountId: accountID, sessionId: "one", itemId: song.id, kind: kind, position: position,
                    isPaused: true, method: "DirectPlay", createdAt: .now.addingTimeInterval(left),
                    duration: song.duration), musicConnection: connection)
        }
        let after = PendingReportQueue(database: { database })
        await after.configure(accountId: accountID, musicConnection: connection, online: true)
        try await playerEventually { isEmpty() }
        #expect(await submissions() == 1)
    }

    /// The song playing when the phone left home still reports with the address it began with.
    @Test func reportsGoToTheServersNewAddress() async throws {
        let database = try AppDatabase.makeInMemory()
        let transport = NativePlaybackHTTPTransport()
        let home = nativePlaybackConnection(transport: transport)
        let away = nativePlaybackConnection(
            transport: transport, baseURL: try #require(URL(string: "https://away.example/music")))
        let accountID = UUID()
        let queue = PendingReportQueue(database: { database })
        await queue.configure(accountId: accountID, musicConnection: home, online: true)
        let reporter = DownloadPlaybackReporter(accountId: accountID, musicConnection: home, queue: queue)
        await queue.configure(accountId: accountID, musicConnection: away, online: true)
        await reporter.stopped(track: nativePlaybackTrack("left-home"), playSessionId: "one", positionSeconds: 180)
        try await playerEventually { (try? database.pendingReports(accountId: accountID).isEmpty) == true }
        let hosts = await transport.requests.compactMap { $0.url?.host() }
        #expect(!hosts.isEmpty)
        #expect(Set(hosts) == ["away.example"])
    }

    @Test func castUsesTheNativeSignedStreamAndArtwork() async throws {
        let connection = nativePlaybackConnection(transport: NativePlaybackHTTPTransport())
        var song = nativePlaybackTrack("cast")
        song.artworkURL = connection.musicLibrary.artworkURL(itemId: song.id, tag: song.id, width: 512)
        let builder = CastStreamBuilder(musicConnection: connection)
        let stream = try await builder.stream(for: song)

        #expect(stream.url.path(percentEncoded: false) == "/music/rest/stream.view")
        #expect(stream.contentType == "audio/flac")
        #expect(nativePlaybackQuery(stream.url)["id"] == song.id)
        #expect(nativePlaybackQuery(stream.url)["api_key"] == nil)
        try expectNativePlaybackSignature(stream.url)
        let artworkURL = try builder.artworkURL(for: song)
        let artwork = try #require(artworkURL)
        #expect(artwork == song.artworkURL)
        try expectNativePlaybackSignature(artwork)

        song.container = "ogg"
        let converted = try await builder.stream(for: song)
        #expect(nativePlaybackQuery(converted.url)["format"] == "mp3")
        #expect(converted.contentType == "audio/mpeg")
        try expectNativePlaybackSignature(converted.url)
    }

    @Test func radioRequestsSimilarSongsThroughTheLibrary() async throws {
        let transport = NativePlaybackHTTPTransport()
        let connection = nativePlaybackConnection(transport: transport)
        try await connection.subsonic?.loadCapabilities()
        let tracks = try await connection.musicLibrary.similarTracks(to: "seed", limit: 20)

        #expect(tracks.map(\.id) == ["similar"])
        let requests = await transport.requests
        let similar = try #require(requests.first { $0.url?.lastPathComponent == "getSimilarSongs2.view" })
        #expect(nativePlaybackQuery(similar.url)["id"] == "artist")
        try expectNativePlaybackSignature(try #require(similar.url))
    }
}

private func nativePlaybackConnection(
    transport: NativePlaybackHTTPTransport, baseURL: URL = URL(string: "https://music.example/music")!
) -> MusicAccountConnection {
    MusicAccountConnection(
        SubsonicConnection(
            baseURL: baseURL, username: "listener", credentials: .password("fixture-password"), transport: transport
        ),
        deviceId: "device", credentialGeneration: UUID()
    )
}

private func nativePlaybackTrack(_ id: String) -> PlayableTrack {
    PlayableTrack(
        id: id, title: id, artist: "Artist", artistId: "artist", album: "Album", albumId: "album",
        duration: 180, container: "flac", bitrate: 900_000
    )
}

private func nativePlaybackQuery(_ url: URL?) -> [String: String] {
    guard let url else { return [:] }
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
}

private func expectNativePlaybackSignature(_ url: URL) throws {
    let query = nativePlaybackQuery(url)
    let salt = try #require(query["s"])
    let token = try #require(query["t"])
    let expected = Insecure.MD5.hash(data: Data(("fixture-password" + salt).utf8))
        .map { String(format: "%02x", $0) }.joined()
    #expect(query["u"] == "listener")
    #expect(!salt.isEmpty)
    #expect(token == expected)
    #expect(query["p"] == nil)
    #expect(url.user == nil)
    #expect(url.password == nil)
    #expect(!url.absoluteString.contains("fixture-password"))
}

private actor NativePlaybackHTTPTransport: HTTPTransport {
    private(set) var requests: [URLRequest] = []

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let url = try #require(request.url)
        let body: String
        switch url.deletingPathExtension().lastPathComponent {
        case "ping":
            body =
                #"{"subsonic-response":{"status":"ok","version":"1.16.1","type":"Navidrome","serverVersion":"0.55.0","openSubsonic":true}}"#
        case "getOpenSubsonicExtensions":
            body =
                #"{"subsonic-response":{"status":"ok","version":"1.16.1","openSubsonicExtensions":[{"name":"playbackReport","versions":[1]}]}}"#
        case "getSong":
            body =
                #"{"subsonic-response":{"status":"ok","version":"1.16.1","song":{"id":"seed","title":"Seed","artist":"Artist","artistId":"artist","album":"Album","albumId":"album","isDir":false,"duration":180,"suffix":"flac"}}}"#
        case "getSimilarSongs2":
            body =
                #"{"subsonic-response":{"status":"ok","version":"1.16.1","similarSongs2":{"song":[{"id":"seed","title":"Seed","artistId":"artist","isDir":false},{"id":"similar","title":"Similar","artist":"Artist","artistId":"artist","isDir":false,"duration":180,"suffix":"flac"}]}}}"#
        case "scrobble", "reportPlayback":
            body = #"{"subsonic-response":{"status":"ok","version":"1.16.1"}}"#
        default:
            throw URLError(.unsupportedURL)
        }
        let response = try #require(
            HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"]
            ))
        return (Data(body.utf8), response)
    }
}

private actor NativePlaybackDownloadTransport: DownloadTransport {
    struct Request: Sendable {
        let request: URLRequest
        let id: DownloadTaskID
    }

    private var handler: (@Sendable (DownloadTransportEvent) async -> Void)?
    private(set) var requests: [Request] = []

    func setHandler(_ handler: @escaping @Sendable (DownloadTransportEvent) async -> Void) async {
        self.handler = handler
    }

    func restore() async -> [DownloadTaskID] { [] }

    func start(_ request: URLRequest, id: DownloadTaskID, resumeData: Data?) async {
        requests.append(Request(request: request, id: id))
    }

    func cancel(_ id: DownloadTaskID) async -> Data? { nil }

    func setSuspended(_ suspended: Bool) async {}

    func complete(_ id: DownloadTaskID, file: URL, bytes: Int64) async {
        await handler?(.completed(id, file: file, bytes: bytes))
    }
}
