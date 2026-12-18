import Testing

struct LyricsSweepGovernorTests {
    @Test func onTimeFramesAdvanceEveryFrame() {
        var governor = LyricsSweepGovernor()
        let advanced = (0..<300).filter { _ in governor.shouldAdvance(frameWasLate: false) }

        #expect(advanced.count == 300)
        #expect(governor.interval == 1)
    }

    @Test func lateFramesHalveTheSweepRateDownToEveryFourthFrame() {
        var governor = LyricsSweepGovernor()
        for _ in 0..<LyricsSweepGovernor.window { _ = governor.shouldAdvance(frameWasLate: true) }
        #expect(governor.interval == 2)

        for _ in 0..<(LyricsSweepGovernor.window * 5) { _ = governor.shouldAdvance(frameWasLate: true) }
        #expect(governor.interval == LyricsSweepGovernor.slowestInterval)
        let advanced = (0..<40).filter { _ in governor.shouldAdvance(frameWasLate: true) }
        #expect(advanced.count == 10)
    }

    @Test func aFewLateFramesKeepTheFullRate() {
        var governor = LyricsSweepGovernor()
        for frame in 0..<(LyricsSweepGovernor.window * 10) {
            _ = governor.shouldAdvance(
                frameWasLate: frame % LyricsSweepGovernor.window < LyricsSweepGovernor.lateFramesToSlow - 1)
        }

        #expect(governor.interval == 1)
    }

    @Test func cleanWindowsStepBackUpOneStepAtATime() {
        var governor = LyricsSweepGovernor()
        for _ in 0..<(LyricsSweepGovernor.window * 2) { _ = governor.shouldAdvance(frameWasLate: true) }
        #expect(governor.interval == 4)

        let cleanFrames = LyricsSweepGovernor.window * LyricsSweepGovernor.cleanWindowsToSpeedUp
        for _ in 0..<cleanFrames { _ = governor.shouldAdvance(frameWasLate: false) }
        #expect(governor.interval == 2)
        for _ in 0..<cleanFrames { _ = governor.shouldAdvance(frameWasLate: false) }
        #expect(governor.interval == 1)
    }

    @Test func aLateFrameResetsTheWaitBeforeSpeedingUp() {
        var governor = LyricsSweepGovernor()
        for _ in 0..<LyricsSweepGovernor.window { _ = governor.shouldAdvance(frameWasLate: true) }
        let window = LyricsSweepGovernor.window
        for _ in 0..<(window * (LyricsSweepGovernor.cleanWindowsToSpeedUp - 1)) {
            _ = governor.shouldAdvance(frameWasLate: false)
        }
        _ = governor.shouldAdvance(frameWasLate: true)
        for _ in 0..<(window * 2) { _ = governor.shouldAdvance(frameWasLate: false) }

        #expect(governor.interval == 2)
    }
}
