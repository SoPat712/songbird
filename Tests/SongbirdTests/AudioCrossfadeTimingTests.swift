import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

struct AudioCrossfadeTimingTests {
    @Test func progressUsesTheActualOverlapAndIncomingTimeline() {
        let fade = AudioPlayer.Crossfade(id: UUID(), nextTrackID: "next", startPosition: 4, duration: 6)
        #expect(fade.progress(at: 0) == 0)
        #expect(fade.progress(at: 4) == 0)
        #expect(fade.progress(at: 5.5) == 0.25)
        #expect(fade.progress(at: 7) == 0.5)
        #expect(fade.progress(at: 10) == 1)
        #expect(fade.progress(at: 100) == 1)
        #expect(fade.progress(at: .nan) == 0)
    }

    @Test func bufferingAndPauseFreezeProgressWhileHostTimeAdvances() {
        let fade = AudioPlayer.Crossfade(id: UUID(), nextTrackID: "next", startPosition: 0, duration: 8)
        let running = PlaybackTimingAnchor(position: 2, hostTime: 100, rate: 1)
        let stopped = PlaybackTimingAnchor(position: 4, hostTime: 102, rate: 0)
        let resumed = PlaybackTimingAnchor(position: 4, hostTime: 500, rate: 1)
        #expect(fade.progress(at: running.position(at: 102)) == 0.5)
        #expect(fade.progress(at: stopped.position(at: 500)) == 0.5)
        #expect(fade.progress(at: resumed.position(at: 500)) == 0.5)
        #expect(fade.progress(at: resumed.position(at: 504)) == 1)
    }

    @Test(arguments: [false, true])
    @MainActor
    func enginePublishesTheWindowAtHandoffAndClearsItOnCompletionOrSeek(seekDuringFade: Bool) async throws {
        let tracks = ["first", "second"].map {
            PlayableTrack(id: $0, title: $0, artist: "Artist", duration: 8, container: "flac")
        }
        var settings = PlaybackSettings()
        settings.crossfadeSeconds = 2
        settings.normalization = .off
        let fixture = try PlayerRegressionFixture(tracks: tracks, settings: settings)
        defer { fixture.cleanUp() }
        fixture.controller.play(tracks)
        try await fixture.audio.prepareForRendering()
        #expect(fixture.audio.crossfade == nil)

        _ = try fixture.audio.render(frames: 6 * 44_100)
        let fade = try #require(fixture.audio.crossfade)
        #expect(fade.nextTrackID == tracks[1].id)
        #expect(fade.duration == 2)
        #expect(fade.progress(at: fixture.audio.position) < 1.0 / 44_100)
        #expect(fixture.controller.crossfade == fade)

        _ = try fixture.audio.render(frames: 44_100)
        fixture.controller.pause()
        #expect(abs(fade.progress(at: fixture.audio.position) - 0.5) < 1e-9)
        #expect(fixture.controller.timingAnchor.rate == 0)
        #expect(fixture.controller.crossfade?.id == fade.id)
        _ = try fixture.audio.render(frames: 44_100)
        #expect(abs(fade.progress(at: fixture.audio.position) - 0.5) < 1e-9)

        if seekDuringFade {
            fixture.controller.seek(to: 5)
        } else {
            fixture.controller.resume()
            _ = try fixture.audio.render(frames: 44_100)
        }
        #expect(fixture.audio.crossfade == nil)
        try await playerEventually { fixture.controller.crossfade == nil }
    }

    @Test(arguments: [0.0, 2.0])
    @MainActor
    func gaplessAlbumHandoffsDoNotPublishAnOverlap(crossfadeSeconds: Double) async throws {
        let tracks = ["first", "second"].map {
            PlayableTrack(id: $0, title: $0, artist: "Artist", albumId: "album", duration: 8, container: "flac")
        }
        var settings = PlaybackSettings()
        settings.crossfadeSeconds = crossfadeSeconds
        settings.crossfadeInsideAlbums = false
        settings.normalization = .off
        let fixture = try PlayerRegressionFixture(tracks: tracks, settings: settings)
        defer { fixture.cleanUp() }
        fixture.controller.play(tracks)
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 7 * 44_100)
        #expect(fixture.audio.currentTrack?.id == tracks[0].id)
        #expect(fixture.audio.crossfade == nil)
        _ = try fixture.audio.render(frames: 2 * 44_100)
        #expect(fixture.audio.currentTrack?.id == tracks[1].id)
        #expect(fixture.audio.crossfade == nil)
        #expect(fixture.controller.crossfade == nil)
    }
}
