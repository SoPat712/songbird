import Foundation
import HTTPTypes
import OpenAPIRuntime
import ServerKit
import SongbirdModels
import Testing

@testable import Persistence
@testable import Player

@Suite(.patientLimit)
struct PlaylistDownloadRefreshTests {
    @Test func downloadingACompletePlaylistPreservesFilesBeyondTheVisiblePage() async throws {
        let fixture = try PlaylistDownloadFixture()
        defer { fixture.cleanUp() }
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        let visible = fixture.track("song-0")
        let later = fixture.track("song-200")
        await fixture.engine.enqueue(
            [visible, later], collection: fixture.collection([visible, later]), quality: .original)
        try await fixture.completeDownloads()
        let laterPath = try #require(
            fixture.database.downloadRecords(accountId: fixture.accountId)
                .first { $0.itemId == later.id }?.path)
        let laterURL = fixture.directory.appending(path: laterPath)
        await fixture.engine.removeSong(accountId: fixture.accountId, itemId: visible.id)

        let transport = CompletePlaylistTransport()
        let library = JellyfinLibrary(connection: fixture.connection, transport: transport)
        let page = try await library.playlist(id: "playlist", entryLimit: 200)
        #expect(page.entries.count == 200)
        #expect(!page.entries.contains { $0.song.id == later.id })
        let complete = try await library.playlist(id: "playlist")
        #expect(complete.entries.count == 201)
        let tracks = complete.entries.map(\.song.track)
        await fixture.engine.enqueue(tracks, collection: fixture.collection(tracks), quality: .original)

