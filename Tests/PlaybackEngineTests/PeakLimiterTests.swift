import AVFAudio
import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine

@Suite(.serialized, .patientLimit)
@MainActor
struct PeakLimiterTests {
    private static let sampleRate = 44_100.0
    /// The limiter's 5 ms.
    private static let delay = 220

    private func player(
        _ songs: [String: EngineTestSourceSpec], limitsPeaks: Bool,
        _ change: (inout PlaybackSettings) -> Void = { _ in }
    ) -> AudioPlayer {
        var settings = PlaybackSettings()
        settings.normalization = .off
        change(&settings)
        return AudioPlayer(
            resolver: EngineTestResolver(), settings: settings, sources: engineTestSources(songs),
            rendering: .offline(sampleRate: Self.sampleRate, limitsPeaks: limitsPeaks))
    }

    private func track(
        _ id: String, frames: Int, trackGain: Float? = nil, albumGain: Float? = nil, trackPeak: Float? = nil,
        albumPeak: Float? = nil
    ) -> PlayableTrack {
        PlayableTrack(
            id: id, title: id, artist: "Test artist", duration: Double(frames) / Self.sampleRate,
            trackGain: trackGain, albumGain: albumGain, trackPeak: trackPeak, albumPeak: albumPeak)
    }

    private func render(_ player: AudioPlayer, frames: Int) throws -> [Float] {
        var samples: [Float] = []
        while samples.count < frames {
            let buffer = try player.render(frames: AVAudioFrameCount(min(1_024, frames - samples.count)))
            let channels = try #require(buffer.floatChannelData)
            samples += UnsafeBufferPointer(start: channels[0], count: Int(buffer.frameLength))
        }
        return samples
    }

    private func highest(_ samples: [Float]) -> Float { samples.reduce(0) { max($0, abs($1)) } }

    /// Nearly at full scale by itself, then raised by the most a song can be and by the equalizer.
    @Test(arguments: EqualizerSettings.Preset.allCases)
    func aLoudSongStaysWithinFullScaleWithEveryPreset(preset: EqualizerSettings.Preset) async throws {
        let frames = 88_200
        let songs = ["loud": EngineTestSourceSpec(frames: 88_200, signal: .tones([62, 250, 1_000, 8_000], sum: 0.95))]
        var peaks: [Bool: Float] = [:]
        for limitsPeaks in [false, true] {
            let player = player(songs, limitsPeaks: limitsPeaks) {
                $0.normalization = .track
                $0.equalizer = .preset(preset)
            }
            defer { player.stop() }
            player.load(track("loud", frames: frames, trackGain: 6), next: nil)
            try await player.prepareForRendering()
            peaks[limitsPeaks] = highest(try render(player, frames: frames))
        }
        #expect(try #require(peaks[false]) > 1.1)
        #expect(try #require(peaks[true]) <= 1)
        #expect(try #require(peaks[true]) > 0.8)
    }

    /// Nothing but the delay: not a sample changes within a song, at a gapless change or while two songs overlap, and
    /// the last song's last moment is heard before the output stops.
    @Test(arguments: [0.0, 0.5])
    func audioWithinFullScaleIsOnlyDelayed(crossfade: Double) async throws {
        let first = 50_000
        let second = 60_000
        let total = first + second - Int(crossfade * Self.sampleRate)
        let songs = [
            "first": EngineTestSourceSpec(frames: 50_000, signal: .tones([110, 440], sum: 0.7)),
            "second": EngineTestSourceSpec(frames: 60_000, signal: .constant(0.6)),
        ]
        var outputs: [[Float]] = []
        for limitsPeaks in [false, true] {
            let player = player(songs, limitsPeaks: limitsPeaks) { $0.crossfadeSeconds = crossfade }
            defer { player.stop() }
            var finishes = 0
            player.onFinished = { finishes += 1 }
            player.load(track("first", frames: first), next: track("second", frames: second))
            try await player.prepareForRendering()
            outputs.append(try render(player, frames: total + 4_096))
            #expect(finishes == 1)
        }
        let plain = outputs[0]
        let limited = outputs[1]
        #expect(limited[..<Self.delay].allSatisfy { $0 == 0 })
        let difference = (0..<total).reduce(Float(0)) { max($0, abs(plain[$1] - limited[$1 + Self.delay])) }
        #expect(difference < 1e-6)
        #expect(abs(plain[total - 1] - 0.6) < 1e-6)
        #expect(limited[(total + Self.delay)...].allSatisfy { abs($0) < 1e-6 })
    }

    @Test func aJumpLeavesNothingOfTheOldPlace() async throws {
        let frames = 10 * Int(Self.sampleRate)
        let player = player(
            ["song": .init(frames: AVAudioFramePosition(frames), signal: .ramp)], limitsPeaks: true)
        defer { player.stop() }
        player.load(track("song", frames: frames), next: nil)
        try await player.prepareForRendering()
        #expect(try highest(render(player, frames: 44_100)) > 0.04)

        player.seek(to: 5)
        try await player.prepareForRendering()
        let samples = try render(player, frames: 4_096)
        #expect(samples[..<Self.delay].allSatisfy { $0 == 0 })
        #expect(abs(samples[Self.delay] - 0.2205) < 1e-5)
    }

    @Test func whatIsHeardIsBehindByTheLimiterToo() async throws {
        let player = player(["song": .init(frames: 88_200, signal: .ramp)], limitsPeaks: true)
        defer { player.stop() }
        player.load(track("song", frames: 88_200), next: nil)
        try await player.prepareForRendering()
        _ = try render(player, frames: 4_096)
        player.setOutputLatency(0.2)
        #expect(abs(player.timingAnchor.outputLatency - 0.205) < 1e-4)
    }

    @Test func aSongIsNotRaisedAboveItsOwnPeak() async throws {
        func level(
            _ normalization: PlaybackSettings.Normalization, trackGain: Float? = nil, albumGain: Float? = nil,
            trackPeak: Float? = nil, albumPeak: Float? = nil
        ) async throws -> Float {
            let player = player(["song": .init(frames: 44_100, signal: .constant(0.5))], limitsPeaks: false) {
                $0.normalization = normalization
            }
            defer { player.stop() }
            player.load(
                track(
                    "song", frames: 44_100, trackGain: trackGain, albumGain: albumGain, trackPeak: trackPeak,
                    albumPeak: albumPeak), next: nil)
            try await player.prepareForRendering()
            return try render(player, frames: 16_384)[16_383]
        }
        #expect(try await abs(level(.track, trackGain: 6, trackPeak: 0.8) - 0.625) < 1e-3)
        #expect(try await abs(level(.track, trackGain: 6, trackPeak: 0.1) - 0.5 * pow(10, 0.3)) < 1e-3)
        // An MP3 over full scale by itself isn't raised, nor lowered by more than its loudness asks for.
        #expect(try await abs(level(.track, trackGain: 6, trackPeak: 1.1) - 0.5) < 1e-3)
        #expect(try await abs(level(.track, trackGain: -6, trackPeak: 1.1) - 0.5 * pow(10, -0.3)) < 1e-3)
        // An album's songs keep their balance: the loudest of them decides.
        #expect(try await abs(level(.album, albumGain: 6, trackPeak: 0.4, albumPeak: 0.8) - 0.625) < 1e-3)
        #expect(try await abs(level(.album, trackGain: 6, trackPeak: 0.8, albumPeak: 1) - 0.625) < 1e-3)
    }
}
