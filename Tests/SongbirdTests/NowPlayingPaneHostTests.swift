import CoreGraphics
import Foundation
import QuartzCore
import Testing

struct NowPlayingPaneHostTests {
    @Test(arguments: [NowPlayingRisePane.lyrics, .queue])
    func visiblePanesHaveNoTransformAndAreOpaque(pane: NowPlayingRisePane) {
        let presentation = pane.presentation(isVisible: true)

        #expect(presentation.isMounted)
        #expect(presentation.opacity == 1)
        #expect(presentation.transform(height: 720) == .identity)
    }

    @Test func hiddenLyricsSinkAroundTheUpperCenterWithoutSliding() {
        let presentation = NowPlayingRisePane.lyrics.presentation(isVisible: false)
        let transform = presentation.transform(height: 720)

        #expect(presentation.isMounted)
        #expect(presentation.opacity == 0)
        #expect(transform.a == 0.93)
        #expect(transform.d == 0.93)
        #expect(transform.tx == 0)
        #expect(transform.ty == 0)
        #expect(NowPlayingRisePane.lyrics.anchor == CGPoint(x: 0.5, y: 0.3))
    }

    @Test(arguments: [CGFloat(420), 720, 936])
    func hiddenQueueRestsOneFullViewportBelowTheStage(height: CGFloat) {
        let presentation = NowPlayingRisePane.queue.presentation(isVisible: false)
        let transform = presentation.transform(height: height)

        #expect(presentation.isMounted)
        #expect(presentation.opacity == 0)
        #expect(transform.a == 1)
        #expect(transform.d == 1)
        #expect(transform.tx == 0)
        #expect(transform.ty == height)
        #expect(NowPlayingRisePane.queue.anchor == CGPoint(x: 0.5, y: 0.5))
    }

    @Test func offsetsAreNotScaledWithThePane() {
        let presentation = NowPlayingPanePresentation(
            isMounted: true, opacity: 0.5, scale: 0.93, offset: 28, shift: -32, rise: 1
        )
        let transform = presentation.transform(height: 720)
        let origin = CGPoint.zero.applying(transform)
        let corner = CGPoint(x: 100, y: 100).applying(transform)

        #expect(origin == CGPoint(x: -32, y: 748))
        #expect(abs(corner.x - 61) < 1e-10)
        #expect(abs(corner.y - 841) < 1e-10)
    }

    @Test(arguments: ["transform", "opacity"])
    func riseUsesTheSameCriticallyDampedSpringForBothProperties(keyPath: String) {
        let spring = NowPlayingPaneSpring.animation(keyPath: keyPath)
        let frequency = 2 * Double.pi / 0.42

        #expect(spring.keyPath == keyPath)
        #expect(spring.mass == 1)
        #expect(abs(spring.stiffness - frequency * frequency) < 1e-10)
        #expect(abs(spring.damping - 2 * frequency) < 1e-10)
        #expect(spring.initialVelocity == 0)
        #expect(spring.duration.isFinite)
        #expect(spring.duration > 0)
        #expect(spring.duration == spring.settlingDuration)
    }
}
