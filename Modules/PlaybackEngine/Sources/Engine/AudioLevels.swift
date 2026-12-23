import AVFAudio
import Accelerate
import Foundation
import Synchronization

/// How the mix being heard sounds right now, each in 0...1, for the Now Playing colors.
public struct AudioLevels: Equatable, Sendable {
    /// Smoothed overall loudness.
    public var loudness: Float
    /// Smoothed energy around 40–150 Hz.
    public var bass: Float
    /// Rises on each kick or bass hit and eases back within about a quarter second.
    public var pulse: Float

    public static let silent = AudioLevels(loudness: 0, bass: 0, pulse: 0)

    public init(loudness: Float, bass: Float, pulse: Float) {
        self.loudness = loudness
        self.bass = bass
        self.pulse = pulse
    }

    /// The pulse's shape after a hit: a 40 ms ease in, then a 220 ms ease out with no hard edge at either end.
    public static func pulse(secondsAfterHit elapsed: TimeInterval) -> Float {
        guard elapsed.isFinite, elapsed >= 0 else { return 0 }
        if elapsed < pulseRise {
            let x = elapsed / pulseRise
            return Float(x * x * (3 - 2 * x))
        }
        let x = (elapsed - pulseRise) / pulseFall
        return x < 1 ? Float(0.5 + 0.5 * cos(.pi * x)) : 0
    }

    static let pulseRise: TimeInterval = 0.04
    static let pulseFall: TimeInterval = 0.22
    /// Once measuring stops (pause, buffering, stop), loudness and bass fall away on this time constant.
    static let fadeTime: TimeInterval = 0.3
}

/// Measures the heard mix on the engine's tap thread and keeps the latest levels for any reader.
/// Reading never waits for analysis and never notifies observers: the Now Playing renderer polls it per frame.
public final class AudioLevelMeter: Sendable {
    private let analyzer = Mutex(AudioLevelAnalyzer())
    private let published = Mutex(Published())

    private struct Published {
        var measurement = AudioLevelMeasurement()
        var outputLatency: TimeInterval = 0
    }

    public init() {}

    /// The levels being heard at a host-clock time, in `PlaybackTimingAnchor.currentHostTime`'s timebase.
    public func levels(at hostTime: TimeInterval = PlaybackTimingAnchor.currentHostTime) -> AudioLevels {
        let state = published.withLock { $0 }
        return state.measurement.levels(at: hostTime - state.outputLatency)
    }

    /// Analyzes one buffer whose first frame rendered at `hostTime`.
    func receive(_ buffer: AVAudioPCMBuffer, renderedAt hostTime: TimeInterval) {
        analyzer.withLock { analyzer in
            analyzer.process(buffer, at: hostTime)
            let measurement = analyzer.measurement
            published.withLock { $0.measurement = measurement }
        }
    }

    /// Rendered audio reaches the ear this much later; hits are shown when they're heard.
    func setOutputLatency(_ seconds: TimeInterval) {
        published.withLock { $0.outputLatency = seconds }
    }

    /// Lets the levels fall away smoothly from `hostTime`, dropping hits not yet heard.
    func fadeOut(at hostTime: TimeInterval) {
        let latency = published.withLock { $0.outputLatency }
        analyzer.withLock { analyzer in
            analyzer.fadeOut(at: hostTime - latency)
            let measurement = analyzer.measurement
            published.withLock { $0.measurement = measurement }
        }
    }

    /// Formed outside the main actor: the engine calls taps on its own thread.
    static func tap(feeding meter: AudioLevelMeter) -> AVAudioNodeTapBlock {
        { buffer, when in
            let rate = max(1, buffer.format.sampleRate)
            let start =
                when.isHostTimeValid
                ? AVAudioTime.seconds(forHostTime: when.hostTime)
                : PlaybackTimingAnchor.currentHostTime - Double(buffer.frameLength) / rate
            meter.receive(buffer, renderedAt: start)
        }
    }
}

/// A song's levels measured from its audio as it is queued, seconds before it plays, and looked up by the song's
/// position. A tap only hears audio after it has played, 100 ms or more at a time, so on a route with little output
/// latency (the phone's own speaker) its hits are known up to a tenth of a second after they are heard.
public final class AudioLevelsAhead: Sendable {
    private let analyzer = Mutex(AudioLevelAnalyzer(keepsHistory: true))

