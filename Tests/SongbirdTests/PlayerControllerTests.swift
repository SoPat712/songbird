import AVFAudio
import Foundation
import Persistence
import ServerKit
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.serialized, .patientLimit)
@MainActor
struct PlayerControllerTests {
    private func track(_ id: String, seconds: TimeInterval = 20) -> PlayableTrack {
        PlayableTrack(id: id, title: id, artist: "Test artist", albumId: "album", duration: seconds, container: "flac")
    }

    private func specifications(_ tracks: [PlayableTrack]) -> [String: PlayerTestSourceSpec] {
        Dictionary(
            tracks.map { ($0.id, PlayerTestSourceSpec(seconds: $0.duration ?? 20)) },
            uniquingKeysWith: { first, _ in first })
    }

    @Test func startsAtTheSelectedAlbumSongAndAdvancesBothQueues() async throws {
        let tracks = (1...5).map { track("song-\($0)", seconds: 1) }
        let harness = PlayerTestHarness(specifications: specifications(tracks), database: try .makeInMemory())
        defer { harness.audio.stop() }
        harness.controller.play(tracks, startingAt: 2, context: .init(kind: .album, title: "Album"))
        #expect(harness.audio.currentTrack?.id == "song-3")
        #expect(harness.controller.queue.peekNext()?.id == "song-4")
        try await harness.audio.prepareForRendering()
        #expect(await harness.resolver.requests == ["song-3", "song-4"])

        _ = try harness.audio.render(frames: 44_100)
        try await harness.audio.prepareForRendering()
        #expect(harness.controller.queue.current?.track.id == "song-4")
        #expect(harness.audio.currentTrack?.id == "song-4")
        #expect(harness.controller.queue.peekNext()?.id == "song-5")
        #expect(await harness.resolver.requests.last == "song-5")
        harness.controller.next()
        #expect(harness.audio.currentTrack?.id == "song-5")
    }

    /// A song picked out of search plays at once in the playing song's place, and what was coming stays: the
    /// listener's own queue first, then the rest of the album. The results it was picked
    /// from used to become the queue.
    @Test func aSongPlayedNowTakesThePlayingSongsPlaceAndKeepsTheQueue() async throws {
        let tracks = [track("first"), track("second"), track("third"), track("queued"), track("searched")]
        let harness = PlayerTestHarness(specifications: specifications(tracks), database: try .makeInMemory())
        defer { harness.audio.stop() }
        harness.controller.play(
            Array(tracks.prefix(3)), context: QueueContext(kind: .album, id: "album", title: "Album"))
        try await harness.audio.prepareForRendering()
        harness.controller.playNext([tracks[3]])

        harness.controller.playNow(tracks[4], context: QueueContext(kind: .search, title: "searched"))
        try await harness.audio.prepareForRendering()
        #expect(harness.controller.queue.current?.track.id == "searched")
        #expect(harness.audio.currentTrack?.id == "searched")
        #expect(harness.controller.queue.playingNext.map(\.track.id) == ["queued"])
        #expect(harness.controller.queue.continuePlaying.map(\.track.id) == ["second", "third"])
        #expect(harness.controller.queue.context?.kind == .album)
        // The song it took the place of is one step back.
        #expect(harness.controller.queue.history.last?.track.id == "first")
    }

    /// Opened again, the app holds its last song paused; a song picked from search then loaded paused too and
    /// needed a second press on the mini player.
    @Test func aSongPlayedNowPlaysEvenWhenTheOneItReplacesWasPaused() async throws {
        let tracks = [track("first"), track("second"), track("searched")]
        let harness = PlayerTestHarness(specifications: specifications(tracks), database: try .makeInMemory())
        defer { harness.audio.stop() }
        harness.controller.play(
            Array(tracks.prefix(2)), context: QueueContext(kind: .album, id: "album", title: "Album"))
        try await harness.audio.prepareForRendering()
        harness.controller.pause()
        #expect(!harness.controller.isPlaying)

        harness.controller.playNow(tracks[2], context: QueueContext(kind: .search, title: "searched"))
        try await harness.audio.prepareForRendering()
        #expect(harness.controller.queue.current?.track.id == "searched")
        #expect(harness.controller.isPlaying)
        #expect(harness.audio.status != .paused)
        #expect(harness.controller.queue.continuePlaying.map(\.track.id) == ["second"])
    }

    @Test func aSongPlayedNowWithNothingPlayingPlaysAlone() async throws {
        let tracks = [track("searched")]
        let harness = PlayerTestHarness(specifications: specifications(tracks), database: try .makeInMemory())
        defer { harness.audio.stop() }
        harness.controller.playNow(tracks[0], context: QueueContext(kind: .search, title: "searched"))
        try await harness.audio.prepareForRendering()
        #expect(harness.controller.queue.current?.track.id == "searched")
        #expect(harness.controller.queue.upcomingCount == 0)
        #expect(harness.controller.queue.context?.kind == .search)
    }

