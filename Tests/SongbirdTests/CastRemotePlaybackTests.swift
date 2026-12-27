import CastKit
import Foundation
import PlaybackEngine
import Player
import SongbirdModels
import Testing

@testable import Casting

@Suite(.serialized, .patientLimit)
@MainActor
struct CastRemotePlaybackTests {
    /// The home network doesn't help where the speaker refuses the certificate or lacks the headers.
    @Test func theFailureNamesWhatTheSpeakerLacks() {
        let plain = CastController.serverMessage(
            deviceName: "Kitchen", hasTrustedCertificate: false, hasHeaders: false)
        #expect(plain.contains("home network"))
        let certificate = CastController.serverMessage(
            deviceName: "Kitchen", hasTrustedCertificate: true, hasHeaders: true)
        #expect(certificate.contains("certificate"))
        let headers = CastController.serverMessage(
            deviceName: "Kitchen", hasTrustedCertificate: false, hasHeaders: true)
        #expect(headers.contains("headers"))
        for message in [plain, certificate, headers] { #expect(message.hasPrefix("Kitchen couldn't")) }
    }

    @Test func queueLoadsElevenAndAppendsTenOnlyBelowTwentyRemaining() async throws {
        let session = RemoteSessionFixture()
        let target = makeTarget(session)
        defer { target.detach() }
        let queue = makeQueue(count: 60, isPlaying: false)
        target.load(queue)
        try await waitUntil { await session.snapshot().inserts.count == 1 }
        let initial = await session.snapshot()
        #expect(initial.loads.count == 1)
        #expect(initial.loads.first?.items.count == 11)
        #expect(initial.loads.first?.startIndex == 0)
        #expect(initial.loads.first?.currentTime == 3)
        #expect(initial.inserts.map(\.count) == [10])
        let sent = (initial.loads.first?.items ?? []) + initial.inserts.flatMap { $0 }
        #expect(sent.map { $0.media.customData?["entryID"] } == queue.entries.prefix(21).map { $0.id.uuidString })
        #expect(
            sent.allSatisfy {
                $0.customData == $0.media.customData && $0.customData?["revision"] == queue.revision.uuidString
            })
        #expect(sent.first?.autoplay == false)
        #expect(sent.dropFirst().allSatisfy { $0.autoplay })

        target.updateQueue(queue)
        try await remainsTrue { await session.snapshot().inserts.count == 1 }
        await session.publish(status(queue, index: 1, position: 4))
        try await waitUntil { await session.snapshot().inserts.count == 2 }
        let afterAdvance = await session.snapshot()
        #expect(afterAdvance.inserts.map(\.count) == [10, 10])
        target.updateQueue(queue)
        try await remainsTrue { await session.snapshot().inserts.count == 2 }
        await session.publish(status(queue, index: 11, position: 5))
        try await waitUntil { await session.snapshot().inserts.count == 3 }
        let final = await session.snapshot()
        #expect(final.loads.count == 1)
        #expect(final.inserts.map(\.count) == [10, 10, 10])
    }

    /// The song plays on while the ones after it change: the receiver is told what to put in and what to take out.
    @Test func aChangedQueueReachesTheReceiverWithoutLoadingItAgain() async throws {
        let session = RemoteSessionFixture()
        let target = makeTarget(session)
        defer { target.detach() }
        let revision = UUID()
        var queue = PlayQueue()
        queue.start(makeTracks(8))
        func update() -> RemotePlaybackQueue {
            RemotePlaybackQueue(revision: revision, queue: queue, position: 3, isPlaying: true)
        }
        target.load(update())
        try await waitUntil { await session.receiverEntries() == update().entries.map(\.id.uuidString) }

        queue.playNext([PlayableTrack(id: "next", title: "Next", artist: "Artist", duration: 60)])
        target.updateQueue(update())
        try await waitUntil { await session.receiverEntries() == update().entries.map(\.id.uuidString) }
        #expect(await session.receiverEntries().count == 9)
        #expect(await session.snapshot().inserts.count == 1)

        let moved = try #require(queue.continuePlaying.last?.id)
        queue.move(moved, to: .continuePlaying, at: 0)
        target.updateQueue(update())
        try await waitUntil { await session.receiverEntries() == update().entries.map(\.id.uuidString) }

        queue.remove(Set(queue.continuePlaying.prefix(3).map(\.id)))
        target.updateQueue(update())
        try await waitUntil { await session.receiverEntries() == update().entries.map(\.id.uuidString) }

        queue.setShuffle(true)
        target.updateQueue(update())
        try await waitUntil { await session.receiverEntries() == update().entries.map(\.id.uuidString) }

        queue.setRepeat(.one)
        target.updateQueue(update())
        try await waitUntil { await session.receiverEntries().count == 1 }
        #expect(await session.snapshot().loads.count == 1)
    }