    public init() {}

    /// Analyzes one queued buffer whose first frame is at `position` seconds of the song. Audio queued again from an
    /// earlier position replaces what was measured from there on.
    func receive(_ buffer: AVAudioPCMBuffer, at position: TimeInterval) {
        analyzer.withLock { $0.process(buffer, at: position) }
    }

    /// The levels at a position of the song, or nil when that moment wasn't measured.
    public func levels(at position: TimeInterval) -> AudioLevels? {
        analyzer.withLock { $0.history?.levels(at: position) }
    }
}

/// The analyzer's levels hop by hop and every hit it found, for a reader that asks about a moment instead of taking
/// the latest. Twenty-five to fifty seconds are kept, more than the player ever queues ahead of what is heard.
struct AudioLevelHistory: Sendable {
    private struct Hop {
        let time: TimeInterval
        let loudness: Float
        let bass: Float
    }

    private struct Hit {
        let time: TimeInterval
        var strength: Float
    }

    private static let kept = 2_500
    private var hops: [Hop] = []
    private var hits: [Hit] = []

    mutating func append(time: TimeInterval, loudness: Float, bass: Float) {
        hops.append(Hop(time: time, loudness: loudness, bass: bass))
        // Trimmed a block at a time, so the array isn't shifted on every hop.
        if hops.count >= Self.kept * 2 {
            hops.removeFirst(Self.kept)
            if let oldest = hops.first?.time { hits.removeAll { $0.time < oldest - 1 } }
        }
    }

    mutating func hit(at time: TimeInterval, strength: Float) {
        hits.append(Hit(time: time, strength: strength))
    }

    mutating func strengthenLastHit(to strength: Float) {
        guard let last = hits.indices.last else { return }
        hits[last].strength = max(hits[last].strength, strength)
    }

    mutating func removeAll(from time: TimeInterval) {
        hops.removeAll { $0.time >= time }
        hits.removeAll { $0.time >= time }
    }

    /// The levels at a moment inside what was measured (or up to half a second past it, held), else nil.
    func levels(at time: TimeInterval) -> AudioLevels? {
        guard let first = hops.first, let last = hops.last, time >= first.time, time <= last.time + 0.5 else {
            return nil
        }
        // The last hop that started at or before `time`.
        var low = 0
        var high = hops.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if hops[middle].time <= time { low = middle } else { high = middle - 1 }
        }
        var pulse: Float = 0
        for hit in hits.reversed() {
            let age = time - hit.time
            if age > AudioLevels.pulseRise + AudioLevels.pulseFall { break }
            if age >= 0 { pulse = max(pulse, hit.strength * AudioLevels.pulse(secondsAfterHit: age)) }
        }
        return AudioLevels(loudness: hops[low].loudness, bass: hops[low].bass, pulse: pulse)
    }
}

/// The latest analysis, in the render clock: smoothed levels and the last few hits.
struct AudioLevelMeasurement: Sendable {
    var loudness: Float = 0
    var bass: Float = 0
    /// The end of the newest measured audio. Levels hold until shortly after it, then fade.
    var measuredThrough = -TimeInterval.infinity
    var holdTime: TimeInterval = 0.2
    var hitTimes = SIMD4<Double>(repeating: -.infinity)
    var hitStrengths = SIMD4<Float>(repeating: 0)

    func levels(at time: TimeInterval) -> AudioLevels {
        let stale = time - measuredThrough - holdTime
        let presence: Float = stale > 0 ? Float(exp(-stale / AudioLevels.fadeTime)) : 1
        var pulse: Float = 0
        for slot in 0..<4 {
            pulse = max(pulse, hitStrengths[slot] * AudioLevels.pulse(secondsAfterHit: time - hitTimes[slot]))
        }
        return AudioLevels(loudness: loudness * presence, bass: bass * presence, pulse: pulse)
    }
}

/// Splits the mix into 10 ms hops and measures loudness and 40–150 Hz energy in each. A hit is that low band
/// jumping well above its recent average. Buffers are allocated once; only a new sample rate rebuilds the filter.
/// Used only inside the meter's lock.
final class AudioLevelAnalyzer: @unchecked Sendable {
    private(set) var measurement = AudioLevelMeasurement()
    /// Every hop and hit, kept only when the analyzer runs ahead of playback (`AudioLevelsAhead`).
    private(set) var history: AudioLevelHistory?