    @Test func playNextReplacesTheEnginePreload() async throws {
        let tracks = [track("first"), track("second"), track("inserted")]
        let harness = PlayerTestHarness(specifications: specifications(tracks), database: try .makeInMemory())
        defer { harness.audio.stop() }
        harness.controller.play(Array(tracks.prefix(2)))
        try await harness.audio.prepareForRendering()
        harness.controller.playNext([tracks[2]])
        try await harness.audio.prepareForRendering()
        #expect(harness.controller.queue.peekNext()?.id == "inserted")
        #expect(await harness.resolver.requests.last == "inserted")
        harness.controller.next()
        #expect(harness.audio.currentTrack?.id == "inserted")
        #expect(harness.controller.queue.peekNext()?.id == "second")
    }

    @Test func previousRestartsAfterThreeSecondsAndOtherwiseReturnsToHistory() async throws {
        let tracks = [track("first"), track("second"), track("third")]
        let harness = PlayerTestHarness(specifications: specifications(tracks), database: try .makeInMemory())
        defer { harness.audio.stop() }
        harness.controller.play(tracks)
        try await harness.audio.prepareForRendering()
        harness.controller.next()
        try await harness.audio.prepareForRendering()
        harness.controller.seek(to: 5)
        harness.controller.previous()
        #expect(harness.audio.currentTrack?.id == "second")
        #expect(harness.audio.position == 0)
        harness.controller.seek(to: 1)
        harness.controller.previous()
        #expect(harness.audio.currentTrack?.id == "first")
        #expect(harness.audio.position == 0)
        #expect(harness.controller.queue.peekNext()?.id == "second")
    }

    @Test func reportsStartProgressAndStopInOrderWhenASongEnds() async throws {
        let song = track("song", seconds: 1)
        let harness = PlayerTestHarness(specifications: specifications([song]), database: try .makeInMemory())
        defer { harness.audio.stop() }
        harness.controller.play([song])
        try await harness.audio.prepareForRendering()
        harness.controller.seek(to: 0.2)
        harness.controller.pause()
        harness.controller.resume()
        _ = try harness.audio.render(frames: 44_100)
        await harness.controller.flushReporting()
        let events = await harness.reporter.events
        #expect(events.map(\.kind) == [.started, .progress, .progress, .progress, .stopped])
        #expect(events[1].position == 0.2)
        #expect(events[2].paused == true)
        #expect(events[3].paused == false)
        #expect(events.last?.position == 1)
        #expect(Set(events.map(\.sessionId)).count == 1)
        #expect(events.first?.method == "directPlay")
        #expect(harness.controller.status == .idle)
        #expect(!harness.controller.isPlaying)
        harness.controller.resume()
        #expect(harness.audio.currentTrack?.id == song.id)
        #expect(harness.audio.position == 0)
    }

    @Test func seekingImmediatelyOnFirstPlayKeepsThePendingReportingSession() async throws {
        let song = track("song")
        let harness = PlayerTestHarness(specifications: specifications([song]), database: try .makeInMemory())
        defer { harness.audio.stop() }
        harness.controller.setRepeat(.one)
        harness.controller.play([song])
        harness.controller.seek(to: 5)
        try await harness.audio.prepareForRendering()
        await harness.controller.flushReporting()
        #expect(harness.audio.position == 5)
        #expect(harness.controller.position == 5)
        #expect(harness.controller.isPlaying)
        let events = await harness.reporter.events
        #expect(events.map(\.kind) == [.started, .progress])
        #expect(events.last?.position == 5)
        #expect(Set(events.map(\.sessionId)).count == 1)
    }

    @Test func secondsLeftAreTheWholeOnesTheTimeLeftShows() async throws {
        let song = track("song", seconds: 10)
        let harness = PlayerTestHarness(specifications: specifications([song]), database: try .makeInMemory())
        defer { harness.audio.stop() }
        #expect(harness.controller.secondsLeft == nil)
        harness.controller.play([song])
        try await harness.audio.prepareForRendering()
        #expect(harness.controller.secondsLeft == 10)

        harness.controller.seek(to: 2.75)
        let duration = try #require(harness.controller.duration)
        #expect(harness.controller.secondsLeft == Int((duration - 2.75).rounded(.down)))
        #expect(harness.controller.secondsLeft == 7)
    }

