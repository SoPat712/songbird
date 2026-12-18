import AVFAudio
import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.patientLimit)
@MainActor
struct PlayerScrobbleListeningStateTests {
    @Test func shortRepeatOneCrossfadesRetainEachOutgoingListen() async throws {
        let track = song()
        var settings = PlaybackSettings()
        settings.crossfadeSeconds = 10
        settings.normalization = .off
        let fixture = try PlayerRegressionFixture(tracks: [track], settings: settings)
        defer { fixture.cleanUp() }
        fixture.controller.setRepeat(.one)
        fixture.controller.play([track])
        try await fixture.audio.prepareForRendering()
        let entryId = try #require(fixture.controller.queue.current?.id)
        let start = ContinuousClock.now
        var listening = PlayerScrobbleListeningState()
        _ = listening.sample(
            track: track, entryId: entryId, playbackId: fixture.controller.playbackID,
            position: 0, isPlaying: true, instant: start, crossfadeSeconds: 10
        )

        for occurrence in 0..<3 {
            let outgoing = try #require(listening.listen)
            let playbackId = fixture.controller.playbackID
            _ = try fixture.audio.render(frames: 9 * 44_100)
            _ = listening.sample(
                track: track, entryId: entryId, playbackId: playbackId,
                position: fixture.audio.position, isPlaying: true,
                instant: start.advanced(by: .seconds(occurrence * 10 + 9)), crossfadeSeconds: 10
            )
            #expect(listening.pendingListen(duration: 20) == nil)
            try await fixture.audio.prepareForRendering()
            _ = try fixture.audio.render(frames: 44_100)
            try await fixture.audio.prepareForRendering()
            #expect(fixture.controller.queue.current?.id == entryId)
            #expect(fixture.controller.playbackID != playbackId)
            _ = listening.sample(
                track: track, entryId: entryId, playbackId: fixture.controller.playbackID,
                position: fixture.audio.position, isPlaying: true,
                instant: start.advanced(by: .seconds((occurrence + 1) * 10)), crossfadeSeconds: 10
            )
            #expect(listening.retiredListens.map(\.id) == [outgoing.id])
            #expect(listening.listen?.id != outgoing.id)
            listening.didSubmit(outgoing.id)
            #expect(listening.retiredListens.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func theAudibleTailCompletesAListenWithoutCountingStallsOrPauses(paused: Bool) throws {
        let track = song()
        let entryId = UUID()
        let firstPlaybackId = UUID()
        let nextPlaybackId = UUID()
        let start = ContinuousClock.now
        var listening = PlayerScrobbleListeningState()
        _ = listening.sample(
            track: track, entryId: entryId, playbackId: firstPlaybackId,
            position: 5, isPlaying: true, instant: start, crossfadeSeconds: 10
        )
        let outgoing = try #require(listening.listen)
        _ = listening.sample(
            track: track, entryId: entryId, playbackId: firstPlaybackId,
            position: 9, isPlaying: true, instant: start.advanced(by: .seconds(4)), crossfadeSeconds: 10
        )
        _ = listening.sample(
            track: track, entryId: entryId, playbackId: nextPlaybackId,
            position: 0, isPlaying: true, instant: start.advanced(by: .seconds(5)), crossfadeSeconds: 10
        )
        #expect(listening.retiredListens.isEmpty)
        for second in [6, 106] {
            _ = listening.sample(
                track: track, entryId: entryId, playbackId: nextPlaybackId,
                position: 0, isPlaying: !paused,
                instant: start.advanced(by: .seconds(second)), crossfadeSeconds: 10
            )
        }
        #expect(listening.retiredListens.isEmpty)
        _ = listening.sample(
            track: track, entryId: entryId, playbackId: nextPlaybackId,
            position: 0, isPlaying: true, instant: start.advanced(by: .seconds(107)), crossfadeSeconds: 10
        )
        _ = listening.sample(
            track: track, entryId: entryId, playbackId: nextPlaybackId,
            position: 4, isPlaying: true, instant: start.advanced(by: .seconds(111)), crossfadeSeconds: 10
        )
        #expect(listening.retiredListens.isEmpty)
        _ = listening.sample(
            track: track, entryId: entryId, playbackId: nextPlaybackId,
            position: 5, isPlaying: true, instant: start.advanced(by: .seconds(112)), crossfadeSeconds: 10
        )
        #expect(listening.retiredListens.map(\.id) == [outgoing.id])
        #expect(listening.pendingListen(duration: 20) == nil)
        listening.didSubmit(outgoing.id)
        _ = listening.sample(
            track: track, entryId: entryId, playbackId: nextPlaybackId,
            position: 6, isPlaying: true, instant: start.advanced(by: .seconds(113)), crossfadeSeconds: 10
        )
        #expect(listening.retiredListens.isEmpty)
    }

    @Test func seekingDuringTheCrossfadeDoesNotCreditAnInaudibleTail() {
        let track = song()
        let entryId = UUID()
        let firstPlaybackId = UUID()
        let nextPlaybackId = UUID()
        let start = ContinuousClock.now
        var listening = PlayerScrobbleListeningState()
        _ = listening.sample(
            track: track, entryId: entryId, playbackId: firstPlaybackId,
            position: 5, isPlaying: true, instant: start, crossfadeSeconds: 10
        )
        _ = listening.sample(
            track: track, entryId: entryId, playbackId: nextPlaybackId,
            position: 0, isPlaying: true, instant: start.advanced(by: .seconds(5)), crossfadeSeconds: 10
        )
        _ = listening.sample(
            track: track, entryId: entryId, playbackId: nextPlaybackId,
            position: 9, isPlaying: true, instant: start.advanced(by: .seconds(5.1)), crossfadeSeconds: 10
        )
        _ = listening.sample(
            track: track, entryId: entryId, playbackId: nextPlaybackId,
            position: 10, isPlaying: true, instant: start.advanced(by: .seconds(6.1)), crossfadeSeconds: 10
        )
        #expect(listening.retiredListens.isEmpty)
        #expect(listening.pendingListen(duration: 20) == nil)
    }

    private func song() -> PlayableTrack {
        PlayableTrack(id: "song", title: "Song", artist: "Artist", duration: 20, container: "flac")
    }
}
