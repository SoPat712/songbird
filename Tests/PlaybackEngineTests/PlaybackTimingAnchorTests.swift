import AVFAudio
import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine

@Suite(.serialized, .patientLimit)
@MainActor
struct PlaybackTimingAnchorTests {
    private func track(_ id: String, seconds: TimeInterval = 20) -> PlayableTrack {
        PlayableTrack(id: id, title: id, artist: "Test artist", duration: seconds)
    }

    private func player(for tracks: [PlayableTrack]) -> AudioPlayer {
        var settings = PlaybackSettings()
        settings.crossfadeSeconds = 0
        settings.normalization = .off
        let specifications = Dictionary(
            tracks.map {
                (
                    $0.id,
                    EngineTestSourceSpec(
                        frames: AVAudioFramePosition(($0.duration ?? 20) * 44_100), signal: .constant(0.2))
                )
            }, uniquingKeysWith: { first, _ in first })
        return AudioPlayer(
            resolver: EngineTestResolver(), settings: settings, sources: engineTestSources(specifications),
            rendering: .offline(sampleRate: 44_100)
        )
    }

    @Test func manualRenderingPublishesExactFramesWithoutWallTimeExtrapolation() async throws {
        let song = track("song")
        let player = player(for: [song])
        defer { player.stop() }
        player.load(song, next: nil, startAt: 2)
        let timelineID = player.timingAnchor.timelineID
        #expect(player.timingAnchor.position == 2)
        try await player.prepareForRendering()
        _ = try player.render(frames: 11_025)

        let anchor = player.timingAnchor
        #expect(anchor.timelineID == timelineID)
        #expect(anchor.position == 2.25)
        #expect(anchor.hostTime > 0)
        #expect(anchor.rate == 0)
        #expect(anchor.position(at: anchor.hostTime + 10) == 2.25)
    }

    @Test func pauseAndSmallSeekPublishImmediatelyWithRouteLatency() async throws {
        let song = track("song")
        let player = player(for: [song])
        defer { player.stop() }
        player.load(song, next: nil)
        try await player.prepareForRendering()
        _ = try player.render(frames: 22_050)
        player.setOutputLatency(0.22)
        player.pause()
        let paused = player.timingAnchor
        #expect(paused.position == 0.5)
        #expect(paused.rate == 0)
        #expect(paused.outputLatency == 0.22)

        player.seek(to: 0.54)
        let sought = player.timingAnchor
        #expect(sought.timelineID != paused.timelineID)
        #expect(sought.position == 0.54)
        #expect(sought.rate == 0)
        #expect(sought.outputLatency == 0.22)
    }

    @Test func repeatingTheSameSongStartsANewTimeline() async throws {
        let song = track("song", seconds: 1)
        let player = player(for: [song])
        defer { player.stop() }
        player.load(song, next: song)
        try await player.prepareForRendering()
        let firstTimelineID = player.timingAnchor.timelineID
        _ = try player.render(frames: 44_100)

        #expect(player.currentTrack?.id == song.id)
        #expect(player.timingAnchor.timelineID != firstTimelineID)
        #expect(player.timingAnchor.position == 0)
    }

    @Test func completionFreezesTheFinalRenderPositionAndStopResetsIt() async throws {
        let song = track("song", seconds: 1)
        let player = player(for: [song])
        defer { player.stop() }
        player.load(song, next: nil)
        try await player.prepareForRendering()
        _ = try player.render(frames: 44_100)

        let finished = player.timingAnchor
        #expect(player.status == .idle)
        #expect(finished.position == 1)
        #expect(finished.rate == 0)
        #expect(finished.position(at: finished.hostTime + 10) == 1)
        player.stop()
        #expect(player.timingAnchor.position == 0)
        #expect(player.timingAnchor.rate == 0)
        #expect(player.timingAnchor.timelineID != finished.timelineID)
    }
}
