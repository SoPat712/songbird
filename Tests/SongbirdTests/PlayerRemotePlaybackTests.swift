import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.serialized, .patientLimit)
@MainActor
struct PlayerRemotePlaybackTests {
    private func tracks(_ count: Int = 4) -> [PlayableTrack] {
        (0..<count).map {
            PlayableTrack(id: "song-\($0)", title: "Song \($0)", artist: "Artist", duration: 60, container: "flac")
        }
    }

    @Test func takeoverPausesTheEngineAndForwardsTransportCommands() async throws {
        let songs = tracks()
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(songs)
        try await fixture.audio.prepareForRendering()
        player.seek(to: 12)
        let entryID = try #require(player.queue.current?.id)
        let target = RemotePlaybackRecorder()

        player.setRemoteTarget(target)
        let load = try #require(target.loads.last)
        #expect(load.entries.first?.id == entryID)
        #expect(load.position == 12)
        #expect(load.isPlaying)
        #expect(fixture.audio.status == .paused)
        #expect(player.remoteDeviceName == "Living Room")
        let timelineID = player.timingAnchor.timelineID

        player.pause()
        player.resume()
        player.seek(to: 23)
        #expect(target.commands == [.pause, .play, .seek(23)])
        #expect(fixture.audio.status == .paused)
        #expect(fixture.audio.position == 12)
        #expect(player.position == 23)
        #expect(player.timingAnchor.timelineID != timelineID)
    }

    @Test func karaokeEndsAndGoesAwayWhileAnotherDevicePlays() async throws {
        let songs = tracks()
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        await player.waitForQueueRestoration()
        fixture.audio.useKaraokeSeparator { _ in throw StemSeparationError.invalidLength }
        player.play(songs)
        try await fixture.audio.prepareForRendering()
        let controls = KaraokeControlsState(player: player, modelAvailable: true)
        controls.tapMicrophone()
        #expect(controls.isOffered)
        #expect(controls.isOn)

        player.setRemoteTarget(RemotePlaybackRecorder())
        controls.playbackDeviceDidChange()
        #expect(!controls.isOffered)
        #expect(!controls.isOn)
        #expect(player.karaoke == nil)

        player.disconnectRemotePlayback()
        #expect(controls.isOffered)
        #expect(!controls.isOn)
    }

    @Test func skipsAndJumpsKeepTheLocalQueueInCharge() async throws {
        let songs = tracks()
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(songs)
        try await fixture.audio.prepareForRendering()
        let firstID = try #require(player.queue.current?.id)
        let lastID = try #require(player.queue.continuePlaying.last?.id)
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)

