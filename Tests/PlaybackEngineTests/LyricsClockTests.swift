import Foundation
import PlaybackEngine
import Testing

struct LyricsClockTests {
    @Test func defaultClockTrustsSourceTimeAndStillCompensatesForTheOutputRoute() {
        var clock = LyricsClock(anchor: PlaybackTimingAnchor(position: 10, hostTime: 100, rate: 1, outputLatency: 0.2))
        #expect(abs(clock.position(at: 100) - 9.8) < 1e-9)
        #expect(abs(clock.position(at: 100.5) - 10.3) < 1e-9)
        clock.offset = 0.1
        #expect(abs(clock.position(at: 100.5) - 10.4) < 1e-9)
    }

    @Test func extrapolatesPastTheLatestSample() {
        let anchor = PlaybackTimingAnchor(position: 12, hostTime: 100, rate: 1)
        let clock = LyricsClock(anchor: anchor, perceptualLead: 0)

        #expect(anchor.position(at: 100.5) == 12.5)
        #expect(clock.position(at: 102) == 14)
        #expect(clock.position(at: 105) == 17)
    }

    @Test func listenerOffsetShiftsLyricsWithoutEasingDrift() {
        let anchor = PlaybackTimingAnchor(position: 12, hostTime: 100, rate: 1)
        var clock = LyricsClock(anchor: anchor, perceptualLead: 0)
        clock.offset = 0.4

        #expect(abs(clock.position(at: 102) - 14.4) < 1e-9)
        // A new render anchor on the same timeline isn't mistaken for drift because of the offset.
        clock.receive(
            PlaybackTimingAnchor(position: 14, hostTime: 102, rate: 1, timelineID: anchor.timelineID), at: 102)
        #expect(abs(clock.position(at: 102) - 14.4) < 1e-9)
        clock.offset = -0.3
        #expect(abs(clock.position(at: 103) - 14.7) < 1e-9)
    }

    @Test func scheduledStartDoesNotAdvanceEarly() {
        let anchor = PlaybackTimingAnchor(position: 12, hostTime: 100, rate: 1)
        #expect(anchor.position(at: 99.995) == 12)
        #expect(anchor.position(at: 100) == 12)
    }

    @Test func wordTimingAdvancesOnEveryDisplayFrameBetweenAnchors() {
        let clock = LyricsClock(
            anchor: PlaybackTimingAnchor(position: 12, hostTime: 100, rate: 1), perceptualLead: 0
        )
        var previous = clock.position(at: 100)
        for frame in 1...120 {
            let elapsed = Double(frame) / 120
            let position = clock.position(at: 100 + elapsed)
            #expect(position > previous)
            #expect(abs(position - (12 + elapsed)) < 1e-9)
            previous = position
        }
    }

    @Test(arguments: [-0.1, 0.1])
    func smallDriftEasesOverAQuarterSecond(drift: Double) {
        let initial = PlaybackTimingAnchor(position: 10, hostTime: 100, rate: 1)
        var clock = LyricsClock(anchor: initial, perceptualLead: 0)
        let correction = PlaybackTimingAnchor(
            position: 10.5 + drift, hostTime: 100.5, rate: 1, timelineID: initial.timelineID
        )
        clock.receive(correction, at: 100.5)

        #expect(abs(clock.position(at: 100.5) - 10.5) < 1e-9)
        #expect(abs(clock.position(at: 100.625) - (10.625 + drift / 2)) < 1e-9)
        #expect(abs(clock.position(at: 100.75) - (10.75 + drift)) < 1e-9)
        #expect(abs(clock.position(at: 102) - (12 + drift)) < 1e-9)
    }

    @Test func overlappingDriftCorrectionsStayContinuous() {
        let initial = PlaybackTimingAnchor(position: 10, hostTime: 100, rate: 1)
        var clock = LyricsClock(anchor: initial, perceptualLead: 0)
        clock.receive(
            PlaybackTimingAnchor(
                position: 10.6, hostTime: 100.5, rate: 1, timelineID: initial.timelineID
            ), at: 100.5)
        let before = clock.position(at: 100.625)
        clock.receive(
            PlaybackTimingAnchor(
                position: 10.7, hostTime: 100.625, rate: 1, timelineID: initial.timelineID
            ), at: 100.625)

        #expect(abs(clock.position(at: 100.625) - before) < 1e-9)
        #expect(abs(clock.position(at: 100.875) - 10.95) < 1e-9)
    }