    @Test func seekingAfterCompletionResumesTheRetainedOccurrenceAtTheSelectedPosition() async throws {
        let tracks = [track("first", seconds: 1), track("last", seconds: 1)]
        let harness = PlayerTestHarness(specifications: specifications(tracks), database: try .makeInMemory())
        defer { harness.audio.stop() }
        harness.controller.play(tracks, startingAt: 1)
        let entryId = try #require(harness.controller.queue.current?.id)
        let generation = harness.controller.playGeneration
        try await harness.audio.prepareForRendering()
        _ = try harness.audio.render(frames: 44_100)
        #expect(!harness.controller.isPlaying)

        harness.controller.seek(to: 0.4)
        #expect(harness.controller.position == 0.4)
        harness.controller.resume()
        try await harness.audio.prepareForRendering()

        #expect(harness.controller.queue.current?.id == entryId)
        #expect(harness.controller.playGeneration == generation)
        #expect(harness.audio.currentTrack == tracks[1])
        #expect(harness.audio.position == 0.4)
        #expect(harness.controller.isPlaying)
    }

    @Test func skipsStopTheOldSessionBeforeStartingANewSession() async throws {
        let tracks = [track("first"), track("second")]
        let harness = PlayerTestHarness(specifications: specifications(tracks), database: try .makeInMemory())
        defer { harness.audio.stop() }
        harness.controller.play(tracks)
        try await harness.audio.prepareForRendering()
        harness.controller.seek(to: 2)
        harness.controller.next()
        try await harness.audio.prepareForRendering()
        await harness.controller.flushReporting()
        let events = await harness.reporter.events
        #expect(events.map(\.kind) == [.started, .progress, .stopped, .started])
        #expect(events.map(\.trackId) == ["first", "first", "first", "second"])
        #expect(events[2].position == 2)
        #expect(events[0].sessionId != events[3].sessionId)
    }

    @Test func periodicProgressRunsOnlyWhilePlayIsRequested() async throws {
        let song = track("song")
        let harness = PlayerTestHarness(
            specifications: specifications([song]), database: try .makeInMemory(), progressInterval: .milliseconds(15)
        )
        defer { harness.audio.stop() }
        harness.controller.play([song])
        try await harness.audio.prepareForRendering()
        try await playerEventually { await harness.reporter.events.contains { $0.kind == .progress } }
        harness.controller.pause()
        await harness.controller.flushReporting()
        let count = await harness.reporter.events.count
        try await Task.sleep(for: .milliseconds(50))
        #expect(await harness.reporter.events.count == count)
    }

    @Test func theServerHearsTheSongsPlaceEveryTimeUnlessPowerIsSavedOffTheScreen() {
        #expect(PlayerController.reportIsDue(afterTurns: 1, inBackground: false, savesPower: false))
        #expect(PlayerController.reportIsDue(afterTurns: 1, inBackground: true, savesPower: false))
        #expect(PlayerController.reportIsDue(afterTurns: 1, inBackground: false, savesPower: true))
        #expect(!PlayerController.reportIsDue(afterTurns: 5, inBackground: true, savesPower: true))
        #expect(PlayerController.reportIsDue(afterTurns: 6, inBackground: true, savesPower: true))
    }

    @Test func inLowPowerModeOffTheScreenTheServerHearsTheSongsPlaceEverySixthTime() async throws {
        let song = track("song")
        let harness = PlayerTestHarness(
            specifications: specifications([song]), database: try .makeInMemory(), progressInterval: .milliseconds(20)
        )
        defer { harness.audio.stop() }
        harness.controller.play([song])
        try await harness.audio.prepareForRendering()
        try await playerEventually { await harness.reporter.events.contains { $0.kind == .progress } }
        harness.controller.savesPower = { true }
        harness.controller.setInBackground(true)
        await harness.controller.flushReporting()
        let clock = ContinuousClock()
        let began = clock.now
        let before = await harness.reporter.events.count
        try await playerEventually { await harness.reporter.events.count >= before + 3 }
        // The first may have been due already; between it and the third lie twelve turns.
        #expect(began.duration(to: clock.now) >= .milliseconds(200))
    }

