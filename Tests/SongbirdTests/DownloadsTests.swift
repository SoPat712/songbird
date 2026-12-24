import AVFAudio
import Foundation
import Observation
import ServerKit
import SongbirdModels
import Synchronization
import Testing

@testable import Persistence
@testable import PlaybackEngine
@testable import Player

@Suite(.patientLimit)
struct DownloadsTests {
    @Test func queuesAtMostThreeTransfersAndPersistsProgressAndCompletion() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        let log = DownloadSnapshotLog()
        await fixture.engine.observe { await log.append($0) }
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        let songs = (1...5).map { fixture.track("song-\($0)") }
        await fixture.engine.enqueue(songs, collection: fixture.collection(songs), quality: .original)
        #expect(await fixture.transport.requests.count == 3)
        #expect(
            try fixture.database.downloadRecords(accountId: fixture.accountId).filter { $0.state == "queued" }.count
                == 2)

        let first = try #require(await fixture.transport.requests.first)
        await fixture.transport.emit(.progress(first.id, bytes: 256, expected: 1_024))
        #expect(
            try fixture.database.downloadRecords(accountId: fixture.accountId).first { $0.itemId == first.id.itemId }?
                .progress == 0.25)
        await fixture.transport.complete(first.id, directory: fixture.directory, bytes: 1_024)
        #expect(await fixture.transport.requests.count == 4)
        #expect(await fixture.transport.peakActiveCount == 3)
        let source = try #require(
            await fixture.engine.localSource(accountId: fixture.accountId, itemId: first.id.itemId))
        guard case .file(let url, let headers, let container) = source else {
            Issue.record("Expected a completed local file")
            return
        }
        #expect(url.isFileURL)
        #expect(headers.isEmpty)
        #expect(container == "flac")
        #expect(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
        let snapshots = await log.values
        #expect(snapshots.contains { $0.items.contains { $0.id == first.id.itemId && $0.state == .queued } })
        #expect(
            snapshots.contains {
                $0.progress?.itemId == first.id.itemId && $0.progress?.state == .downloading(progress: 0.25)
            })
        #expect(
            snapshots.contains {
                $0.items.contains { $0.id == first.id.itemId && $0.state == .downloaded(bytes: 1_024) }
            })
        await fixture.engine.removeAll(accountId: fixture.accountId)
    }

    @Test func progressKeepsItemAndCollectionSnapshotsAndRevisions() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        let log = DownloadSnapshotLog()
        await fixture.engine.observe { await log.append($0) }
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        let songs = (1...20).map { fixture.track("song-\($0)") }
        await fixture.engine.enqueue(songs, collection: fixture.collection(songs), quality: .original)
        let baseline = try #require(await log.values.last)
        let request = try #require(await fixture.transport.requests.first)
        for bytes in [Int64(256), 512, 768] {
            await fixture.transport.emit(.progress(request.id, bytes: bytes, expected: 1_024))
            let progress = try #require(await log.values.last)
            #expect(progress.itemsRevision == baseline.itemsRevision)
            #expect(progress.collectionsRevision == baseline.collectionsRevision)
            #expect(progress.items == baseline.items)
            #expect(progress.collections == baseline.collections)
            #expect(progress.progress?.itemId == request.id.itemId)
            #expect(progress.progress?.state == .downloading(progress: Double(bytes) / 1_024))
            #expect(progress.storage.accountBytes == bytes)
        }
        await fixture.engine.republish()
        #expect(await log.values.last?.itemsRevision == baseline.itemsRevision)
        await fixture.engine.removeAll(accountId: fixture.accountId)
    }

    @Test func transferTransitionsPublishDeltasAndSeparateCompletedMembership() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        let log = DownloadSnapshotLog()
        await fixture.engine.observe { await log.append($0) }
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        let songs = (1...20).map { fixture.track("delta-\($0)") }
        await fixture.engine.enqueue(songs, collection: fixture.collection(songs), quality: .original)
        let values = await log.values
        let queued = try #require(values.first { $0.itemUpdates.count == songs.count })
        let starts = values.filter { snapshot in
            snapshot.itemUpdates.count == 1 && snapshot.itemUpdates.first?.state == .downloading(progress: nil)
        }
        #expect(starts.count == 3)
        #expect(starts.allSatisfy { $0.downloadedItemsRevision == queued.downloadedItemsRevision })
        let first = try #require(await fixture.transport.requests.first)

        await fixture.transport.complete(first.id, directory: fixture.directory, bytes: 1_024)

        let completed = try #require(await log.values.first { $0.downloadedItems.count == 1 })
        #expect(completed.itemUpdates.map(\.id) == [first.id.itemId])
        #expect(completed.itemUpdates.first?.state == .downloaded(bytes: 1_024))
        #expect(completed.downloadedItems.map(\.id) == [first.id.itemId])
        #expect(completed.downloadedItemsRevision != queued.downloadedItemsRevision)
        await fixture.engine.removeSong(accountId: fixture.accountId, itemId: first.id.itemId)
        let removed = try #require(await log.values.last { !$0.removedItemIds.isEmpty })
        #expect(removed.removedItemIds == [first.id.itemId])
        #expect(removed.downloadedItems.isEmpty)
        await fixture.engine.removeAll(accountId: fixture.accountId)
    }

    @MainActor
    @Test func completionKeepsUnchangedSongStateObservation() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        let manager = DownloadManager(
            directory: fixture.directory, database: { fixture.database }, transport: fixture.transport,
            observesNetwork: false
        )
        await manager.activate(accountId: fixture.accountId, connection: fixture.connection)
        let first = fixture.track("completed")
        let other = fixture.track("unchanged")
        await manager.download(first)
        await manager.download(other)
        let revision = manager.downloadedItemsRevision
        let unchangedSong = DownloadObservationCounter()
        withObservationTracking {
            _ = manager.state(for: other.id)
        } onChange: {
            unchangedSong.increment()
        }
        let request = try #require(await fixture.transport.requests.first { $0.id.itemId == first.id })

        await fixture.transport.complete(request.id, directory: fixture.directory, bytes: 1_024)

        #expect(unchangedSong.value == 0)
        #expect(manager.state(for: first.id) == .downloaded(bytes: 1_024))
        #expect(manager.downloadedItems.map(\.id) == [first.id])
        #expect(manager.isDownloaded(first.id))
        #expect(!manager.isDownloaded(other.id))
        #expect(manager.downloadedItemsRevision != revision)
        await manager.removeAll()
    }

    @Test func progressPublishesAtMostOncePerIntervalAndFinishingAtOnce() async throws {
        let fixture = try DownloadFixture(progressInterval: .seconds(60))
        defer { fixture.cleanUp() }
        let log = DownloadSnapshotLog()
        await fixture.engine.observe { await log.append($0) }
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        let song = fixture.track("song")
        await fixture.engine.enqueue([song], collection: fixture.collection([song]), quality: .original)
        let request = try #require(await fixture.transport.requests.first)

        for bytes in [Int64(256), 512, 768] {
            await fixture.transport.emit(.progress(request.id, bytes: bytes, expected: 1_024))
        }

        #expect(await log.values.compactMap(\.progress).map(\.state) == [.downloading(progress: 0.25)])
        #expect(try fixture.database.downloadRecords(accountId: fixture.accountId).first?.progress == 0.25)
        await fixture.transport.complete(request.id, directory: fixture.directory, bytes: 1_024)
        #expect(await log.values.last?.items.first?.state == .downloaded(bytes: 1_024))
        await fixture.engine.removeAll(accountId: fixture.accountId)
    }

    /// iOS reports the same connection again when only its quality moved; each report looked for the server again.
    @MainActor
    @Test func onlyAnotherNetworkCountsAsAChange() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        let manager = DownloadManager(
            directory: fixture.directory, database: { fixture.database }, transport: fixture.transport,
            observesNetwork: false
        )
        let home = NetworkRoute(
            isConnected: true, isCellular: false, interfaces: ["en0"], gateways: [.hostPort(host: "192.0.2.1", port: 0)]
        )
        await manager.networkReported(home)
        await manager.networkReported(home)
        #expect(manager.networkChanges == 0)
        await manager.networkReported(NetworkRoute(isConnected: true, isCellular: true, interfaces: ["pdp_ip0"]))
        #expect(manager.networkChanges == 1)
        await manager.networkReported(home)
        await manager.networkReported(home)
        #expect(manager.networkChanges == 2)
        var otherWiFi = home
        otherWiFi.gateways = [.hostPort(host: "198.51.100.1", port: 0)]
        await manager.networkReported(otherWiFi)
        #expect(manager.networkChanges == 3)
    }

    @MainActor
    @Test func downloadedSongsAreNotRedrawnWhenMembershipStaysTheSame() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        let manager = DownloadManager(
            directory: fixture.directory, database: { fixture.database }, transport: fixture.transport,
            observesNetwork: false
        )
        await manager.activate(accountId: fixture.accountId, connection: fixture.connection)
        let first = fixture.track("first")
        let second = fixture.track("second")
        await manager.download(first)
        let request = try #require(await fixture.transport.requests.first { $0.id.itemId == first.id })
        await fixture.transport.complete(request.id, directory: fixture.directory, bytes: 1_024)
        #expect(manager.isDownloaded(first.id))
        let membership = DownloadObservationCounter()
        withObservationTracking {
            _ = manager.isDownloaded(first.id)
        } onChange: {
            membership.increment()
        }

        await manager.download(second)

        #expect(manager.state(for: second.id) == .downloading(progress: nil))
        #expect(membership.value == 0)
        let next = try #require(await fixture.transport.requests.first { $0.id.itemId == second.id })
        await fixture.transport.complete(next.id, directory: fixture.directory, bytes: 1_024)
        #expect(membership.value == 1)
        #expect(manager.isDownloaded(second.id))
        await manager.removeAll()
    }

    /// An album or playlist from a list's menu fetches its songs after the menu has closed, so a failure is kept for
    /// the main screen to tell, named, and nothing is queued.
    @MainActor
    @Test func aListDownloadWhoseSongsCantBeFetchedIsKeptForTheMainScreen() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        let manager = DownloadManager(
            directory: fixture.directory, database: { fixture.database }, transport: fixture.transport,
            observesNetwork: false
        )
        // music.example.test never resolves, so the album's songs can't be fetched.
        await manager.activate(accountId: fixture.accountId, connection: fixture.connection)
        await manager.download(
            album: AlbumSummary(id: "album-1", title: "Brat", artist: "Charli XCX", year: 2024, artworkURL: nil))
        #expect(manager.collectionFailure?.title == "Brat")
        #expect(manager.collectionFailure?.kind == .album)
        #expect(manager.collections.isEmpty)
    }

    @MainActor
    @Test func offlineStateNotifiesOnlyWhenItFlips() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        let manager = DownloadManager(
            directory: fixture.directory, database: { fixture.database }, transport: fixture.transport,
            observesNetwork: false
        )
        await manager.activate(accountId: fixture.accountId, connection: fixture.connection)
        manager.useReachability(.reachable, accountId: fixture.accountId)
        let offline = DownloadObservationCounter()
        withObservationTracking {
            _ = manager.isOffline
        } onChange: {
            offline.increment()
        }

        manager.useReachability(.reachable, accountId: fixture.accountId)
        await manager.download(fixture.track("song"))
        #expect(offline.value == 0)
        #expect(!manager.isOffline)

        manager.useReachability(.unreachable, accountId: fixture.accountId)
        #expect(offline.value == 1)
        #expect(manager.isOffline)
        await manager.removeAll()
    }

    @Test func restoredProgressIncludesAlreadyStoredBytes() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        try fixture.database.migrateDownloads()
        try fixture.database.setCurrentAccountId(fixture.accountId)
        let active = fixture.track("active")
        let completed = fixture.track("completed")
        let id = DownloadTaskID(accountId: fixture.accountId, itemId: active.id)
        try Data(repeating: 1, count: 100).write(to: fixture.directory.appending(path: "completed.flac"))
        try fixture.database.saveDownloads([
            DownloadRecord(
                accountId: fixture.accountId, itemId: active.id, state: "downloading", bytes: 128, quality: "original",
                metadata: JSONEncoder().encode(active), progress: 0.125, attempts: 1, taskId: id.attempt
            ),
            DownloadRecord(
                accountId: fixture.accountId, itemId: completed.id, state: "downloaded", bytes: 100,
                quality: "original",
                path: "completed.flac", metadata: JSONEncoder().encode(completed)
            ),
        ])
        await fixture.transport.setRestored([id])
        await fixture.transport.setRestorationEvent(.progress(id, bytes: 256, expected: 1_024))
        let log = DownloadSnapshotLog()

        await fixture.engine.observe { await log.append($0) }

        #expect(await log.values.last?.storage.accountBytes == 356)
        #expect(await log.values.last?.storage.totalBytes == 356)
        await fixture.transport.emit(.progress(id, bytes: 512, expected: 1_024))
        #expect(await log.values.last?.storage.accountBytes == 612)
        #expect(await log.values.last?.storage.totalBytes == 612)
        await fixture.engine.removeAll(accountId: fixture.accountId)
    }

    @MainActor
    @Test func progressInvalidatesOnlyTheAffectedSongsState() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        let manager = DownloadManager(
            directory: fixture.directory, database: { fixture.database }, transport: fixture.transport,
            observesNetwork: false
        )
        await manager.activate(accountId: fixture.accountId, connection: fixture.connection)
        let first = fixture.track("first")
        let other = fixture.track("other")
        await manager.download(first)
        await manager.download(other)
        let request = try #require(await fixture.transport.requests.first { $0.id.itemId == first.id })
        let lists = DownloadObservationCounter()
        let changedSong = DownloadObservationCounter()
        let unchangedSong = DownloadObservationCounter()
        withObservationTracking {
            _ = manager.items
            _ = manager.collections
            _ = manager.downloadedItems
            _ = manager.downloadedItemsRevision
        } onChange: {
            lists.increment()
        }
        withObservationTracking {
            _ = manager.state(for: first.id)
        } onChange: {
            changedSong.increment()
        }
        withObservationTracking {
            _ = manager.state(for: other.id)
        } onChange: {
            unchangedSong.increment()
        }

        await fixture.transport.emit(.progress(request.id, bytes: 256, expected: 1_024))

        #expect(manager.state(for: first.id) == .downloading(progress: 0.25))
        #expect(lists.value == 0)
        #expect(changedSong.value == 1)
        #expect(unchangedSong.value == 0)
        await manager.removeAll()
    }

    @MainActor
    @Test func downloadedMembershipTracksCompletionRemovalAndAccountSwitches() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        let manager = DownloadManager(
            directory: fixture.directory, database: { fixture.database }, transport: fixture.transport,
            observesNetwork: false
        )
        await manager.activate(accountId: fixture.accountId, connection: fixture.connection)
        let song = fixture.track("same-id")
        let removed = fixture.track("removed")
        await manager.download(song)
        await manager.download(removed)
        #expect(!manager.isDownloaded(song.id))
        for request in await fixture.transport.requests {
            await fixture.transport.complete(request.id, directory: fixture.directory, bytes: 100)
        }
        #expect(manager.isDownloaded(song.id))
        #expect(manager.isDownloaded(removed.id))
        await manager.remove(removed)
        #expect(!manager.isDownloaded(removed.id))
        #expect(manager.downloadedItems.map(\.id) == [song.id])
        var settings = manager.settings
        settings.offlineMode = true
        await manager.update(settings: settings)
        #expect(manager.canPlay(song.id))
        #expect(!manager.canPlay(removed.id))

        let otherAccount = UUID()
        await manager.activate(accountId: otherAccount, connection: fixture.connection)
        #expect(!manager.isDownloaded(song.id))
        #expect(manager.state(for: song.id) == nil)
        await manager.download(song)
        #expect(!manager.isDownloaded(song.id))
        let request = try #require(await fixture.transport.requests.last)
        await fixture.transport.complete(request.id, directory: fixture.directory, bytes: 60)
        #expect(manager.isDownloaded(song.id))
        await manager.removeAll()
        #expect(!manager.isDownloaded(song.id))
        await manager.activate(accountId: fixture.accountId, connection: fixture.connection)
        #expect(manager.isDownloaded(song.id))
        #expect(!manager.isDownloaded(removed.id))
        await manager.activate(accountId: nil, connection: nil)
        #expect(!manager.isDownloaded(song.id))
        #expect(manager.downloadedItems.isEmpty)
        #expect(manager.state(for: song.id) == nil)
    }

    @MainActor
    @Test func downloadFeedbackReceivesOneTerminalChangePerAttempt() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        let manager = DownloadManager(
            directory: fixture.directory, database: { fixture.database }, transport: fixture.transport,
            observesNetwork: false
        )
        await manager.activate(accountId: fixture.accountId, connection: fixture.connection)
        let song = fixture.track("feedback")
        await manager.download(song)
        let first = try #require(await fixture.transport.requests.first)
        #expect(manager.state(for: song.id) == .downloading(progress: nil))
        let failureChanges = DownloadObservationCounter()
        withObservationTracking {
            _ = manager.state(for: song.id)
            _ = manager.lastError
        } onChange: {
            failureChanges.increment()
        }

        await fixture.transport.emit(.failed(first.id, resumeData: nil, retryable: false))

        #expect(manager.state(for: song.id) == .failed)
        #expect(manager.lastError != nil)
        #expect(failureChanges.value == 1)
        let repeatedFailureChanges = DownloadObservationCounter()
        withObservationTracking {
            _ = manager.state(for: song.id)
            _ = manager.lastError
        } onChange: {
            repeatedFailureChanges.increment()
        }
        await fixture.transport.emit(.failed(first.id, resumeData: nil, retryable: false))
        #expect(repeatedFailureChanges.value == 0)

        await manager.download(song)
        let retry = try #require(await fixture.transport.requests.last)
        #expect(retry.id != first.id)
        #expect(manager.lastError == nil)
        let completionChanges = DownloadObservationCounter()
        withObservationTracking {
            _ = manager.state(for: song.id)
        } onChange: {
            completionChanges.increment()
        }
        await fixture.transport.complete(retry.id, directory: fixture.directory, bytes: 128)
        #expect(manager.state(for: song.id) == .downloaded(bytes: 128))
        #expect(completionChanges.value == 1)
        let repeatedCompletionChanges = DownloadObservationCounter()
        withObservationTracking {
            _ = manager.state(for: song.id)
        } onChange: {
            repeatedCompletionChanges.increment()
        }
        await fixture.transport.complete(retry.id, directory: fixture.directory, bytes: 128)
        #expect(repeatedCompletionChanges.value == 0)
        #expect(manager.lastError == nil)
        await manager.removeAll()
    }

    @MainActor
    @Test func cancellingAQueuedDownloadClearsItsStatusWithoutAnError() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        let manager = DownloadManager(
            directory: fixture.directory, database: { fixture.database }, transport: fixture.transport,
            observesNetwork: false
        )
        await manager.activate(accountId: fixture.accountId, connection: nil)
        let song = fixture.track("cancelled-feedback")
        await manager.download(song)
        #expect(manager.state(for: song.id) == .queued)
        #expect(await fixture.transport.requests.isEmpty)
        let changes = DownloadObservationCounter()
        withObservationTracking {
            _ = manager.state(for: song.id)
        } onChange: {
            changes.increment()
        }

        await manager.remove(song)

        #expect(manager.state(for: song.id) == nil)
        #expect(manager.lastError == nil)
        #expect(changes.value == 1)
    }

    @Test func retriesWithResumeDataAndEndsInFailedAfterThreeAttempts() async throws {
        let fixture = try DownloadFixture(retryInterval: 0.005)
        defer { fixture.cleanUp() }
        await fixture.engine.start()
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        let track = fixture.track("retry")
        await fixture.engine.enqueue([track], collection: fixture.collection([track]), quality: .high)
        for attempt in 1...3 {
            try await downloadEventually { await fixture.transport.requests.count == attempt }
            let request = try #require(await fixture.transport.requests.last)
            await fixture.transport.fail(request.id, resumeData: Data([UInt8(attempt)]))
        }
        let record = try #require(fixture.database.downloadRecords(accountId: fixture.accountId).first)
        #expect(record.state == "failed")
        #expect(record.attempts == 3)
        #expect(await fixture.transport.requests.map(\.resumeData) == [nil, Data([1]), Data([2])])
        #expect(await fixture.engine.localSource(accountId: fixture.accountId, itemId: track.id) == nil)
    }

    @Test func aTryThatMovedTheSongOnAndCanResumeDoesNotCountTowardGivingUp() async throws {
        let fixture = try DownloadFixture(retryInterval: 0.005)
        defer { fixture.cleanUp() }
        await fixture.engine.start()
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        let track = fixture.track("long")
        await fixture.engine.enqueue([track], collection: fixture.collection([track]), quality: .original)
        let megabyte: Int64 = 1_048_576
        for attempt in 1...5 {
            try await downloadEventually { await fixture.transport.requests.count == attempt }
            let request = try #require(await fixture.transport.requests.last)
            await fixture.transport.emit(
                .progress(request.id, bytes: Int64(attempt) * megabyte, expected: 20 * megabyte))
            await fixture.transport.fail(request.id, resumeData: Data([UInt8(attempt)]))
        }
        try await downloadEventually { await fixture.transport.requests.count == 6 }
        let record = try #require(fixture.database.downloadRecords(accountId: fixture.accountId).first)
        #expect(record.state == "downloading")
        #expect(record.attempts == 1)
        #expect(await fixture.transport.requests.last?.resumeData == Data([5]))
    }

    @Test func downloadsKeepMeteredWiFiUnderTheCellularChoice() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        let song = fixture.track("song")
        let refused = try await DownloadEngine.request(
            track: song, quality: .original, connection: fixture.connection, allowsCellular: false)
        #expect(!refused.allowsCellularAccess)
        #expect(!refused.allowsExpensiveNetworkAccess)
        let allowed = try await DownloadEngine.request(
            track: song, quality: .original, connection: fixture.connection, allowsCellular: true)
        #expect(allowed.allowsCellularAccess)
        #expect(allowed.allowsExpensiveNetworkAccess)
    }

    @Test func unknownLengthDoesNotInventProgressAndOfflinePolicyStopsNewTransfers() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        let log = DownloadSnapshotLog()
        await fixture.engine.observe { await log.append($0) }
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        var settings = DownloadSettings()
        settings.offlineMode = true
        await fixture.engine.update(settings: settings, for: fixture.accountId)
        let song = fixture.track("offline")
        await fixture.engine.enqueue([song], collection: fixture.collection([song]), quality: .normal)
        #expect(await fixture.transport.requests.isEmpty)
        #expect(await log.values.last?.isOffline == true)
        settings.offlineMode = false
        await fixture.engine.update(settings: settings, for: fixture.accountId)
        let request = try #require(await fixture.transport.requests.first)
        await fixture.transport.emit(.progress(request.id, bytes: 2_000_000, expected: -1))
        #expect(await log.values.last?.items.first?.state == .downloading(progress: nil))
        await fixture.engine.networkChanged(connected: false, cellular: false)
        #expect(await log.values.last?.isOffline == true)
        #expect(await fixture.transport.isSuspended)
        await fixture.engine.removeAll(accountId: fixture.accountId)
    }

    @Test func accountsKeepSeparateFilesPreferencesAndRemoval() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        let log = DownloadSnapshotLog()
        await fixture.engine.observe { await log.append($0) }
        let otherAccountId = UUID()
        let song = fixture.track("same-id")
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        var settings = DownloadSettings()
        settings.quality = .normal
        settings.allowsCellular = true
        await fixture.engine.update(settings: settings, for: fixture.accountId)
        await fixture.engine.enqueue([song], collection: fixture.collection([song]), quality: .original)
        let first = try #require(await fixture.transport.requests.last)
        await fixture.transport.complete(first.id, directory: fixture.directory, bytes: 100)
        await fixture.engine.activate(accountId: otherAccountId, connection: fixture.connection)
        #expect(await log.values.last?.settings == DownloadSettings())
        var collection = fixture.collection([song])
        collection.accountId = otherAccountId
        await fixture.engine.enqueue([song], collection: collection, quality: .high)
        let second = try #require(await fixture.transport.requests.last)
        await fixture.transport.complete(second.id, directory: fixture.directory, bytes: 60)
        let firstSource = await fixture.engine.localSource(accountId: fixture.accountId, itemId: song.id)
        let secondSource = await fixture.engine.localSource(accountId: otherAccountId, itemId: song.id)
        #expect(firstSource != secondSource)
        #expect(await log.values.last?.storage.accountBytes == 60)
        #expect(await log.values.last?.storage.totalBytes == 160)
        await fixture.engine.removeAll(accountId: fixture.accountId)
        #expect(await fixture.engine.localSource(accountId: fixture.accountId, itemId: song.id) == nil)
        #expect(await fixture.engine.localSource(accountId: otherAccountId, itemId: song.id) == secondSource)
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        #expect(await log.values.last?.settings == settings)
    }

    @Test func switchingAccountsReleasesTransferSlotsAndKeepsTheOtherQueue() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        await fixture.engine.start()
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        let firstSongs = (1...3).map { fixture.track("first-\($0)") }
        await fixture.engine.enqueue(firstSongs, collection: fixture.collection(firstSongs), quality: .original)
        let other = UUID()
        await fixture.engine.activate(accountId: other, connection: fixture.connection)
        let otherSongs = (1...3).map { fixture.track("other-\($0)") }
        var otherCollection = fixture.collection(otherSongs)
        otherCollection.accountId = other
        await fixture.engine.enqueue(otherSongs, collection: otherCollection, quality: .original)
        #expect(await fixture.transport.requests.count == 6)
        #expect(try fixture.database.downloadRecords(accountId: fixture.accountId).allSatisfy { $0.state == "queued" })
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        #expect(await fixture.transport.requests.count == 9)
        #expect(await fixture.transport.peakActiveCount == 3)
        await fixture.engine.removeAll(accountId: fixture.accountId)
        await fixture.engine.removeAll(accountId: other)
    }

    @Test func removingACollectionRetainsSharedSongsAndLateCompletionsAreDiscarded() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        await fixture.engine.start()
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        let song = fixture.track("shared")
        await fixture.engine.enqueue([song], collection: fixture.collection([song]), quality: .original)
        var playlist = fixture.collection([song])
        playlist.id = "playlist"
        playlist.kind = "playlist"
        await fixture.engine.enqueue([song], collection: playlist, quality: .original)
        let request = try #require(await fixture.transport.requests.first)
        await fixture.transport.complete(request.id, directory: fixture.directory, bytes: 100)
        await fixture.engine.removeCollection(accountId: fixture.accountId, id: "album", kind: "album")
        #expect(await fixture.engine.localSource(accountId: fixture.accountId, itemId: song.id) != nil)
        await fixture.engine.removeCollection(accountId: fixture.accountId, id: "playlist", kind: "playlist")
        #expect(await fixture.engine.localSource(accountId: fixture.accountId, itemId: song.id) == nil)

        await fixture.engine.enqueue([song], collection: fixture.collection([song]), quality: .original)
        let pending = try #require(await fixture.transport.requests.last)
        await fixture.engine.removeSong(accountId: fixture.accountId, itemId: song.id)
        let staged = fixture.directory.appending(path: "late-completion")
        try Data([1, 2, 3]).write(to: staged)
        await fixture.transport.emit(.completed(pending.id, file: staged, bytes: 3))
        #expect(!FileManager.default.fileExists(atPath: staged.path(percentEncoded: false)))
        #expect(try fixture.database.downloadRecords(accountId: fixture.accountId).isEmpty)
    }

    @Test(arguments: [true, false])
    func partialRemovalForgetsFilesDeletedBeforeALaterFailure(removeAll: Bool) async throws {
        let deletion = DownloadDeletionFailure()
        let fixture = try DownloadFixture(removeFile: { try deletion.remove($0) })
        defer { fixture.cleanUp() }
        let log = DownloadSnapshotLog()
        await fixture.engine.observe { await log.append($0) }
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        let songs = (1...3).map { fixture.track("song-\($0)") }
        await fixture.engine.enqueue(songs, collection: fixture.collection(songs), quality: .original)
        for request in await fixture.transport.requests {
            await fixture.transport.complete(request.id, directory: fixture.directory, bytes: 100)
        }
        let original = try fixture.database.downloadRecords(accountId: fixture.accountId)
        #expect(original.count == songs.count)

        if removeAll {
            await fixture.engine.removeAll(accountId: fixture.accountId)
        } else {
            await fixture.engine.removeCollection(accountId: fixture.accountId, id: "album", kind: "album")
        }

        let removed = Set(
            original.compactMap { record -> String? in
                guard let path = record.path,
                    !FileManager.default.fileExists(
                        atPath: fixture.directory.appending(path: path).path(percentEncoded: false))
                else { return nil }
                return record.itemId
            })
        #expect(removed.count == 1)
        let retained = Set(songs.map(\.id)).subtracting(removed)
        #expect(Set(try fixture.database.downloadRecords(accountId: fixture.accountId).map(\.itemId)) == retained)
        let snapshot = try #require(await log.values.last)
        #expect(snapshot.error != nil)
        #expect(Set(snapshot.items.filter(\.isDownloaded).map(\.id)) == retained)
        #expect(snapshot.storage.accountBytes == 200)
        for song in songs {
            let source = await fixture.engine.localSource(accountId: fixture.accountId, itemId: song.id)
            #expect((source != nil) == retained.contains(song.id))
        }
    }

    @Test func partialRemoveAllCancelsReconciledTransfersAndReleasesTheirSlots() async throws {
        let deletion = DownloadDeletionFailure()
        let fixture = try DownloadFixture(removeFile: { try deletion.remove($0) })
        defer { fixture.cleanUp() }
        try fixture.database.migrateDownloads()
        let songs = (1...3).map { fixture.track("restored-\($0)") }
        let ids = songs.map { DownloadTaskID(accountId: fixture.accountId, itemId: $0.id) }
        for (song, id) in zip(songs, ids) {
            let path = DownloadEngine.relativePath(
                accountId: fixture.accountId, itemId: song.id, container: song.container)
            let file = fixture.directory.appending(path: path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1, 2, 3]).write(to: file)
            try fixture.database.saveDownload(
                DownloadRecord(
                    accountId: fixture.accountId, itemId: song.id, state: "downloading", quality: "original",
                    path: path,
                    metadata: JSONEncoder().encode(song), attempts: 1, taskId: id.attempt
                ))
        }
        await fixture.transport.setRestored(ids)
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        await fixture.engine.removeAll(accountId: fixture.accountId)

        let retained = Set(try fixture.database.downloadRecords(accountId: fixture.accountId).map(\.itemId))
        let removed = ids.filter { !retained.contains($0.itemId) }
        #expect(removed.count == 1)
        #expect(Set(await fixture.transport.cancelled) == Set(removed))
        let removedID = try #require(removed.first)
        await fixture.transport.emit(.failed(removedID, resumeData: Data([1]), retryable: true))
        let staged = fixture.directory.appending(path: "late-partial-removal")
        try Data([1, 2, 3]).write(to: staged)
        await fixture.transport.emit(.completed(removedID, file: staged, bytes: 3))
        #expect(!FileManager.default.fileExists(atPath: staged.path(percentEncoded: false)))

        let additions = (1...3).map { fixture.track("new-\($0)") }
        await fixture.engine.enqueue(additions, collection: fixture.collection(additions), quality: .original)
        #expect(await fixture.transport.requests.count == 1)
        for id in ids where retained.contains(id.itemId) {
            await fixture.transport.complete(id, directory: fixture.directory, bytes: 100)
        }
        #expect(await fixture.transport.requests.count == 3)
        #expect(await fixture.transport.peakActiveCount == 3)
        await fixture.engine.removeAll(accountId: fixture.accountId)
    }

    @Test func reattachesExistingBackgroundTasksWithoutStartingDuplicates() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        try fixture.database.migrateDownloads()
        let song = fixture.track("restored")
        try fixture.database.saveDownload(
            DownloadRecord(
                accountId: fixture.accountId, itemId: song.id, state: "downloading", quality: "original",
                metadata: JSONEncoder().encode(song), attempts: 1
            ))
        let id = DownloadTaskID(accountId: fixture.accountId, itemId: song.id)
        await fixture.transport.setRestored([id])
        await fixture.engine.start()
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        #expect(await fixture.transport.requests.isEmpty)
        await fixture.transport.complete(id, directory: fixture.directory, bytes: 100)
        #expect(await fixture.engine.localSource(accountId: fixture.accountId, itemId: song.id) != nil)
    }

    @Test func persistsACompletionDeliveredBeforeTaskRestorationFinishes() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        try fixture.database.migrateDownloads()
        let song = fixture.track("finished-before-restoration")
        let id = DownloadTaskID(accountId: fixture.accountId, itemId: song.id)
        try fixture.database.saveDownload(
            DownloadRecord(
                accountId: fixture.accountId, itemId: song.id, state: "downloading", quality: "original",
                metadata: JSONEncoder().encode(song), attempts: 1, taskId: id.attempt
            ))
        let file = fixture.directory.appending(path: "restored-file")
        try Data(repeating: 1, count: 100).write(to: file)
        await fixture.transport.setRestorationEvent(.completed(id, file: file, bytes: 100))
        await fixture.engine.start()
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        #expect(await fixture.transport.requests.isEmpty)
        #expect(await fixture.engine.localSource(accountId: fixture.accountId, itemId: song.id) != nil)
        #expect(try fixture.database.downloadRecords(accountId: fixture.accountId).first?.state == "downloaded")
    }

    @MainActor
    @Test func aDownloadThatWontPlayWholeStreamsAndDownloadsAgain() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        let account = try fixture.database.save(
            Account(
                serverId: "server", serverName: "Music", userId: "user", userName: "Listener",
                addresses: [fixture.connection.baseURL]
            ))
        try fixture.database.setCurrentAccountId(account.id)
        let manager = DownloadManager(
            directory: fixture.directory, database: { fixture.database }, transport: fixture.transport,
            observesNetwork: false
        )
        await manager.activate(accountId: account.id, connection: fixture.connection)
        let song = fixture.track("cut-off")
        await manager.download(song)
        let request = try #require(await fixture.transport.requests.first)
        // The server ended the transfer a minute into the three-minute song.
        let file = try WholeSongFixture.write(WholeSongFixture.cutOffFLAC, in: fixture.directory)
        await fixture.transport.emit(
            .completed(request.id, file: file, bytes: Int64(WholeSongFixture.cutOffFLAC.count)))
        try await downloadEventually {
            (try? fixture.database.downloadRecords(accountId: account.id))?.first?.state == "downloaded"
        }
        let resolver = PlayerStreamResolver(networkKind: { .wifi }, downloads: manager)
        resolver.configure(connection: fixture.connection, settings: .init(onWiFi: .original))
        resolver.prepare(song, next: nil)

        let source = try await resolver.source(for: song)
        #expect(!source.isLocalFile)
        try await downloadEventually { await fixture.transport.requests.count == 2 }
    }

    @MainActor
    @Test func resolverPrefersTheCurrentAccountsCompletedLocalFile() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        let account = try fixture.database.save(
            Account(
                serverId: "server", serverName: "Music", userId: "user", userName: "Listener",
                addresses: [fixture.connection.baseURL]
            ))
        try fixture.database.setCurrentAccountId(account.id)
        let manager = DownloadManager(
            directory: fixture.directory, database: { fixture.database }, transport: fixture.transport,
            observesNetwork: false
        )
        await manager.activate(accountId: account.id, connection: fixture.connection)
        let song = fixture.track("local")
        await manager.download(song)
        let request = try #require(await fixture.transport.requests.first)
        let file = try WholeSongFixture.write(in: fixture.directory)
        await fixture.transport.emit(.completed(request.id, file: file, bytes: Int64(WholeSongFixture.flac.count)))
        let resolver = PlayerStreamResolver(networkKind: { .wifi }, downloads: manager)
        resolver.configure(connection: fixture.connection, settings: .init(onWiFi: .high))
        resolver.prepare(song, next: nil)
        let source = try await resolver.source(for: song)
        guard case .file(let url, let headers, let container) = source else {
            Issue.record("Expected downloaded audio instead of a transcode")
            return
        }
        #expect(url.isFileURL)
        #expect(url.path().contains(account.id.uuidString))
        #expect(headers.isEmpty)
        #expect(container == "flac")
        var settings = manager.settings
        settings.offlineMode = true
        await manager.update(settings: settings)
        await #expect(throws: DownloadPlaybackError.self) {
            try await resolver.source(for: fixture.track("not-downloaded"))
        }
    }

    @Test func localFileFactoryDecodesAndSeeksWithoutAStreamCache() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "local.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 441))
        buffer.frameLength = 441
        for index in 0..<441 { buffer.floatChannelData?[0][index] = 0.25 }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        let source = try PCMSourceFactory.downloadedFiles.open(.file(url: url, headers: [:], container: "wav"), 0.005)
        #expect(source.knownLengthInFrames == 441)
        #expect(source.position == 221)
        let decoded = try #require(try source.read(maxFrames: 10))
        #expect(decoded.frameLength == 10)
        #expect(abs((decoded.floatChannelData?[0][0] ?? 0) - 0.25) < 0.001)
    }

    @Test func downloadQualityAlwaysUsesItsRequestedFormat() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        var song = fixture.track("song")
        song.container = "mp3"
        song.bitrate = 128_000
        let original = try await DownloadEngine.request(
            track: song, quality: .original, connection: fixture.connection, allowsCellular: false)
        #expect(original.url?.path().hasSuffix("/Audio/song/stream") == true)
        #expect(
            URLComponents(url: try #require(original.url), resolvingAgainstBaseURL: false)?.queryItems?.contains(
                URLQueryItem(name: "static", value: "true")) == true)
        for (quality, bitrate) in [(DownloadQuality.high, "320000"), (.normal, "192000")] {
            let request = try await DownloadEngine.request(
                track: song, quality: quality, connection: fixture.connection, allowsCellular: true)
            #expect(request.url?.path().hasSuffix("/Audio/song/stream.mp3") == true)
            #expect(
                URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems?.contains(
                    URLQueryItem(name: "audioBitRate", value: bitrate)) == true)
            #expect(request.value(forHTTPHeaderField: "Authorization") == fixture.connection.authorization)
            #expect(request.url?.absoluteString.contains(fixture.connection.authorization) == false)
        }
    }

    @Test func eachQualityNamesItsTierBitrateAndTitle() {
        #expect(DownloadQuality.allCases.map(\.rawValue) == ["original", "high", "normal", "small", "smallest"])
        let tiers: [AllstarrPlaybackTier] = [.original, .high, .normal, .low, .lowest]
        #expect(DownloadQuality.allCases.map(\.allstarrTier) == tiers)
        let bitrates: [Int?] = [nil, 256_000, 160_000, 96_000, 64_000]
        #expect(DownloadQuality.allCases.map(\.bitrate) == bitrates)
        #expect(DownloadQuality.allCases.map(\.converts) == [false, true, true, true, true])
        #expect(
            DownloadQuality.allCases.map(\.title) == [
                "Original", "High · 256 kbps", "Normal · 160 kbps", "Small · 96 kbps", "Smallest · 64 kbps",
            ])
        // Records and settings saved before the smaller qualities existed read as they did.
        #expect(DownloadQuality(rawValue: "high") == .high && DownloadQuality(rawValue: "normal") == .normal)
    }

    @Test func theSmallestQualitiesAreOfferedOnlyWhereTheServerConvertsDownloads() {
        let converts = AllstarrCapabilities(serverVersion: "2", apiVersion: 2, features: ["resumableDownloads": true])
        let older = AllstarrCapabilities(
            serverVersion: "2", apiVersion: 2, features: ["tracks": true, "resumableDownloads": false])
        let withoutConversion: [DownloadQuality] = [.original, .high, .normal]
        #expect(DownloadQuality.offered(for: converts) == withoutConversion + [.small, .smallest])
        #expect(DownloadQuality.offered(for: older) == withoutConversion)
        #expect(DownloadQuality.offered(for: nil) == withoutConversion)
    }

    @Test func aDownloadAsksAllstarrForItsLinkOnlyWhereTheServerConvertsDownloads() async throws {
        let asked = Mutex<[PlaybackResolveBody]>([])
        let server = ServerTestSession { request in
            let body = try playbackResolveBody(request)
            asked.withLock { $0.append(body) }
            return try playbackResolveResponse(
                request, body: playbackResolveAnswer(link: "https://media.example.test/allstarr/v1/stream/signed-token")
            )
        }
        defer { withExtendedLifetime(server) {} }
        let allstarr = JellyfinConnection(
            baseURL: server.address, authorization: "test-authorization", deviceId: "device", userId: "user",
            isAllstarr: true
        )
        let jellyfin = JellyfinConnection(
            baseURL: server.address, authorization: "test-authorization", deviceId: "device", userId: "user",
            isAllstarr: false
        )
        let converts = AllstarrCapabilities(serverVersion: "2", apiVersion: 2, features: ["resumableDownloads": true])
        let older = AllstarrCapabilities(serverVersion: "2", apiVersion: 2, features: ["tracks": true])
        let song = PlayableTrack(id: "ext-deezer-song-1", title: "Song", artist: "Artist", container: "flac")

        let resolved = try await DownloadEngine.request(
            track: song, quality: .smallest, connection: allstarr, allowsCellular: false,
            capabilities: converts, session: server.session
        )
        // The signed link as the server wrote it, with nothing of the account's added.
        #expect(resolved.url?.absoluteString == "https://media.example.test/allstarr/v1/stream/signed-token")
        #expect(resolved.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(resolved.allHTTPHeaderFields?.isEmpty != false)
        #expect(!resolved.allowsCellularAccess && !resolved.allowsExpensiveNetworkAccess)
        #expect(
            asked.withLock { $0 } == [
                PlaybackResolveBody(trackId: "ext-deezer-song-1", tier: "lowest", purpose: "download")
            ])

        // A server that doesn't announce converted downloads, and a plain Jellyfin one, keep the stream route.
        let others: [(JellyfinConnection, AllstarrCapabilities?)] = [
            (allstarr, older), (allstarr, nil), (jellyfin, converts),
        ]
        for (connection, capabilities) in others {
            let request = try await DownloadEngine.request(
                track: song, quality: .normal, connection: connection, allowsCellular: true,
                capabilities: capabilities, session: server.session
            )
            #expect(request.url?.path().hasSuffix("/Audio/ext-deezer-song-1/stream.mp3") == true)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "test-authorization")
        }
        // There the two smallest come as the stream route's smallest.
        let smallest = try await DownloadEngine.request(
            track: song, quality: .smallest, connection: jellyfin, allowsCellular: true)
        #expect(
            URLComponents(url: try #require(smallest.url), resolvingAgainstBaseURL: false)?.queryItems?
                .contains(URLQueryItem(name: "audioBitRate", value: "128000")) == true)
        #expect(asked.withLock { $0.count } == 1)
    }

    @Test func convertedQualitiesTransferTwoAtATimeAndOriginalsTakeTheThirdPlace() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        await fixture.engine.start()
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        let converted = (1...4).map { fixture.track("converted-\($0)") }
        await fixture.engine.enqueue(converted, collection: fixture.collection(converted), quality: .normal)
        #expect(await fixture.transport.requests.count == 2)

        // A file sent as it is doesn't wait for the server to convert anything.
        let originals = (1...2).map { fixture.track("original-\($0)") }
        await fixture.engine.enqueue(
            originals, collection: fixture.collection(converted + originals), quality: .original)
        #expect(await fixture.transport.requests.count == 3)
        #expect(await fixture.transport.requests.last?.id.itemId.hasPrefix("original-") == true)

        // A finished conversion frees its place for the next one, which was queued before the other original.
        let first = try #require(await fixture.transport.requests.first)
        await fixture.transport.complete(first.id, directory: fixture.directory, bytes: 64)
        #expect(await fixture.transport.requests.count == 4)
        #expect(await fixture.transport.requests.last?.id.itemId.hasPrefix("converted-") == true)
        #expect(await fixture.transport.peakActiveCount == 3)
        #expect(
            try fixture.database.downloadRecords(accountId: fixture.accountId).filter { $0.state == "queued" }.count
                == 2)
        await fixture.engine.removeAll(accountId: fixture.accountId)
    }

    @Test func aBusyServersWaitIsTakenWithoutCountingATry() async throws {
        let fixture = try DownloadFixture(retryInterval: 0.005)
        defer { fixture.cleanUp() }
        await fixture.engine.start()
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        let song = fixture.track("busy")
        await fixture.engine.enqueue([song], collection: fixture.collection([song]), quality: .normal)
        let first = try #require(await fixture.transport.requests.first)
        let asked = Date()

        await fixture.transport.emit(.refused(first.id, status: 503, retryAfter: 30))

        let waiting = try #require(fixture.database.downloadRecords(accountId: fixture.accountId).first)
        #expect(waiting.state == "queued")
        #expect(waiting.attempts == 0)
        let wait = try #require(waiting.retryAt).timeIntervalSince(asked)
        #expect(wait > 29 && wait < 32)
        // Nothing is asked again before the server's time, however short the engine's own retry pause.
        try await Task.sleep(for: .milliseconds(60))
        #expect(await fixture.transport.requests.count == 1)
        await fixture.engine.removeAll(accountId: fixture.accountId)
    }

    @Test func aRefusalCountsAsATryOnlyWhenAnotherCouldGoBetter() async throws {
        let fixture = try DownloadFixture(retryInterval: 60)
        defer { fixture.cleanUp() }
        await fixture.engine.start()
        await fixture.engine.activate(accountId: fixture.accountId, connection: fixture.connection)
        let unlucky = fixture.track("server-error")
        let missing = fixture.track("missing")
        await fixture.engine.enqueue(
            [unlucky, missing], collection: fixture.collection([unlucky, missing]), quality: .original)
        let requests = await fixture.transport.requests
        let unluckyRequest = try #require(requests.first { $0.id.itemId == unlucky.id })
        let missingRequest = try #require(requests.first { $0.id.itemId == missing.id })

        // A busy answer without a time to come back is an ordinary failed try.
        await fixture.transport.emit(.refused(unluckyRequest.id, status: 503, retryAfter: nil))
        await fixture.transport.emit(.refused(missingRequest.id, status: 404, retryAfter: nil))

        let records = try fixture.database.downloadRecords(accountId: fixture.accountId)
        let retried = try #require(records.first { $0.itemId == unlucky.id })
        #expect(retried.state == "queued" && retried.attempts == 1 && retried.retryAt != nil)
        #expect(records.first { $0.itemId == missing.id }?.state == "failed")
        await fixture.engine.removeAll(accountId: fixture.accountId)
    }

    @MainActor
    @Test func aDownloadCanChooseItsOwnQuality() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        let manager = DownloadManager(
            directory: fixture.directory, database: { fixture.database }, transport: fixture.transport,
            observesNetwork: false
        )
        await manager.activate(accountId: fixture.accountId, connection: fixture.connection)
        var settings = manager.settings
        settings.quality = .high
        await manager.update(settings: settings)

        await manager.download(fixture.track("at-the-setting"))
        await manager.download(fixture.track("chosen"), quality: .smallest)

        let records = try fixture.database.downloadRecords(accountId: fixture.accountId)
        #expect(records.first { $0.itemId == "at-the-setting" }?.quality == "high")
        #expect(records.first { $0.itemId == "chosen" }?.quality == "smallest")
        #expect(manager.items.first { $0.id == "chosen" }?.quality == .smallest)
        #expect(manager.settings.quality == .high)
        await manager.removeAll()
    }

    @Test func pendingReportsSurviveRelaunchAndFlushInOrderWithoutCrossingAccounts() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.cleanUp() }
        let transport = DownloadReportTransport()
        let queue = PendingReportQueue(database: { fixture.database }, transport: transport)
        await queue.configure(accountId: fixture.accountId, connection: fixture.connection, online: false)
        for kind in ["started", "progress", "stopped"] {
            try await queue.enqueue(fixture.report(kind), connection: fixture.connection)
        }
        var other = fixture.report("started")
        other.accountId = UUID()
        try await queue.enqueue(other, connection: fixture.connection)
        #expect(await transport.sent.isEmpty)
        let restored = PendingReportQueue(database: { fixture.database }, transport: transport)
        await transport.failNext()
        await restored.configure(accountId: fixture.accountId, connection: fixture.connection, online: true)
        #expect(try fixture.database.pendingReports(accountId: fixture.accountId).count == 3)
        await restored.setOnline(true)
        #expect(await transport.sent.map(\.kind) == ["started", "progress", "stopped"])
        #expect(try fixture.database.pendingReports(accountId: fixture.accountId).isEmpty)
        #expect(try fixture.database.pendingReports(accountId: other.accountId).count == 1)
    }

    @Test func additiveMigrationPreservesAccountsAndSettingsAndCanBeReopened() throws {
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(
            Account(serverId: "server", serverName: "Music", userId: "user", userName: "Listener", addresses: []))
        try database.setSetting("unchanged", forKey: "existing")
        try database.migrateDownloads()
        try database.migrateDownloads()
        let record = DownloadRecord(
            accountId: account.id, itemId: "song", state: "queued", quality: "original", metadata: Data())
        try database.saveDownload(record)
        let reopened = try AppDatabase(database.writer)
        // Compare identity: the database stores dates at millisecond precision.
        #expect(try reopened.accounts().map(\.id) == [account.id])
        #expect(try reopened.setting(String.self, forKey: "existing") == "unchanged")
        #expect(try reopened.downloadRecords(accountId: account.id).map(\.itemId) == ["song"])
        #expect(try reopened.downloadCollections(accountId: account.id).isEmpty)
        #expect(try reopened.pendingReports(accountId: account.id).isEmpty)
    }
}

