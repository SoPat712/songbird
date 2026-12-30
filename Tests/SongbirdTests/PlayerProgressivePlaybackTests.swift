import Foundation
import Persistence
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.serialized, .patientLimit)
@MainActor
struct PlayerProgressivePlaybackTests {
    private func track(_ id: String) -> PlayableTrack {
        PlayableTrack(id: id, title: id, artist: "Artist", duration: 1, container: "flac")
    }

    private func harness(_ tracks: [PlayableTrack], database: AppDatabase) -> PlayerTestHarness {
        PlayerTestHarness(
            specifications: Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, PlayerTestSourceSpec(seconds: 1)) }),
            database: database
        )
    }

    @Test func restartingTheSameContextChangesTheQueueGeneration() throws {
        let tracks = [track("first"), track("second")]
        let fixture = harness(tracks, database: try .makeInMemory())
        defer { fixture.audio.stop() }
        let context = QueueContext(kind: .playlist, id: "playlist", title: "Playlist")
        fixture.controller.play([tracks[0]], context: context)
        let firstGeneration = fixture.controller.playGeneration
        fixture.controller.appendToContext([tracks[1]])
        fixture.controller.setShuffle(true)
        fixture.controller.playLast([tracks[1]])
        #expect(fixture.controller.playGeneration == firstGeneration)
        fixture.controller.play([tracks[0]], context: context)
        #expect(fixture.controller.queue.context == context)
        #expect(fixture.controller.playGeneration != firstGeneration)
        let secondGeneration = fixture.controller.playGeneration
        fixture.controller.play([], context: context)
        #expect(fixture.controller.playGeneration != secondGeneration)
    }

    @Test func earlierPagesPersistInCanonicalOrderWhenPlaybackStartsInTheMiddle() async throws {
        let tracks = (0..<8).map { track("song-\($0)") }
        let database = try AppDatabase.makeInMemory()
        let fixture = harness(tracks, database: database)
        defer { fixture.audio.stop() }
        let context = QueueContext(kind: .playlist, id: "playlist", title: "Playlist")
        fixture.controller.play(Array(tracks[2..<4]), startingAt: 1, context: context, shuffle: true)
        let entry = fixture.controller.queue.current
        let generation = fixture.controller.playGeneration
        fixture.controller.insertIntoContext(Array(tracks.prefix(2)), atContextIndex: 0)
        fixture.controller.appendToContext(Array(tracks.dropFirst(4)))
        #expect(fixture.controller.queue.upcomingCount == tracks.count - 1)
        fixture.controller.setShuffle(false)
        #expect(fixture.controller.queue.current == entry)
        #expect(fixture.controller.queue.continuePlaying.map(\.track) == Array(tracks.dropFirst(4)))
        #expect(fixture.controller.playGeneration == generation)

        await fixture.controller.flushPersistence()
        let accountId = try #require(fixture.controller.accountId)
        let saved = try #require(PlayerQueueStorage(database: database).restore(accountId: accountId))
        #expect(saved.contextTracks == tracks)
        #expect(saved.queue == fixture.controller.queue)
    }

    @Test func endingTheLoadedSongsBuffersAndAppendingContinuesAtTheNewPage() async throws {
        let tracks = [track("first"), track("second"), track("third")]
        let database = try AppDatabase.makeInMemory()
        let fixture = harness(tracks, database: database)
        defer { fixture.audio.stop() }
        fixture.controller.play([tracks[0]])
        fixture.controller.setContextLoading(true)
        let generation = fixture.controller.playGeneration
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100)
        #expect(fixture.controller.status == .buffering)
        #expect(fixture.controller.isPlaying)
        #expect(fixture.controller.currentTrack == tracks[0])
        await fixture.controller.flushPersistence()
        let accountId = try #require(fixture.controller.accountId)
        #expect(PlayerQueueStorage(database: database).restore(accountId: accountId)?.hasEnded == false)

        fixture.controller.appendToContext(Array(tracks.dropFirst()))
        #expect(fixture.controller.currentTrack == tracks[1])
        #expect(fixture.controller.queue.history.map(\.track) == [tracks[0]])
        #expect(fixture.controller.queue.peekNext() == tracks[2])
        #expect(fixture.controller.playGeneration == generation)
        try await fixture.audio.prepareForRendering()
        #expect(fixture.audio.position == 0)
        #expect(fixture.controller.isPlaying)
        fixture.controller.setContextLoading(false)
        _ = try fixture.audio.render(frames: 44_100)
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100)
        #expect(fixture.controller.status == .idle)
        #expect(!fixture.controller.isPlaying)
        await fixture.controller.flushReporting()
        #expect(await fixture.reporter.events.filter { $0.kind == .started }.map(\.trackId) == tracks.map(\.id))
    }

    /// A long playlist still coming in would otherwise fill the section again a moment after it was cleared.
    @Test func clearingTheRestOfAListStopsItsLaterPages() async throws {
        let tracks = [track("first"), track("second"), track("third")]
        let fixture = harness(tracks, database: try .makeInMemory())
        defer { fixture.audio.stop() }
        let controller = fixture.controller
        controller.setAutoplay(false)
        controller.play(tracks)
        controller.setContextLoading(true)
        controller.playNext([track("queued")])
        let generation = controller.playGeneration
        controller.clear(.continuePlaying)
        #expect(controller.queue.continuePlaying.isEmpty)
        #expect(controller.queue.playingNext.map(\.track.id) == ["queued"])
        #expect(controller.currentTrack == tracks[0])
        #expect(controller.isPlaying)
        #expect(!controller.contextHasMore)
        // What loads the pages stops when this changes.
        #expect(controller.playGeneration != generation)

        controller.clear(.playingNext)
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100)
        #expect(controller.status == .idle)
        controller.resume()
        #expect(controller.currentTrack == tracks[0])
        #expect(controller.queue.upcomingCount == 0)
    }

    @Test func abandoningLoadingEndsNormallyAndPlayRestartsTheContext() async throws {
        let song = track("song")
        let fixture = harness([song], database: try .makeInMemory())
        defer { fixture.audio.stop() }
        fixture.controller.play([song])
        fixture.controller.setContextLoading(true)
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100)
        #expect(fixture.controller.status == .buffering)
        let generation = fixture.controller.playGeneration
        let requestToken = fixture.controller.playbackRequestToken
        fixture.controller.setContextLoading(false)
        #expect(fixture.controller.status == .idle)
        #expect(!fixture.controller.isPlaying)
        #expect(fixture.controller.position == 1)
        fixture.controller.resume()
        #expect(fixture.controller.playGeneration != generation)
        #expect(fixture.controller.playbackRequestToken != requestToken)
        #expect(fixture.controller.currentTrack == song)
        #expect(fixture.controller.position == 0)
        #expect(fixture.controller.isPlaying)
    }

    @Test(arguments: [false, true])
    func nextWhileWaitingRetainsOnePendingAdvanceAndThePlayIntent(_ paused: Bool) async throws {
        let tracks = [track("first"), track("second"), track("third")]
        let fixture = harness(tracks, database: try .makeInMemory())
        defer { fixture.audio.stop() }
        fixture.controller.play([tracks[0]])
        fixture.controller.setContextLoading(true)
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100)
        if paused { fixture.controller.pause() }
        let entry = fixture.controller.queue.current
        let generation = fixture.controller.playGeneration

        fixture.controller.next()
        fixture.controller.next()
        #expect(fixture.controller.queue.current == entry)
        #expect(fixture.controller.currentTrack == tracks[0])
        #expect(fixture.controller.queue.history.isEmpty)
        #expect(fixture.controller.status == (paused ? .paused : .buffering))
        #expect(fixture.controller.isPlaying == !paused)

        fixture.controller.appendToContext(Array(tracks.dropFirst()))
        fixture.controller.setContextLoading(false)
        #expect(fixture.controller.currentTrack == tracks[1])
        #expect(fixture.controller.queue.history.map(\.track) == [tracks[0]])
        #expect(fixture.controller.queue.peekNext() == tracks[2])
        #expect(fixture.controller.playGeneration == generation)
        #expect(fixture.controller.isPlaying == !paused)
        if paused { fixture.controller.resume() }
        try await fixture.audio.prepareForRendering()
        #expect(fixture.audio.currentTrack == tracks[1])
        #expect(fixture.audio.position == 0)
    }

    @Test func nextAtTheLoadedEndWaitsForAPageBeforeTheSongFinishes() async throws {
        let tracks = [track("first"), track("second")]
        let fixture = harness(tracks, database: try .makeInMemory())
        defer { fixture.audio.stop() }
        fixture.controller.play([tracks[0]])
        fixture.controller.setContextLoading(true)
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 22_050)
        fixture.controller.next()
        #expect(fixture.controller.status == .buffering)
        #expect(fixture.controller.isPlaying)
        #expect(fixture.controller.currentTrack == tracks[0])
        #expect(fixture.controller.queue.history.isEmpty)

        fixture.controller.appendToContext([tracks[1]])
        #expect(fixture.controller.queue.history.map(\.track) == [tracks[0]])
        #expect(fixture.controller.currentTrack == tracks[1])
        try await fixture.audio.prepareForRendering()
        #expect(fixture.audio.currentTrack == tracks[1])
        #expect(fixture.audio.position == 0)
    }

    @Test(arguments: [false, true])
    func seekingBackWhileWaitingReopensAudioAndKeepsThePlayIntent(_ paused: Bool) async throws {
        let tracks = [track("first"), track("second")]
        let fixture = harness(tracks, database: try .makeInMemory())
        defer { fixture.audio.stop() }
        fixture.controller.play([tracks[0]])
        fixture.controller.setContextLoading(true)
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100)
        if paused { fixture.controller.pause() }
        let entry = fixture.controller.queue.current
        let revision = fixture.controller.seekRevision

        fixture.controller.seek(to: 0.25)
        try await fixture.audio.prepareForRendering()
        #expect(fixture.controller.queue.current == entry)
        #expect(fixture.controller.seekRevision == revision + 1)
        #expect(fixture.audio.currentTrack == tracks[0])
        #expect(abs(fixture.audio.position - 0.25) < 0.001)
        #expect(fixture.controller.isPlaying == !paused)
        #expect(fixture.audio.status == (paused ? .paused : .playing))

        fixture.controller.appendToContext([tracks[1]])
        fixture.controller.setContextLoading(false)
        #expect(fixture.controller.currentTrack == tracks[0])
        #expect(fixture.controller.queue.peekNext() == tracks[1])
        if paused { fixture.controller.resume() }
        _ = try fixture.audio.render(frames: 4_410)
        #expect(abs(fixture.audio.position - 0.35) < 0.001)
        #expect(fixture.controller.currentTrack == tracks[0])
    }

    @Test func previousAfterThreeSecondsReopensTheWaitingSongAtTheBeginning() async throws {
        let song = PlayableTrack(id: "long", title: "Long", artist: "Artist", duration: 4, container: "flac")
        let fixture = try PlayerRegressionFixture(tracks: [song])
        defer { fixture.cleanUp() }
        fixture.controller.play([song])
        fixture.controller.setContextLoading(true)
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 176_400)
        #expect(fixture.controller.status == .buffering)
        #expect(fixture.controller.position > 3)
        let entry = fixture.controller.queue.current

        fixture.controller.previous()
        try await fixture.audio.prepareForRendering()
        #expect(fixture.controller.queue.current == entry)
        #expect(fixture.controller.isPlaying)
        #expect(fixture.audio.position == 0)
        _ = try fixture.audio.render(frames: 4_410)
        #expect(abs(fixture.audio.position - 0.1) < 0.001)
    }

    @Test func pausingWhileWaitingKeepsTheAppendedPagePausedUntilPlay() async throws {
        let tracks = [track("first"), track("second")]
        let fixture = harness(tracks, database: try .makeInMemory())
        defer { fixture.audio.stop() }
        fixture.controller.play([tracks[0]])
        fixture.controller.setContextLoading(true)
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100)
        fixture.controller.pause()
        #expect(fixture.controller.status == .paused)
        fixture.controller.appendToContext([tracks[1]])
        fixture.controller.setContextLoading(false)
        #expect(fixture.controller.currentTrack == tracks[1])
        #expect(fixture.controller.status == .paused)
        #expect(!fixture.controller.isPlaying)
        fixture.controller.resume()
        try await fixture.audio.prepareForRendering()
        #expect(fixture.audio.currentTrack == tracks[1])
        #expect(fixture.controller.isPlaying)
    }

    @Test func aSongPlayingFromAFileOnThisIPhoneIsFullyLoaded() async throws {
        let song = track("on-this-iphone")
        let fixture = harness([song], database: try .makeInMemory())
        defer { fixture.audio.stop() }
        #expect(fixture.controller.loadedRanges.isEmpty)
        fixture.controller.play([song])
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 4_410)
        try await playerEventually { fixture.controller.isFullyLoaded }
        #expect(fixture.controller.loadedRanges == [0...1])
        fixture.audio.stop()
        try await playerEventually { !fixture.controller.isFullyLoaded }
        #expect(fixture.controller.loadedRanges.isEmpty)
    }

    @Test func aReplacementQueueDoesNotInheritContextLoading() async throws {
        let tracks = [track("first"), track("replacement")]
        let fixture = harness(tracks, database: try .makeInMemory())
        defer { fixture.audio.stop() }
        fixture.controller.play([tracks[0]])
        fixture.controller.setContextLoading(true)
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100)
        fixture.controller.play([tracks[1]])
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100)
        #expect(fixture.controller.status == .idle)
        #expect(!fixture.controller.isPlaying)
        #expect(fixture.controller.currentTrack == tracks[1])
    }
}
