import AVFAudio
import Foundation
import SongbirdModels
import Synchronization
import Testing

@testable import Persistence
@testable import PlaybackEngine
@testable import Player

@Suite(.patientLimit)
@MainActor
struct PlayerQueuePersistenceTests {
    private func track(_ id: String) -> PlayableTrack {
        PlayableTrack(id: id, title: id, artist: "Test artist", duration: 120, container: "flac")
    }

    private func savedQueue(
        _ tracks: [PlayableTrack], position: TimeInterval = 0, hasEnded: Bool = false
    ) -> PlayerSavedQueue {
        var queue = PlayQueue()
        queue.start(tracks)
        queue.setAutoplay(false)
        return PlayerSavedQueue(queue: queue, position: position, contextTracks: tracks, hasEnded: hasEnded)
    }

    private func player(
        database: AppDatabase, accountId: UUID, tracks: [PlayableTrack] = [],
        progressInterval: Duration = .seconds(10), loader: (@Sendable (UUID) -> PlayerSavedQueue?)? = nil
    ) -> (controller: PlayerController, audio: AudioPlayer) {
        let resolver = PlayerTestResolver()
        var settings = PlaybackSettings()
        settings.crossfadeSeconds = 0
        settings.normalization = .off
        let specifications = Dictionary(
            uniqueKeysWithValues: tracks.map { ($0.id, PlayerTestSourceSpec(seconds: 120)) })
        let audio = AudioPlayer(
            resolver: resolver, settings: settings, sources: playerTestSources(specifications),
            rendering: .offline(sampleRate: 44_100))
        let controller = PlayerController(
            audio: audio, reporter: PlayerTestReporter(), similarTracks: { _, _ in [] },
            database: database, accountId: accountId, progressInterval: progressInterval,
            queueLoader: loader)
        return (controller, audio)
    }

    @Test func restoreReadsAndDecodesAwayFromTheMainActor() async throws {
        let database = try AppDatabase.makeInMemory()
        let accountId = UUID()
        let saved = savedQueue((0..<2_000).map { track("song-\($0)") }, position: 17)
        try database.setSetting(saved, forKey: "queue.\(accountId.uuidString)")
        let gate = QueueRestoreGate(database: database, blockedAccountId: accountId)
        let fixture = player(database: database, accountId: accountId, loader: { gate.load($0) })
        defer {
            gate.release()
            fixture.audio.stop()
        }

        try await playerEventually { gate.hasStarted(accountId) }
        #expect(!gate.readOnMainThread)
        #expect(fixture.controller.currentTrack == nil)
        gate.release()
        await fixture.controller.waitForQueueRestoration()
        #expect(fixture.controller.queue == saved.queue)
        #expect(fixture.controller.position == 17)
        #expect(fixture.controller.status == .paused)
        #expect(fixture.audio.currentTrack == nil)
    }