        player.next()
        #expect(player.currentTrack == songs[1])
        #expect(target.loads.last?.entries.first?.id == player.queue.current?.id)
        #expect(target.loads.last?.position == 0)
        player.previous()
        #expect(player.queue.current?.id == firstID)
        #expect(target.loads.last?.entries.first?.id == firstID)
        player.jump(to: lastID)
        #expect(player.queue.current?.id == lastID)
        #expect(target.loads.last?.entries.first?.id == lastID)
        #expect(fixture.audio.currentTrack == songs[0])
        #expect(fixture.audio.status == .paused)
    }

    @Test func levelMeteringFollowsRequestsAndStopsWhileAnotherDevicePlays() async throws {
        let songs = tracks()
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(songs)
        try await fixture.audio.prepareForRendering()
        #expect(!fixture.audio.isMeteringLevels)

        // Now Playing and a sheet over it each ask; measuring runs until both are done.
        player.beginLevelMetering()
        player.beginLevelMetering()
        #expect(fixture.audio.isMeteringLevels)
        #expect(player.audioLevels === fixture.audio.levelMeter)

        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        #expect(player.audioLevels == nil)
        #expect(!fixture.audio.isMeteringLevels)
        player.disconnectRemotePlayback()
        #expect(player.audioLevels === fixture.audio.levelMeter)
        #expect(fixture.audio.isMeteringLevels)

        player.endLevelMetering()
        #expect(fixture.audio.isMeteringLevels)
        player.endLevelMetering()
        #expect(!fixture.audio.isMeteringLevels)
        // Tests render offline, which never taps the mix.
        #expect(!fixture.audio.isMeasuringLevels)
    }

    @Test(arguments: [true, false])
    func disconnectResumesLocallyAtTheRemotePosition(playing: Bool) async throws {
        let songs = tracks()
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(songs)
        try await fixture.audio.prepareForRendering()
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        let secondID = try #require(player.queue.continuePlaying.first?.id)
        try target.report(entryID: secondID, position: 27, playing: playing)
        #expect(player.currentTrack == songs[1])
        #expect(player.position == 27)
        #expect(player.status == (playing ? .playing : .paused))
        #expect(player.timingAnchor.position == 27)
        #expect(player.timingAnchor.outputLatency == 0)

        target.onDisconnect?()
        try await fixture.audio.prepareForRendering()
        #expect(player.remoteDeviceName == nil)
        #expect(player.queue.current?.id == secondID)
        #expect(fixture.audio.currentTrack == songs[1])
        #expect(fixture.audio.position == 27)
        #expect(player.isPlaying == playing)
        #expect(fixture.audio.status == (playing ? .playing : .paused))
        #expect(target.stopCount == 1)
    }

    /// Loaded again for them, the speaker dropped the playing song whenever one was queued.
    @Test func queueEditsShuffleRepeatAndAutoplayLeaveThePlayingSongAlone() async throws {
        let songs = tracks()
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(Array(songs.prefix(3)))
        try await fixture.audio.prepareForRendering()
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        try target.report(position: 15)
        let currentID = player.queue.current?.id

        player.playNext([songs[3]])
        #expect(target.updates.last?.entries.dropFirst().first?.track == songs[3])
        let insertionID = try #require(player.queue.playingNext.first?.id)
        player.move(entryID: insertionID, to: .continuePlaying, at: 1)
        #expect(target.updates.last?.entries.dropFirst(2).first?.id == insertionID)
        player.remove(insertionID)
        #expect(target.updates.last?.entries.contains(where: { $0.id == insertionID }) == false)
        player.setShuffle(true)
        #expect(target.updates.last?.isShuffled == true)
        player.setRepeat(.all)
        #expect(target.updates.last?.repeatMode == .all)
        player.setAutoplay(false)
        #expect(target.loads.count == 1)
        #expect(target.updates.allSatisfy { $0.revision == target.loads.last?.revision })
        #expect(target.updates.allSatisfy { $0.entries.first?.id == currentID })

        // Another song is another load.
        player.next()
        #expect(target.loads.count == 2)
        #expect(target.loads.last?.position == 0)
    }

    @Test func naturalAdvancesRequestMoreUpcomingEntriesWithoutReloading() async throws {
        let songs = tracks(80)
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(songs)
        try await fixture.audio.prepareForRendering()
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        let firstLoad = try #require(target.loads.last)
        #expect(firstLoad.entries.count == 51)
        let nextID = try #require(player.queue.continuePlaying.first?.id)
        try target.report(entryID: nextID, position: 2)

        #expect(target.loads.count == 1)
        let update = try #require(target.updates.last)
        #expect(update.revision == firstLoad.revision)
        #expect(update.entries.first?.id == nextID)
        #expect(update.entries.count == 51)
        #expect(update.entries.last?.track == songs[51])
        #expect(player.queue.history.last?.id == firstLoad.entries.first?.id)
    }

    /// Pages of a long list and Autoplay's songs come after what the receiver has, so its song plays on.
    @Test func addedSongsReachTheReceiverWithoutReloading() async throws {
        let songs = tracks(6)
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(Array(songs.prefix(3)))
        try await fixture.audio.prepareForRendering()
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        try target.report(position: 15)

        player.appendToContext([songs[3]])
        player.insertIntoContext([songs[4]], atContextIndex: 4)
        #expect(target.loads.count == 1)
        #expect(target.updates.last?.revision == target.loads.last?.revision)
        #expect(target.updates.last?.entries.map(\.track) == Array(songs.prefix(5)))

        player.insertIntoContext([songs[5]], atContextIndex: 1)
        #expect(target.loads.count == 1)
        #expect(target.updates.last?.entries.dropFirst().first?.track == songs[5])
    }

    /// Queued by hand behind the last song, they come after what the receiver has just as well.
    @Test func songsQueuedLastReachTheReceiverWithoutReloading() async throws {
        let songs = tracks(5)
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.setAutoplay(false)
        player.play([songs[0]])
        try await fixture.audio.prepareForRendering()
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        try target.report(position: 15)

        player.playNext([songs[1]])
        player.playLast([songs[2]])
        #expect(target.loads.count == 1)
        #expect(target.updates.last?.entries.map(\.track) == Array(songs.prefix(3)))

        player.playNext([songs[3]])
        #expect(target.loads.count == 1)
        #expect(target.updates.last?.entries.map(\.track) == [songs[0], songs[3], songs[1], songs[2]])
    }

    /// The receiver is idle after its last song and refuses additions, which would end the connection.
    @Test func songsAddedAfterTheLastOneEndedAreLoadedPaused() async throws {
        let songs = tracks(3)
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.setAutoplay(false)
        player.play([songs[0]])
        try await fixture.audio.prepareForRendering()
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        try target.report(position: 59)
        try target.report(position: 60, finished: true)
        #expect(!player.isPlaying)

        player.appendToContext([songs[1]])
        #expect(target.updates.isEmpty)
        #expect(target.loads.count == 2)
        #expect(target.loads.last?.isPlaying == false)
        #expect(!player.isPlaying)
    }

    @Test func aSongPickedFromTheListPlaysAlsoWhilePaused() async throws {
        let songs = tracks()
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(songs)
        try await fixture.audio.prepareForRendering()
        player.pause()
        let picked = try #require(player.queue.continuePlaying.last?.id)

        player.jump(to: picked)
        #expect(player.isPlaying)
        try await fixture.audio.prepareForRendering()
        #expect(fixture.audio.currentTrack == songs.last)
        #expect(fixture.audio.status == .playing)
    }

    @Test func duplicateSongsAdvanceByOccurrenceAndStaleLoadsAreIgnored() async throws {
        let songs = tracks()
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play([songs[0], songs[0], songs[1]])
        try await fixture.audio.prepareForRendering()
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        let original = try #require(target.loads.last)
        let duplicateID = try #require(player.queue.continuePlaying.first?.id)
        try target.report(entryID: duplicateID, position: 3)
        #expect(player.queue.current?.id == duplicateID)
        #expect(player.queue.history.count == 1)

        player.next()
        target.onUpdate?(
            RemotePlaybackState(
                revision: original.revision, entryID: duplicateID, position: 40,
                status: .playing, isPlaying: true
            ))
        #expect(player.currentTrack == songs[1])
        #expect(player.position == 0)
    }

    @Test func repeatOneReloadsTheSameOccurrenceWithANewPlaybackIdentity() async throws {
        let songs = tracks()
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(songs)
        player.setRepeat(.one)
        try await fixture.audio.prepareForRendering()
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        let entryID = player.queue.current?.id
        let playbackID = player.playbackID
        try target.report(position: 60, finished: true)

        #expect(player.queue.current?.id == entryID)
        #expect(player.playbackID != playbackID)
        #expect(target.loads.count == 2)
        #expect(target.loads.last?.position == 0)
        #expect(player.isPlaying)
        player.next()
        #expect(player.currentTrack == songs[1])
    }

    @Test func completionRetainsTheQueueAndResumeReloadsItsBeginning() async throws {
        let songs = tracks(1)
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(songs)
        try await fixture.audio.prepareForRendering()
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        try target.report(position: 60, finished: true)
        #expect(player.status == .idle)
        #expect(!player.isPlaying)
        #expect(player.currentTrack == songs[0])
        player.resume()
        #expect(player.isPlaying)
        #expect(target.loads.last?.position == 0)
        #expect(target.loads.count == 2)
    }

    /// The receiver has nothing loaded any more, so a seek alone left the song loading for ever.
    @Test func goingBackAfterTheLastSongLoadsItAgain() async throws {
        let songs = tracks(1)
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.setAutoplay(false)
        player.play(songs)
        try await fixture.audio.prepareForRendering()
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        try target.report(position: 60, finished: true)

        player.previous()
        #expect(target.loads.count == 2)
        #expect(target.loads.last?.position == 0)
        #expect(target.loads.last?.isPlaying == false)
        player.resume()
        #expect(target.commands == [.play])
        #expect(target.loads.count == 2)
    }

    @Test func aSongStoppedOnTheReceiverPlaysOnFromThereAsTheSamePlay() async throws {
        let songs = tracks()
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(songs)
        try await fixture.audio.prepareForRendering()
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        try target.report(position: 27)
        try target.report(position: 27, playing: false, ending: .stopped)
        #expect(!player.isPlaying)
        #expect(player.status == .paused)
        #expect(player.position == 27)

        player.resume()
        #expect(target.commands.isEmpty)
        #expect(target.loads.count == 2)
        #expect(target.loads.last?.position == 27)
        #expect(target.loads.last?.isPlaying == true)
        try target.report(position: 28)
        player.next()
        try await playerEventually { await fixture.reporter.events.filter { $0.kind == .started }.count == 2 }
        #expect(await fixture.reporter.events.filter { $0.kind == .started }.map(\.trackId) == ["song-0", "song-1"])
    }

    /// A speaker that was stopped has no queue. Asked to change it, it refused, which counted as a lost connection.
    @Test func songsQueuedAfterAStopOnTheReceiverWaitForPlay() async throws {
        let songs = tracks(4)
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play([songs[0], songs[1]])
        try await fixture.audio.prepareForRendering()
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        try target.report(position: 27)
        let loads = target.loads.count
        let second = try #require(target.loads.last?.entries.dropFirst().first?.id)
        try target.report(entryID: second, position: 12, playing: false, ending: .stopped)
        let updates = target.updates.count

        player.playNext([songs[2]])
        player.playLast([songs[3]])
        #expect(target.updates.count == updates)
        #expect(target.loads.count == loads)
        #expect(!player.isPlaying)

        player.resume()
        #expect(target.loads.count == loads + 1)
        #expect(target.loads.last?.position == 12)
        #expect(target.loads.last?.entries.map(\.track.id) == ["song-1", "song-2", "song-3"])
    }

    @Test func songsTheReceiverCannotPlayAreSkippedUpToThree() async throws {
        let songs = tracks(5)
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(songs)
        try await fixture.audio.prepareForRendering()
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        try target.report(position: 0, ending: .failed)
        #expect(player.currentTrack == songs[1])
        #expect(player.isPlaying)
        #expect(player.playbackFailure?.skipped == true)
        #expect(target.loads.last?.entries.first?.track == songs[1])
        try target.report(position: 5)

        for song in songs[2...3] {
            try target.report(position: 0, ending: .failed)
            #expect(player.currentTrack == song)
        }
        try target.report(position: 0, ending: .failed)
        #expect(player.currentTrack == songs[3])
        #expect(!player.isPlaying)
        #expect(player.playbackFailure?.skipped == false)
        // The song it stopped at is loaded paused and fails again; that is no reason to go on.
        try target.report(position: 0, playing: false, ending: .failed)
        #expect(player.currentTrack == songs[3])

        player.resume()
        #expect(player.isPlaying)
        #expect(target.loads.last?.isPlaying == true)
        #expect(target.loads.last?.entries.first?.track == songs[3])
    }

    @Test func accountChangesStopTheRemoteWithoutResumingTheOldAccount() async throws {
        let songs = tracks()
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(songs)
        try await fixture.audio.prepareForRendering()
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        let oldCallback = try #require(target.onUpdate)
        let oldQueue = try #require(target.loads.last)
        let entryID = try #require(oldQueue.entries.first?.id)
        let nextAccountID = UUID()

        player.activateAccount(nextAccountID)
        await player.waitForQueueRestoration()
        oldCallback(
            RemotePlaybackState(
                revision: oldQueue.revision, entryID: entryID, position: 40,
                status: .playing, isPlaying: true
            ))
        #expect(player.accountId == nextAccountID)
        #expect(player.remoteDeviceName == nil)
        #expect(!player.isPlaying)
        #expect(player.currentTrack == nil)
        #expect(fixture.audio.status == .idle)
        #expect(target.stopCount == 1)
    }

    @Test func skippingAtAPagingBoundaryWaitsWithoutRestartingTheOldSong() async throws {
        let songs = tracks(2)
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play([songs[0]])
        try await fixture.audio.prepareForRendering()
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        player.setContextLoading(true)
        player.next()
        try target.report(position: 2, playing: false)

        #expect(player.status == .buffering)
        #expect(player.isPlaying)
        #expect(target.loads.count == 1)
        #expect(target.commands.last == .pause)
        player.appendToContext([songs[1]])
        #expect(player.currentTrack == songs[1])
        #expect(target.loads.count == 2)
        #expect(target.loads.last?.entries.first?.track == songs[1])
        #expect(target.loads.last?.isPlaying == true)
    }

    /// To the server the song goes on: a stop at the hand-over counted it once there and again at its end, and the
    /// phone took it back under a play that had already ended.
    @Test func aSongMovedToAnotherDeviceAndBackIsOnePlay() async throws {
        let songs = tracks()
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(songs)
        try await fixture.audio.prepareForRendering()
        player.seek(to: 12)
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        try target.report(position: 40)
        target.onDisconnect?()
        try await fixture.audio.prepareForRendering()
        #expect(fixture.audio.position == 40)
        player.next()
        try await playerEventually { await fixture.reporter.events.filter { $0.kind == .started }.count == 2 }

        let first = await fixture.reporter.events.filter { $0.trackId == songs[0].id }
        #expect(Set(first.map(\.sessionId)).count == 1)
        #expect(first.filter { $0.kind == .started }.map(\.position) == [0])
        #expect(first.filter { $0.kind == .stopped }.map(\.position) == [40])
        #expect(first.last?.kind == .stopped)
    }

    @Test(arguments: [(10.0, 10.0), (58.0, 60.0)])
    func aSongLeftOnTheReceiverStopsWhereItWasLeft(last: TimeInterval, expected: TimeInterval) async throws {
        let songs = tracks()
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(songs)
        try await fixture.audio.prepareForRendering()
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        try target.report(position: last)
        try target.report(entryID: #require(player.queue.continuePlaying.first?.id), position: 0)

        #expect(player.currentTrack == songs[1])
        try await playerEventually { await fixture.reporter.events.contains { $0.kind == .stopped } }
        #expect(await fixture.reporter.events.first { $0.kind == .stopped }?.position == expected)
    }

    @Test(arguments: [false, true])
    func songsAddedAfterTheEndPlayNextInsteadOfTheAlbumAgain(last: Bool) async throws {
        let songs = tracks(3)
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play([songs[0], songs[1]], startingAt: 1)
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 61 * 44_100)
        try await playerEventually { !player.isPlaying }

        if last { player.playLast([songs[2]]) } else { player.playNext([songs[2]]) }
        #expect(!player.isPlaying)
        player.resume()
        try await fixture.audio.prepareForRendering()

        #expect(player.isPlaying)
        #expect(player.currentTrack == songs[2])
        #expect(fixture.audio.currentTrack == songs[2])
        #expect(fixture.audio.position == 0)
        #expect(player.queue.upcomingCount == 0)
    }

    /// The receiver holds the stream it was given, so a service chosen for the song that plays there needs the queue
    /// loaded anew. That interrupts it, and happens once, for that song alone.
    @Test(arguments: [true, false])
    func aSourceChosenForTheSongOnTheReceiverLoadsItAgainInPlace(playing: Bool) async throws {
        let songs = tracks()
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(songs)
        try await fixture.audio.prepareForRendering()
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        try target.report(position: 20, playing: playing)
        let entries = try #require(target.loads.last).entries.map(\.id)
        let loads = target.loads.count
        let updates = target.updates.count
        let commands = target.commands

        player.sourceChosen(forTrackID: songs[1].id)
        #expect(target.loads.count == loads)

        player.sourceChosen(forTrackID: songs[0].id)
        #expect(target.loads.count == loads + 1)
        let load = try #require(target.loads.last)
        #expect(load.entries.map(\.id) == entries)
        #expect(load.position == 20 && load.isPlaying == playing)
        #expect(player.position == 20 && player.isPlaying == playing)
        #expect(target.updates.count == updates && target.commands == commands)
        #expect(player.sourceChange == nil && !player.isChangingSource)
    }

    /// Stopped at the speaker or played to the end, nothing plays there to be interrupted or started again.
    @Test(arguments: [RemotePlaybackState.Ending.stopped, .finished])
    func aSourceChosenAfterTheReceiverStoppedStartsNothing(ending: RemotePlaybackState.Ending) async throws {
        let songs = tracks(1)
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(songs)
        try await fixture.audio.prepareForRendering()
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        try target.report(position: 20, finished: ending == .finished, ending: ending)
        let loads = target.loads.count

        player.sourceChosen(forTrackID: songs[0].id)
        #expect(target.loads.count == loads)
        #expect(!player.isPlaying)
    }

    @Test func completedRemoteQueueCanRestartLocallyAfterDisconnecting() async throws {
        let songs = tracks(1)
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(songs)
        try await fixture.audio.prepareForRendering()
        let target = RemotePlaybackRecorder()
        player.setRemoteTarget(target)
        try target.report(position: 60, finished: true)
        target.onDisconnect?()
        #expect(player.status == .idle)
        #expect(!player.isPlaying)
        #expect(player.position == 60)

        player.resume()
        try await fixture.audio.prepareForRendering()
        #expect(player.isPlaying)
        #expect(fixture.audio.currentTrack == songs[0])
        #expect(fixture.audio.position == 0)
    }
}

