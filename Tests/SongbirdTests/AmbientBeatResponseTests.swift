import Foundation
import PlaybackEngine
import Testing

struct AmbientBeatResponseTests {
    private static let frame = 1 / 30.0

    @Test func withoutLevelsTheFieldKeepsItsUsualMotion() {
        let beat = AmbientBeatResponse()
        for index in 0...300 {
            beat.advance(nil, at: 10 + Double(index) * Self.frame, motionSpeed: 1)
        }
        #expect(beat.swell == 0)
        #expect(abs(beat.phaseOffset) < 1e-9)
    }

    @Test func aHitSwellsWithinBoundsAndSettles() {
        let beat = AmbientBeatResponse()
        var previous = 0.0
        var peak = 0.0
        var largestStep = 0.0
        for index in 0...45 {
            let time = Double(index) * Self.frame
            let pulse = Double(AudioLevels.pulse(secondsAfterHit: time - 0.2))
            beat.advance(AmbientLevels(loudness: 0.8, bass: 0, pulse: pulse), at: time, motionSpeed: 1)
            largestStep = max(largestStep, abs(beat.swell - previous))
            previous = beat.swell
            peak = max(peak, beat.swell)
        }
        #expect(peak > 0.4 && peak <= 1)
        // Two or more frames to the top: a swell, not a flash.
        #expect(largestStep < 0.5)
        #expect(beat.swell < 0.01)
    }

    @Test func loudPassagesDriftLivelierAndQuietOnesCalmer() {
        let loud = AmbientBeatResponse()
        let quiet = AmbientBeatResponse()
        var loudAtTwenty = 0.0
        var quietAtTwenty = 0.0
        for index in 0...900 {
            let time = Double(index) * Self.frame
            loud.advance(AmbientLevels(loudness: 1, bass: 0, pulse: 0), at: time, motionSpeed: 1)
            quiet.advance(AmbientLevels(loudness: 0, bass: 0, pulse: 0), at: time, motionSpeed: 1)
            if index == 600 {
                loudAtTwenty = loud.phaseOffset
                quietAtTwenty = quiet.phaseOffset
            }
        }
        // Settled, the field runs at 1.5x when loud and 0.75x when quiet.
        #expect(abs((loud.phaseOffset - loudAtTwenty) / 10 - (AmbientBeatResponse.loudSpeed - 1)) < 0.01)
        #expect(abs((quiet.phaseOffset - quietAtTwenty) / 10 - (AmbientBeatResponse.quietSpeed - 1)) < 0.01)

        // A paused field doesn't drift, however loud the last audio was.
        let paused = loud.phaseOffset
        for index in 901...960 {
            loud.advance(AmbientLevels(loudness: 1, bass: 0, pulse: 0), at: Double(index) * Self.frame, motionSpeed: 0)
        }
        #expect(loud.phaseOffset == paused)
    }

    // MARK: Colors that move with the beat

    /// Kicks every half second for `count` beats from `start`, at 30 frames a second.
    private static func kicks(
        _ beat: AmbientBeatResponse, count: Int, from start: TimeInterval = 0, loudness: Double = 0.8,
        each: (TimeInterval) -> Void = { _ in }
    ) -> TimeInterval {
        let end = start + Double(count) * 0.5
        var time = start
        while time < end {
            let sinceKick = (time - start).truncatingRemainder(dividingBy: 0.5)
            let pulse = Double(AudioLevels.pulse(secondsAfterHit: sinceKick))
            beat.advance(AmbientLevels(loudness: loudness, bass: 0, pulse: pulse), at: time, motionSpeed: 1)
            each(time)
            time += frame
        }
        return time
    }

    @Test func everyFourthHitHandsTheLeadOnThroughBothCloudsAndTheBase() {
        let beat = AmbientBeatResponse()
        #expect(beat.lead == 1)
        var time = Self.kicks(beat, count: 3)
        #expect(beat.lead == 1 && beat.hits == 3)
        time = Self.kicks(beat, count: 1, from: time)
        #expect(beat.lead == 2 && beat.hits == 0)
        time = Self.kicks(beat, count: 4, from: time)
        #expect(beat.lead == 0)
        _ = Self.kicks(beat, count: 4, from: time)
        // Round again, and the dark patch never leads.
        #expect(beat.lead == 1)
        #expect(!AmbientBeatResponse.leadOrder.contains(3))
    }

