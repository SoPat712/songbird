import Foundation
import GRDB
import SongbirdModels
import Synchronization
import Testing

@testable import Persistence
@testable import Player

@Suite(.patientLimit)
struct DownloadPersistencePerformanceTests {
    @Test func bulkSaveAndDeleteEachCommitOnceAndKeepAccountsSeparate() throws {
        let database = try AppDatabase.makeInMemory()
        try database.migrateDownloads()
        let accountId = UUID()
        let otherAccountId = UUID()
        let records = (0..<1_200).map {
            DownloadRecord(
                accountId: accountId, itemId: "song-\($0)", state: "queued", quality: "original", metadata: Data())
        }
        let other = DownloadRecord(
            accountId: otherAccountId, itemId: records[0].itemId, state: "queued", quality: "original", metadata: Data()
        )
        let collection = DownloadCollectionRecord(
            accountId: accountId, id: "playlist", kind: "playlist", title: "Playlist", subtitle: "",
            itemIds: records.map(\.itemId)
        )
        let observer = DownloadTransactionObserver()
        database.writer.add(transactionObserver: observer)

        try database.saveDownloads(records + [other], collection: collection)

        #expect(observer.counts.commits == 1)
        #expect(observer.counts.downloadChanges == 1_201)
        #expect(observer.counts.collectionChanges == 1)
        #expect(try database.downloadRecords(accountId: accountId).count == 1_200)
        #expect(try database.downloadCollections(accountId: accountId).first?.itemIds == collection.itemIds)
        try database.saveDownloads([])
        try database.deleteDownloads(accountId: accountId, itemIds: [])
        #expect(observer.counts.commits == 1)

        try database.deleteDownloads(accountId: accountId, itemIds: records.map(\.itemId))

        #expect(observer.counts.commits == 2)
        #expect(observer.counts.downloadChanges == 2_401)
        #expect(try database.downloadRecords(accountId: accountId).isEmpty)
        #expect(try database.downloadRecords(accountId: otherAccountId).map(\.itemId) == [other.itemId])
    }

    @Test func enqueuingAPlaylistCommitsItsSongsAndMembershipTogether() async throws {
        let fixture = try DownloadPersistenceFixture()
        defer { fixture.cleanUp() }
        let engine = fixture.engine()
        await engine.start()
        let observer = DownloadTransactionObserver()
        fixture.database.writer.add(transactionObserver: observer)
        let tracks = (0..<1_200).map { PlayableTrack(id: "song-\($0)", title: "Song", artist: "Artist") }
        let collection = DownloadCollectionRecord(
            accountId: fixture.accountId, id: "playlist", kind: "playlist", title: "Playlist", subtitle: "",
            itemIds: tracks.map(\.id)
        )

        await engine.enqueue(tracks, collection: collection, quality: .original)

        #expect(observer.counts.commits == 1)
        #expect(observer.counts.downloadChanges == tracks.count)
        #expect(observer.counts.collectionChanges == 1)
        await engine.removeCollection(accountId: fixture.accountId, id: collection.id, kind: collection.kind)
        #expect(observer.counts.downloadChanges == tracks.count * 2)
        #expect(observer.counts.commits == 3)
        #expect(try fixture.database.downloadRecords(accountId: fixture.accountId).isEmpty)
    }