    @Test func anAccountChangeDropsAnOlderRestorationWithoutSavingItsEmptyPlaceholder() async throws {
        let database = try AppDatabase.makeInMemory()
        let firstId = UUID()
        let secondId = UUID()
        let first = savedQueue([track("first")], position: 11)
        let second = savedQueue([track("second")], position: 23)
        try database.setSetting(first, forKey: "queue.\(firstId.uuidString)")
        try database.setSetting(second, forKey: "queue.\(secondId.uuidString)")
        let gate = QueueRestoreGate(database: database, blockedAccountId: firstId)
        let fixture = player(database: database, accountId: firstId, loader: { gate.load($0) })
        defer {
            gate.release()
            fixture.audio.stop()
        }

        let switchAccount = Task {
            defer { gate.release() }
            try await playerEventually { gate.hasStarted(firstId) }
            fixture.controller.activateAccount(secondId)
            await fixture.controller.waitForQueueRestoration()
            #expect(fixture.controller.queue == second.queue)
        }
        await fixture.controller.waitForQueueRestoration()
        try await switchAccount.value
        #expect(fixture.controller.accountId == secondId)
        #expect(fixture.controller.queue == second.queue)
        #expect(fixture.controller.position == 23)
        #expect(
            try database.setting(PlayerSavedQueue.self, forKey: "queue.\(firstId.uuidString)")?.queue == first.queue)
    }

    @Test func startingANewQueueDropsAnInFlightRestoration() async throws {
        let database = try AppDatabase.makeInMemory()
        let accountId = UUID()
        try database.setSetting(savedQueue([track("old")]), forKey: "queue.\(accountId.uuidString)")
        let gate = QueueRestoreGate(database: database, blockedAccountId: accountId)
        let replacement = track("replacement")
        let fixture = player(database: database, accountId: accountId, tracks: [replacement], loader: { gate.load($0) })
        defer {
            gate.release()
            fixture.audio.stop()
        }

        let startPlayback = Task {
            defer { gate.release() }
            try await playerEventually { gate.hasStarted(accountId) }
            fixture.controller.setAutoplay(false)
            fixture.controller.play([replacement])
        }
        await fixture.controller.waitForQueueRestoration()
        try await startPlayback.value
        #expect(fixture.controller.currentTrack == replacement)
        #expect(!fixture.controller.queue.isAutoplayOn)
        #expect(fixture.controller.isPlaying)
    }

    @Test func replacingAnUnfinishedRestorationKeepsDeferredInsertionsInPlayingNext() async throws {
        let database = try AppDatabase.makeInMemory()
        let accountId = UUID()
        try database.setSetting(savedQueue([track("old")]), forKey: "queue.\(accountId.uuidString)")
        let gate = QueueRestoreGate(database: database, blockedAccountId: accountId)
        let replacement = track("replacement")
        let queued = ["last-1", "last-2", "next-1", "next-2", "last-3"].map { track($0) }
        let fixture = player(
            database: database, accountId: accountId, tracks: [replacement] + queued, loader: { gate.load($0) })
        defer {
            gate.release()
            fixture.audio.stop()
        }

        let startPlayback = Task {
            defer { gate.release() }
            try await playerEventually { gate.hasStarted(accountId) }
            fixture.controller.playLast([track("last-1"), track("last-2")])
            fixture.controller.playNext([track("next-1"), track("next-2")])
            fixture.controller.playLast([track("last-3")])
            fixture.controller.setAutoplay(false)
            fixture.controller.play([replacement])
        }
        await fixture.controller.waitForQueueRestoration()
        try await startPlayback.value
        #expect(fixture.controller.currentTrack == replacement)
        #expect(fixture.controller.queue.history.isEmpty)
        #expect(
            fixture.controller.queue.playingNext.map(\.track.id) == ["next-1", "next-2", "last-1", "last-2", "last-3"])
        #expect(fixture.controller.queue.playingNext.allSatisfy { $0.origin == .user })
        #expect(fixture.controller.isPlaying)
    }

    @Test func queueEditsDuringRestorationApplyToTheRestoredQueue() async throws {
        let database = try AppDatabase.makeInMemory()
        let accountId = UUID()
        let tracks = [track("first"), track("second")]
        let saved = savedQueue(tracks, position: 9)
        try database.setSetting(saved, forKey: "queue.\(accountId.uuidString)")
        let gate = QueueRestoreGate(database: database, blockedAccountId: accountId)
        let fixture = player(database: database, accountId: accountId, loader: { gate.load($0) })
        defer {
            gate.release()
            fixture.audio.stop()
        }
        fixture.controller.setRepeat(.all)
        fixture.controller.setAutoplay(false)
        fixture.controller.playLast([track("queued")])
        gate.release()
        await fixture.controller.waitForQueueRestoration()
        #expect(fixture.controller.queue.current == saved.queue.current)
        #expect(fixture.controller.position == 9)
        #expect(fixture.controller.queue.repeatMode == .all)
        #expect(!fixture.controller.queue.isAutoplayOn)
        #expect(fixture.controller.queue.playingNext.map(\.track.id) == ["queued"])
        #expect(fixture.controller.queue.continuePlaying.map(\.track) == [tracks[1]])
    }

    @Test func replacingTrackIDsSavesTheStructureForAFreshController() async throws {
        let database = try AppDatabase.makeInMemory()
        let accountId = UUID()
        let saved = savedQueue([track("ext-a"), track("ext-b")], position: 9)
        try await storeQueue(saved, database: database, accountId: accountId)
        let fixture = player(database: database, accountId: accountId)
        defer { fixture.audio.stop() }
        await fixture.controller.waitForQueueRestoration()
        await fixture.controller.flushPersistence()

        fixture.controller.replaceTrackIDs(["ext-a": "lib-a", "ext-b": "lib-b"])
        await fixture.controller.flushPersistence()

        let restored = player(database: database, accountId: accountId)
        defer { restored.audio.stop() }
        await restored.controller.waitForQueueRestoration()
        #expect(restored.controller.queue.current == saved.queue.current)
        #expect(restored.controller.queue.continuePlaying.map(\.track.id) == ["lib-b"])
        #expect(restored.controller.queue.continuePlaying.map(\.id) == saved.queue.continuePlaying.map(\.id))
        #expect(restored.controller.position == 9)
        #expect(
            PlayerQueueStorage(database: database).restore(accountId: accountId)?.contextTracks.map(\.id) == [
                "lib-a", "lib-b",
            ])
        #expect(restored.audio.currentTrack == nil)
    }

    @Test(arguments: [false, true])
    func theLatestLibraryIDsApplyWhenRestorationFinishes(duringAccountSwitch: Bool) async throws {
        let database = try AppDatabase.makeInMemory()
        let accountId = UUID()
        let saved = savedQueue([track("ext-a"), track("ext-b")], position: 9)
        try await storeQueue(saved, database: database, accountId: accountId)
        let gate = QueueRestoreGate(database: database, blockedAccountId: accountId)
        let fixture = player(
            database: database, accountId: duringAccountSwitch ? UUID() : accountId, loader: { gate.load($0) })
        defer {
            gate.release()
            fixture.audio.stop()
        }
        if duringAccountSwitch {
            await fixture.controller.waitForQueueRestoration()
            fixture.controller.activateAccount(accountId)
        }
        try await playerEventually { gate.hasStarted(accountId) }

        fixture.controller.replaceTrackIDs(["ext-b": "earlier-library-b"])
        fixture.controller.replaceTrackIDs(["ext-a": "lib-a", "ext-b": "lib-b", "ext-c": "lib-c"])
        fixture.controller.playLast([track("ext-c")])
        #expect(fixture.controller.queue.current == nil)
        gate.release()
        await fixture.controller.waitForQueueRestoration()

        #expect(fixture.controller.queue.current == saved.queue.current)
        #expect(fixture.controller.queue.playingNext.map(\.track.id) == ["lib-c"])
        #expect(fixture.controller.queue.continuePlaying.map(\.track.id) == ["lib-b"])
        #expect(fixture.controller.position == 9)
        await fixture.controller.flushPersistence()
        let stored = PlayerQueueStorage(database: database).restore(accountId: accountId)
        #expect(stored?.queue == fixture.controller.queue)
        #expect(stored?.contextTracks.map(\.id) == ["lib-a", "lib-b"])
    }

    @Test(arguments: [false, true])
    func knownLibraryIDsApplyWhenPlaybackInstallsANewQueue(duringRestoration: Bool) async throws {
        let database = try AppDatabase.makeInMemory()
        let accountId = UUID()
        let tracks = [track("ext-a"), track("ext-b")]
        let gate = QueueRestoreGate(database: database, blockedAccountId: accountId)
        let fixture = player(
            database: database, accountId: accountId, tracks: tracks + [track("lib-b")], loader: { gate.load($0) })
        defer {
            gate.release()
            fixture.audio.stop()
        }
        if duringRestoration {
            try await playerEventually { gate.hasStarted(accountId) }
        } else {
            gate.release()
            await fixture.controller.waitForQueueRestoration()
        }
        fixture.controller.setAutoplay(false)
        fixture.controller.replaceTrackIDs(["ext-a": "lib-a", "ext-b": "lib-b"])

        fixture.controller.play(tracks)
        gate.release()

        #expect(fixture.controller.queue.current?.track.id == "ext-a")
        #expect(fixture.controller.queue.continuePlaying.map(\.track.id) == ["lib-b"])
        await fixture.controller.flushPersistence()
        #expect(
            PlayerQueueStorage(database: database).restore(accountId: accountId)?.contextTracks.map(\.id) == [
                "lib-a", "lib-b",
            ])
    }

    @Test func libraryIDReplacementsStayWithTheirAccount() async throws {
        let database = try AppDatabase.makeInMemory()
        let firstId = UUID()
        let secondId = UUID()
        let saved = savedQueue([track("ext-a"), track("ext-b")])
        try await storeQueue(saved, database: database, accountId: firstId)
        try await storeQueue(saved, database: database, accountId: secondId)
        let fixture = player(database: database, accountId: firstId)
        defer { fixture.audio.stop() }
        await fixture.controller.waitForQueueRestoration()
        fixture.controller.replaceTrackIDs(["ext-b": "first-library-b"])

        fixture.controller.activateAccount(secondId)
        await fixture.controller.waitForQueueRestoration()
        #expect(fixture.controller.queue.continuePlaying.map(\.track.id) == ["ext-b"])
        fixture.controller.replaceTrackIDs(["ext-b": "second-library-b"])

        fixture.controller.activateAccount(firstId)
        await fixture.controller.waitForQueueRestoration()
        #expect(fixture.controller.queue.continuePlaying.map(\.track.id) == ["first-library-b"])
        fixture.controller.activateAccount(secondId)
        await fixture.controller.waitForQueueRestoration()
        #expect(fixture.controller.queue.continuePlaying.map(\.track.id) == ["second-library-b"])
    }

    @Test func positionCheckpointsLeaveTheQueueStructureUntouched() async throws {
        let database = try AppDatabase.makeInMemory()
        let accountId = UUID()
        try observeQueueWrites(database, accountId: accountId)
        let tracks = (0..<2_000).map { track("song-\($0)") }
        let fixture = player(
            database: database, accountId: accountId, tracks: tracks, progressInterval: .milliseconds(30))
        defer { fixture.audio.stop() }
        fixture.controller.setAutoplay(false)
        fixture.controller.play(tracks)
        try await fixture.audio.prepareForRendering()
        await fixture.controller.flushPersistence()
        let structureWrites = try #require(try database.setting(Int.self, forKey: "test.queueStructureWrites"))
        let checkpoints = try #require(try database.setting(Int.self, forKey: "test.queueCheckpointWrites"))
        #expect(structureWrites == 1)
        // Twice, half a second further each time: the same position again isn't written.
        for write in 1...2 {
            _ = try fixture.audio.render(frames: 22_050)
            try await playerEventually {
                ((try? database.setting(Int.self, forKey: "test.queueCheckpointWrites")) ?? 0) >= checkpoints + write
            }
        }
        fixture.controller.pause()
        await fixture.controller.flushPersistence()
        #expect(try database.setting(Int.self, forKey: "test.queueStructureWrites") == structureWrites)
        let checkpoint = try #require(
            try database.setting(PlayerQueueCheckpoint.self, forKey: "queuePosition.\(accountId.uuidString)"))
        #expect(checkpoint.entryId == fixture.controller.queue.current?.id)
        #expect(checkpoint.position == 1)
        let stored = try #require(
            try database.setting(QueueStructureFields.self, forKey: "queue.\(accountId.uuidString)"))
        #expect(stored.position == nil)
        #expect(stored.hasEnded == nil)

        fixture.controller.appendToContext([track("appended")])
        await fixture.controller.flushPersistence()
        #expect(try database.setting(Int.self, forKey: "test.queueStructureWrites") == structureWrites + 1)
        let restored = PlayerQueueStorage(database: database).restore(accountId: accountId)
        #expect(restored?.queue == fixture.controller.queue)
        #expect(restored?.position == 1)
    }

    @Test(arguments: [PlayQueue.Section.playingNext, .continuePlaying, .autoplay])
    func movedAutoplayDestinationsSurviveStoredQueueRestoration(_ destination: PlayQueue.Section) async throws {
        let database = try AppDatabase.makeInMemory()
        let accountId = UUID()
        let tracks = [track("context")]
        var queue = PlayQueue()
        queue.start(tracks)
        let context = try #require(queue.current)
        queue.appendAutoplay([track("moved"), track("remaining")])
        let suggestion = try #require(queue.autoplay.first)
        let remaining = queue.autoplay[1]
        queue.move(suggestion.id, to: .playingNext, at: 0)
        queue.move(suggestion.id, to: destination, at: 0)
        queue.advance()
        let saved = PlayerSavedQueue(queue: queue, position: 23, contextTracks: tracks, hasEnded: false)
        let writer = PlayerQueueWriter(database: database)

        await writer.save(
            structure: saved,
            checkpoint: .init(entryId: suggestion.id, position: 23, hasEnded: false), accountId: accountId)

        let restored = try #require(PlayerQueueStorage(database: database).restore(accountId: accountId))
        #expect(restored.queue == saved.queue)
        #expect(restored.position == 23)
        #expect(restored.contextTracks == tracks)
        var restoredQueue = restored.queue
        let previous = restoredQueue.previous()
        #expect(previous == context.track)
        #expect(restoredQueue.current == context)
        #expect(restoredQueue.playingNext == (destination == .playingNext ? [suggestion] : []))
        #expect(restoredQueue.continuePlaying == (destination == .continuePlaying ? [suggestion] : []))
        #expect(restoredQueue.autoplay == (destination == .autoplay ? [suggestion, remaining] : [remaining]))
        let forward = restoredQueue.advance()
        #expect(forward == suggestion.track)
        #expect(restoredQueue.current == suggestion)
        #expect(restoredQueue.current?.origin == .autoplay)
    }

    @Test func legacyStoredQueuesWithoutDestinationsRestoreByOrigin() async throws {
        let database = try AppDatabase.makeInMemory()
        let accountId = UUID()
        let tracks = [track("context")]
        var queue = PlayQueue()
        queue.start(tracks)
        let context = try #require(queue.current)
        queue.appendAutoplay([track("moved")])
        let suggestion = try #require(queue.autoplay.first)
        queue.move(suggestion.id, to: .continuePlaying, at: 0)
        queue.advance()
        let saved = PlayerSavedQueue(queue: queue, position: 12, contextTracks: tracks, hasEnded: true)
        let encoded = try JSONEncoder().encode(saved)
        var fields = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var queueFields = try #require(fields["queue"] as? [String: Any])
        queueFields.removeValue(forKey: "explicitDestinations")
        fields["queue"] = queueFields
        let json = String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
        try await database.writer.write { db in
            try db.execute(
                sql: "INSERT INTO setting (key, value) VALUES (?, ?)",
                arguments: ["queue.\(accountId.uuidString)", json])
        }

        let restored = try #require(PlayerQueueStorage(database: database).restore(accountId: accountId))

        #expect(restored.position == 12)
        #expect(restored.hasEnded)
        #expect(restored.contextTracks == tracks)
        #expect(restored.queue.current == suggestion)
        var restoredQueue = restored.queue
        let previous = restoredQueue.previous()
        #expect(previous == context.track)
        #expect(restoredQueue.playingNext.isEmpty)
        #expect(restoredQueue.continuePlaying.isEmpty)
        #expect(restoredQueue.autoplay == [suggestion])
        let forward = restoredQueue.advance()
        #expect(forward == suggestion.track)
        #expect(restoredQueue.current == suggestion)
    }

    @Test func checkpointsMatchOccurrencesAndLegacySnapshotsRemainReadable() throws {
        let database = try AppDatabase.makeInMemory()
        let accountId = UUID()
        let saved = savedQueue([track("duplicate"), track("duplicate")], position: 12, hasEnded: true)
        try database.setSetting(saved, forKey: "queue.\(accountId.uuidString)")
        let storage = PlayerQueueStorage(database: database)
        #expect(storage.restore(accountId: accountId)?.position == 12)
        #expect(storage.restore(accountId: accountId)?.hasEnded == true)

        try storage.saveCheckpoint(
            .init(entryId: saved.queue.continuePlaying[0].id, position: 42, hasEnded: false), accountId: accountId)
        #expect(storage.restore(accountId: accountId)?.position == 12)
        #expect(storage.restore(accountId: accountId)?.hasEnded == true)
        try storage.saveStructure(saved, accountId: accountId)
        #expect(storage.restore(accountId: accountId)?.position == 0)
        #expect(storage.restore(accountId: accountId)?.hasEnded == false)
        try storage.saveCheckpoint(
            .init(entryId: saved.queue.current?.id, position: 31, hasEnded: true), accountId: accountId)
        #expect(storage.restore(accountId: accountId)?.position == 31)
        #expect(storage.restore(accountId: accountId)?.hasEnded == true)
    }

    @Test func aCheckpointRetriesAFailedStructureWriteBeforeSavingPosition() async throws {
        let database = try AppDatabase.makeInMemory()
        let accountId = UUID()
        let saved = savedQueue([track("song")])
        try database.setSetting(true, forKey: "test.failQueueWrite")
        try await database.writer.write { db in
            try db.execute(
                sql: """
                    CREATE TRIGGER fail_queue_write BEFORE INSERT ON setting
                    WHEN NEW.key = 'queue.\(accountId.uuidString)'
                        AND (SELECT value FROM setting WHERE key = 'test.failQueueWrite') = 'true'
                    BEGIN
                        SELECT RAISE(ABORT, 'Queue write failed');
                    END
                    """)
        }
        let writer = PlayerQueueWriter(database: database)
        await writer.save(
            structure: saved, checkpoint: .init(entryId: saved.queue.current?.id, position: 4, hasEnded: false),
            accountId: accountId)
        #expect(
            try database.setting(PlayerQueueCheckpoint.self, forKey: "queuePosition.\(accountId.uuidString)") == nil)
        try database.setSetting(false, forKey: "test.failQueueWrite")
        await writer.save(
            structure: nil, checkpoint: .init(entryId: saved.queue.current?.id, position: 9, hasEnded: false),
            accountId: accountId)
        let restored = PlayerQueueStorage(database: database).restore(accountId: accountId)
        #expect(restored?.queue == saved.queue)
        #expect(restored?.position == 9)
    }

    @Test func aDeletedAccountsQueueGoesWithItAndNoOtherDoes() throws {
        let database = try AppDatabase.makeInMemory()
        let storage = PlayerQueueStorage(database: database)
        let saved = savedQueue([track("song")])
        let accountIds = [UUID(), UUID()]
        for accountId in accountIds {
            try storage.saveStructure(saved, accountId: accountId)
            try storage.saveCheckpoint(
                .init(entryId: saved.queue.current?.id, position: 4, hasEnded: false), accountId: accountId)
        }
        try database.delete(accountId: accountIds[0])
        #expect(storage.restore(accountId: accountIds[0]) == nil)
        #expect(
            try database.setting(
                PlayerQueueCheckpoint.self, forKey: "queuePosition.\(accountIds[0].uuidString)") == nil)
        #expect(storage.restore(accountId: accountIds[1])?.position == 4)
    }

    @Test func seekRevisionChangesOnlyForExplicitSeeks() async throws {
        let song = track("song")
        let fixture = player(database: try .makeInMemory(), accountId: UUID(), tracks: [song])
        defer { fixture.audio.stop() }
        fixture.controller.setAutoplay(false)
        fixture.controller.play([song])
        try await fixture.audio.prepareForRendering()
        let revision = fixture.controller.seekRevision
        _ = try fixture.audio.render(frames: 44_100)
        #expect(fixture.controller.seekRevision == revision)
        fixture.controller.seek(to: 6)
        #expect(fixture.controller.seekRevision == revision + 1)
        fixture.controller.pause()
        fixture.controller.seek(to: 6.1)
        #expect(fixture.controller.seekRevision == revision + 2)
        #expect(fixture.controller.position == 6.1)
    }

    private func storeQueue(_ saved: PlayerSavedQueue, database: AppDatabase, accountId: UUID) async throws {
        let json = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
        try await database.writer.write { db in
            try db.execute(
                sql: "INSERT INTO setting (key, value) VALUES (?, ?)",
                arguments: ["queue.\(accountId.uuidString)", json])
        }
    }

    private func observeQueueWrites(_ database: AppDatabase, accountId: UUID) throws {
        try database.setSetting(0, forKey: "test.queueStructureWrites")
        try database.setSetting(0, forKey: "test.queueCheckpointWrites")
        try database.writer.write { db in
            for (name, key, counter) in [
                ("structure", "queue.\(accountId.uuidString)", "test.queueStructureWrites"),
                ("checkpoint", "queuePosition.\(accountId.uuidString)", "test.queueCheckpointWrites"),
            ] {
                for event in ["INSERT", "UPDATE"] {
                    try db.execute(
                        sql: """
                            CREATE TRIGGER count_queue_\(name)_\(event) AFTER \(event) ON setting
                            WHEN NEW.key = '\(key)'
                            BEGIN
                                UPDATE setting SET value = CAST(CAST(value AS INTEGER) + 1 AS TEXT)
                                WHERE key = '\(counter)';
                            END
                            """)
                }
            }
        }
    }
}

private struct QueueStructureFields: Decodable {
    let position: TimeInterval?
    let hasEnded: Bool?
}

private final class QueueRestoreGate: Sendable {
    private struct State {
        var started: Set<UUID> = []
        var readOnMainThread = false
    }

    private let state = Mutex(State())
    private let semaphore = DispatchSemaphore(value: 0)
    private let database: AppDatabase
    private let blockedAccountId: UUID

    init(database: AppDatabase, blockedAccountId: UUID) {
        self.database = database
        self.blockedAccountId = blockedAccountId
    }

    var readOnMainThread: Bool { state.withLock { $0.readOnMainThread } }

    func hasStarted(_ accountId: UUID) -> Bool { state.withLock { $0.started.contains(accountId) } }

    func load(_ accountId: UUID) -> PlayerSavedQueue? {
        let onMainThread = Thread.isMainThread
        let saved = PlayerQueueStorage(database: database).restore(accountId: accountId)
        state.withLock {
            $0.started.insert(accountId)
            $0.readOnMainThread = $0.readOnMainThread || onMainThread
        }
        if accountId == blockedAccountId, !onMainThread {
            _ = semaphore.wait(timeout: .now() + 5)
        }
        return saved
    }

    func release() { semaphore.signal() }
}