    private static let chunkFrames = 4_096
    private static let sections = 3
    private let mono = UnsafeMutablePointer<Float>.allocate(capacity: AudioLevelAnalyzer.chunkFrames)
    private let low = UnsafeMutablePointer<Float>.allocate(capacity: AudioLevelAnalyzer.chunkFrames)
    private let delays = UnsafeMutablePointer<Float>.allocate(capacity: 2 * AudioLevelAnalyzer.sections + 2)
    private var filter: vDSP_biquad_Setup?
    private var sampleRate = 0.0
    private var hopFrames = 480
    private var fastFactor: Float = 0
    private var averageFactor: Float = 0
    private var loudnessFactor: Float = 0
    private var bassFactor: Float = 0

    private var hopFilled = 0
    private var hopEnergy: Float = 0
    private var hopBassEnergy: Float = 0
    private var hopStart: TimeInterval = 0
    private var warmupHops = 0
    private var bassPower: Float = 0
    private var bassAverage: Float = 0
    private var isArmed = true
    private var lastHit = -TimeInterval.infinity
    private var risingSlot: Int?
    private var risingPeak: Float = 0
    private var risingHops = 0
    private var nextSlot = 0

    init(keepsHistory: Bool = false) {
        delays.initialize(repeating: 0, count: 2 * Self.sections + 2)
        history = keepsHistory ? AudioLevelHistory() : nil
    }

    deinit {
        if let filter { vDSP_biquad_DestroySetup(filter) }
        mono.deallocate()
        low.deallocate()
        delays.deallocate()
    }

    func process(_ buffer: AVAudioPCMBuffer, at hostTime: TimeInterval) {
        let frames = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        let rate = buffer.format.sampleRate
        guard frames > 0, channelCount > 0, rate > 0, let channels = buffer.floatChannelData,
            !buffer.format.isInterleaved || channelCount == 1
        else { return }
        if rate != sampleRate { configure(sampleRate: rate) }
        guard let filter else { return }
        if history != nil, hostTime < measurement.measuredThrough - 0.001 {
            // The same audio queued again from an earlier point: what was measured from there on is replaced.
            history?.removeAll(from: hostTime)
            restart()
            lastHit = -.infinity
        }
        // After a gap (a pause, or Now Playing closed) the averages start afresh instead of comparing with old music.
        if abs(hostTime - measurement.measuredThrough) > 0.5 { restart() }
        let left = channels[0]
        let right = channels[min(1, channelCount - 1)]
        var half: Float = 0.5
        var offset = 0
        while offset < frames {
            let count = min(Self.chunkFrames, frames - offset)
            vDSP_vasm(left + offset, 1, right + offset, 1, &half, mono, 1, vDSP_Length(count))
            vDSP_biquad(filter, delays, mono, 1, low, 1, vDSP_Length(count))
            var index = 0
            while index < count {
                if hopFilled == 0 { hopStart = hostTime + Double(offset + index) / rate }
                let take = min(hopFrames - hopFilled, count - index)
                var energy: Float = 0
                var bassEnergy: Float = 0
                vDSP_svesq(mono + index, 1, &energy, vDSP_Length(take))
                vDSP_svesq(low + index, 1, &bassEnergy, vDSP_Length(take))
                hopEnergy += energy
                hopBassEnergy += bassEnergy
                hopFilled += take
                index += take
                if hopFilled == hopFrames { finishHop() }
            }
            offset += count
        }
        let duration = Double(frames) / rate
        measurement.measuredThrough = hostTime + duration
        // Taps arrive one buffer at a time, so levels hold for a buffer and a little more before fading.
        measurement.holdTime = duration + 0.1
    }

    func fadeOut(at time: TimeInterval) {
        measurement.measuredThrough = min(measurement.measuredThrough, time - measurement.holdTime)
        for slot in 0..<4 where measurement.hitTimes[slot] > time {
            measurement.hitStrengths[slot] = 0
        }
        risingSlot = nil
    }