        let saved = try #require(fixture.database.downloadCollections(accountId: fixture.accountId).first)
        #expect(saved.itemIds == (0...200).map { "song-\($0)" })
        #expect(FileManager.default.fileExists(atPath: laterURL.path(percentEncoded: false)))
        #expect(await fixture.engine.localSource(accountId: fixture.accountId, itemId: later.id) != nil)
        #expect(await fixture.transport.cancelled.isEmpty)
    }

    @Test func replacingAPlaylistUsesItsNewOrderAndRemovesOrphanedFiles() async throws {
        let fixture = try PlaylistDownloadFixture()
        defer { fixture.cleanUp() }
        let snapshots = PlaylistDownloadSnapshots()
        await fixture.engine.observe { await snapshots.append($0) }
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        let first = fixture.track("first")
        let removed = fixture.track("removed")
        let last = fixture.track("last")
        var original = fixture.collection([first, removed, last])
        original.addedAt = Date(timeIntervalSince1970: 1_700_000_000)
        await fixture.engine.enqueue([first, removed, last], collection: original, quality: .original)
        try await fixture.completeDownloads()
        let records = try fixture.database.downloadRecords(accountId: fixture.accountId)
        let removedPath = try #require(records.first { $0.itemId == removed.id }?.path)
        let removedURL = fixture.directory.appending(path: removedPath)
        #expect(FileManager.default.fileExists(atPath: removedURL.path(percentEncoded: false)))

        var replacement = fixture.collection([last, first, last])
        replacement.addedAt = original.addedAt.addingTimeInterval(60)
        await fixture.engine.enqueue([last, first, last], collection: replacement, quality: .original)

        let saved = try #require(fixture.database.downloadCollections(accountId: fixture.accountId).first)
        #expect(saved.itemIds == [last.id, first.id])
        #expect(saved.addedAt == original.addedAt)
        #expect(await snapshots.latest?.collections.first?.tracks.map(\.id) == [last.id, first.id])
        #expect(
            Set(try fixture.database.downloadRecords(accountId: fixture.accountId).map(\.itemId))
                == Set([first.id, last.id]))
        #expect(!FileManager.default.fileExists(atPath: removedURL.path(percentEncoded: false)))
        #expect(await fixture.engine.localSource(accountId: fixture.accountId, itemId: removed.id) == nil)
        #expect(await fixture.engine.localSource(accountId: fixture.accountId, itemId: first.id) != nil)
        #expect(await fixture.engine.localSource(accountId: fixture.accountId, itemId: last.id) != nil)
        #expect(await fixture.transport.requests.count == 3)
    }

    @Test(arguments: ["album", "playlist", "savedSongs"])
    func replacingAPlaylistPreservesSongsNeededByOtherCollections(kind: String) async throws {
        let fixture = try PlaylistDownloadFixture()
        defer { fixture.cleanUp() }
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        let shared = fixture.track("shared")
        let removed = fixture.track("removed")
        await fixture.engine.enqueue(
            [shared, removed], collection: fixture.collection([shared, removed]), quality: .original)
        try await fixture.completeDownloads()
        let records = try fixture.database.downloadRecords(accountId: fixture.accountId)
        let sharedPath = try #require(records.first { $0.itemId == shared.id }?.path)
        let removedPath = try #require(records.first { $0.itemId == removed.id }?.path)
        let owner = fixture.collection([shared], id: "other", kind: kind)
        await fixture.engine.enqueue([shared], collection: owner, quality: .original)

        await fixture.engine.enqueue([], collection: fixture.collection([]), quality: .original)

        let collections = try fixture.database.downloadCollections(accountId: fixture.accountId)
        #expect(collections.first { $0.id == "playlist" }?.itemIds == [])
        #expect(collections.first { $0.id == "other" }?.itemIds == [shared.id])
        #expect(try fixture.database.downloadRecords(accountId: fixture.accountId).map(\.itemId) == [shared.id])
        #expect(
            FileManager.default.fileExists(
                atPath: fixture.directory.appending(path: sharedPath).path(percentEncoded: false)))
        #expect(
            !FileManager.default.fileExists(
                atPath: fixture.directory.appending(path: removedPath).path(percentEncoded: false)))
        #expect(await fixture.engine.localSource(accountId: fixture.accountId, itemId: shared.id) != nil)
        #expect(await fixture.engine.localSource(accountId: fixture.accountId, itemId: removed.id) == nil)
    }

    @Test(arguments: ["album", "savedSongs", "songs"])
    func incrementalCollectionsStillAccumulateSongs(kind: String) async throws {
        let fixture = try PlaylistDownloadFixture()
        defer { fixture.cleanUp() }
        let first = fixture.track("first")
        let last = fixture.track("last")
        await fixture.engine.enqueue([first], collection: fixture.collection([first], kind: kind), quality: .original)
        await fixture.engine.enqueue(
            [last, first], collection: fixture.collection([last, first], kind: kind), quality: .original)

        let saved = try #require(fixture.database.downloadCollections(accountId: fixture.accountId).first)
        #expect(saved.itemIds == [first.id, last.id])
        #expect(
            Set(try fixture.database.downloadRecords(accountId: fixture.accountId).map(\.itemId))
                == Set([first.id, last.id]))
        #expect(await fixture.transport.requests.isEmpty)
    }

    /// A playlist can be downloaded at a quality of its own. The songs it gains later come at that quality, not at
    /// the account's setting.
    @Test func songsAddedToAKeptPlaylistFollowItsQuality() async throws {
        let database = try AppDatabase.makeInMemory()
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "playlist quality-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = DownloadEngine(
            directory: directory, database: { database }, transport: PlaylistDownloadTransport(),
            library: { JellyfinLibrary(connection: $0, transport: CompletePlaylistTransport()) }
        )
        let accountId = UUID()
        let connection = JellyfinConnection(
            baseURL: URL(string: "https://music.example.test")!, authorization: "test-authorization",
            deviceId: "device", userId: "user", isAllstarr: false
        )
        await engine.activate(accountId: accountId, connection: connection)
        let first = PlayableTrack(id: "song-0", title: "Song", artist: "Artist", container: "flac")
        let kept = DownloadCollectionRecord(
            accountId: accountId, id: "playlist", kind: "playlist", title: "Playlist", subtitle: "Playlist",
            itemIds: [first.id]
        )
        await engine.enqueue([first], collection: kept, quality: .small)

        // The account's own setting is Original; the server's playlist now has 201 songs.
        await engine.refreshCollections(accountId: accountId, connection: connection, settings: DownloadSettings())

        let records = try database.downloadRecords(accountId: accountId)
        #expect(records.count == 201)
        #expect(records.allSatisfy { $0.quality == "small" })
        await engine.removeAll(accountId: accountId)
    }

    /// A playlist changed on the phone is looked at alone: the others, and the favorites, wait for the next look.
    @Test func onePlaylistCanBeFollowedAlone() async throws {
        let fixture = try PlaylistDownloadFixture(library: {
            JellyfinLibrary(connection: $0, transport: CompletePlaylistTransport(songCount: 3))
        })
        defer { fixture.cleanUp() }
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        let song = fixture.track("song-0")
        await fixture.engine.enqueue([song], collection: fixture.collection([song]), quality: .original)
        await fixture.engine.enqueue([song], collection: fixture.collection([song], id: "other"), quality: .original)

        await fixture.engine.refreshCollections(
            accountId: fixture.accountId, musicConnection: MusicAccountConnection(fixture.connection),
            settings: DownloadSettings(), only: "playlist")

        let saved = try fixture.database.downloadCollections(accountId: fixture.accountId)
        #expect(saved.first { $0.id == "playlist" }?.itemIds == ["song-0", "song-1", "song-2"])
        #expect(saved.first { $0.id == "other" }?.itemIds == [song.id])
    }

    /// Taken off the phone one by one, a song of a followed playlist stays off until it is asked for again.
    @Test func aSongRemovedAloneIsNotDownloadedAgainByItsPlaylist() async throws {
        let fixture = try PlaylistDownloadFixture(library: {
            JellyfinLibrary(connection: $0, transport: CompletePlaylistTransport(songCount: 3))
        })
        defer { fixture.cleanUp() }
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        let songs = ["song-0", "song-1"].map(fixture.track)
        await fixture.engine.enqueue(songs, collection: fixture.collection(songs), quality: .original)
        await fixture.engine.removeSong(accountId: fixture.accountId, itemId: "song-1")

        await fixture.engine.refreshCollections(
            accountId: fixture.accountId, connection: fixture.connection, settings: DownloadSettings())
        var saved = try fixture.database.downloadCollections(accountId: fixture.accountId)
        #expect(saved.first?.itemIds == ["song-0", "song-2"])
        #expect(try !fixture.database.downloadRecords(accountId: fixture.accountId).contains { $0.itemId == "song-1" })

        await fixture.engine.enqueue(songs, collection: fixture.collection(songs), quality: .original)
        await fixture.engine.refreshCollections(
            accountId: fixture.accountId, connection: fixture.connection, settings: DownloadSettings())
        saved = try fixture.database.downloadCollections(accountId: fixture.accountId)
        #expect(saved.first?.itemIds == ["song-0", "song-1", "song-2"])
    }

    /// What is kept besides the audio is cleaned up against this list, so it holds every account's songs.
    @Test func everyAccountsSongsKeepTheirExtras() async throws {
        let fixture = try PlaylistDownloadFixture()
        defer { fixture.cleanUp() }
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        let other = UUID()
        let cover = try #require(URL(string: "https://music.example.test/Items/album/Images/Primary"))
        let mine = fixture.track("mine")
        let theirs = PlayableTrack(id: "theirs", title: "theirs", artist: "Artist", artworkURL: cover)
        await fixture.engine.enqueue([mine], collection: fixture.collection([mine]), quality: .original)
        await fixture.engine.enqueue(
            [theirs],
            collection: DownloadCollectionRecord(
                accountId: other, id: "album", kind: "album", title: "Album", subtitle: "Album",
                itemIds: [theirs.id]), quality: .original)

        var wanted = try #require(await fixture.engine.wantedExtras())
        #expect(wanted.songs == [fixture.accountId: [mine.id], other: [theirs.id]])
        #expect(wanted.covers == [cover])

        await fixture.engine.removeAll(accountId: other)
        wanted = try #require(await fixture.engine.wantedExtras())
        #expect(wanted.songs == [fixture.accountId: [mine.id]])
        #expect(wanted.covers.isEmpty)
    }

    /// With favorites downloaded by themselves, removing them brought every one back at the next look.
    @MainActor
    @Test(arguments: [true, false]) func removedFavoritesAreNoLongerDownloadedByThemselves(all: Bool) async throws {
        let database = try AppDatabase.makeInMemory()
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "removed favorites-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = DownloadManager(
            directory: directory, database: { database }, transport: PlaylistDownloadTransport(),
            observesNetwork: false)
        let accountId = UUID()
        await manager.activate(accountId: accountId, connection: nil)
        var settings = manager.settings
        settings.automaticallyDownloadSavedSongs = true
        await manager.update(settings: settings)
        let song = PlayableTrack(id: "song", title: "Song", artist: "Artist")
        await manager.savedSongChanged(song, isSaved: true, accountId: accountId)
        let favorites = try #require(manager.collections.first)
        #expect(favorites.kind == .savedSongs)

        if all { await manager.removeAll() } else { await manager.remove(favorites) }

        #expect(manager.items.isEmpty)
        #expect(!manager.settings.automaticallyDownloadSavedSongs)
        await manager.savedSongChanged(song, isSaved: true, accountId: accountId)
        #expect(manager.items.isEmpty)
    }

    /// A server that lost sight of its music for a while answers with an empty playlist; the files stay.
    @Test func aPlaylistThatComesBackEmptyKeepsItsFiles() async throws {
        let fixture = try PlaylistDownloadFixture(library: {
            JellyfinLibrary(connection: $0, transport: CompletePlaylistTransport(songCount: 0))
        })
        defer { fixture.cleanUp() }
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        let song = fixture.track("song-0")
        await fixture.engine.enqueue([song], collection: fixture.collection([song]), quality: .original)
        try await fixture.completeDownloads()

        await fixture.engine.refreshCollections(
            accountId: fixture.accountId, connection: fixture.connection, settings: DownloadSettings())

        let saved = try #require(fixture.database.downloadCollections(accountId: fixture.accountId).first)
        #expect(saved.itemIds == [song.id])
        #expect(await fixture.engine.localSource(accountId: fixture.accountId, itemId: song.id) != nil)
    }

    @Test func replacingAPlaylistCancelsRemovedTransfersAndRechecksMembershipAfterCancellation() async throws {
        let fixture = try PlaylistDownloadFixture()
        defer { fixture.cleanUp() }
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        let removed = fixture.track("removed")
        let retained = fixture.track("retained-during-cancellation")
        await fixture.engine.enqueue(
            [removed, retained], collection: fixture.collection([removed, retained]), quality: .original)
        let requests = await fixture.transport.requests
        let removedRequest = try #require(requests.first { $0.itemId == removed.id })
        let retainedRequest = try #require(requests.first { $0.itemId == retained.id })
        await fixture.transport.onCancellation { _ in
            await fixture.engine.enqueue(
                [retained], collection: fixture.collection([retained], id: "album", kind: "album"), quality: .original
            )
        }

        await fixture.engine.enqueue([], collection: fixture.collection([]), quality: .original)

        #expect(await fixture.transport.cancelled == [removedRequest])
        #expect(try fixture.database.downloadRecords(accountId: fixture.accountId).map(\.itemId) == [retained.id])
        let lateFile = fixture.directory.appending(path: "late-completion")
        try Data([1, 2, 3]).write(to: lateFile)
        await fixture.transport.emit(.completed(removedRequest, file: lateFile, bytes: 3))
        #expect(!FileManager.default.fileExists(atPath: lateFile.path(percentEncoded: false)))
        #expect(await fixture.engine.localSource(accountId: fixture.accountId, itemId: removed.id) == nil)
        try await fixture.transport.complete(retainedRequest, directory: fixture.directory)
        #expect(await fixture.engine.localSource(accountId: fixture.accountId, itemId: retained.id) != nil)
    }
}

