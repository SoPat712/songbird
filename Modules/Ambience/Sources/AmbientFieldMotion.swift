import Foundation

enum AmbientFieldMotion {
    struct Layer: Sendable {
        let center: CGPoint
        let orbitRadius: Double
        let period: TimeInterval
        let angle: Double
        let drift: CGSize
        let scale: Double
    }

    static let framesPerSecond = 30.0
    static let rotationPeriod: TimeInterval = 90

    // Irrational period ratios keep the clouds from returning to a shared pose.
    static let layers = [
        Layer(
            center: CGPoint(x: 0.5, y: 0.5), orbitRadius: 51.2, period: sqrt(733), angle: 0.4,
            drift: CGSize(width: 0.33, height: 0.27), scale: 1.75),
        Layer(
            center: CGPoint(x: 0.62, y: 0.38), orbitRadius: 43.2, period: -sqrt(457), angle: 2.1,
            drift: CGSize(width: 0.54, height: 0.42), scale: 1.15),
        Layer(
            center: CGPoint(x: 0.32, y: 0.6), orbitRadius: 56, period: sqrt(887), angle: 4.3,
            drift: CGSize(width: 0.48, height: 0.42), scale: 1),
        Layer(
            center: CGPoint(x: 0.7, y: 0.76), orbitRadius: 62.4, period: -sqrt(619), angle: 5.5,
            drift: CGSize(width: 0.405, height: 0.3), scale: 0.92),
    ]

    static func rotation(at phase: TimeInterval) -> Double {
        phase * 2 * .pi / rotationPeriod
    }

    static func baseSide(size: CGSize) -> CGFloat {
        let layer = layers[0]
        let diagonal = hypot(size.width, size.height)
        let travel = hypot(size.width * layer.drift.width, size.height * layer.drift.height) + layer.orbitRadius
        return max(diagonal * layer.scale, diagonal + 2 * travel)
    }

    static func position(of layer: Layer, size: CGSize, phase: TimeInterval) -> CGPoint {
        let angle = phase * 2 * .pi / layer.period + layer.angle
        let orbitAngle = angle / sqrt(2)
        let x =
            size.width * (layer.center.x - 0.5 + sin(angle) * layer.drift.width)
            + cos(orbitAngle) * layer.orbitRadius
        let y =
            size.height * (layer.center.y - 0.5 + cos(angle) * layer.drift.height)
            + sin(orbitAngle) * layer.orbitRadius
        let rotation = rotation(at: phase)
        return CGPoint(
            x: size.width / 2 + x * cos(rotation) - y * sin(rotation),
            y: size.height / 2 + x * sin(rotation) + y * cos(rotation)
        )
    }
}
