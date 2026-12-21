import AVFAudio
import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.patientLimit)
@MainActor
struct PlayerSleepTimerTests {
    private func track(seconds: TimeInterval) -> PlayableTrack {
        PlayableTrack(id: "song", title: "Song", artist: "Artist", duration: seconds, container: "flac")
    }

    private func tailLevel(_ buffer: AVAudioPCMBuffer) throws -> Float {
        let samples = try #require(buffer.floatChannelData?[0])
        let count = Int(buffer.frameLength)
        let start = max(0, count - 1_024)
        return (start..<count).reduce(Float(0)) { $0 + abs(samples[$1]) } / Float(count - start)
    }

    @Test func cancellingAMidFadeDeadlineRestoresVolumeImmediately() async throws {
        let song = track(seconds: 120)
        let fixture = try PlayerRegressionFixture(tracks: [song])
        defer { fixture.cleanUp() }
        fixture.controller.play([song])
        try await fixture.audio.prepareForRendering()
        fixture.controller.startSleepTimer(minutes: 1)
        try await Task.sleep(for: .milliseconds(10))
        let faded = try fixture.audio.render(frames: 30 * 44_100)
        #expect(try tailLevel(faded) < 0.06)
        fixture.controller.cancelSleepTimer()
        let restored = try fixture.audio.render(frames: 4_410)
        #expect(abs(try tailLevel(restored) - 0.1) < 0.002)
        #expect(fixture.controller.sleepTimer == nil)
        #expect(fixture.controller.isPlaying)
    }

    @Test(arguments: [false, true])
    func deadlineTimersRespectTheFadeSwitchAndPauseAtTheirDeadline(fadeEnabled: Bool) async throws {
        let song = track(seconds: 120)
        let fixture = try PlayerRegressionFixture(tracks: [song])
        defer { fixture.cleanUp() }
        fixture.controller.update(sleepTimerFadeEnabled: fadeEnabled)
        fixture.controller.play([song])
        try await fixture.audio.prepareForRendering()
        fixture.controller.startSleepTimer(until: .now.addingTimeInterval(60))
        if fadeEnabled {
            try await playerEventually {
                guard let output = try? fixture.audio.render(frames: 44_100),
                    let level = try? tailLevel(output)
                else { return false }
                return level < 0.08
            }
        }
        let output = try fixture.audio.render(frames: 4_410)
        let level = try tailLevel(output)
        #expect(fadeEnabled ? level < 0.08 : abs(level - 0.1) < 0.002)
        fixture.controller.startSleepTimer(until: .distantPast)
        try await playerEventually { fixture.controller.sleepTimer == nil }
        #expect(!fixture.controller.isPlaying)
        fixture.controller.resume()
        let resumed = try fixture.audio.render(frames: 4_410)
        #expect(abs(try tailLevel(resumed) - 0.1) < 0.002)
    }

    @Test(arguments: [false, true])
    func endOfTrackFadesAcrossTheLastMinuteWhenEnabled(fadeEnabled: Bool) async throws {
        let song = track(seconds: 120)
        let fixture = try PlayerRegressionFixture(tracks: [song])
        defer { fixture.cleanUp() }
        fixture.controller.update(sleepTimerFadeEnabled: fadeEnabled)
        fixture.controller.play([song])
        try await fixture.audio.prepareForRendering()
        fixture.controller.seek(to: 90)
        try await fixture.audio.prepareForRendering()
        try await playerEventually { fixture.controller.status == .playing }
        fixture.controller.startSleepTimerAtEndOfTrack()
        let output = try fixture.audio.render(frames: 4_410)
        let level = try tailLevel(output)
        #expect(fadeEnabled ? abs(level - 0.05) < 0.003 : abs(level - 0.1) < 0.002)
        fixture.controller.cancelSleepTimer()
        let restored = try fixture.audio.render(frames: 4_410)
        #expect(abs(try tailLevel(restored) - 0.1) < 0.002)
    }

