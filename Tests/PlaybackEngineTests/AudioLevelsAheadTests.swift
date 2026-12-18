import AVFAudio
import Foundation
import Testing

@testable import PlaybackEngine

/// Levels measured from audio as it is queued, looked up by the song's position.
struct AudioLevelsAheadTests {
    private static let sampleRate = 48_000.0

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

    private func buffer(from start: TimeInterval, frames: Int, signal: (Double) -> Double) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        let channels = try #require(buffer.floatChannelData)
        for index in 0..<frames {
            let value = Float(signal(start + Double(index) / Self.sampleRate))
            channels[0][index] = value
            channels[1][index] = value
        }
        return buffer
    }

    /// Queues `seconds` of a signal that starts at `position` of the song, in buffers of `frames`.
    private func queue(
        _ levels: AudioLevelsAhead, seconds: Double, at position: TimeInterval, frames: Int = 8_192,
        signal: (Double) -> Double
    ) throws {
        let total = Int((seconds * Self.sampleRate).rounded())
        var frame = 0
        while frame < total {
            let count = min(frames, total - frame)
            let start = Double(frame) / Self.sampleRate
            levels.receive(try buffer(from: start, frames: count, signal: signal), at: position + start)
            frame += count
        }
    }

    /// When the pulse is at its highest within `window` of the song.
    private func peak(
        _ levels: AudioLevelsAhead, in window: ClosedRange<TimeInterval>
    ) -> (time: TimeInterval, pulse: Float) {
        var best = (time: window.lowerBound, pulse: Float(0))
        for time in stride(from: window.lowerBound, through: window.upperBound, by: 0.002) {
            let pulse = levels.levels(at: time)?.pulse ?? 0
            if pulse > best.pulse { best = (time, pulse) }
        }
        return best
    }

    @Test func everyKickIsKnownAtItsPlaceInTheSongBeforeItPlays() throws {
        let levels = AudioLevelsAhead()
        let kicks: [TimeInterval] = [0.5, 1.0, 1.5, 2.0, 2.5]
        // The song was started 30 s in, and three seconds of it are queued at once.
        try queue(levels, seconds: 3, at: 30, signal: kickPattern(kicks))
        for kick in kicks {
            let peak = peak(levels, in: (30 + kick - 0.05)...(30 + kick + 0.2))
            #expect(peak.pulse > 0.5)
            // A hit is found within two hops of the thump and the pulse takes 40 ms to rise.
            #expect(peak.time - (30 + kick) > 0.03 && peak.time - (30 + kick) < 0.08)
        }
        // Between kicks the pulse rests, and loudness is steady.
        #expect((levels.levels(at: 30.9)?.pulse ?? 1) < 0.05)
        #expect((levels.levels(at: 32)?.loudness ?? 0) > 0.2)
    }

    @Test func aMomentThatWasNotMeasuredHasNoLevels() throws {
        let levels = AudioLevelsAhead()
        #expect(levels.levels(at: 10) == nil)
        try queue(levels, seconds: 1, at: 30, signal: kickPattern([0.5]))
        // Before the queued audio (it was queued before measuring began) and well past its end.
        #expect(levels.levels(at: 29.5) == nil)
        #expect(levels.levels(at: 30.5) != nil)
        // Just past the end the last levels hold, so a late buffer doesn't blink the colors.
        #expect(levels.levels(at: 31.2) != nil)
        #expect(levels.levels(at: 32) == nil)
    }

    @Test func audioQueuedAgainFromAnEarlierPointReplacesWhatWasMeasured() throws {
        let levels = AudioLevelsAhead()
        try queue(levels, seconds: 3, at: 0, signal: kickPattern([0.5, 1.0, 1.5, 2.0, 2.5]))
        #expect(peak(levels, in: 2.45...2.7).pulse > 0.5)
        // The queue was rebuilt from 1.2 s with different audio: a single kick at 2.2 s.
        let rebuilt = kickPattern([2.2])
        try queue(levels, seconds: 1.8, at: 1.2) { rebuilt($0 + 1.2) }
        #expect(peak(levels, in: 0.45...0.7).pulse > 0.5)
        #expect(peak(levels, in: 1.45...1.7).pulse < 0.05)
        #expect(peak(levels, in: 2.15...2.4).pulse > 0.5)
        #expect(peak(levels, in: 2.45...2.7).pulse < 0.3)
    }

    @Test func itFindsTheHitsTheTapFindsOnTheSameAudio() throws {
        let kicks: [TimeInterval] = [0.4, 0.9, 1.4, 1.9]
        let signal = kickPattern(kicks)
        let ahead = AudioLevelsAhead()
        try queue(ahead, seconds: 2.4, at: 0, signal: signal)
        // The tap's meter, fed the same audio in 100 ms buffers on a clock that starts at 1000 s.
        let meter = AudioLevelMeter()
        var frame = 0
        var tapPeaks: [TimeInterval: (time: TimeInterval, pulse: Float)] = [:]
        while frame < Int(2.4 * Self.sampleRate) {
            let start = Double(frame) / Self.sampleRate
            meter.receive(try buffer(from: start, frames: 4_800, signal: signal), renderedAt: 1_000 + start)
            frame += 4_800
            // Read back everything this buffer covered, as a reader with enough latency would.
            for time in stride(from: start, to: start + 0.1, by: 0.002) {
                let pulse = meter.levels(at: 1_000 + time).pulse
                guard let kick = kicks.last(where: { $0 <= time + 0.05 }) else { continue }
                if pulse > (tapPeaks[kick]?.pulse ?? 0) { tapPeaks[kick] = (time, pulse) }
            }
        }
        for kick in kicks {
            let tap = try #require(tapPeaks[kick])
            let queued = peak(ahead, in: (kick - 0.05)...(kick + 0.2))
            #expect(abs(queued.time - tap.time) < 0.012)
            #expect(abs(queued.pulse - tap.pulse) < 0.15)
        }
    }
}