    @Test func aLongKickOrAPulseWaveringAtTheEdgeIsOneHit() {
        let held = AmbientBeatResponse()
        for index in 0...90 {
            held.advance(
                AmbientLevels(loudness: 0.8, bass: 0, pulse: 1), at: Double(index) * Self.frame, motionSpeed: 1)
        }
        #expect(held.hits == 1)

        let wavering = AmbientBeatResponse()
        for index in 0...90 {
            let pulse = index % 2 == 0 ? 0.55 : 0.45
            wavering.advance(
                AmbientLevels(loudness: 0.8, bass: 0, pulse: pulse), at: Double(index) * Self.frame, motionSpeed: 1)
        }
        #expect(wavering.hits == 1)
    }

    @Test func theLeadingCloudGrowsAndAtTheBasesTurnEveryCloudDrawsBack() {
        let beat = AmbientBeatResponse()
        var time = Self.kicks(beat, count: 3)
        // Settled on the first cloud's lead.
        for index in 0...60 {
            beat.advance(
                AmbientLevels(loudness: 0.8, bass: 0, pulse: 0), at: time + Double(index) * Self.frame, motionSpeed: 1)
        }
        time += 61 * Self.frame
        #expect(abs(beat.emphasis[1] - 1) < 0.05)
        #expect(
            beat.emphasis[0].magnitude < 0.05 && beat.emphasis[2].magnitude < 0.05 && beat.emphasis[3].magnitude < 0.05)

        // The fourth hit hands the lead to the second cloud, four more to the base.
        time = Self.kicks(beat, count: 5, from: time)
        #expect(beat.lead == 0)
        for index in 0...60 {
            beat.advance(
                AmbientLevels(loudness: 0.8, bass: 0, pulse: 0), at: time + Double(index) * Self.frame, motionSpeed: 1)
        }
        #expect(abs(beat.emphasis[0] - 1) < 0.05)
        for index in 1...3 { #expect(abs(beat.emphasis[index] + 0.5) < 0.05) }
    }

    @Test func aChangeOfLeadEasesInsteadOfJumping() {
        let beat = AmbientBeatResponse()
        var previous = beat.emphasis
        var largestStep = 0.0
        _ = Self.kicks(beat, count: 24) { _ in
            for (now, before) in zip(beat.emphasis, previous) { largestStep = max(largestStep, abs(now - before)) }
            previous = beat.emphasis
        }
        // About a twentieth of the way per frame at 30 frames a second: a change takes more than half a second.
        #expect(largestStep < 0.1)
        #expect(largestStep > 0.01)
    }