private struct CompletePlaylistTransport: ClientTransport {
    var songCount = 201

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let json: String
        if operationID == "GetItem" {
            json = #"{"Id":"playlist","Name":"Playlist","ChildCount":\#(songCount)}"#
        } else {
            let url = try #require(URL(string: "https://music.example.test" + (request.path ?? "")))
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let start = query.first { $0.name == "startIndex" }?.value.flatMap(Int.init) ?? 0
            let count = query.first { $0.name == "limit" }?.value.flatMap(Int.init) ?? 200
            let entries = (start..<max(start, min(start + count, songCount))).map {
                #"{"Id":"song-\#($0)","PlaylistItemId":"entry-\#($0)","Name":"Song","MediaSources":[{"Container":"flac"}]}"#
            }.joined(separator: ",")
            json = #"{"Items":[\#(entries)],"TotalRecordCount":\#(songCount)}"#
        }
        return (HTTPResponse(status: .ok, headerFields: [.contentType: "application/json"]), HTTPBody(Data(json.utf8)))
    }
}

private struct PlaylistDownloadFixture: Sendable {
    let database: AppDatabase
    let directory: URL
    let accountId = UUID()
    let transport: PlaylistDownloadTransport
    let engine: DownloadEngine
    let connection = JellyfinConnection(
        baseURL: URL(string: "https://music.example.test")!, authorization: "test-authorization", deviceId: "device",
        userId: "user", isAllstarr: false
    )

