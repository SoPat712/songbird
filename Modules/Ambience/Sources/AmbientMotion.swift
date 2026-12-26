import Foundation

/// Whether the field should hold still to save power.
enum AmbientEconomy {
    /// In Low Power Mode, and once the device is so warm that the system slows everything down: the moving field is
    /// what the player spends the most on, and the lyrics and the controls need what is left.
    static func isNeeded(isLowPowerMode: Bool, thermalState: ProcessInfo.ThermalState) -> Bool {
        isLowPowerMode || thermalState == .serious || thermalState == .critical
    }

    static var isNeededNow: Bool {
        let device = ProcessInfo.processInfo
        #if DEBUG
        // `-SongbirdDebugHot`: as on a device that has become too warm.
        if device.arguments.contains("-SongbirdDebugHot") { return true }
        #endif
        return isNeeded(isLowPowerMode: device.isLowPowerModeEnabled, thermalState: device.thermalState)
    }
}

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