    @Test func comingBackAfterALongGapDoesNotJump() {
        let beat = AmbientBeatResponse()
        // The fourth hit has just handed the lead on, so the clouds are mid-change.
        let time = Self.kicks(beat, count: 4)
        let before = (emphasis: beat.emphasis, saturation: beat.saturation)
        // Now Playing closed for a minute, then opened again: one frame later the field has moved on a little only.
        beat.advance(AmbientLevels(loudness: 0, bass: 0, pulse: 0), at: time + 60, motionSpeed: 1)
        for (now, earlier) in zip(beat.emphasis, before.emphasis) { #expect(abs(now - earlier) < 0.2) }
        #expect(abs(beat.saturation - before.saturation) < 0.05)
    }

    @Test func withNothingToFollowTheColorsReturnToHowTheyAreDrawn() {
        let beat = AmbientBeatResponse()
        let time = Self.kicks(beat, count: 6, loudness: 1)
        #expect(beat.saturation > 1.05)
        for index in 0...120 {
            beat.advance(nil, at: time + Double(index) * Self.frame, motionSpeed: 1)
        }
        for share in beat.emphasis { #expect(share.magnitude < 0.01) }
        #expect(abs(beat.saturation - 1) < 0.01)
        #expect(beat.swell < 1e-6)
    }

    @Test func colorsDeepenWhenLoudAndSoftenWhenQuietWithinBounds() {
        #expect(abs(AmbientBeatResponse.saturation(at: AmbientBeatResponse.neutralLoudness) - 1) < 1e-9)
        #expect(abs(AmbientBeatResponse.saturation(at: 1) - AmbientBeatResponse.loudSaturation) < 1e-9)
        #expect(abs(AmbientBeatResponse.saturation(at: 0) - AmbientBeatResponse.quietSaturation) < 1e-9)

        let beat = AmbientBeatResponse()
        var low = 2.0
        var high = 0.0
        var state: UInt32 = 0x5EED_1234
        for index in 0...1_800 {
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            // Loudness jumping anywhere, every frame, for a minute.
            let loudness = Double(state % 1_000) / 999
            beat.advance(
                AmbientLevels(loudness: loudness, bass: 0, pulse: 0), at: Double(index) * Self.frame, motionSpeed: 1)
            low = min(low, beat.saturation)
            high = max(high, beat.saturation)
        }
        #expect(low >= AmbientBeatResponse.quietSaturation - 1e-9)
        #expect(high <= AmbientBeatResponse.loudSaturation + 1e-9)

        let loud = AmbientBeatResponse()
        let quiet = AmbientBeatResponse()
        for index in 0...600 {
            let time = Double(index) * Self.frame
            loud.advance(AmbientLevels(loudness: 1, bass: 0, pulse: 0), at: time, motionSpeed: 1)
            quiet.advance(AmbientLevels(loudness: 0, bass: 0, pulse: 0), at: time, motionSpeed: 1)
        }
        #expect(loud.saturation > 1.12)
        #expect(quiet.saturation < 0.9)
    }

    @Test func eachWayShowsOnlyItsOwnChange() {
        let beat = AmbientBeatResponse()
        var peakTint = 0.0
        _ = Self.kicks(beat, count: 6, loudness: 1) { _ in
            peakTint = max(peakTint, beat.look(colors: .flash).tint)
        }
        let still = beat.look(colors: .still)
        #expect(still.emphasis.isEmpty && still.saturation == 1 && still.tint == 0)
        #expect(still.swell == beat.swell)
        let turns = beat.look(colors: .turns)
        #expect(turns.emphasis == beat.emphasis && turns.saturation == 1 && turns.tint == 0)
        let richer = beat.look(colors: .richer)
        #expect(richer.emphasis.isEmpty && richer.saturation == beat.saturation && richer.tint == 0)
        let both = beat.look(colors: .turnsAndRicher)
        #expect(both.emphasis == beat.emphasis && both.saturation == beat.saturation)
        #expect(peakTint > 0.15 && peakTint <= AmbientBeatResponse.strongestTint)
        #expect(beat.look(colors: .flash).emphasis.isEmpty)
    }

    @Test func cloudSizesStayWithinBoundsAtEveryShare() {
        for swell in stride(from: 0.0, through: 1, by: 0.25) {
            for share in stride(from: -1.0, through: 1, by: 0.25) {
                let look = AmbientBeatLook(swell: swell, emphasis: [0, share, share, share])
                let scale = look.scale(of: 1)
                #expect(scale >= 1 - AmbientBeatResponse.leadGrowth - 1e-9)
                #expect(scale <= (1 + 2 * AmbientBeatResponse.swellScale) * (1 + AmbientBeatResponse.leadGrowth) + 1e-9)
            }
        }
        // A part the look has no share for (a texture with fewer patches) is as drawn.
        #expect(AmbientBeatLook(swell: 0, emphasis: [1]).scale(of: 3) == 1)
        #expect(AmbientBeatLook.still.scale(of: 2) == 1)
    }

    @Test func motionSpeedMatchesThePhaseItEases() {
        var motion = AmbientMotion()
        motion.setRunning(true, at: 100)
        for time in stride(from: 100.0, through: 102, by: 0.1) {
            let derivative = (motion.phase(at: time + 1e-5) - motion.phase(at: time - 1e-5)) / 2e-5
            #expect(abs(motion.speed(at: time) - derivative) < 1e-4)
        }
        #expect(motion.speed(at: 99) == 0)
        #expect(motion.speed(at: 103) == 1)
    }
}