    private func configure(sampleRate rate: Double) {
        sampleRate = rate
        hopFrames = max(32, Int((rate / 100).rounded()))
        let hop = Double(hopFrames) / rate
        func factor(_ seconds: TimeInterval) -> Float { Float(1 - exp(-hop / seconds)) }
        fastFactor = factor(0.015)
        averageFactor = factor(0.5)
        loudnessFactor = factor(0.4)
        bassFactor = factor(0.12)
        if let filter { vDSP_biquad_DestroySetup(filter) }
        // A 40 Hz high-pass and two 150 Hz low-passes keep kicks and bass, not vocals or rumble.
        let coefficients =
            Self.biquad(highPass: true, frequency: 40, rate: rate)
            + Self.biquad(highPass: false, frequency: 150, rate: rate)
            + Self.biquad(highPass: false, frequency: 150, rate: rate)
        filter = coefficients.withUnsafeBufferPointer {
            vDSP_biquad_CreateSetup($0.baseAddress!, vDSP_Length(Self.sections))
        }
        restart()
    }

    private func restart() {
        delays.update(repeating: 0, count: 2 * Self.sections + 2)
        hopFilled = 0
        hopEnergy = 0
        hopBassEnergy = 0
        // The filter settles over the first few hops; they set the averages without looking for hits.
        warmupHops = 3
        isArmed = true
        risingSlot = nil
    }

    private func finishHop() {
        let frames = Float(hopFrames)
        let loudness = Self.unit((Self.decibels(hopEnergy / frames) + 50) / 40)
        let bassMeanSquare = hopBassEnergy / frames
        let bass = Self.unit((Self.decibels(bassMeanSquare) + 54) / 40)
        hopEnergy = 0
        hopBassEnergy = 0
        hopFilled = 0
        if warmupHops > 0 {
            warmupHops -= 1
            bassPower = bassMeanSquare
            bassAverage = Self.decibels(bassMeanSquare)
            measurement.loudness = loudness
            measurement.bass = bass
            history?.append(time: hopStart, loudness: loudness, bass: bass)
            return
        }
        measurement.loudness += (loudness - measurement.loudness) * loudnessFactor
        measurement.bass += (bass - measurement.bass) * bassFactor
        history?.append(time: hopStart, loudness: measurement.loudness, bass: measurement.bass)
        bassPower += (bassMeanSquare - bassPower) * fastFactor
        let level = Self.decibels(bassPower)
        let rise = level - bassAverage
        bassAverage += (level - bassAverage) * averageFactor
        detectHit(rise: rise, level: level)
    }

    /// A hit starts when the low band rises 5 dB over its recent average; its strength follows the peak rise
    /// over the next few hops. Another needs the band to settle first and at least 150 ms to pass.
    private func detectHit(rise: Float, level: Float) {
        if let slot = risingSlot {
            risingHops += 1
            if rise > risingPeak {
                risingPeak = rise
                measurement.hitStrengths[slot] = Self.strength(rise)
                history?.strengthenLastHit(to: Self.strength(rise))
            }
            if rise < risingPeak - 1 || risingHops >= 4 { risingSlot = nil }
        } else if isArmed, rise >= 5, level > -48, hopStart - lastHit >= 0.15 {
            let slot = nextSlot
            nextSlot = (nextSlot + 1) % 4
            measurement.hitTimes[slot] = hopStart
            measurement.hitStrengths[slot] = Self.strength(rise)
            history?.hit(at: hopStart, strength: Self.strength(rise))
            risingSlot = slot
            risingPeak = rise
            risingHops = 1
            isArmed = false
            lastHit = hopStart
        }
        if !isArmed, risingSlot == nil, rise < 2 { isArmed = true }
    }

    private static func strength(_ rise: Float) -> Float {
        min(1, max(0.25, (rise - 2) / 10))
    }

    private static func decibels(_ meanSquare: Float) -> Float {
        10 * log10(meanSquare + 1e-12)
    }

    private static func unit(_ value: Float) -> Float {
        min(1, max(0, value))
    }

    /// Normalized RBJ coefficients (b0, b1, b2, a1, a2) for a Butterworth-Q section.
    private static func biquad(highPass: Bool, frequency: Double, rate: Double) -> [Double] {
        let omega = 2 * Double.pi * min(frequency, rate * 0.45) / rate
        let alpha = sin(omega) / (2 * 0.707_106_781)
        let cosine = cos(omega)
        let a0 = 1 + alpha
        let b0 = (highPass ? 1 + cosine : 1 - cosine) / 2
        let b1 = highPass ? -(1 + cosine) : 1 - cosine
        return [b0 / a0, b1 / a0, b0 / a0, -2 * cosine / a0, (1 - alpha) / a0]
    }
}
