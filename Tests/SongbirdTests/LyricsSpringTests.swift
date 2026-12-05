import Foundation
import LyricsKit
import Testing

struct LyricsSpringTests {
    @Test func springFeelsMatchTheMotionModel() {
        #expect(LyricsSpring.Feel.height.response == 0.8)
        #expect(LyricsSpring.Feel.height.dampingRatio == 0.4)
        #expect(LyricsSpring.Feel.size.response == 1.4)
        #expect(LyricsSpring.Feel.size.dampingRatio == 0.6)
        #expect(LyricsSpring.Feel.glow.response == 1)
        #expect(LyricsSpring.Feel.glow.dampingRatio == 0.5)
    }

    @Test(arguments: [0.4, 0.6, 1.0, 1.5])
    func exactStepsAreIndependentOfFrameRate(damping: Double) {
        let feel = LyricsSpring.Feel(response: 0.8, dampingRatio: damping)
        var single = LyricsSpring(value: 0)
        var frames = single
        single.advance(toward: 1, elapsed: 0.5, feel: feel)
        for _ in 0..<60 {
            frames.advance(toward: 1, elapsed: 1.0 / 120, feel: feel)
        }
        #expect(abs(single.value - frames.value) < 1e-12)
        #expect(abs(single.velocity - frames.velocity) < 1e-12)
    }

    @Test func targetJumpsPreservePositionAndVelocityAtTheBoundary() {
        var spring = LyricsSpring(value: 0)
        spring.advance(toward: 1, elapsed: 1.0 / 60, feel: .glow)
        let value = spring.value
        let velocity = spring.velocity
        spring.advance(toward: -1, elapsed: 0, feel: .glow)
        #expect(spring.value == value)
        #expect(spring.velocity == velocity)
        spring.advance(toward: -1, elapsed: 1e-6, feel: .glow)
        #expect(abs(spring.value - value) < 0.00001)
    }

    @Test func underdampedMotionOvershootsAndThenSettles() {
        var spring = LyricsSpring(value: 0)
        var maximum = 0.0
        for _ in 0..<600 {
            spring.advance(toward: 1, elapsed: 1.0 / 60, feel: .height)
            maximum = max(maximum, spring.value)
        }
        #expect(maximum > 1.1)
        #expect(spring.isSettled(toward: 1))
    }

    @Test(arguments: [0.4, 1.0, 1.5])
    func longFrameRemainsFiniteAndConverges(damping: Double) {
        var spring = LyricsSpring(value: -2)
        spring.advance(toward: 1, elapsed: 60, feel: .init(response: 0.8, dampingRatio: damping))
        #expect(spring.value.isFinite)
        #expect(spring.velocity.isFinite)
        #expect(spring.isSettled(toward: 1))
    }

    @Test func invalidFramesAndFeelsLeaveTheStateUntouched() {
        var spring = LyricsSpring(value: 0.5)
        for elapsed in [Double.nan, .infinity, -.infinity, -1, 0] {
            spring.advance(toward: 1, elapsed: elapsed, feel: .size)
        }
        spring.advance(toward: .nan, elapsed: 1, feel: .size)
        spring.advance(toward: 1, elapsed: 1, feel: .init(response: 0, dampingRatio: 0.5))
        spring.advance(toward: 1, elapsed: 1, feel: .init(response: 1, dampingRatio: -1))
        #expect(spring.value == 0.5)
        #expect(spring.velocity == 0)
    }

    @Test func currentHeightNeverDropsEvenAcrossBackwardTimingCorrections() throws {
        var motion = LyricsMotionState()
        motion.advance(toward: [.unsung], at: 0)
        var previousHeight = 0.01
        for frame in 1...600 {
            let progress = frame < 120 ? Double(frame) / 120 : (frame < 240 ? 0.1 : 1)
            motion.advance(toward: [LyricsMotionTargets.word(progress: progress)], at: Double(frame) / 120)
            let value = try #require(motion.values.first)
            #expect(value.height <= previousHeight + 1e-12)
            #expect(value.height >= -0.017 - 1e-12)
            #expect((0...1).contains(value.glow))
            #expect((0...1).contains(value.progress))
            previousHeight = value.height
        }
        #expect(abs(previousHeight + 0.017) < 1e-12)
        #expect(motion.isSettled)
    }

    @Test func lineAndHeldLetterSpringsChaseJumpyTargetsWithoutSnapping() throws {
        var motion = LyricsMotionState()
        motion.advance(toward: [.unsung, .unsung], at: 1)
        let targets = [
            LyricsMotionTargets.word(progress: 0.7),
            LyricsMotionTargets.letter(wordProgress: 0.7, index: 0, count: 4),
        ]
        motion.advance(toward: targets, at: 1)
        #expect(motion.values == [.unsung, .unsung])
        motion.advance(toward: targets, at: 1 + 1.0 / 120)
        let word = try #require(motion.values.first)
        #expect(word.scale > 0.96)
        #expect(word.scale < targets[0].scale)
        #expect(word.height < 0.01)
        #expect(word.height > targets[0].height)
        #expect(word.glow > 0)
        #expect(word.glow < targets[0].glow)
    }

    @Test func hiddenTimeDoesNotAdvanceSpringsAndResetReleasesTheLine() {
        var motion = LyricsMotionState()
        let targets = [LyricsMotionTargets.word(progress: 0.7)]
        motion.advance(toward: targets, at: 1)
        motion.advance(toward: targets, at: 1.1)
        let before = motion.values
        motion.pause()
        motion.advance(toward: targets, at: 100)
        #expect(motion.values == before)
        motion.advance(toward: targets, at: 99)
        #expect(motion.values == before)
        motion.reset()
        #expect(motion.values.isEmpty)
        #expect(motion.isSettled)
        motion.advance(toward: targets, at: 101)
        #expect(motion.values == [.unsung])
    }
}
