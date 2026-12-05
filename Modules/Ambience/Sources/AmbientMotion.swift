import Foundation

struct AmbientMotion: Sendable {
    private var anchorTime: TimeInterval = 0
    // This moment separates the bright upper cloud from the deep lower shadow when still.
    private var anchorPhase: TimeInterval = 6
    private var initialSpeed: Double = 0
    private var targetSpeed: Double = 0

    func isAdvancing(at time: TimeInterval) -> Bool {
        targetSpeed > 0 || (initialSpeed > 0 && time - anchorTime < 1)
    }

    func phase(at time: TimeInterval) -> TimeInterval {
        let elapsed = max(0, time - anchorTime)
        let ramp = min(elapsed, 1)
        // Integrating smoothstep keeps both position and velocity continuous on interruption.
        let integral = ramp * ramp * ramp - 0.5 * ramp * ramp * ramp * ramp
        return anchorPhase + initialSpeed * ramp + (targetSpeed - initialSpeed) * integral
            + targetSpeed * max(0, elapsed - 1)
    }

    /// Phase per second at `time`, easing between stopped and running like the phase itself.
    func speed(at time: TimeInterval) -> Double {
        let progress = min(1, max(0, time - anchorTime))
        let eased = progress * progress * (3 - 2 * progress)
        return initialSpeed + (targetSpeed - initialSpeed) * eased
    }

    mutating func setRunning(_ running: Bool, at time: TimeInterval, immediately: Bool = false) {
        let position = phase(at: time)
        let speed = self.speed(at: time)
        anchorTime = time
        anchorPhase = position
        targetSpeed = running ? 1 : 0
        initialSpeed = immediately ? targetSpeed : speed
    }
}
