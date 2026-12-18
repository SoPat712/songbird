import AVFAudio
import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine

struct AudioLevelMeterTests {
    private static let sampleRate = 48_000.0
    /// iOS delivers taps of about 100 ms.
    private static let tapFrames = 4_800
    private static let start: TimeInterval = 1_000

    private struct Reading {
        /// Seconds since the first fed frame.
        let time: TimeInterval
        let levels: AudioLevels
    }

    /// Feeds `seconds` of a signal in tap-sized buffers, reading the levels every 5 ms of each buffer once it
    /// has arrived, as the renderer would with the route's latency accounted for.
    private func feed(
        _ meter: AudioLevelMeter, seconds: Double, from offset: TimeInterval = 0, signal: (Double) -> Double
    ) throws -> [Reading] {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 2))
        let total = Int((seconds * Self.sampleRate).rounded())
        var readings: [Reading] = []
        var frame = 0
        while frame < total {
            let count = min(Self.tapFrames, total - frame)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
            buffer.frameLength = AVAudioFrameCount(count)
            let channels = try #require(buffer.floatChannelData)
            for index in 0..<count {
                let value = Float(signal(offset + Double(frame + index) / Self.sampleRate))
                channels[0][index] = value
                channels[1][index] = value
            }
            let bufferStart = offset + Double(frame) / Self.sampleRate
            meter.receive(buffer, renderedAt: Self.start + bufferStart)
            for step in stride(from: 0, to: count, by: 240) {
                let time = bufferStart + Double(step) / Self.sampleRate
                readings.append(Reading(time: time, levels: meter.levels(at: Self.start + time)))
            }
            frame += count
        }
        return readings
    }

    /// A decaying 55 Hz thump on each beat over a quiet bass line and a mid tone.
    private func kickPattern(_ kicks: [TimeInterval]) -> (Double) -> Double {
        { time in
            var value = 0.03 * sin(2 * .pi * 82 * time) + 0.03 * sin(2 * .pi * 660 * time)
            if let kick = kicks.last(where: { $0 <= time }), time - kick < 0.25 {
                let age = time - kick
                value += 0.6 * exp(-age / 0.07) * sin(2 * .pi * 55 * age)
            }
            return value
        }
    }

    @Test func steadyToneHoldsSteadyLoudnessWithoutPulses() throws {
        let meter = AudioLevelMeter()
        let readings = try feed(meter, seconds: 4) { time in
            0.1 * sin(2 * .pi * 60 * time) + 0.05 * sin(2 * .pi * 440 * time)
        }
        let settled = readings.filter { $0.time >= 1 }.map(\.levels)
        let loudness = settled.map(\.loudness)
        #expect(try #require(loudness.min()) > 0.5)
        #expect(try #require(loudness.max()) - (loudness.min() ?? 0) < 0.02)
        #expect(settled.allSatisfy { $0.bass > 0.4 })
        #expect(readings.allSatisfy { $0.levels.pulse == 0 })
    }

    @Test func kicksPulseOnEachBeatAndRestBetween() throws {
        let meter = AudioLevelMeter()
        // 120 BPM, off the 10 ms analysis grid.
        let kicks = (0..<8).map { 0.523 + Double($0) * 0.5 }
        let readings = try feed(meter, seconds: 4.5, signal: kickPattern(kicks))
        let pulses = readings.map(\.levels.pulse)
        let peaks = pulses.indices.dropFirst().dropLast().filter { index in
            pulses[index] > 0.2 && pulses[index] >= pulses[index - 1] && pulses[index] > pulses[index + 1]
        }
        try #require(peaks.count == kicks.count)
        for (peak, kick) in zip(peaks, kicks) {
            // A hit peaks as its 40 ms ease-in completes, within one analysis hop of the kick.
            #expect(abs(readings[peak].time - (kick + AudioLevels.pulseRise)) < 0.025)
            #expect(pulses[peak] > 0.6)
        }
        for kick in kicks {
            let rest = readings.filter { $0.time > kick + 0.3 && $0.time < kick + 0.48 }
            #expect(!rest.isEmpty && rest.allSatisfy { $0.levels.pulse == 0 })
        }
        // The pulse eases in and out without a jump between 5 ms readings.
        #expect(zip(pulses, pulses.dropFirst()).allSatisfy { abs($1 - $0) < 0.25 })
    }

    @Test func silenceAndStoppedAudioFadeToZero() throws {
        let meter = AudioLevelMeter()
        _ = try feed(meter, seconds: 2) { 0.2 * sin(2 * .pi * 70 * $0) }
        let playing = meter.levels(at: Self.start + 2)
        #expect(playing.loudness > 0.5 && playing.bass > 0.5)

        // Silent buffers, as after a seek or between songs, bring the levels down smoothly.
        let silence = try feed(meter, seconds: 2, from: 2) { _ in 0 }
        let loudness = silence.map(\.levels.loudness)
        #expect(zip(loudness, loudness.dropFirst()).allSatisfy { $1 <= $0 })
        #expect(try #require(silence.last).levels.loudness < 0.01)
        #expect(try #require(silence.last).levels.bass < 0.01)
        #expect(silence.allSatisfy { $0.levels.pulse == 0 })

        // With no buffers at all (paused or stopped), the levels fade from the last measured audio.
        let paused = AudioLevelMeter()
        _ = try feed(paused, seconds: 1) { 0.2 * sin(2 * .pi * 70 * $0) }
        let held = paused.levels(at: Self.start + 1.1)
        let fading = paused.levels(at: Self.start + 1.4)
        let gone = paused.levels(at: Self.start + 3)
        #expect(held.loudness > 0.5)
        #expect(fading.loudness < held.loudness && fading.loudness > 0.1)
        #expect(gone.loudness < 0.01 && gone.bass < 0.01 && gone.pulse == 0)
    }

    @Test func hitsAreShownWhenHeardAndDroppedWhenMeteringStops() throws {
        let meter = AudioLevelMeter()
        // Bluetooth-like latency: a hit rendered at 0.52 s is heard 200 ms later.
        meter.setOutputLatency(0.2)
        _ = try feed(meter, seconds: 1, signal: kickPattern([0.523]))
        #expect(meter.levels(at: Self.start + 0.56).pulse == 0)
        #expect(meter.levels(at: Self.start + 0.76).pulse > 0.6)

        let later = AudioLevelMeter()
        later.setOutputLatency(0.2)
        _ = try feed(later, seconds: 1, signal: kickPattern([0.523]))
        // Metering turned off before the hit reaches the ear: it never shows.
        later.fadeOut(at: Self.start + 0.6)
        #expect(later.levels(at: Self.start + 0.76).pulse == 0)
        #expect(later.levels(at: Self.start + 2).loudness < 0.01)
    }

    @Test @MainActor func offlineRenderingNeverInstallsTheTap() async throws {
        let graph = try AudioGraph(rendering: .offline(sampleRate: 44_100))
        graph.meterLevels(AudioLevelMeter())
        #expect(!graph.isMeteringLevels)

        let player = AudioPlayer(
            resolver: EngineTestResolver(),
            sources: engineTestSources(["tone": .init(frames: 88_200, signal: .sine(frequency: 60, amplitude: 0.5))]),
            rendering: .offline(sampleRate: 44_100)
        )
        defer { player.stop() }
        player.setLevelMetering(true)
        #expect(player.isMeteringLevels)
        player.load(PlayableTrack(id: "tone", title: "tone", artist: "Test artist", duration: 2), next: nil)
        try await player.prepareForRendering()
        _ = try player.render(frames: 44_100)
        #expect(!player.isMeasuringLevels)
        #expect(player.levelMeter.levels() == .silent)
        player.setLevelMetering(false)
        #expect(!player.isMeteringLevels)
    }
}