    @Test(arguments: [-2.0, -0.15, 0.15, 2.0])
    func largerCorrectionsJumpImmediately(drift: Double) {
        let initial = PlaybackTimingAnchor(position: 10, hostTime: 100, rate: 1)
        var clock = LyricsClock(anchor: initial, perceptualLead: 0)
        clock.receive(
            PlaybackTimingAnchor(
                position: 10.5 + drift, hostTime: 100.5, rate: 1, timelineID: initial.timelineID
            ), at: 100.5)

        #expect(abs(clock.position(at: 100.5) - (10.5 + drift)) < 1e-9)
    }

    @Test(arguments: [-0.149, 0.149])
    func driftCorrectionKeepsTheWordSweepMovingForward(drift: Double) {
        let initial = PlaybackTimingAnchor(position: 10, hostTime: 100, rate: 1)
        var clock = LyricsClock(anchor: initial, perceptualLead: 0)
        clock.receive(
            PlaybackTimingAnchor(
                position: 10.5 + drift, hostTime: 100.5, rate: 1, timelineID: initial.timelineID
            ), at: 100.5)
        var previous = clock.position(at: 100.5)
        for frame in 1...30 {
            let position = clock.position(at: 100.5 + Double(frame) / 120)
            #expect(position > previous)
            previous = position
        }
    }

    @Test func evenASmallExplicitSeekJumpsImmediately() {
        let initial = PlaybackTimingAnchor(position: 10, hostTime: 100, rate: 1)
        var clock = LyricsClock(anchor: initial, perceptualLead: 0)
        clock.receive(PlaybackTimingAnchor(position: 10.54, hostTime: 100.5, rate: 1), at: 100.5)

        #expect(abs(clock.position(at: 100.5) - 10.54) < 1e-9)
        #expect(abs(clock.position(at: 100.6) - 10.64) < 1e-9)
    }

    @Test func pausingClearsDriftAndFreezesAtTheRenderedPosition() {
        let initial = PlaybackTimingAnchor(position: 10, hostTime: 100, rate: 1, outputLatency: 0.2)
        var clock = LyricsClock(anchor: initial)
        clock.receive(
            PlaybackTimingAnchor(
                position: 10.6, hostTime: 100.5, rate: 1, outputLatency: 0.2, timelineID: initial.timelineID
            ), at: 100.5)
        clock.receive(
            PlaybackTimingAnchor(
                position: 10.65, hostTime: 100.6, rate: 0, outputLatency: 0.2, timelineID: initial.timelineID
            ), at: 100.6)

        #expect(abs(clock.position(at: 100.6) - 10.45) < 1e-9)
        #expect(abs(clock.position(at: 110) - 10.45) < 1e-9)
    }

    @Test func bufferingAndResumeUseTheNewRateImmediately() {
        let initial = PlaybackTimingAnchor(position: 10, hostTime: 100, rate: 1)
        var clock = LyricsClock(anchor: initial, perceptualLead: 0)
        clock.receive(
            PlaybackTimingAnchor(
                position: 10.5, hostTime: 100.5, rate: 0, timelineID: initial.timelineID
            ), at: 100.5)
        #expect(clock.position(at: 110) == 10.5)

        clock.receive(
            PlaybackTimingAnchor(
                position: 10.5, hostTime: 110, rate: 1, timelineID: initial.timelineID
            ), at: 110)
        #expect(clock.position(at: 111) == 11.5)
    }

    @Test func rateChangesUseTheNewRateImmediately() {
        let initial = PlaybackTimingAnchor(position: 10, hostTime: 100, rate: 1)
        var clock = LyricsClock(anchor: initial, perceptualLead: 0)
        clock.receive(
            PlaybackTimingAnchor(
                position: 10.5, hostTime: 100.5, rate: 2, timelineID: initial.timelineID
            ), at: 100.5)

        #expect(clock.position(at: 101) == 11.5)
    }

