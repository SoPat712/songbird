import Foundation
import Persistence
import ServerKit
import SongbirdModels
import Testing

@testable import Player

@Suite(.patientLimit)
struct DownloadedFileCheckTests {
    @Test func aFileThatIsNotTheSongIsFetchedAgain() async throws {
        let fixture = try CheckedDownloadFixture()
        defer { fixture.cleanUp() }
        await fixture.enqueue(container: "flac")
        let first = try #require(await fixture.transport.requests.first)
        try await fixture.finish(first.id, with: "error page")
        #expect(try fixture.record().state != "downloaded")
        #expect(try fixture.record().path == nil)

        let second = try await fixture.request(number: 2)
        try await fixture.finish(second.id, with: "whole song")
        #expect(try fixture.record().state == "downloaded")
    }

    @Test func aSongThatNeverArrivesWholeStopsBeingTried() async throws {
        let fixture = try CheckedDownloadFixture()
        defer { fixture.cleanUp() }
        await fixture.enqueue(container: "flac")
        for number in 1...3 {
            let request = try await fixture.request(number: number)
            try await fixture.finish(request.id, with: "error page")
        }
        #expect(try fixture.record().state == "failed")
        #expect(await fixture.transport.requests.count == 3)
    }

    @Test func anOriginalThePlayerCannotOpenIsConverted() async throws {
        let fixture = try CheckedDownloadFixture()
        defer { fixture.cleanUp() }
        await fixture.enqueue(container: "opus")
        let request = try #require(await fixture.transport.requests.first)
        #expect(request.url?.path().hasSuffix("/Audio/song/stream.mp3") == true)
        try await fixture.finish(request.id, with: "whole song")
        #expect(try fixture.record().path?.hasSuffix(".mp3") == true)
    }

    /// The server has another file for the song now, of a kind the player can't open.
    @Test func aCopyReplacedByAnotherKindOfFileIsConvertedToo() async throws {
        let fixture = try CheckedDownloadFixture()
        defer { fixture.cleanUp() }
        await fixture.enqueue(container: "mp3")
        let first = try #require(await fixture.transport.requests.first)
        #expect(first.url?.path().hasSuffix("/Audio/song/stream.mp3") != true)
        try await fixture.finish(first.id, with: "whole song")

        await fixture.engine.replaceRecording(
            accountId: fixture.accountId, itemId: "song",
            with: PlayableTrack(id: "song", title: "Song", artist: "Artist", container: "opus"))
        let second = try await fixture.request(number: 2)
        #expect(second.url?.path().hasSuffix("/Audio/song/stream.mp3") == true)
        try await fixture.finish(second.id, with: "whole song")
        #expect(try fixture.record().state == "downloaded")
    }
}

private struct CheckedDownloadFixture: Sendable {
    let accountId = UUID()
    let database: AppDatabase
    let directory: URL
    let transport = CheckedDownloadTransport()
    let engine: DownloadEngine

    init() throws {
        let database = try AppDatabase.makeInMemory()
        self.database = database
        directory = FileManager.default.temporaryDirectory
            .appending(path: "checked downloads \(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        engine = DownloadEngine(
            directory: directory, database: { database }, transport: transport, retryInterval: 0,
            playsWhole: { file, _, _ in (try? Data(contentsOf: file)) == Data("whole song".utf8) }
        )
    }

    func enqueue(container: String) async {
        guard let address = URL(string: "https://music.example.test") else { return }
        let connection = JellyfinConnection(
            baseURL: address, authorization: "test-authorization", deviceId: "device", userId: "user",
            isAllstarr: false
        )
        await engine.activate(accountId: accountId, connection: connection)
        let track = PlayableTrack(id: "song", title: "Song", artist: "Artist", container: container)
        let collection = DownloadCollectionRecord(
            accountId: accountId, id: "songs", kind: "songs", title: "Songs", subtitle: "Artist", itemIds: [track.id]
        )
        await engine.enqueue([track], collection: collection, quality: .original)
    }

    /// The song's nth transfer, which starts a moment after the one before it failed.
    func request(number: Int) async throws -> CheckedDownloadTransport.Request {
        for _ in 0..<200 where await transport.requests.count < number {
            try await Task.sleep(for: .milliseconds(10))
        }
        return try #require(await transport.requests.last)
    }

    func finish(_ id: DownloadTaskID, with contents: String) async throws {
        let file = directory.appending(path: UUID().uuidString)
        try Data(contents.utf8).write(to: file)
        await transport.emit(.completed(id, file: file, bytes: Int64(contents.utf8.count)))
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    }

    func record() throws -> DownloadRecord {
        try #require(database.downloadRecords(accountId: accountId).first)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: directory) }
}

private actor CheckedDownloadTransport: DownloadTransport {
    struct Request: Sendable {
        let url: URL?
        let id: DownloadTaskID
    }

    private var handler: (@Sendable (DownloadTransportEvent) async -> Void)?
    var requests: [Request] = []

    func setHandler(_ handler: @escaping @Sendable (DownloadTransportEvent) async -> Void) async {
        self.handler = handler
    }
    func restore() async -> [DownloadTaskID] { [] }
    func start(_ request: URLRequest, id: DownloadTaskID, resumeData: Data?) async {
        requests.append(Request(url: request.url, id: id))
    }
    func cancel(_ id: DownloadTaskID) async -> Data? { nil }
    func setSuspended(_ suspended: Bool) async {}
    func emit(_ event: DownloadTransportEvent) async { await handler?(event) }
}