    /// A speaker that won't say what its queue holds gets it afresh, from where the song is.
    @Test func aSpeakerThatCannotChangeItsQueueLoadsItAgainWhereTheSongIs() async throws {
        let session = RemoteSessionFixture()
        await session.keepItemIDsSecret()
        let target = makeTarget(session)
        defer { target.detach() }
        let observations = RemoteObservations()
        target.onUpdate = { observations.states.append($0) }
        target.onFailure = { observations.failures += 1 }
        let revision = UUID()
        var queue = PlayQueue()
        queue.start(makeTracks(4))
        let first = RemotePlaybackQueue(revision: revision, queue: queue, position: 3, isPlaying: true)
        target.load(first)
        try await waitUntil { await session.snapshot().commands.contains(.play) }
        await session.publish(status(first, index: 0, position: 31, state: .paused))
        try await waitUntil { observations.states.last?.position == 31 }

        queue.playNext([PlayableTrack(id: "next", title: "Next", artist: "Artist", duration: 60)])
        target.updateQueue(RemotePlaybackQueue(revision: revision, queue: queue, position: 3, isPlaying: true))
        try await waitUntil { await session.snapshot().loads.count == 2 }
        let load = try #require(await session.snapshot().loads.last)
        #expect(load.currentTime == 31)
        let current = try #require(queue.current)
        let wanted = [current] + queue.playingNext + queue.continuePlaying
        #expect(load.items.compactMap { $0.customData?["entryID"] } == wanted.map(\.id.uuidString))
        try await remainsTrue { await session.snapshot().loads.count == 2 }
        #expect(observations.failures == 0)
    }

