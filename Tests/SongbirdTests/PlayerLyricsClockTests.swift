import AVFAudio
import Foundation
import Persistence
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.serialized, .patientLimit)
@MainActor
struct PlayerLyricsClockTests {
    private func track(_ id: String, seconds: TimeInterval = 20) -> PlayableTrack {
        PlayableTrack(id: id, title: id, artist: "Test artist", duration: seconds, container: "flac")
    }

    @Test func pausedClockAndSmallSeeksPublishWithoutWaitingForAnObserver() async throws {
        let song = track("song")
        let harness = PlayerTestHarness(
            specifications: [song.id: PlayerTestSourceSpec(seconds: 20)], database: try .makeInMemory()
        )
        defer { harness.audio.stop() }
        harness.controller.play([song])
        try await harness.audio.prepareForRendering()
        _ = try harness.audio.render(frames: 44_100)
        harness.audio.setOutputLatency(0.2)
        harness.controller.pause()

        let paused = harness.controller.timingAnchor
        #expect(paused == harness.audio.timingAnchor)
        #expect(paused.position == 1)
        #expect(abs(harness.controller.lyricsClock.position(at: paused.hostTime + 10) - 0.8) < 1e-9)

        harness.controller.seek(to: 1.04)
        let sought = harness.controller.timingAnchor
        #expect(sought == harness.audio.timingAnchor)
        #expect(sought.timelineID != paused.timelineID)
        #expect(abs(harness.controller.lyricsClock.position(at: sought.hostTime) - 0.84) < 1e-9)
    }

    @Test func seekingToALyricSearchLineUsesTheSharedClock() async throws {
        let song = track("song")
        let harness = PlayerTestHarness(
            specifications: [song.id: PlayerTestSourceSpec(seconds: 20)], database: try .makeInMemory()
        )
        defer { harness.audio.stop() }
        harness.controller.play([song])
        try await harness.audio.prepareForRendering()
        try await playerEventually { harness.controller.status == .playing }
        harness.controller.seek(to: 7.5)

        let anchor = harness.controller.timingAnchor
        #expect(anchor == harness.audio.timingAnchor)
        #expect(anchor.position == 7.5)
        #expect(abs(harness.controller.lyricsClock.position(at: anchor.hostTime) - 7.5) < 1e-9)
    }

    @Test func naturalSongChangesResetTheClockAndCompletionFreezesIt() async throws {
        let first = track("first", seconds: 1)
        let second = track("second", seconds: 1)
        let harness = PlayerTestHarness(
            specifications: [first.id: PlayerTestSourceSpec(seconds: 1), second.id: PlayerTestSourceSpec(seconds: 1)],
            database: try .makeInMemory()
        )
        defer { harness.audio.stop() }
        harness.controller.play([first, second])
        try await harness.audio.prepareForRendering()
        let firstTimelineID = harness.controller.timingAnchor.timelineID
        _ = try harness.audio.render(frames: 44_100)

        #expect(harness.controller.currentTrack?.id == second.id)
        #expect(harness.controller.timingAnchor.timelineID != firstTimelineID)
        #expect(harness.controller.timingAnchor.position == 0)
        _ = try harness.audio.render(frames: 44_100)
        let finished = harness.controller.timingAnchor
        #expect(finished.position == 1)
        #expect(finished.rate == 0)
        #expect(abs(harness.controller.lyricsClock.position(at: finished.hostTime + 10) - 1) < 1e-9)
    }
}