    @Test func aShortSongFadesAcrossItsWholeDurationAndTurningFadeOffRestoresVolume() async throws {
        let song = track(seconds: 20)
        let fixture = try PlayerRegressionFixture(tracks: [song])
        defer { fixture.cleanUp() }
        fixture.controller.play([song])
        try await fixture.audio.prepareForRendering()
        try await playerEventually { fixture.controller.status == .playing }
        fixture.controller.startSleepTimerAtEndOfTrack()
        let output = try fixture.audio.render(frames: 10 * 44_100)
        #expect(abs(try tailLevel(output) - 0.05) < 0.003)
        fixture.controller.update(sleepTimerFadeEnabled: false)
        let restored = try fixture.audio.render(frames: 4_410)
        #expect(abs(try tailLevel(restored) - 0.1) < 0.002)
        #expect(fixture.controller.sleepTimer?.end == .endOfTrack)
        _ = try fixture.audio.render(frames: 10 * 44_100)
        #expect(fixture.controller.sleepTimer == nil)
        #expect(!fixture.controller.isPlaying)
    }

    @Test(arguments: [false, true])
    func endOfTrackPlaysToItsEndUnderRepeatOneWithCrossfadeOn(fadeEnabled: Bool) async throws {
        let song = track(seconds: 60)
        var settings = PlaybackSettings()
        settings.normalization = .off
        // Crossfade is off by default; these handoffs need it on.
        settings.crossfadeSeconds = 6
        let fixture = try PlayerRegressionFixture(tracks: [song], settings: settings)
        defer { fixture.cleanUp() }
        fixture.controller.update(sleepTimerFadeEnabled: fadeEnabled)
        fixture.controller.setRepeat(.one)
        fixture.controller.play([song])
        try await fixture.audio.prepareForRendering()
        try await playerEventually { fixture.controller.status == .playing }
        let entryId = fixture.controller.queue.current?.id
        let playbackId = fixture.controller.playbackID
        fixture.controller.startSleepTimerAtEndOfTrack()
        // The repeat's deck is prepared asynchronously. A crossfade would begin at 54 s; the song plays past it.
        _ = try fixture.audio.render(frames: 50 * 44_100)
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 8 * 44_100)
        #expect(fixture.controller.sleepTimer?.end == .endOfTrack)
        #expect(fixture.audio.crossfade == nil)
        #expect(fixture.controller.playbackID == playbackId)
        #expect(fixture.controller.isPlaying)
        _ = try fixture.audio.render(frames: 2 * 44_100 + 22_050)
        try await playerEventually { fixture.controller.sleepTimer == nil }
        #expect(fixture.controller.queue.current?.id == entryId)
        #expect(!fixture.controller.isPlaying)
        // Paused at the seam: at the song's end, or at the start of its repeat with nothing of it played.
        #expect(fixture.audio.position < 0.5 || fixture.audio.position > 59)
    }

    @Test func endOfAlbumFadesOnlyItsLastQueuedSong() async throws {
        var first = track(seconds: 20)
        first.albumId = "album"
        let last = PlayableTrack(
            id: "last", title: "Last", artist: "Artist", albumId: "album", duration: 20, container: "flac")
        let fixture = try PlayerRegressionFixture(tracks: [first, last])
        defer { fixture.cleanUp() }
        fixture.controller.play([first, last])
        try await fixture.audio.prepareForRendering()
        fixture.controller.startSleepTimerAtEndOfAlbum()
        let firstOutput = try fixture.audio.render(frames: 10 * 44_100)
        #expect(abs(try tailLevel(firstOutput) - 0.1) < 0.002)
        _ = try fixture.audio.render(frames: 10 * 44_100)
        try await fixture.audio.prepareForRendering()
        let lastOutput = try fixture.audio.render(frames: 10 * 44_100)
        #expect(abs(try tailLevel(lastOutput) - 0.05) < 0.003)
        _ = try fixture.audio.render(frames: 10 * 44_100)
        #expect(fixture.controller.sleepTimer == nil)
        #expect(!fixture.controller.isPlaying)
    }
}