    /// Whatever changes, the songs ahead are the wanted ones afterwards, and those that stay are left alone.
    @Test func anEditTurnsTheSongsAheadIntoTheWantedOnes() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let songs = (0..<40).map { _ in UUID() }
            let ahead = Array(songs.shuffled(using: &random).prefix(Int.random(in: 0...29, using: &random)))
            let wanted = Array(songs.shuffled(using: &random).prefix(Int.random(in: 0...40, using: &random)))
            guard let edit = CastQueueEdit(ahead: ahead, wanted: wanted) else {
                #expect(wanted.starts(with: ahead))
                continue
            }
            var list = ahead.map { (entry: $0, wasThere: true) }
            for insertion in edit.insertions {
                #expect(insertion.entries.count <= CastQueueEdit.batch)
                let index = list.firstIndex { $0.wasThere && $0.entry == insertion.before }
                #expect((index == nil) == (insertion.before == nil))
                list.insert(contentsOf: insertion.entries.map { (entry: $0, wasThere: false) }, at: index ?? list.count)
            }
            list.removeAll { $0.wasThere && edit.removals.contains($0.entry) }
            #expect(wanted.starts(with: list.map(\.entry)))
            #expect(list.count >= min(wanted.count, CastQueueEdit.batch))
        }
        let songs = (0..<13).map { _ in UUID() }
        let next = CastQueueEdit(ahead: Array(songs[1...10]), wanted: songs)
        #expect(next?.insertions == [.init(entries: [songs[0]], before: songs[1])])
        #expect(next?.removals.isEmpty == true)
    }

    @Test func repeatOneLoadsOnlyTheCurrentOccurrence() async throws {
        let session = RemoteSessionFixture()
        let target = makeTarget(session)
        defer { target.detach() }
        let queue = makeQueue(count: 30, repeatMode: .one)
        target.load(queue)
        try await waitUntil { await session.snapshot().commands.contains(.play) }
        target.updateQueue(queue)
        let snapshot = await session.snapshot()
        #expect(snapshot.loads.first?.items.count == 1)
        #expect(snapshot.loads.first?.items.first?.customData?["entryID"] == queue.entries.first?.id.uuidString)
        try await remainsTrue { await session.snapshot().inserts.isEmpty }
    }

    @Test func currentItemMapsDuplicateSongsByOccurrenceAndRejectsOldRevision() async throws {
        let session = RemoteSessionFixture()
        let target = makeTarget(session)
        defer { target.detach() }
        let observations = RemoteObservations()
        target.onUpdate = { observations.states.append($0) }
        target.onFailure = { observations.failures += 1 }
        let queue = makeQueue(count: 3, duplicateSongs: true)
        target.load(queue)
        try await waitUntil { await session.snapshot().commands.contains(.play) }
        await session.publish(status(queue, index: 1, position: 17, itemCustomDataOnly: true))
        try await waitUntil { observations.states.last?.position == 17 }
        #expect(observations.states.last?.entryID == queue.entries[1].id)
        #expect(observations.states.last?.entryID != queue.entries[0].id)
        #expect(observations.states.last?.duration == 60)

        let replacement = makeQueue(count: 3)
        target.load(replacement)
        try await waitUntil { await session.snapshot().loads.count == 2 }
        try await waitUntil { observations.states.last?.revision == replacement.revision }
        let marker = observations.states.count
        await session.publish(status(queue, index: 1, position: 44))
        await session.publish(status(queue, index: 1, position: 44, state: .idle, idleReason: "ERROR"))
        await session.publish(status(replacement, index: 2, position: 27))
        try await waitUntil { observations.states.last?.position == 27 }
        #expect(observations.states.last?.entryID == replacement.entries[2].id)
        #expect(
            observations.states.dropFirst(marker).allSatisfy {
                $0.revision == replacement.revision && $0.position != 44
            })
        #expect(observations.failures == 0)
    }

    @Test func finishedIsReportedOnceForTheQueueRevision() async throws {
        let session = RemoteSessionFixture()
        let target = makeTarget(session)
        defer { target.detach() }
        let observations = RemoteObservations()
        target.onUpdate = { observations.states.append($0) }
        let queue = makeQueue(count: 1)
        target.load(queue)
        try await waitUntil { await session.snapshot().commands.contains(.play) }
        let finished = status(queue, index: 0, position: 59, state: .idle, idleReason: "FINISHED")
        await session.publish(finished)
        try await waitUntil { observations.states.contains { $0.ending == .finished } }
        await session.publish(finished)
        target.captureState()
        try await remainsTrue { observations.states.filter { $0.ending == .finished }.count == 1 }
        let completion = try #require(observations.states.first { $0.ending == .finished })
        #expect(completion.position == 60)
        #expect(completion.status == .idle)
        #expect(!completion.isPlaying)
    }

    /// A tap that reaches the receiver just after its last song isn't a lost connection.
    @Test func aCommandAfterTheLastSongEndedIsNoFailure() async throws {
        let session = RemoteSessionFixture()
        let target = makeTarget(session)
        defer { target.detach() }
        let observations = RemoteObservations()
        target.onUpdate = { observations.states.append($0) }
        target.onFailure = { observations.failures += 1 }
        let queue = makeQueue(count: 1)
        target.load(queue)
        try await waitUntil { await session.snapshot().commands.contains(.play) }

        await session.refuseCommands()
        target.pause()
        await session.publish(status(queue, index: 0, position: 59, state: .idle, idleReason: "FINISHED"))
        try await waitUntil { observations.states.contains { $0.ending == .finished } }
        try await Task.sleep(for: .milliseconds(400))
        #expect(observations.failures == 0)
    }

    @Test func aRefusedCommandWithASongStillThereIsAFailure() async throws {
        let session = RemoteSessionFixture()
        let target = makeTarget(session)
        defer { target.detach() }
        let observations = RemoteObservations()
        target.onFailure = { observations.failures += 1 }
        target.load(makeQueue(count: 1))
        try await waitUntil { await session.snapshot().commands.contains(.play) }

        await session.refuseCommands()
        target.pause()
        try await waitUntil { observations.failures == 1 }
    }

    /// Nothing has played yet, so it is the server the receiver can't reach.
    @Test func receiverErrorReportsFailureOnce() async throws {
        let session = RemoteSessionFixture()
        let target = makeTarget(session)
        defer { target.detach() }
        let observations = RemoteObservations()
        target.onFailure = { observations.failures += 1 }
        let queue = makeQueue(count: 1, isPlaying: false)
        target.load(queue)
        try await waitUntil { await session.snapshot().commands.contains(.pause) }
        let failed = status(queue, index: 0, position: 4, state: .idle, idleReason: "ERROR")
        await session.publish(failed)
        try await waitUntil { observations.failures == 1 }
        await session.publish(failed)
        target.captureState()
        try await remainsTrue { observations.failures == 1 }
    }

    /// Between two songs a receiver refuses a pause, and a busy one doesn't answer in time.
    @Test(arguments: [CastError.requestFailed("INVALID_PLAYER_STATE"), .timedOut])
    func aCommandTheReceiverDoesNotTakeKeepsTheSession(error: CastError) async throws {
        let session = RemoteSessionFixture()
        let target = makeTarget(session)
        defer { target.detach() }
        let observations = RemoteObservations()
        target.onUpdate = { observations.states.append($0) }
        target.onFailure = { observations.failures += 1 }
        let queue = makeQueue(count: 1)
        target.load(queue)
        try await waitUntil { observations.states.last?.status == .playing }

        await session.refuseCommands(with: error)
        target.pause()
        if error != .timedOut {
            try await waitUntil { await session.snapshot().refusals == 2 }
            // The song plays on, and the button says so.
            await session.publish(status(queue, index: 0, position: 9, state: .playing))
            try await waitUntil { observations.states.last?.isPlaying == true }
        } else {
            try await waitUntil { await session.snapshot().refusals == 1 }
        }
        try await remainsTrue { observations.failures == 0 }
    }

    @Test func aSongTheReceiverCannotPlayIsNamedInsteadOfEndingTheSession() async throws {
        let session = RemoteSessionFixture()
        let target = makeTarget(session)
        defer { target.detach() }
        let observations = RemoteObservations()
        target.onUpdate = { observations.states.append($0) }
        target.onFailure = { observations.failures += 1 }
        let queue = makeQueue(count: 3)
        target.load(queue)
        try await waitUntil { observations.states.last?.status == .playing }
        await session.publish(status(queue, index: 1, position: 0, state: .idle, idleReason: "ERROR"))
        try await waitUntil { observations.states.last?.ending == .failed }
        #expect(observations.states.last?.entryID == queue.entries[1].id)
        #expect(observations.states.last?.isPlaying == true)

        // The next song is refused as it is loaded.
        await session.refuseLoads()
        let next = makeQueue(count: 2)
        target.load(next)
        try await waitUntil { observations.states.last?.revision == next.revision }
        #expect(observations.states.last?.ending == .failed)
        #expect(observations.states.last?.entryID == next.entries[0].id)
        #expect(observations.failures == 0)
    }

    /// By voice, with the TV's remote or from another phone: the receiver stays open with nothing loaded.
    @Test(arguments: [true, false])
    func aStopOnTheReceiverIsReportedOnceWhereTheSongWas(isGone: Bool) async throws {
        let session = RemoteSessionFixture()
        let target = makeTarget(session)
        defer { target.detach() }
        let observations = RemoteObservations()
        target.onUpdate = { observations.states.append($0) }
        let queue = makeQueue(count: 2)
        target.load(queue)
        try await waitUntil { observations.states.last?.status == .playing }
        await session.publish(status(queue, index: 0, position: 25))
        try await waitUntil { observations.states.last?.position == 25 }
        let stopped = isGone ? nil : status(queue, index: 0, position: 0, state: .idle, idleReason: "CANCELLED")
        await session.publish(stopped)
        try await waitUntil { observations.states.last?.ending == .stopped }
        await session.publish(stopped)
        target.captureState()
        try await remainsTrue { observations.states.filter { $0.ending != nil }.count == 1 }
        let last = try #require(observations.states.last)
        #expect(last.position == 25)
        #expect(last.status == .paused)
        #expect(!last.isPlaying)
    }

    @Test(arguments: [true, false])
    func commandsDuringBlockedLoadReplayTheLatestSeekAndResumeState(playing: Bool) async throws {
        let session = RemoteSessionFixture(blockLoad: true)
        let target = makeTarget(session)
        defer { target.detach() }
        let observations = RemoteObservations()
        target.onUpdate = { observations.states.append($0) }
        target.load(makeQueue(count: 1))
        try await waitUntil { await session.snapshot().loadBlocked }
        target.pause()
        target.seek(to: 9)
        target.play()
        target.seek(to: 17)
        if !playing { target.pause() }
        let blocked = await session.snapshot()
        #expect(blocked.commands.isEmpty)
        await session.releaseLoad()
        let expected = RemoteSessionFixture.Command.seek(17, playing ? "PLAYBACK_START" : "PLAYBACK_PAUSE")
        try await waitUntil { await session.snapshot().commands.contains(expected) }
        let completed = await session.snapshot()
        #expect(completed.loads.first?.currentTime == 3)
        #expect(completed.commands == [expected])
        try await waitUntil { observations.states.last?.isPlaying == playing }
    }

    @Test func aSeekTheReceiverSkippedPastDoesNotHoldTheNextSong() async throws {
        let session = RemoteSessionFixture()
        let target = makeTarget(session)
        defer { target.detach() }
        let observations = RemoteObservations()
        target.onUpdate = { observations.states.append($0) }
        let queue = makeQueue(count: 3)
        target.load(queue)
        try await waitUntil { await session.snapshot().commands.contains(.play) }
        await session.publish(status(queue, index: 0, position: 10))
        try await waitUntil { observations.states.last?.position == 10 }

        target.seek(to: 175)
        await session.publish(status(queue, index: 1, position: 4))
        try await waitUntil { observations.states.last?.entryID == queue.entries[1].id }
        #expect(observations.states.last?.position == 4)
    }

    @Test func streamFadeLeavesDeviceVolumeUnchangedWhenStopped() async throws {
        let session = RemoteSessionFixture(supportsStreamVolume: true)
        let target = makeTarget(session)
        defer { target.detach() }
        let observations = RemoteObservations()
        target.onUpdate = { observations.states.append($0) }
        target.onStop = { observations.stops += 1 }
        target.load(makeQueue(count: 1))
        try await waitUntil { !observations.states.isEmpty }
        target.setVolume(0.25, rampDuration: 0.21)
        try await waitUntil { await session.snapshot().commands.contains(.streamVolume(0.25)) }
        target.stop()
        try await waitUntil { observations.stops == 1 }
        let commands = await session.snapshot().commands
        let levels = commands.compactMap { command -> Double? in
            if case .streamVolume(let level) = command { return level }
            return nil
        }
        #expect(levels.count == 2)
        #expect((levels.first ?? 0) > (levels.last ?? 0))
        #expect(
            commands.filter {
                if case .deviceVolume = $0 { return true }
                return false
            }.isEmpty)
        #expect(commands.last == .stop)
    }

    @Test func deviceFadeRestoresTheOriginalLevelAfterStopping() async throws {
        let session = RemoteSessionFixture(supportsStreamVolume: false)
        let target = makeTarget(session)
        defer { target.detach() }
        let observations = RemoteObservations()
        target.onStop = { observations.stops += 1 }
        target.load(makeQueue(count: 1))
        try await waitUntil { await session.snapshot().commands.contains(.play) }
        try await waitUntil {
            target.setVolume(0.25, rampDuration: 0)
            return await session.snapshot().commands.contains { command in
                if case .deviceVolume(let level) = command { return abs(level - 0.2) < 0.000_001 }
                return false
            }
        }
        target.stop()
        try await waitUntil { observations.stops == 1 }
        let commands = await session.snapshot().commands
        #expect(
            commands.filter {
                if case .streamVolume = $0 { return true }
                return false
            }.isEmpty)
        #expect(Array(commands.suffix(2)) == [.stop, .deviceVolume(0.8)])
    }

    /// While a song loads, the receiver hasn't said yet that it has a level of its own.
    @Test func aFadeBegunOnTheSpeakersLevelEndsThere() async throws {
        let session = RemoteSessionFixture(blockLoad: true)
        let target = makeTarget(session)
        defer { target.detach() }
        let observations = RemoteObservations()
        target.onUpdate = { observations.states.append($0) }
        target.load(makeQueue(count: 1))
        try await waitUntil { await session.snapshot().loadBlocked }
        try await waitUntil {
            target.setVolume(0, rampDuration: 0)
            return await session.snapshot().commands.contains(.deviceVolume(0))
        }
        await session.releaseLoad()
        try await waitUntil { !observations.states.isEmpty }
        target.setVolume(1, rampDuration: 0)
        try await waitUntil { await session.snapshot().commands.last == .deviceVolume(0.8) }

        // Back at its own level, the next fade is the song's.
        try await waitUntil {
            target.setVolume(0.5, rampDuration: 0)
            return await session.snapshot().commands.contains(.streamVolume(0.5))
        }
    }

    @Test func reconnectJoinsTheExistingQueueAndRejectsAnotherSendersMedia() async throws {
        let original = RemoteSessionFixture()
        let target = makeTarget(original)
        defer { target.detach() }
        let queue = makeQueue(count: 3)
        let observations = RemoteObservations()
        target.onUpdate = { observations.states.append($0) }
        target.load(queue)
        try await waitUntil { !observations.states.isEmpty }
        target.suspendConnection()
        let joined = status(queue, index: 1, position: 25)
        #expect(target.canResume(joined))
        #expect(!target.canResume(status(makeQueue(count: 3), index: 0, position: 0)))
        let replacement = RemoteSessionFixture()
        target.replaceSession(replacement)
        await replacement.publish(joined)
        try await waitUntil { observations.states.last?.position == 25 }
        #expect(observations.states.last?.entryID == queue.entries[1].id)
        #expect(await replacement.snapshot().loads.isEmpty)
    }

    /// Picked before anything was played, a speaker "couldn't reach your server".
    @Test func aSpeakerChosenWithNothingQueuedStaysConnected() async throws {
        let session = RemoteSessionFixture()
        await session.refuseCommands()
        let target = makeTarget(session)
        defer { target.detach() }
        let observations = RemoteObservations()
        target.onFailure = { observations.failures += 1 }
        target.load(RemotePlaybackQueue(revision: UUID(), queue: PlayQueue(), position: 0, isPlaying: false))
        try await waitUntil { await session.snapshot().refusals == 1 }
        try await remainsTrue { observations.failures == 0 }

        target.load(makeQueue(count: 1))
        try await waitUntil { await session.snapshot().loads.count == 1 }
        #expect(observations.failures == 0)
    }

    @Test func aSkipMadeWithoutTheConnectionIsLoadedOnceItIsBack() async throws {
        let target = makeTarget(RemoteSessionFixture())
        defer { target.detach() }
        let queue = makeQueue(count: 3)
        let observations = RemoteObservations()
        target.onUpdate = { observations.states.append($0) }
        target.load(queue)
        try await waitUntil { !observations.states.isEmpty }
        target.suspendConnection()

        let skipped = makeQueue(count: 2)
        target.load(skipped)
        #expect(target.canResume(status(queue, index: 0, position: 25)))
        #expect(!target.canResume(status(makeQueue(count: 3), index: 0, position: 0)))
        let replacement = RemoteSessionFixture()
        target.replaceSession(replacement)
        try await waitUntil { await replacement.snapshot().loads.count == 1 }
        #expect(
            await replacement.snapshot().loads.first?.items.first?.customData?["entryID"]
                == skipped.entries[0].id.uuidString)
    }

    @Test func aSessionLostRightAfterASkipReturnsPaused() async throws {
        let target = makeTarget(RemoteSessionFixture())
        defer { target.detach() }
        let observations = RemoteObservations()
        target.onUpdate = { observations.states.append($0) }
        target.load(makeQueue(count: 3))
        try await waitUntil { !observations.states.isEmpty }
        target.suspendConnection()
        let skipped = makeQueue(count: 2)
        target.load(skipped)
        target.sessionEnded()

        let last = try #require(observations.states.last)
        #expect(last.revision == skipped.revision)
        #expect(last.entryID == skipped.entries[0].id)
        #expect(last.position == 3)
        #expect(!last.isPlaying)
    }

    /// The receiver closes itself some minutes after its last song.
    @Test func aSessionLostAfterTheLastSongStaysEnded() async throws {
        let session = RemoteSessionFixture()
        let target = makeTarget(session)
        defer { target.detach() }
        let observations = RemoteObservations()
        target.onUpdate = { observations.states.append($0) }
        target.onDisconnect = { observations.disconnects += 1 }
        let queue = makeQueue(count: 1)
        target.load(queue)
        try await waitUntil { !observations.states.isEmpty }
        await session.publish(status(queue, index: 0, position: 59, state: .idle, idleReason: "FINISHED"))
        try await waitUntil { observations.states.last?.ending == .finished }
        target.sessionEnded()

        #expect(observations.states.last?.ending == .finished)
        #expect(observations.disconnects == 1)
    }

    @Test func lostSessionReturnsTheLastReceiverPositionPaused() async throws {
        let session = RemoteSessionFixture()
        let target = makeTarget(session)
        defer { target.detach() }
        let queue = makeQueue(count: 1)
        let observations = RemoteObservations()
        target.onUpdate = { observations.states.append($0) }
        target.onDisconnect = { observations.disconnects += 1 }
        target.load(queue)
        try await waitUntil { !observations.states.isEmpty }
        await session.publish(status(queue, index: 0, position: 19, state: .playing))
        try await waitUntil { (observations.states.last?.position ?? 0) >= 19 }
        target.suspendConnection()
        target.sessionEnded()
        let last = try #require(observations.states.last)
        #expect(last.position == 19)
        #expect(last.status == .paused)
        #expect(!last.isPlaying)
        #expect(observations.disconnects == 1)
    }

    private func makeTarget(_ session: RemoteSessionFixture) -> CastRemotePlayback {
        CastRemotePlayback(session: session, deviceName: "Fixture speaker") { track in
            CastMedia(
                contentID: "https://example.test/\(track.id).mp3", contentType: "audio/mpeg", duration: track.duration)
        }
    }

    private func makeTracks(_ count: Int) -> [PlayableTrack] {
        (0..<count).map { PlayableTrack(id: "song-\($0)", title: "Song", artist: "Artist", duration: 60) }
    }

    private func makeQueue(
        count: Int, repeatMode: RepeatMode = .off, duplicateSongs: Bool = false, isPlaying: Bool = true
    ) -> RemotePlaybackQueue {
        let tracks = (0..<count).map { index in
            PlayableTrack(id: duplicateSongs ? "same" : "song-\(index)", title: "Song", artist: "Artist", duration: 60)
        }
        var queue = PlayQueue()
        queue.start(tracks)
        queue.setRepeat(repeatMode)
        return RemotePlaybackQueue(revision: UUID(), queue: queue, position: 3, isPlaying: isPlaying)
    }

    private func status(
        _ queue: RemotePlaybackQueue, index: Int, position: Double, state: CastPlayerState = .paused,
        idleReason: String? = nil, itemCustomDataOnly: Bool = false
    ) -> CastMediaStatus {
        let data = ["revision": queue.revision.uuidString, "entryID": queue.entries[index].id.uuidString]
        let itemMedia =
            itemCustomDataOnly
            ? nil
            : CastMedia(
                contentID: "https://example.test/same.mp3", contentType: "audio/mpeg", duration: 60, customData: data
            )
        return CastMediaStatus(
            mediaSessionID: 41, playerState: state, idleReason: idleReason, currentTime: position,
            media: CastMedia(contentID: "https://example.test/old.mp3", contentType: "audio/mpeg"),
            currentItemID: index + 101,
            items: [CastQueueItemStatus(itemID: index + 101, media: itemMedia, customData: data)]
        )
    }

    private func waitUntil(_ predicate: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: TestPatience.wait)
        while ContinuousClock.now < deadline {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw RemoteFixtureError.deadlineExceeded
    }

    private func remainsTrue(_ predicate: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(30))
        repeat {
            let matches = await predicate()
            #expect(matches)
            if !matches { return }
            try await Task.sleep(for: .milliseconds(2))
        } while ContinuousClock.now < deadline
    }
}

