import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

/// Once allstarr adds a streaming song to the library, queued copies point at the library item.
struct QueueLibraryIDTests {
    private func tracks(_ ids: [String]) -> [PlayableTrack] {
        ids.map { PlayableTrack(id: $0, title: "Song \($0)", artist: "Juno Reyes") }
    }

    @Test func upcomingSongsMoveToTheirLibraryCopies() {
        var queue = PlayQueue()
        queue.start(tracks(["ext-a", "ext-b", "c"]), at: 0)
        queue.playNext(tracks(["ext-b"]))
        let entries = (queue.playingNext + queue.continuePlaying).map(\.id)

        queue.replaceTrackIDs(["ext-b": "lib-b"])

        #expect(queue.playingNext.map(\.track.id) == ["lib-b"])
        #expect(queue.continuePlaying.map(\.track.id) == ["lib-b", "c"])
        // Every entry keeps its place and identity.
        #expect((queue.playingNext + queue.continuePlaying).map(\.id) == entries)
    }

    @Test func theSongPlayingNowKeepsWhatItStartedWith() {
        var queue = PlayQueue()
        queue.start(tracks(["ext-a", "ext-b"]), at: 0)

        queue.replaceTrackIDs(["ext-a": "lib-a"])

        #expect(queue.current?.track.id == "ext-a")
    }

    @Test func historyKeepsTheIDsThatPlayed() {
        var queue = PlayQueue()
        queue.start(tracks(["ext-a", "ext-b", "ext-c"]), at: 0)
        queue.advance()
        let history = queue.history
        let current = queue.current

        queue.replaceTrackIDs(["ext-a": "lib-a", "ext-b": "lib-b", "ext-c": "lib-c"])

        #expect(queue.history == history)
        #expect(queue.current == current)
        #expect(queue.continuePlaying.map(\.track.id) == ["lib-c"])
    }
}

@Suite(.patientLimit)
@MainActor
struct PlayerQueueLibraryIDTests {
    private func track(_ id: String, seconds: TimeInterval = 2) -> PlayableTrack {
        PlayableTrack(id: id, title: id, artist: "Test artist", duration: seconds, container: "flac")
    }

    @Test(arguments: [false, true])
    func renamedPreloadKeepsItsPreparedTransition(crossfades: Bool) async throws {
        let tracks = [track("ext-a"), track("ext-b", seconds: 20), track("tail", seconds: 20)]
        let resolver = PlayerTestResolver()
        var settings = PlaybackSettings()
        settings.crossfadeSeconds = crossfades ? 1 : 0
        settings.normalization = .off
        let fixture = try PlayerRegressionFixture(tracks: tracks, settings: settings, sourceResolver: resolver)
        defer { fixture.cleanUp() }
        fixture.controller.play(tracks)
        try await fixture.audio.prepareForRendering()
        #expect(await resolver.requests == ["ext-a", "ext-b"])

        fixture.controller.replaceTrackIDs(["ext-a": "lib-a", "ext-b": "lib-b"])
        #expect(fixture.controller.queue.current?.track.id == "ext-a")
        #expect(fixture.controller.currentTrack?.id == "ext-a")
        // A later queue refresh must keep the audio already prepared under the streaming ID.
        fixture.controller.setShuffle(false)
        try await fixture.audio.prepareForRendering()
        #expect(await resolver.requests == ["ext-a", "ext-b"])
        fixture.controller.replaceTrackIDs([:])

        let frames = crossfades ? 55_125 : 99_225
        _ = try fixture.audio.render(frames: UInt32(frames))
        try await fixture.audio.prepareForRendering()

        #expect(fixture.controller.queue.current?.track.id == "lib-b")
        #expect(fixture.controller.queue.history.map(\.track.id) == ["ext-a"])
        #expect(fixture.audio.currentTrack?.id == "ext-b")
        #expect(abs(fixture.audio.position - 0.25) < 0.001)
        #expect((fixture.audio.crossfade != nil) == crossfades)
        #expect(await resolver.requests == ["ext-a", "ext-b", "tail"])
    }

    @Test func resumeRebuildsTheEndedContextWithLibraryIDs() async throws {
        let tracks = [track("ext-a", seconds: 1), track("ext-b", seconds: 1)]
        let specifications = Dictionary(
            uniqueKeysWithValues: ["ext-a", "ext-b", "lib-a", "lib-b"].map { ($0, PlayerTestSourceSpec(seconds: 1)) }
        )
        let fixture = try PlayerRegressionFixture(tracks: tracks, sources: playerTestSources(specifications))
        defer { fixture.cleanUp() }
        fixture.controller.play(tracks, context: .init(kind: .album, title: "Album"))
        try await fixture.audio.prepareForRendering()
        fixture.controller.replaceTrackIDs(["ext-a": "lib-a", "ext-b": "lib-b"])

        _ = try fixture.audio.render(frames: 44_100)
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100)
        #expect(!fixture.controller.isPlaying)
        #expect(fixture.controller.status == .idle)
        #expect(fixture.controller.queue.history.map(\.track.id) == ["ext-a"])

        fixture.controller.resume()
        try await fixture.audio.prepareForRendering()

        #expect(fixture.controller.queue.current?.track.id == "lib-a")
        #expect(fixture.controller.queue.continuePlaying.map(\.track.id) == ["lib-b"])
        #expect(fixture.audio.currentTrack?.id == "lib-a")
        #expect(fixture.audio.position == 0)
    }
}