@MainActor
private final class RemotePlaybackRecorder: RemotePlaybackTarget {
    enum Command: Equatable {
        case play, pause
        case seek(TimeInterval)
    }

    let deviceName = "Living Room"
    var onUpdate: (@MainActor (RemotePlaybackState) -> Void)?
    var onDisconnect: (@MainActor () -> Void)?
    private(set) var loads: [RemotePlaybackQueue] = []
    private(set) var updates: [RemotePlaybackQueue] = []
    private(set) var commands: [Command] = []
    private(set) var stopCount = 0

    func load(_ queue: RemotePlaybackQueue) { loads.append(queue) }
    func updateQueue(_ queue: RemotePlaybackQueue) { updates.append(queue) }
    func play() { commands.append(.play) }
    func pause() { commands.append(.pause) }
    func seek(to seconds: TimeInterval) { commands.append(.seek(seconds)) }
    func stop() { stopCount += 1 }
    func setVolume(_ volume: Float, rampDuration: TimeInterval) {}

    func report(
        entryID: UUID? = nil, position: TimeInterval, playing: Bool = true, finished: Bool = false,
        ending: RemotePlaybackState.Ending? = nil
    ) throws {
        let ending = finished ? .finished : ending
        let queue = try #require(loads.last)
        let firstID = try #require(queue.entries.first?.id)
        onUpdate?(
            RemotePlaybackState(
                revision: queue.revision, entryID: entryID ?? firstID, position: position,
                duration: 60, status: finished ? .idle : (playing ? .playing : .paused),
                isPlaying: playing && !finished && ending != .stopped, ending: ending
            ))
    }
}