    @Test(arguments: [0.005, 0.02, 0.2, 2.0])
    func subtractsTheEntireReportedRouteLatency(latency: TimeInterval) {
        let clock = LyricsClock(
            anchor: PlaybackTimingAnchor(position: 12, hostTime: 100, rate: 1, outputLatency: latency),
            perceptualLead: 0
        )
        #expect(abs(clock.position(at: 101) - (13 - latency)) < 1e-9)
    }

    @Test func addsAnExplicitPerceptualLead() {
        let clock = LyricsClock(
            anchor: PlaybackTimingAnchor(position: 12, hostTime: 100, rate: 1, outputLatency: 0.2), perceptualLead: 0.06
        )
        #expect(abs(clock.position(at: 101) - 12.86) < 1e-9)
    }

    @Test func routeChangePreservesAirPlayLatencyWithoutACap() {
        let initial = PlaybackTimingAnchor(position: 12, hostTime: 100, rate: 1, outputLatency: 0.02)
        var clock = LyricsClock(anchor: initial)
        clock.receive(
            PlaybackTimingAnchor(
                position: 12.5, hostTime: 100.5, rate: 1, outputLatency: 2, timelineID: initial.timelineID
            ), at: 100.5)

        #expect(abs(clock.position(at: 100.5) - 10.5) < 1e-9)
        #expect(abs(clock.position(at: 101) - 11) < 1e-9)
    }

    @Test func songChangesResetAnOutstandingCorrection() {
        let initial = PlaybackTimingAnchor(position: 10, hostTime: 100, rate: 1)
        var clock = LyricsClock(anchor: initial)
        clock.receive(
            PlaybackTimingAnchor(
                position: 10.6, hostTime: 100.5, rate: 1, timelineID: initial.timelineID
            ), at: 100.5)
        clock.receive(PlaybackTimingAnchor(position: 0, hostTime: 100.6, rate: 0, outputLatency: 0.2), at: 100.6)

        #expect(clock.position(at: 100.6) == 0)
        #expect(clock.position(at: 200) == 0)
    }

    @Test func delayedDeliveryExtrapolatesFromRenderTime() {
        let anchor = PlaybackTimingAnchor(position: 12, hostTime: 100, rate: 1, outputLatency: 0.2)
        var clock = LyricsClock(perceptualLead: 0)
        clock.receive(anchor, at: 100.4)

        #expect(abs(clock.position(at: 100.4) - 12.2) < 1e-9)
        #expect(abs(clock.position(at: 101) - 12.8) < 1e-9)
    }

    @Test func wordTapSkimSweepsUpToTheHeardPositionAndMeetsItAtPlaybackSpeed() throws {
        var clock = LyricsClock(anchor: PlaybackTimingAnchor(position: 20, hostTime: 100, rate: 1), perceptualLead: 0)
        let skim = try #require(LyricsSkim(from: 15, to: 20, at: 100))
        clock.skim = skim

        #expect(abs(skim.duration - 0.4) < 1e-12)
        #expect(clock.position(at: 100) == 15)
        var previous = clock.position(at: 100)
        for frame in 1...48 {
            let position = clock.position(at: 100 + Double(frame) / 120)
            #expect(position > previous)
            previous = position
        }
        #expect(abs(clock.position(at: 100.4) - 20.4) < 1e-9)
        let finalSpeed = (clock.position(at: 100.4) - clock.position(at: 100.4 - 1.0 / 120)) * 120
        #expect(abs(finalSpeed - 1) < 0.05)
    }

    @Test func skimRunsOnlyForwardAndOnlyForItsDuration() throws {
        #expect(LyricsSkim(from: 20, to: 15, at: 100) == nil)
        #expect(LyricsSkim(from: 20, to: 20, at: 100) == nil)
        #expect(try #require(LyricsSkim(from: 10, to: 10.5, at: 0)).duration == 0.25)
        #expect(try #require(LyricsSkim(from: 0, to: 60, at: 0)).duration == 0.6)

        let skim = try #require(LyricsSkim(from: 10, to: 14, at: 100))
        #expect(skim.isActive(at: 100.3))
        #expect(!skim.isActive(at: 100.33))
        #expect(skim.position(14.7, at: 100.7) == 14.7)
        // A later seek behind the sweep shows at once.
        #expect(skim.position(9, at: 100.1) == 9)
    }
}