    @Test func startupOnlyWritesChangedRecordsInOneTransaction() async throws {
        let fixture = try DownloadPersistenceFixture()
        defer { fixture.cleanUp() }
        try fixture.database.migrateDownloads()
        func metadata(_ id: String) throws -> Data {
            try JSONEncoder().encode(PlayableTrack(id: id, title: "Song", artist: "Artist"))
        }
        let validPath = "valid.flac"
        try Data([1]).write(to: fixture.directory.appending(path: validPath))
        let restored = DownloadTaskID(accountId: fixture.accountId, itemId: "restored")
        try fixture.database.saveDownloads([
            DownloadRecord(
                accountId: fixture.accountId, itemId: "queued", state: "queued", quality: "original",
                metadata: metadata("queued")),
            DownloadRecord(
                accountId: fixture.accountId, itemId: "failed", state: "failed", quality: "original",
                metadata: metadata("failed")),
            DownloadRecord(
                accountId: fixture.accountId, itemId: "valid", state: "downloaded", bytes: 1, quality: "original",
                path: validPath, metadata: metadata("valid")),
            DownloadRecord(
                accountId: fixture.accountId, itemId: "interrupted", state: "downloading", quality: "original",
                metadata: metadata("interrupted")),
            DownloadRecord(
                accountId: fixture.accountId, itemId: "missing", state: "downloaded", bytes: 100, quality: "original",
                path: "missing.flac", metadata: metadata("missing")),
            DownloadRecord(
                accountId: fixture.accountId, itemId: restored.itemId, state: "queued", quality: "original",
                metadata: metadata(restored.itemId)),
        ])
        let observer = DownloadTransactionObserver()
        fixture.database.writer.add(transactionObserver: observer)
        let engine = fixture.engine(restored: [restored])

        await engine.start()

        #expect(observer.counts.commits == 1)
        #expect(observer.counts.downloadChanges == 3)
        let records = try fixture.database.downloadRecords(accountId: fixture.accountId)
        #expect(records.first { $0.itemId == "valid" }?.state == "downloaded")
        #expect(records.first { $0.itemId == "interrupted" }?.state == "queued")
        #expect(records.first { $0.itemId == "missing" }?.bytes == 0)
        #expect(records.first { $0.itemId == restored.itemId }?.taskId == restored.attempt)

        let relaunched = fixture.engine(restored: [restored])
        await relaunched.start()

        #expect(observer.counts.commits == 1)
        #expect(observer.counts.downloadChanges == 3)
    }
}

private struct DownloadPersistenceFixture: Sendable {
    let database: AppDatabase
    let accountId = UUID()
    let directory: URL

    init() throws {
        database = try AppDatabase.makeInMemory()
        directory = FileManager.default.temporaryDirectory.appending(path: "download-persistence-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func engine(restored: [DownloadTaskID] = []) -> DownloadEngine {
        DownloadEngine(
            directory: directory, database: { database }, transport: DownloadPersistenceTransport(restored: restored))
    }

    func cleanUp() { try? FileManager.default.removeItem(at: directory) }
}

private actor DownloadPersistenceTransport: DownloadTransport {
    let restored: [DownloadTaskID]

    init(restored: [DownloadTaskID]) { self.restored = restored }
    func setHandler(_ handler: @escaping @Sendable (DownloadTransportEvent) async -> Void) async {}
    func restore() async -> [DownloadTaskID] { restored }
    func start(_ request: URLRequest, id: DownloadTaskID, resumeData: Data?) async {}
    func cancel(_ id: DownloadTaskID) async -> Data? { nil }
    func setSuspended(_ suspended: Bool) async {}
}

private final class DownloadTransactionObserver: TransactionObserver, Sendable {
    struct Counts: Sendable {
        var commits = 0
        var downloadChanges = 0
        var collectionChanges = 0
    }

    private struct State: Sendable {
        var counts = Counts()
        var pendingDownloads = 0
        var pendingCollections = 0
    }

    private let state = Mutex(State())
    var counts: Counts { state.withLock { $0.counts } }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool {
        eventKind.tableName == "download" || eventKind.tableName == "downloadCollection"
    }

    func databaseDidChange(with event: DatabaseEvent) {
        state.withLock {
            if event.tableName == "download" { $0.pendingDownloads += 1 }
            if event.tableName == "downloadCollection" { $0.pendingCollections += 1 }
        }
    }

    func databaseWillCommit() throws {}

    func databaseDidCommit(_ db: Database) {
        state.withLock {
            if $0.pendingDownloads + $0.pendingCollections > 0 {
                $0.counts.commits += 1
                $0.counts.downloadChanges += $0.pendingDownloads
                $0.counts.collectionChanges += $0.pendingCollections
            }
            $0.pendingDownloads = 0
            $0.pendingCollections = 0
        }
    }

    func databaseDidRollback(_ db: Database) {
        state.withLock {
            $0.pendingDownloads = 0
            $0.pendingCollections = 0
        }
    }
}
