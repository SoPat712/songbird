import AVFAudio
import Darwin
import Foundation

/// A media position paired with the monotonic host time at which it was rendered.
public struct PlaybackTimingAnchor: Equatable, Sendable {
    /// Seconds in the song's original timeline, before output latency compensation.
    public let position: TimeInterval
    /// Host-clock seconds, in the same timebase as `currentHostTime`.
    public let hostTime: TimeInterval
    /// Media seconds per host second; zero freezes paused or buffering playback.
    public let rate: Double
    /// How long after its render time audio is heard, in seconds: the peak limiter's delay and the output route's.
    public let outputLatency: TimeInterval
    /// Changes on every seek or song replacement, including repeats of the same song.
    public let timelineID: UUID

    /// Creates an anchor; latency is not capped, including on AirPlay routes.
    public init(
        position: TimeInterval = 0, hostTime: TimeInterval = 0, rate: Double = 0,
        outputLatency: TimeInterval = 0, timelineID: UUID = UUID()
    ) {
        self.position = position.isFinite ? max(0, position) : 0
        self.hostTime = hostTime.isFinite ? hostTime : 0
        self.rate = rate.isFinite ? max(0, rate) : 0
        self.outputLatency = outputLatency.isFinite ? max(0, outputLatency) : 0
        self.timelineID = timelineID
    }

    /// The Core Audio host clock in seconds, independent of wall-clock changes.
    public static var currentHostTime: TimeInterval {
        AVAudioTime.seconds(forHostTime: mach_absolute_time())
    }

    /// Extrapolates beyond the last sample, without advancing before a scheduled start.
    public func position(at hostTime: TimeInterval) -> TimeInterval {
        position + max(0, hostTime - self.hostTime) * rate
    }
}

/// A quick sweep after a tap seeks forward to a word: the lyrics run from where they were to the heard
/// position, word by word, instead of jumping there, and end at normal speed.
public struct LyricsSkim: Equatable, Sendable {
    /// Where the lyrics were drawn when the tap landed.
    public let from: TimeInterval
    /// Host-clock seconds, in the lyrics frame timebase.
    public let startHostTime: TimeInterval
    /// Seconds, longer for farther jumps.
    public let duration: TimeInterval

    /// Returns nil when the target isn't ahead, so the lyrics jump as before.
    public init?(from: TimeInterval, to: TimeInterval, at hostTime: TimeInterval) {
        guard from.isFinite, to.isFinite, hostTime.isFinite, to > from else { return nil }
        self.from = from
        startHostTime = hostTime
        duration = min(0.6, max(0.25, (to - from) * 0.08))
    }

    /// Whether the sweep is still catching up at host time.
    public func isActive(at hostTime: TimeInterval) -> Bool {
        hostTime < startHostTime + duration
    }

    /// The drawn position for a heard position; it eases out, so it meets playback at playback speed.
    public func position(_ heard: TimeInterval, at hostTime: TimeInterval) -> TimeInterval {
        let progress = min(1, max(0, (hostTime - startHostTime) / duration))
        guard progress < 1, heard > from else { return heard }
        let remaining = 1 - progress
        return from + (heard - from) * (1 - remaining * remaining * remaining)
    }
}

/// A display-frame lyrics clock that follows rendered audio with smooth drift correction.
public struct LyricsClock: Equatable, Sendable {
    /// Trust source timestamps by default; route latency and listener offsets remain separate.
    public static let perceptualLead: TimeInterval = 0

    /// The latest uncorrected render anchor, including the current route latency.
    public private(set) var anchor: PlaybackTimingAnchor
    /// A catch-up sweep after a word tap, applied on top of the heard position.
    public var skim: LyricsSkim?
    /// The listener's timing nudge for the lyrics in use; positive shows lyrics earlier.
    public var offset: TimeInterval = 0
    private let lead: TimeInterval
    private var correction: TimeInterval = 0
    private var correctionStartedAt: TimeInterval = 0
    private static let correctionDuration: TimeInterval = 0.25
    private static let driftThreshold: TimeInterval = 0.15

    /// Creates a clock; a zero lead is useful for a static lyrics preview.
    public init(
        anchor: PlaybackTimingAnchor = PlaybackTimingAnchor(), perceptualLead: TimeInterval = LyricsClock.perceptualLead
    ) {
        self.anchor = anchor
        lead = perceptualLead.isFinite ? max(0, perceptualLead) : Self.perceptualLead
    }

    /// Receives a render anchor at host time, easing small drift while jumping on transport changes.
    public mutating func receive(_ anchor: PlaybackTimingAnchor, at hostTime: TimeInterval) {
        guard anchor != self.anchor else { return }
        let difference = unboundedPosition(at: hostTime) - targetPosition(for: anchor, at: hostTime)
        let eases =
            anchor.timelineID == self.anchor.timelineID && anchor.rate == self.anchor.rate
            && anchor.rate > 0 && abs(difference) < Self.driftThreshold
        self.anchor = anchor
        correction = eases ? difference : 0
        correctionStartedAt = hostTime
    }

    /// Returns the time heard at a display frame, with route latency removed and the perceptual lead added.
    public func position(at hostTime: TimeInterval) -> TimeInterval {
        let heard = max(0, unboundedPosition(at: hostTime))
        return skim?.position(heard, at: hostTime) ?? heard
    }

    private func targetPosition(for anchor: PlaybackTimingAnchor, at hostTime: TimeInterval) -> TimeInterval {
        anchor.position(at: hostTime) - anchor.outputLatency + lead + offset
    }

    private func unboundedPosition(at hostTime: TimeInterval) -> TimeInterval {
        let progress = min(1, max(0, (hostTime - correctionStartedAt) / Self.correctionDuration))
        let eased = progress * progress * (3 - 2 * progress)
        return targetPosition(for: anchor, at: hostTime) + correction * (1 - eased)
    }
}