private struct DownloadFixture: Sendable {
    let database: AppDatabase
    let directory: URL
    let accountId = UUID()
    let transport: DownloadTestTransport
    let engine: DownloadEngine
    let connection = JellyfinConnection(
        baseURL: URL(string: "https://music.example.test")!, authorization: "test-authorization", deviceId: "device",
        userId: "user", isAllstarr: false
    )

    init(
        retryInterval: TimeInterval = 2,
        progressInterval: Duration = .zero,
        removeFile: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    ) throws {
        let database = try AppDatabase.makeInMemory()
        self.database = database
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "downloads test-\(UUID().uuidString)", directoryHint: .isDirectory)
        self.directory = directory
        let transport = DownloadTestTransport()
        self.transport = transport
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        engine = DownloadEngine(
            directory: directory, database: { database }, transport: transport,
            retryInterval: retryInterval, progressInterval: progressInterval, removeFile: removeFile
        )
    }

    func track(_ id: String) -> PlayableTrack {
        PlayableTrack(
            id: id, title: id, artist: "Artist", album: "Album", albumId: "album", duration: 180, container: "flac")
    }

    func collection(_ tracks: [PlayableTrack]) -> DownloadCollectionRecord {
        DownloadCollectionRecord(
            accountId: accountId, id: "album", kind: "album", title: "Album", subtitle: "Album · Artist",
            itemIds: tracks.map(\.id))
    }

    func report(_ kind: String) -> PendingReportRecord {
        PendingReportRecord(
            accountId: accountId, sessionId: "session", itemId: "song", kind: kind, position: 10, isPaused: false,
            method: "DirectPlay")
    }

    func cleanUp() { try? FileManager.default.removeItem(at: directory) }
}