    @Test func playbackAndQualitySettingsRoundTripAndApplyImmediately() async throws {
        let database = try AppDatabase.makeInMemory()
        let accountId = UUID()
        let first = PlayerTestHarness(specifications: [:], database: database, accountId: accountId)
        var playback = PlaybackSettings()
        playback.crossfadeSeconds = 4
        playback.normalization = .album
        playback.equalizer = .init(preset: .custom, bands: [3, 2, 1, 0, -1, -2, 0, 1, 2, 3], preamp: -2)
        let quality = StreamingQualitySettings(onWiFi: .normal, onCellular: .low)
        first.controller.update(playback: playback)
        first.controller.update(quality: quality)
        #expect(first.audio.settings == playback)
        await first.controller.flushPersistence()
        #expect(try database.setting(PlaybackSettings.self, forKey: "playback.\(accountId.uuidString)") == playback)
        #expect(
            try database.setting(StreamingQualitySettings.self, forKey: "streamingQuality.\(accountId.uuidString)")
                == quality)
        let second = PlayerTestHarness(specifications: [:], database: database, accountId: accountId)
        #expect(second.controller.playbackSettings == playback)
        #expect(second.audio.settings == playback)
        #expect(second.controller.qualitySettings == quality)
        try database.setSetting(nil as StreamingQualitySettings?, forKey: "streamingQuality.\(accountId.uuidString)")
        #expect(
            try database.setting(StreamingQualitySettings.self, forKey: "streamingQuality.\(accountId.uuidString)")
                == nil)
    }

    @Test func restoresTheSameQueueAndPositionPausedWithoutOpeningAudio() async throws {
        let database = try AppDatabase.makeInMemory()
        let accountId = UUID()
        let tracks = [track("first"), track("second"), track("third")]
        var savedEntryId: UUID?
        weak var original: PlayerController?
        do {
            let first = PlayerTestHarness(
                specifications: specifications(tracks), database: database, accountId: accountId)
            original = first.controller
            first.controller.play(tracks, startingAt: 1)
            try await first.audio.prepareForRendering()
            first.controller.playNext([tracks[0]])
            first.controller.seek(to: 7.25)
            first.controller.pause()
            savedEntryId = first.controller.queue.current?.id
            await first.controller.flushPersistence()
        }
        try await playerEventually { original == nil }
        let second = PlayerTestHarness(specifications: specifications(tracks), database: database, accountId: accountId)
        defer { second.audio.stop() }
        await second.controller.waitForQueueRestoration()
        #expect(second.controller.queue.current?.id == savedEntryId)
        #expect(second.controller.currentTrack?.id == "second")
        #expect(second.controller.position == 7.25)
        #expect(second.controller.queue.peekNext()?.id == "first")
        #expect(second.controller.status == .paused)
        #expect(!second.controller.isPlaying)
        #expect(second.audio.currentTrack == nil)
        #expect(await second.resolver.requests.isEmpty)
        second.controller.resume()
        try await second.audio.prepareForRendering()
        #expect(second.audio.position == 7.25)
        #expect(second.controller.isPlaying)
    }

    @Test func autoplayKeepsOneRequestInFlightAndPreloadsItsResults() async throws {
        let song = track("song")
        let recommendations = [track("similar-1"), track("similar-2"), track("similar-3")]
        let similar = PlayerTestSimilarTracks(result: recommendations, suspended: true)
        let harness = PlayerTestHarness(
            specifications: specifications([song] + recommendations), database: try .makeInMemory(),
            similar: similar, autoplay: true
        )
        defer { harness.audio.stop() }
        harness.controller.play([song])
        try await playerEventually { await similar.requests.count == 1 }
        #expect(harness.controller.isLoadingAutoplay)
        harness.controller.setShuffle(true)
        harness.controller.playLast([])
        harness.controller.setRepeat(.off)
        #expect(await similar.requests == [song.id])
        await similar.release()
        try await playerEventually { harness.controller.queue.autoplay.count == 3 }
        #expect(!harness.controller.isLoadingAutoplay)
        #expect(await similar.requests.count == 1)
        #expect(harness.controller.queue.peekNext()?.id == "similar-1")
        try await harness.audio.prepareForRendering()
        #expect(await harness.resolver.requests.last == "similar-1")
        harness.controller.next()
        #expect(harness.audio.currentTrack?.id == "similar-1")
    }

    @Test func skippingPastTheLastSongWaitsForAutoplayInsteadOfEnding() async throws {
        let song = track("song")
        let recommendations = [track("similar-1"), track("similar-2"), track("similar-3")]
        let similar = PlayerTestSimilarTracks(result: recommendations, suspended: true)
        let harness = PlayerTestHarness(
            specifications: specifications([song] + recommendations), database: try .makeInMemory(),
            similar: similar, autoplay: true
        )
        defer { harness.audio.stop() }
        harness.controller.play([song])
        try await playerEventually { await similar.requests.count == 1 }
        harness.controller.next()
        #expect(harness.controller.queue.current?.track.id == "song")
        #expect(harness.controller.status == .buffering)
        #expect(harness.controller.isPlaying)
        // A second skip while waiting changes nothing and asks nothing more.
        harness.controller.next()
        #expect(harness.controller.queue.current?.track.id == "song")
        #expect(await similar.requests.count == 1)
        await similar.release()
        try await playerEventually { harness.controller.queue.current?.track.id == "similar-1" }
        #expect(harness.controller.isPlaying)
        try await harness.audio.prepareForRendering()
        #expect(harness.audio.currentTrack?.id == "similar-1")
    }

    @Test func skippingPastTheLastSongAsksAgainWhenNoRequestIsOut() async throws {
        let song = track("song")
        let recommendations = [track("similar-1"), track("similar-2"), track("similar-3")]
        let similar = PlayerTestSimilarTracks(result: recommendations, suspended: true, fails: true)
        let harness = PlayerTestHarness(
            specifications: specifications([song] + recommendations), database: try .makeInMemory(),
            similar: similar, autoplay: true
        )
        defer { harness.audio.stop() }
        harness.controller.play([song])
        try await playerEventually { await similar.requests.count == 1 }
        await similar.release()
        try await playerEventually { !harness.controller.isLoadingAutoplay }
        // The failed request waits 15 s to try again; a skip at the end asks at once.
        await similar.hold()
        harness.controller.next()
        try await playerEventually { await similar.requests.count == 2 }
        #expect(harness.controller.status == .buffering)
        await similar.release()
        try await playerEventually { harness.controller.queue.current?.track.id == "similar-1" }
    }

    @Test(arguments: [PlayQueue.Section.playingNext, .continuePlaying, .autoplay])
    func movingAnUnderfilledAutoplayRetriesWithoutDuplicatingTheMovedSong(_ destination: PlayQueue.Section) async throws
    {
        let song = track("current")
        let recommendations = [track("similar-1"), track("similar-2")]
        let similar = PlayerTestSimilarTracks(result: recommendations)
        let harness = PlayerTestHarness(
            specifications: specifications([song] + recommendations), database: try .makeInMemory(),
            similar: similar, autoplay: true
        )
        defer { harness.audio.stop() }
        harness.controller.play([song])
        try await playerEventually { await similar.requests.count == 2 }
        let moved = try #require(harness.controller.queue.autoplay.first)

        harness.controller.move(entryID: moved.id, to: destination, at: 1)

        try await playerEventually { await similar.requests.count >= 3 }
        let queue = harness.controller.queue
        let upcoming = queue.playingNext + queue.continuePlaying + queue.autoplay
        #expect(upcoming.count == 2)
        #expect(upcoming.filter { $0.track.id == moved.track.id } == [moved])
        #expect(queue.needsAutoplay)
        #expect(queue.playingNext.contains(moved) == (destination == .playingNext))
        #expect(queue.continuePlaying.contains(moved) == (destination == .continuePlaying))
        #expect(queue.autoplay.contains(moved) == (destination == .autoplay))
    }

    @Test(arguments: [PlayQueue.Section.playingNext, .continuePlaying])
    func removingAutoplayRefillsAroundAMovedSuggestion(_ destination: PlayQueue.Section) async throws {
        let song = track("current")
        let recommendations = [track("similar-1"), track("similar-2"), track("similar-3")]
        let similar = PlayerTestSimilarTracks(result: recommendations)
        let harness = PlayerTestHarness(
            specifications: specifications([song] + recommendations), database: try .makeInMemory(),
            similar: similar, autoplay: true
        )
        defer { harness.audio.stop() }
        harness.controller.play([song])
        try await playerEventually { harness.controller.queue.autoplay.count == 3 }
        let moved = try #require(harness.controller.queue.autoplay.first)
        harness.controller.move(entryID: moved.id, to: destination, at: 0)
        let removed = try #require(harness.controller.queue.autoplay.first)

        harness.controller.remove(removed.id)

        try await playerEventually { harness.controller.queue.upcomingCount == 3 }
        let queue = harness.controller.queue
        let upcoming = queue.playingNext + queue.continuePlaying + queue.autoplay
        #expect(await similar.requests.count == 2)
        #expect(upcoming.filter { $0.track.id == moved.track.id } == [moved])
        #expect(!upcoming.contains(where: { $0.id == removed.id }))
        #expect(queue.autoplay.count == 2)
        #expect(Set(upcoming.map(\.track.id)).count == upcoming.count)
    }

    @Test(arguments: [PlayQueue.Section.playingNext, .continuePlaying])
    func refillDoesNotDuplicateAMovedSongAfterItGetsALibraryID(_ destination: PlayQueue.Section) async throws {
        let song = track("current")
        let recommendations = [track("external-a"), track("external-b")]
        let similar = PlayerTestSimilarTracks(result: recommendations)
        let harness = PlayerTestHarness(
            specifications: specifications([song, track("library-a")] + recommendations), database: try .makeInMemory(),
            similar: similar, autoplay: true
        )
        defer { harness.audio.stop() }
        harness.controller.play([song])
        try await playerEventually { await similar.requests.count == 2 }
        let movedID = try #require(harness.controller.queue.autoplay.first?.id)
        harness.controller.move(entryID: movedID, to: destination, at: 0)
        harness.controller.replaceTrackIDs(["external-a": "library-a"])
        let removedID = try #require(harness.controller.queue.autoplay.first?.id)

        harness.controller.remove(removedID)

        try await playerEventually {
            harness.controller.queue.autoplay.count == 1 && harness.controller.queue.upcomingCount == 2
        }
        let queue = harness.controller.queue
        let upcoming = queue.playingNext + queue.continuePlaying + queue.autoplay
        #expect(upcoming.count == 2)
        #expect(upcoming.first(where: { $0.id == movedID })?.track.id == "library-a")
        #expect(!upcoming.contains(where: { $0.track.id == "external-a" }))
        #expect(queue.autoplay.map(\.track.id) == ["external-b"])
        #expect(Set(upcoming.map(\.track.id)).count == upcoming.count)
    }

    /// The server turned the account down: playback stops on the first song with a sign-in message, instead of
    /// skipping songs that would all fail alike and blaming the connection.
    @Test func aRefusedSignInStopsAtOnceAndSaysSo() async throws {
        let tracks = [track("first"), track("second"), track("third")]
        var sources = specifications(tracks)
        for song in tracks { sources[song.id]?.openStatus = 401 }
        let harness = PlayerTestHarness(specifications: sources, database: try .makeInMemory())
        defer { harness.audio.stop() }
        harness.controller.play(tracks)
        try await harness.audio.prepareForRendering()
        try await playerEventually { harness.controller.playbackFailure != nil }
        #expect(
            harness.controller.playbackFailure?.message
                == "Your server didn't accept your sign-in. Sign in again in Settings.")
        #expect(harness.controller.queue.current?.track.id == "first")
        #expect(!harness.controller.isPlaying)
    }

    /// Three songs the server answered with an error stop playback, and the message puts it on the server, not the
    /// listener's connection.
    @Test func threeServerFailuresSayTheServerCouldNotOpenThem() async throws {
        let tracks = [track("first"), track("second"), track("third"), track("fourth")]
        var sources = specifications(tracks)
        for song in tracks { sources[song.id]?.openStatus = 404 }
        let harness = PlayerTestHarness(specifications: sources, database: try .makeInMemory())
        defer { harness.audio.stop() }
        harness.controller.play(tracks)
        try await harness.audio.prepareForRendering()
        try await playerEventually { harness.controller.playbackFailure?.message.contains("next 2 songs") == true }
        #expect(
            harness.controller.playbackFailure?.message
                == "Couldn't play first and the next 2 songs. Your server couldn't open them. Try again later.")
    }

    @Test func failedSongShowsAnErrorUntilTheNextSongStarts() async throws {
        let tracks = [track("broken"), track("healthy")]
        var sources = specifications(tracks)
        sources["broken"]?.failsToOpen = true
        let harness = PlayerTestHarness(specifications: sources, database: try .makeInMemory())
        defer { harness.audio.stop() }
        harness.controller.play([tracks[0]])
        try await harness.audio.prepareForRendering()
        #expect(harness.controller.lastError == "Couldn't play broken.")
        #expect(harness.controller.status == .idle)
        #expect(!harness.controller.isPlaying)
        harness.controller.play([tracks[1]])
        #expect(harness.controller.lastError == nil)
        try await harness.audio.prepareForRendering()
        #expect(harness.audio.currentTrack?.id == "healthy")
        #expect(harness.controller.isPlaying)
    }

    @Test func aLostConnectionHoldsTheSongAndCarriesOnWhereItStopped() async throws {
        let tracks = [track("first"), track("second")]
        let connection = PlayerTestConnection(isConnected: false)
        let harness = PlayerTestHarness(
            specifications: specifications(tracks), database: try .makeInMemory(), connection: connection
        )
        defer { harness.audio.stop() }
        harness.controller.play(tracks)
        try await harness.audio.prepareForRendering()
        try await playerEventually { harness.controller.isWaitingForConnection }
        #expect(harness.controller.queue.current?.track.id == "first")
        #expect(harness.controller.isPlaying)
        #expect(harness.controller.status == .buffering)
        #expect(harness.controller.lastError == nil)
        #expect(harness.controller.playbackFailure == nil)

        harness.controller.seek(to: 5)
        connection.isConnected = true
        harness.controller.connectionDidChange(isConnected: true)
        try await harness.audio.prepareForRendering()
        _ = try harness.audio.render(frames: 4_410)
        #expect(harness.audio.currentTrack?.id == "first")
        #expect(harness.audio.position >= 5)
        try await playerEventually { !harness.controller.isWaitingForConnection }
        #expect(harness.controller.isPlaying)
    }

    /// A call while the song was held for the connection: when it ends, the song loads again and plays. Nothing
    /// was loaded to resume, so the music stayed off after the call.
    @Test func aCallDuringAConnectionHoldResumesWhenItEnds() async throws {
        let song = track("first")
        let connection = PlayerTestConnection(isConnected: false)
        let harness = PlayerTestHarness(
            specifications: specifications([song]), database: try .makeInMemory(), connection: connection,
            connectionRetryDelays: [.seconds(600)]
        )
        defer { harness.audio.stop() }
        harness.controller.play([song])
        try await harness.audio.prepareForRendering()
        try await playerEventually { harness.controller.isWaitingForConnection }

        harness.controller.handleAudioSession(.interruptionBegan)
        #expect(!harness.controller.isPlaying)
        connection.isConnected = true
        harness.controller.handleAudioSession(.interruptionEnded(shouldResume: true))
        #expect(harness.controller.isPlaying)
        try await harness.audio.prepareForRendering()
        _ = try harness.audio.render(frames: 4_410)
        #expect(harness.audio.currentTrack?.id == "first")
        try await playerEventually { harness.controller.status == .playing }
    }

    @Test func theServerAnsweringAgainRetriesTheHeldSongAtOnce() async throws {
        let song = track("first")
        let connection = PlayerTestConnection(isConnected: false)
        let harness = PlayerTestHarness(
            specifications: specifications([song]), database: try .makeInMemory(), connection: connection,
            // Long enough that only the server's return can have retried it.
            connectionRetryDelays: [.seconds(600)]
        )
        defer { harness.audio.stop() }
        harness.controller.play([song])
        try await harness.audio.prepareForRendering()
        try await playerEventually { harness.controller.isWaitingForConnection }

        connection.isConnected = true
        harness.controller.serverIsReachableAgain()
        try await harness.audio.prepareForRendering()
        _ = try harness.audio.render(frames: 4_410)
        #expect(harness.audio.currentTrack?.id == "first")
        try await playerEventually { !harness.controller.isWaitingForConnection }
        #expect(harness.controller.isPlaying)
    }

    @Test func pausingWhileWaitingForAConnectionStopsRetryingUntilPlay() async throws {
        let song = track("first")
        let connection = PlayerTestConnection(isConnected: false)
        let harness = PlayerTestHarness(
            specifications: specifications([song]), database: try .makeInMemory(), connection: connection,
            connectionRetryDelays: [.milliseconds(5)]
        )
        defer { harness.audio.stop() }
        harness.controller.play([song])
        try await harness.audio.prepareForRendering()
        try await playerEventually { harness.controller.isWaitingForConnection }
        harness.controller.pause()
        #expect(!harness.controller.isWaitingForConnection)
        #expect(harness.controller.status == .paused)

        connection.isConnected = true
        harness.controller.connectionDidChange(isConnected: true)
        #expect(harness.audio.currentTrack == nil)
        harness.controller.resume()
        try await harness.audio.prepareForRendering()
        #expect(harness.audio.currentTrack?.id == "first")
        #expect(harness.controller.isPlaying)
    }

    @Test func aSongThatKeepsTimingOutWhileConnectedIsSkipped() async throws {
        let tracks = [track("slow"), track("healthy")]
        var sources = specifications(tracks)
        sources["slow"]?.timesOut = true
        let clock = PlayerTestRetryClock()
        let harness = PlayerTestHarness(
            specifications: sources, database: try .makeInMemory(),
            connection: PlayerTestConnection(isConnected: true),
            connectionRetryNow: { clock.now }, connectionRetrySleep: { try await clock.sleep(for: $0) }
        )
        defer { harness.audio.stop() }
        harness.controller.play(tracks)
        try await harness.audio.prepareForRendering()
        try await playerEventually { clock.pendingDelays == [.seconds(1)] }
        clock.advance(by: .seconds(120))
        try await playerEventually {
            try? await harness.audio.prepareForRendering()
            return harness.controller.queue.current?.track.id == "healthy"
        }
        #expect(harness.controller.playbackFailure?.message == "Couldn't play slow. Skipped to the next song.")
        #expect(!harness.controller.isWaitingForConnection)
    }

    @Test func replacingTheContextWaitsForACancelledAutoplayRequestToFinish() async throws {
        let tracks = [track("old"), track("new")]
        let recommendations = [track("similar-1"), track("similar-2"), track("similar-3")]
        let similar = PlayerTestSimilarTracks(result: recommendations, suspended: true)
        let harness = PlayerTestHarness(
            specifications: specifications(tracks + recommendations), database: try .makeInMemory(),
            similar: similar, autoplay: true
        )
        defer { harness.audio.stop() }
        harness.controller.play([tracks[0]])
        try await playerEventually { await similar.requests.count == 1 }
        harness.controller.play([tracks[1]])
        #expect(await similar.requests == ["old"])
        await similar.release()
        try await playerEventually { harness.controller.queue.autoplay.count == 3 }
        #expect(await similar.requests == ["old", "new"])
        #expect(harness.controller.currentTrack?.id == "new")
    }

    @Test func failedPreloadsKeepTheQueueAlignedWhenTheEngineSkipsThem() async throws {
        let tracks = [track("first", seconds: 1), track("broken", seconds: 1), track("third", seconds: 1)]
        var sources = specifications(tracks)
        sources["broken"]?.failsToOpen = true
        let harness = PlayerTestHarness(specifications: sources, database: try .makeInMemory())
        defer { harness.audio.stop() }
        harness.controller.play(tracks)
        try await harness.audio.prepareForRendering()
        _ = try harness.audio.render(frames: 44_100)
        try await harness.audio.prepareForRendering()
        #expect(harness.controller.queue.current?.track.id == "third")
        #expect(harness.audio.currentTrack?.id == "third")
        #expect(harness.controller.queue.history.map(\.track.id) == ["first", "broken"])
        #expect(harness.controller.lastError == nil)
    }

    @Test func repeatOneCreatesANewReportingSessionForEachPlayAndAllowsSkipping() async throws {
        let tracks = [track("first", seconds: 1), track("second", seconds: 1)]
        let harness = PlayerTestHarness(specifications: specifications(tracks), database: try .makeInMemory())
        defer { harness.audio.stop() }
        harness.controller.setRepeat(.one)
        harness.controller.play(tracks)
        try await harness.audio.prepareForRendering()
        _ = try harness.audio.render(frames: 44_100)
        try await harness.audio.prepareForRendering()
        await harness.controller.flushReporting()
        let starts = await harness.reporter.events.filter { $0.kind == .started }
        #expect(starts.count == 2)
        #expect(Set(starts.map(\.sessionId)).count == 2)
        #expect(harness.controller.queue.current?.track.id == "first")
        harness.controller.next()
        #expect(harness.audio.currentTrack?.id == "second")
    }

    @Test func transcodeReportingUsesTheSessionInTheResolvedURLAndQualityRefreshesTheNextSong() async throws {
        let tracks = [track("first"), track("second")]
        let connection = JellyfinConnection(
            baseURL: try #require(URL(string: "https://music.example")), authorization: "test-authorization",
            deviceId: "test-device", userId: "test-user", isAllstarr: false
        )
        let resolver = PlayerStreamResolver(networkKind: { .cellular })
        resolver.configure(connection: connection, settings: .init(onCellular: .low))
        let log = PlayerTestStreamLog()
        let audio = AudioPlayer(
            resolver: resolver, sources: playerTestSources(specifications(tracks), log: log),
            rendering: .offline(sampleRate: 44_100)
        )
        defer { audio.stop() }
        let reporter = PlayerTestReporter()
        let controller = PlayerController(
            audio: audio, resolver: resolver, reporter: reporter, similarTracks: { _, _ in [] },
            database: try .makeInMemory(), accountId: UUID()
        )
        controller.setAutoplay(false)
        // The cellular default is the original file; this test is about transcodes.
        controller.update(quality: .init(onCellular: .low))
        controller.play(tracks)
        try await audio.prepareForRendering()
        await controller.flushReporting()
        guard case .transcode(let firstURL, _, _) = try #require(log.sources.first) else {
            Issue.record("Expected a transcode")
            return
        }
        let firstQuery = URLComponents(url: firstURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let firstStart = try #require(await reporter.events.first)
        #expect(firstQuery.first { $0.name == "playSessionId" }?.value == firstStart.sessionId)
        #expect(firstStart.method == "transcode")
        controller.update(quality: .init(onCellular: .normal))
        try await audio.prepareForRendering()
        guard case .transcode(let nextURL, _, _) = try #require(log.sources.last) else {
            Issue.record("Expected a transcode")
            return
        }
        let nextQuery = URLComponents(url: nextURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(nextQuery.first { $0.name == "audioBitRate" }?.value == "192000")
        controller.next()
        try await audio.prepareForRendering()
        await controller.flushReporting()
        let nextStart = try #require(await reporter.events.last { $0.kind == .started })
        #expect(nextQuery.first { $0.name == "playSessionId" }?.value == nextStart.sessionId)
        #expect(firstStart.sessionId != nextStart.sessionId)
    }

    @Test func anAccountWrittenAgainUnchangedKeepsThePreparedNextSong() throws {
        let id = UUID()
        let address = try #require(URL(string: "https://music.example"))
        func connection(
            at address: URL = address, authorization: String = "test-authorization", generation: UUID? = nil,
            libraries: [String] = [], hidden: Set<String> = [], lyrics: Bool = false
        ) -> MusicAccountConnection {
            MusicAccountConnection(
                JellyfinConnection(
                    baseURL: address, authorization: authorization, deviceId: "test-device", userId: "test-user",
                    isAllstarr: true, credentialGeneration: generation, musicLibraryIds: libraries,
                    hiddenPlaylistIds: hidden, allstarrTrackLyrics: lyrics
                ))
        }
        let streams = PlayerController.StreamAccount(id: id, connection: connection())
        // What every check of the server writes again, and what changes no stream.
        #expect(streams == .init(id: id, connection: connection()))
        #expect(
            streams == .init(id: id, connection: connection(libraries: ["music"], hidden: ["playlist"], lyrics: true)))
        // What makes a prepared stream the wrong one.
        #expect(streams != .init(id: UUID(), connection: connection()))
        #expect(streams != .init(id: id, connection: nil))
        #expect(
            streams != .init(id: id, connection: connection(at: try #require(URL(string: "http://192.168.1.2:8096")))))
        #expect(streams != .init(id: id, connection: connection(authorization: "another-sign-in")))
        #expect(streams != .init(id: id, connection: connection(generation: UUID())))
    }
}
