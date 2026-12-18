import Foundation

/// An exact damped-spring step that remains stable across irregular display intervals.
public struct LyricsSpring: Sendable {
    /// Response time and damping ratio for a spring.
    public struct Feel: Sendable {
        /// Approximate inverse frequency, in seconds.
        public let response: TimeInterval
        /// Damping relative to critical damping.
        public let dampingRatio: Double

        /// Creates a spring feel; invalid values are ignored when advancing.
        public init(response: TimeInterval, dampingRatio: Double) {
            self.response = response
            self.dampingRatio = dampingRatio
        }

        /// The liveliest motion, used for vertical offsets.
        public static let height = Feel(response: 0.8, dampingRatio: 0.4)
        /// The slower swell of words and letters.
        public static let size = Feel(response: 1.4, dampingRatio: 0.6)
        /// Soft onset and release for glow.
        public static let glow = Feel(response: 1, dampingRatio: 0.5)
        /// A quick, critically damped fill that follows timing without a hard edge.
        public static let sweep = Feel(response: 0.25, dampingRatio: 1)
    }

    /// The current drawn value.
    public private(set) var value: Double
    /// Current velocity in value units per second.
    public private(set) var velocity: Double = 0

    /// Starts at rest at a finite value.
    public init(value: Double) {
        self.value = value.isFinite ? value : 0
    }

    /// Moves toward a fixed target for the elapsed frame time, preserving velocity when the target changes.
    public mutating func advance(toward target: Double, elapsed: TimeInterval, feel: Feel) {
        guard target.isFinite, elapsed.isFinite, elapsed > 0,
            feel.response.isFinite, feel.response > 0,
            feel.dampingRatio.isFinite, feel.dampingRatio >= 0
        else { return }
        let frequency = 2 * Double.pi / feel.response
        let damping = feel.dampingRatio
        let displacement = value - target
        let nextDisplacement: Double
        let nextVelocity: Double

        if damping < 1 {
            let decay = damping * frequency
            let oscillation = frequency * sqrt(1 - damping * damping)
            let phase = oscillation * elapsed
            let envelope = exp(-decay * elapsed)
            let sineCoefficient = (velocity + decay * displacement) / oscillation
            let wave = displacement * cos(phase) + sineCoefficient * sin(phase)
            nextDisplacement = envelope * wave
            nextVelocity =
                envelope
                * (-decay * wave - displacement * oscillation * sin(phase) + sineCoefficient * oscillation * cos(phase))
        } else if damping == 1 {
            let coefficient = velocity + frequency * displacement
            let envelope = exp(-frequency * elapsed)
            nextDisplacement = envelope * (displacement + coefficient * elapsed)
            nextVelocity = envelope * (velocity - frequency * coefficient * elapsed)
        } else {
            let root = sqrt(damping * damping - 1)
            let slow = -frequency / (damping + root)
            let fast = -frequency * (damping + root)
            let slowCoefficient = (velocity - fast * displacement) / (slow - fast)
            let fastCoefficient = displacement - slowCoefficient
            let slowWave = slowCoefficient * exp(slow * elapsed)
            let fastWave = fastCoefficient * exp(fast * elapsed)
            nextDisplacement = slowWave + fastWave
            nextVelocity = slow * slowWave + fast * fastWave
        }

        guard nextDisplacement.isFinite, nextVelocity.isFinite, (target + nextDisplacement).isFinite else { return }
        value = target + nextDisplacement
        velocity = nextVelocity
    }

    /// Places a constrained value at rest, clearing any velocity into the constraint.
    public mutating func reset(to value: Double) {
        guard value.isFinite else { return }
        self.value = value
        velocity = 0
    }

    /// Whether a frozen target no longer needs display-frame integration.
    public func isSettled(toward target: Double) -> Bool {
        abs(value - target) < 0.0001 && abs(velocity) < 0.001
    }
}

/// Per-element springs owned by one current line or interlude, independent of rendering frameworks.
public struct LyricsMotionState: Sendable {
    private struct Element: Sendable {
        var progress = LyricsSpring(value: 0)
        var scale = LyricsSpring(value: 0.96)
        var height = LyricsSpring(value: 0.01)
        var glow = LyricsSpring(value: 0)
        var target = LyricsMotionValues.unsung

        var values: LyricsMotionValues {
            LyricsMotionValues(
                progress: min(1, max(0, progress.value)), scale: scale.value,
                height: height.value, glow: min(1, max(0, glow.value))
            )
        }

        var isSettled: Bool {
            progress.isSettled(toward: target.progress) && scale.isSettled(toward: target.scale)
                && height.isSettled(toward: target.height) && glow.isSettled(toward: target.glow)
        }

        mutating func advance(toward target: LyricsMotionValues, elapsed: TimeInterval) {
            let previousHeight = height.value
            let heightTarget = min(previousHeight, target.height)
            self.target = LyricsMotionValues(
                progress: target.progress, scale: target.scale, height: heightTarget, glow: target.glow)
            progress.advance(toward: target.progress, elapsed: elapsed, feel: .sweep)
            scale.advance(toward: target.scale, elapsed: elapsed, feel: .size)
            height.advance(toward: heightTarget, elapsed: elapsed, feel: .height)
            glow.advance(toward: target.glow, elapsed: elapsed, feel: .glow)
            // Neither clock corrections nor an underdamped overshoot may pull a current word downward.
            let constrainedHeight = max(heightTarget, min(previousHeight, height.value))
            if constrainedHeight != height.value { height.reset(to: constrainedHeight) }
        }
    }

    private var elements: [Element] = []
    private var lastFrameTime: TimeInterval?

    /// Creates an empty set of springs; the first frame starts at the unsung appearance.
    public init() {}

    /// Snapshots safe to pass to a renderer without sharing mutable state.
    public var values: [LyricsMotionValues] { elements.map(\.values) }

    /// Whether a paused clock can stop requesting display frames.
    public var isSettled: Bool { elements.allSatisfy(\.isSettled) }

    /// Integrates once per monotonic display timestamp, preserving continuity across target changes.
    public mutating func advance(toward targets: [LyricsMotionValues], at frameTime: TimeInterval) {
        guard frameTime.isFinite else { return }
        if elements.count != targets.count {
            elements = targets.map { _ in Element() }
            lastFrameTime = nil
        }
        let elapsed = lastFrameTime.map { max(0, frameTime - $0) } ?? 0
        lastFrameTime = max(lastFrameTime ?? frameTime, frameTime)
        for index in elements.indices {
            elements[index].advance(toward: targets[index], elapsed: elapsed)
        }
    }

    /// Drops elapsed hidden time while preserving the current appearance.
    public mutating func pause() {
        lastFrameTime = nil
    }

    /// Releases the line's state when it stops being current.
    public mutating func reset() {
        elements = []
        lastFrameTime = nil
    }
}
