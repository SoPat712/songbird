import CoreGraphics
import QuartzCore
import Testing

struct NowPlayingCoverTransitionTests {
    @Test @MainActor func returningFromEitherCompactPaneAnimatesTheCoverWithoutASwiftUIAnimation() throws {
        let geometry = NowPlayingCoverGeometry(width: 393, stageHeight: 650, compactHeight: 56, expandedHeight: 96)
        let layer = CALayer()
        var motion = NowPlayingCoverMotion()
        motion.update(layer: layer, geometry: geometry, isCompact: true, transition: nil)
        #expect(layer.animation(forKey: "cover") == nil)
        let thumbnail = layer.transform

        CATransaction.begin()
        // An unattached macOS layer discards animations when committed. Inspect its pending animation;
        // the simulator harness covers committed presentation-layer motion in the real UIKit host.
        defer { CATransaction.commit() }
        CATransaction.setDisableActions(true)
        motion.update(
            layer: layer, geometry: geometry, isCompact: false, transition: NowPlayingCoverTransition(isCompact: false))

        let group = try #require(layer.animation(forKey: "cover") as? CAAnimationGroup)
        let growth = try #require(group.animations?.last as? CABasicAnimation)
        let from = try #require(growth.fromValue as? NSValue)
        #expect(CATransform3DEqualToTransform(from.caTransform3DValue, thumbnail))
        #expect(CATransform3DIsIdentity(layer.transform))
        #expect(layer.position == geometry.expandedCover)
        #expect(group.duration == 0.35)
        // Metadata/header updates during expansion must leave the in-flight animation installed.
        motion.update(layer: layer, geometry: geometry, isCompact: false, transition: nil)
        #expect(layer.animation(forKey: "cover") != nil)
    }

    @Test @MainActor func coverMotionCanReverseAndInitialPlacementDoesNotAnimate() throws {
        let geometry = NowPlayingCoverGeometry(width: 393, stageHeight: 650, compactHeight: 56, expandedHeight: 96)
        let layer = CALayer()
        var motion = NowPlayingCoverMotion()
        motion.update(
            layer: layer, geometry: geometry, isCompact: false, transition: NowPlayingCoverTransition(isCompact: false))
        #expect(layer.animation(forKey: "cover") == nil)
        for compact in [true, false, true, false] {
            motion.update(
                layer: layer, geometry: geometry, isCompact: compact,
                transition: NowPlayingCoverTransition(isCompact: compact))
            let group = try #require(layer.animation(forKey: "cover") as? CAAnimationGroup)
            #expect(group.duration == (compact ? 0.38 : 0.35))
            #expect(layer.position == (compact ? geometry.compactCover : geometry.expandedCover))
        }
        // Rotation/initial settlement changes placement immediately without a cover transition token.
        motion.update(layer: layer, geometry: geometry, isCompact: true, transition: nil)
        #expect(layer.animation(forKey: "cover") == nil)
    }

    @Test(arguments: [CGFloat(320), 393, 440])
    func compactCoverAndHeaderKeepTheSharedPortraitInsets(width: CGFloat) {
        let geometry = NowPlayingCoverGeometry(width: width, stageHeight: 600, compactHeight: 56, expandedHeight: 96)

        #expect(geometry.compactCover == CGPoint(x: 24, y: 0))
        #expect(geometry.compactHeader.minX - (geometry.compactCover.x + NowPlayingCoverGeometry.compactSide) == 12)
        #expect(geometry.compactHeader.maxX == width - 24)
        #expect(geometry.compactHeader.height == NowPlayingCoverGeometry.compactSide)
        #expect(geometry.coverSide <= 330)
        #expect(geometry.coverSide <= width - 60)
    }

    @Test func expandedBlockCentersInTheRoomAboveTheCoverPanel() {
        let geometry = NowPlayingCoverGeometry(width: 393, stageHeight: 650, compactHeight: 56, expandedHeight: 96)
        let blockBottom = geometry.expandedHeader.maxY + 30

        #expect(geometry.expandedCover.x + geometry.coverSide / 2 == 393 / 2.0)
        #expect(geometry.expandedCover.y - 34 == 650 - blockBottom)
        #expect(geometry.expandedHeader.minY - (geometry.expandedCover.y + geometry.coverSide) == 26)
        #expect(geometry.expandedHeader.minX == 28)
        let expectedRight = CGFloat(393 - 28)
        #expect(geometry.expandedHeader.maxX == expectedRight)
    }

    @Test func shortStageKeepsTheExpandedBlockAtItsTopInset() {
        let geometry = NowPlayingCoverGeometry(width: 393, stageHeight: 300, compactHeight: 56, expandedHeight: 96)

        #expect(geometry.expandedCover.y == 34)
        #expect(geometry.expandedHeader.minY == 34 + geometry.coverSide + 26)
    }

    @Test func tallerCompactHeaderCentersTheThumbnailWithoutMovingTheExpandedBlock() {
        let regular = NowPlayingCoverGeometry(width: 393, stageHeight: 650, compactHeight: 56, expandedHeight: 96)
        let taller = NowPlayingCoverGeometry(width: 393, stageHeight: 650, compactHeight: 80, expandedHeight: 96)

        #expect(taller.compactCover.y == (80 - NowPlayingCoverGeometry.compactSide) / 2)
        #expect(taller.compactCover.y + NowPlayingCoverGeometry.compactSide / 2 == taller.compactHeader.midY)
        #expect(taller.expandedCover == regular.expandedCover)
        #expect(taller.expandedHeader == regular.expandedHeader)
    }

    @Test(arguments: [true, false])
    func coverMotionKeepsTheExistingDurationAndCurve(isCompact: Bool) {
        let transition = NowPlayingCoverTransition(isCompact: isCompact)
        var first = [Float](repeating: 0, count: 2)
        var second = [Float](repeating: 0, count: 2)
        transition.timing.getControlPoint(at: 1, values: &first)
        transition.timing.getControlPoint(at: 2, values: &second)

        #expect(transition.duration == (isCompact ? 0.38 : 0.35))
        #expect(first == (isCompact ? [0.32, 0.72] : [0.3, 0]))
        #expect(second == (isCompact ? [0, 1] : [0.2, 1]))
    }
}