    init(library: @escaping @Sendable (JellyfinConnection) -> any MusicLibraryClient = { $0.musicLibrary }) throws {
        let database = try AppDatabase.makeInMemory()
        self.database = database
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "playlist downloads-\(UUID().uuidString)", directoryHint: .isDirectory)
        self.directory = directory
        let transport = PlaylistDownloadTransport()
        self.transport = transport
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        engine = DownloadEngine(
            directory: directory, database: { database }, transport: transport, library: library)
    }

    func track(_ id: String) -> PlayableTrack {
        PlayableTrack(
            id: id, title: id, artist: "Artist", album: "Album", albumId: "album", duration: 180, container: "flac")
    }

    func collection(
        _ tracks: [PlayableTrack], id: String = "playlist", kind: String = "playlist"
    ) -> DownloadCollectionRecord {
        DownloadCollectionRecord(
            accountId: accountId, id: id, kind: kind, title: id, subtitle: kind, itemIds: tracks.map(\.id))
    }

    func completeDownloads() async throws {
        for request in await transport.requests {
            try await transport.complete(request, directory: directory)
        }
    }

    func cleanUp() { try? FileManager.default.removeItem(at: directory) }
}

private actor PlaylistDownloadSnapshots {
    var latest: DownloadSnapshot?
    func append(_ snapshot: DownloadSnapshot) { latest = snapshot }
}

