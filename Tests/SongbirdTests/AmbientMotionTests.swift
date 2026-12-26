import Foundation
import Testing

struct AmbientMotionTests {
    @Test func periodsOrbitsAndDriftStayWithinTheCalmMotionBounds() {
        #expect(AmbientFieldMotion.layers.count == 4)
        #expect(AmbientFieldMotion.framesPerSecond == 30)
        #expect((85...95).contains(AmbientFieldMotion.rotationPeriod))
        let originalOrbits = [32.0, 27, 35, 39]
        let originalDrift = [
            CGSize(width: 0.22, height: 0.18), CGSize(width: 0.36, height: 0.28),
            CGSize(width: 0.32, height: 0.28), CGSize(width: 0.27, height: 0.2),
        ]
        for (index, layer) in AmbientFieldMotion.layers.enumerated() {
            #expect((20...30).contains(abs(layer.period)))
            #expect(abs(layer.orbitRadius / originalOrbits[index] - 1.6) < 1e-12)
            #expect(abs(layer.drift.width / originalDrift[index].width - 1.5) < 1e-12)
            #expect(abs(layer.drift.height / originalDrift[index].height - 1.5) < 1e-12)
            #expect((0.9...1.8).contains(layer.scale))
        }
        #expect(AmbientFieldMotion.layers.contains { $0.period < 0 })
        #expect(AmbientFieldMotion.layers.contains { $0.period > 0 })
    }

    @Test(arguments: [CGSize(width: 402, height: 874), CGSize(width: 1_376, height: 1_032)])
    func positionsStayBoundedAndFramesStaySmooth(size: CGSize) {
        let interval = 1 / AmbientFieldMotion.framesPerSecond
        for layer in AmbientFieldMotion.layers {
            let bound =
                hypot(
                    size.width * (abs(layer.center.x - 0.5) + layer.drift.width),
                    size.height * (abs(layer.center.y - 0.5) + layer.drift.height)
                ) + layer.orbitRadius
            for frame in stride(from: 0, through: 5_400, by: 7) {
                let phase = Double(frame) * interval
                let position = AmbientFieldMotion.position(of: layer, size: size, phase: phase)
                let next = AmbientFieldMotion.position(of: layer, size: size, phase: phase + interval)
                #expect(position.x.isFinite && position.y.isFinite)
                #expect(hypot(position.x - size.width / 2, position.y - size.height / 2) <= bound + 1e-9)
                #expect(hypot(next.x - position.x, next.y - position.y) < max(size.width, size.height) * 0.01)
            }
        }
        #expect(abs(AmbientFieldMotion.rotation(at: 90) - 2 * .pi) < 1e-12)
    }

    @Test func pauseAndResumePreservePhaseAndEaseVelocity() {
        var motion = AmbientMotion()
        let initial = motion.phase(at: 100)
        motion.setRunning(true, at: 100)
        #expect(motion.phase(at: 100) == initial)
        #expect(motion.phase(at: 100.001) - initial < 0.000001)
        #expect(abs(motion.phase(at: 101) - initial - 0.5) < 1e-12)

        let beforePause = motion.phase(at: 102)
        motion.setRunning(false, at: 102)
        #expect(motion.phase(at: 102) == beforePause)
        let stopped = motion.phase(at: 103)
        #expect(abs(stopped - beforePause - 0.5) < 1e-12)
        #expect(motion.phase(at: 200) == stopped)
        #expect(!motion.isAdvancing(at: 200))

        motion.setRunning(true, at: 200)
        #expect(motion.phase(at: 200) == stopped)
        motion.setRunning(false, at: 200.3, immediately: true)
        let hidden = motion.phase(at: 200.3)
        #expect(motion.phase(at: 1_000) == hidden)
    }

    @Test func theFieldRestsInLowPowerModeAndOnAHotDevice() {
        for state in [ProcessInfo.ThermalState.nominal, .fair] {
            #expect(!AmbientEconomy.isNeeded(isLowPowerMode: false, thermalState: state))
            #expect(AmbientEconomy.isNeeded(isLowPowerMode: true, thermalState: state))
        }
        for state in [ProcessInfo.ThermalState.serious, .critical] {
            #expect(AmbientEconomy.isNeeded(isLowPowerMode: false, thermalState: state))
        }
    }

    @Test(arguments: [CGSize(width: 320, height: 568), CGSize(width: 700, height: 300)])
    func theBaseCropCoversEveryCornerThroughoutTheWiderOrbit(size: CGSize) {
        let layer = AmbientFieldMotion.layers[0]
        let halfSide = AmbientFieldMotion.baseSide(size: size) / 2
        let corners = [
            CGPoint.zero, CGPoint(x: size.width, y: 0),
            CGPoint(x: 0, y: size.height), CGPoint(x: size.width, y: size.height),
        ]
        for phase in stride(from: 0.0, through: 180, by: 0.3) {
            let center = AmbientFieldMotion.position(of: layer, size: size, phase: phase)
            let angle = phase * 2 * .pi / layer.period + layer.angle + AmbientFieldMotion.rotation(at: phase)
            for corner in corners {
                let x = corner.x - center.x
                let y = corner.y - center.y
                #expect(abs(x * cos(angle) + y * sin(angle)) <= halfSide)
                #expect(abs(-x * sin(angle) + y * cos(angle)) <= halfSide)
            }
        }
    }
}