private actor DownloadSnapshotLog {
    var values: [DownloadSnapshot] = []
    func append(_ value: DownloadSnapshot) { values.append(value) }
}

private final class DownloadObservationCounter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func increment() { count.withLock { $0 += 1 } }
}

private final class DownloadDeletionFailure: Sendable {
    private let attempts = Mutex(0)

    func remove(_ url: URL) throws {
        let attempt = attempts.withLock {
            $0 += 1
            return $0
        }
        if attempt == 2 { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.removeItem(at: url)
    }
}

private actor DownloadTestTransport: DownloadTransport {
    struct Request: Sendable {
        let request: URLRequest
        let id: DownloadTaskID
        let resumeData: Data?
    }

    private var handler: (@Sendable (DownloadTransportEvent) async -> Void)?
    private var active: Set<DownloadTaskID> = []
    private var restored: [DownloadTaskID] = []
    private var restorationEvent: DownloadTransportEvent?
    var requests: [Request] = []
    var cancelled: [DownloadTaskID] = []
    var peakActiveCount = 0
    var isSuspended = false

    func setHandler(_ handler: @escaping @Sendable (DownloadTransportEvent) async -> Void) async {
        self.handler = handler
    }
    func restore() async -> [DownloadTaskID] {
        active.formUnion(restored)
        if let event = restorationEvent {
            restorationEvent = nil
            await handler?(event)
        }
        return restored
    }
    func setRestored(_ ids: [DownloadTaskID]) { restored = ids }
    func setRestorationEvent(_ event: DownloadTransportEvent) { restorationEvent = event }
    func start(_ request: URLRequest, id: DownloadTaskID, resumeData: Data?) async {
        requests.append(Request(request: request, id: id, resumeData: resumeData))
        active.insert(id)
        peakActiveCount = max(peakActiveCount, active.count)
    }
    func cancel(_ id: DownloadTaskID) async -> Data? {
        cancelled.append(id)
        active.remove(id)
        return nil
    }
    func setSuspended(_ suspended: Bool) async { isSuspended = suspended }
    /// Ends like a batch from iOS, which the engine answers once the next songs have started.
    func emit(_ event: DownloadTransportEvent) async {
        await handler?(event)
        if case .progress = event { return }
        await handler?(.finishedBackgroundEvents)
    }
    func complete(_ id: DownloadTaskID, directory: URL, bytes: Int) async {
        let file = directory.appending(path: UUID().uuidString)
        do {
            try Data(repeating: 1, count: bytes).write(to: file)
            active.remove(id)
            await emit(.completed(id, file: file, bytes: Int64(bytes)))
        } catch { Issue.record(error) }
    }
    func fail(_ id: DownloadTaskID, resumeData: Data) async {
        active.remove(id)
        await emit(.failed(id, resumeData: resumeData, retryable: true))
    }
}

private actor DownloadReportTransport: PendingReportTransport {
    private var shouldFail = false
    var sent: [PendingReportRecord] = []
    func failNext() { shouldFail = true }
    func send(_ report: PendingReportRecord, connection: JellyfinConnection) async throws {
        if shouldFail {
            shouldFail = false
            throw URLError(.notConnectedToInternet)
        }
        sent.append(report)
    }
}

private enum DownloadTestFailure: Error { case timedOut }

private func downloadEventually(_ condition: @escaping @Sendable () async -> Bool) async throws {
    // Counted in looks, not in seconds: a Mac that pauses the tests would use the time up.
    for _ in 0..<600 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    throw DownloadTestFailure.timedOut
}