private actor PlaylistDownloadTransport: DownloadTransport {
    private var handler: (@Sendable (DownloadTransportEvent) async -> Void)?
    private var cancellationHandler: (@Sendable (DownloadTaskID) async -> Void)?
    var requests: [DownloadTaskID] = []
    var cancelled: [DownloadTaskID] = []

    func setHandler(_ handler: @escaping @Sendable (DownloadTransportEvent) async -> Void) async {
        self.handler = handler
    }
    func restore() async -> [DownloadTaskID] { [] }
    func start(_ request: URLRequest, id: DownloadTaskID, resumeData: Data?) async { requests.append(id) }
    func cancel(_ id: DownloadTaskID) async -> Data? {
        cancelled.append(id)
        let callback = cancellationHandler
        cancellationHandler = nil
        await callback?(id)
        return nil
    }
    func setSuspended(_ suspended: Bool) async {}
    func onCancellation(_ handler: @escaping @Sendable (DownloadTaskID) async -> Void) { cancellationHandler = handler }
    /// Ends like a batch from iOS, which the engine answers once the next songs have started.
    func emit(_ event: DownloadTransportEvent) async {
        await handler?(event)
        if case .progress = event { return }
        await handler?(.finishedBackgroundEvents)
    }
    func complete(_ id: DownloadTaskID, directory: URL) async throws {
        let file = directory.appending(path: UUID().uuidString)
        try Data(repeating: 1, count: 100).write(to: file)
        await emit(.completed(id, file: file, bytes: 100))
    }
}