@MainActor
private final class RemoteObservations {
    var states: [RemotePlaybackState] = []
    var failures = 0
    var stops = 0
    var disconnects = 0
}

private enum RemoteFixtureError: Error { case deadlineExceeded }

private actor RemoteSessionFixture: CastPlaybackSession {
    enum Command: Sendable, Equatable {
        case play, pause
        case seek(Double, String?)
        case stop
        case streamVolume(Double)
        case deviceVolume(Double)
    }

    struct Load: Sendable {
        let items: [CastQueueItem]
        let startIndex: Int
        let currentTime: Double
    }

    struct Snapshot: Sendable {
        let loads: [Load]
        let inserts: [[CastQueueItem]]
        let commands: [Command]
        let loadBlocked: Bool
        let refusals: Int
    }

    private let mediaPair = AsyncStream<CastMediaStatus?>.makeStream(bufferingPolicy: .bufferingNewest(100))
    private let receiverPair = AsyncStream<CastReceiverStatus>.makeStream(bufferingPolicy: .bufferingNewest(10))
    private let supportsStreamVolume: Bool
    private var blockLoad: Bool
    private var refusal: CastError?
    private var refusals = 0
    private var refusesLoads = false
    private var loadGate: CheckedContinuation<Void, any Error>?
    private var loads: [Load] = []
    private var inserts: [[CastQueueItem]] = []
    private var receiverItems: [(id: Int, entry: String?)] = []
    private var tellsItemIDs = true
    private var commands: [Command] = []

    init(blockLoad: Bool = false, supportsStreamVolume: Bool = true) {
        self.blockLoad = blockLoad
        self.supportsStreamVolume = supportsStreamVolume
        receiverPair.continuation.yield(
            CastReceiverStatus(
                applications: [], volume: CastVolume(level: 0.8), isActiveInput: nil, isStandBy: nil
            ))
    }

    deinit {
        loadGate?.resume(throwing: CancellationError())
        mediaPair.continuation.finish()
        receiverPair.continuation.finish()
    }

    func snapshot() -> Snapshot {
        Snapshot(loads: loads, inserts: inserts, commands: commands, loadBlocked: loadGate != nil, refusals: refusals)
    }

    func loadQueue(_ items: [CastQueueItem], startIndex: Int, currentTime: TimeInterval) async throws {
        loads.append(Load(items: items, startIndex: startIndex, currentTime: currentTime))
        if refusesLoads { throw CastError.requestFailed("LOAD_FAILED") }
        if blockLoad {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { loadGate = $0 }
            } onCancel: {
                Task { await self.cancelLoad() }
            }
        }
        try Task.checkCancellation()
        receiverItems = items.enumerated().map { (id: $0 + 101, entry: $1.customData?["entryID"]) }
        let current = items[startIndex]
        mediaPair.continuation.yield(
            CastMediaStatus(
                mediaSessionID: 41, playerState: current.autoplay ? .playing : .paused, currentTime: currentTime,
                media: current.media, volume: CastVolume(level: 0.6), currentItemID: startIndex + 101,
                items: items.enumerated().map { index, item in
                    CastQueueItemStatus(itemID: index + 101, media: item.media, customData: item.customData)
                }, supportedMediaCommands: supportsStreamVolume ? 4 : 0
            ))
    }

    func releaseLoad() {
        blockLoad = false
        let continuation = loadGate
        loadGate = nil
        continuation?.resume()
    }

    private func cancelLoad() {
        let continuation = loadGate
        loadGate = nil
        continuation?.resume(throwing: CancellationError())
    }

    func insertQueueItems(_ items: [CastQueueItem], before itemID: Int?) {
        inserts.append(items)
        let start = (receiverItems.map(\.id).max() ?? 100) + 1
        let place = receiverItems.firstIndex { $0.id == itemID } ?? receiverItems.endIndex
        receiverItems.insert(
            contentsOf: items.enumerated().map { (id: start + $0, entry: $1.customData?["entryID"]) }, at: place)
    }
    func removeQueueItems(_ itemIDs: [Int]) { receiverItems.removeAll { itemIDs.contains($0.id) } }
    func queueItemIDs() throws -> [Int] {
        guard tellsItemIDs else { throw CastError.timedOut }
        return receiverItems.map(\.id)
    }
    func keepItemIDsSecret() { tellsItemIDs = false }
    /// The songs the receiver holds, in order.
    func receiverEntries() -> [String] { receiverItems.compactMap(\.entry) }
    func play() { commands.append(.play) }
    func pause() throws {
        try takeCommand()
        commands.append(.pause)
    }
    func refuseCommands(with error: CastError = .invalidState) { refusal = error }
    func refuseLoads() { refusesLoads = true }
    func seek(to time: TimeInterval, resumeState: CastSeekResumeState?) {
        commands.append(.seek(time, resumeState?.rawValue))
    }
    func stop() throws {
        try takeCommand()
        commands.append(.stop)
    }
    private func takeCommand() throws {
        guard let refusal else { return }
        refusals += 1
        throw refusal
    }
    func setStreamVolume(_ level: Double) { commands.append(.streamVolume(level)) }
    func setVolume(_ level: Double) { commands.append(.deviceVolume(level)) }
    func mediaStatuses() -> AsyncStream<CastMediaStatus?> { mediaPair.stream }
    func receiverStatuses() -> AsyncStream<CastReceiverStatus> { receiverPair.stream }
    func publish(_ status: CastMediaStatus?) { mediaPair.continuation.yield(status) }
}
