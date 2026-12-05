import Foundation
import Testing

struct AmbientBlendTests {
    struct Sample: Sendable {
        let progress: Double
        let weight: Double
    }

    private struct Palette: Sendable, Equatable {
        let red: Double
        let green: Double
        let blue: Double
    }

    private let outgoing = Palette(red: 1, green: 0.2, blue: 0)
    private let incoming = Palette(red: 0, green: 0.4, blue: 1)

    @Test(arguments: [
        Sample(progress: -1.0, weight: 0.0),
        Sample(progress: 0.0, weight: 0.0),
        Sample(progress: 0.25, weight: 0.15625),
        Sample(progress: 0.5, weight: 0.5),
        Sample(progress: 0.75, weight: 0.84375),
        Sample(progress: 1.0, weight: 1.0),
        Sample(progress: 2.0, weight: 1.0),
    ])
    func paletteFollowsEasedAudioProgress(sample: Sample) {
        var blend = AmbientBlend(scene: outgoing)
        blend.transition(to: incoming, at: 100)
        let contributions = blend.contributions(at: 200, progress: sample.progress)
        let color = mixed(contributions)

        #expect(abs(color.red - (1 - sample.weight)) < 1e-12)
        #expect(abs(color.green - (0.2 + 0.2 * sample.weight)) < 1e-12)
        #expect(abs(color.blue - sample.weight) < 1e-12)
        #expect(abs(contributions.reduce(0) { $0 + $1.weight } - 1) < 1e-12)
        #expect(contributions.allSatisfy { (0...1).contains($0.weight) })
    }

    @Test func gaplessSongChangeKeepsTheExistingDuration() {
        var blend = AmbientBlend(scene: outgoing)
        blend.transition(to: incoming, at: 10)
        let halfway = mixed(blend.contributions(at: 10.6))
        #expect(abs(halfway.red - 0.5) < 1e-12)
        #expect(abs(halfway.blue - 0.5) < 1e-12)
        #expect(AmbientBlend<Palette>.duration == 1.2)
        #expect(blend.remaining(at: 11.2) < 1e-12)
        let finished = mixed(blend.contributions(at: 11.2))
        #expect(abs(finished.red) < 1e-12)
        #expect(abs(finished.blue - 1) < 1e-12)
    }

    @Test func lateArtworkDoesNotRestartTheAudioBlend() throws {
        var blend = AmbientBlend(scene: outgoing)
        blend.transition(to: incoming, at: 10)
        let prepared = Palette(red: 0.1, green: 0.3, blue: 0.9)
        blend.updateTarget(prepared)
        let contributions = blend.contributions(at: 15, progress: 0.5)
        let first = try #require(contributions.first)
        let last = try #require(contributions.last)
        #expect(first.scene.red == outgoing.red)
        #expect(first.weight == 0.5)
        #expect(last.scene.blue == prepared.blue)
        #expect(last.weight == 0.5)

        blend.finish()
        let finished = blend.contributions(at: 15, progress: 0.5)
        #expect(finished.count == 1)
        #expect(finished.first?.weight == 1)
        #expect(finished.first?.scene.blue == prepared.blue)
    }

    @Test func anInterruptedNormalFadeKeepsTheVisiblePalette() {
        var blend = AmbientBlend(scene: outgoing)
        blend.transition(to: incoming, at: 0)
        let before = mixed(blend.contributions(at: 0.4))
        blend.transition(to: Palette(red: 0.2, green: 1, blue: 0.2), at: 0.4)
        let after = mixed(blend.contributions(at: 0.4))
        #expect(abs(before.red - after.red) < 1e-12)
        #expect(abs(before.green - after.green) < 1e-12)
        #expect(abs(before.blue - after.blue) < 1e-12)
    }

    /// The cover and Up next, pressed back and forth: each scene is one drawing however often it comes round, and
    /// what shows never jumps. Every press used to add one more whole field to draw until the fades ran out.
    @Test func goingBackAndForthNeverStacksScenes() {
        var blend = AmbientBlend(scene: outgoing)
        for press in 0..<40 {
            let time = Double(press) * 0.3
            let before = mixed(blend.contributions(at: time))
            blend.transition(to: press.isMultiple(of: 2) ? incoming : outgoing, at: time)
            let contributions = blend.contributions(at: time)
            let after = mixed(contributions)
            #expect(contributions.count <= 2)
            #expect(abs(contributions.reduce(0) { $0 + $1.weight } - 1) < 1e-9)
            #expect(abs(before.red - after.red) < 1e-9)
            #expect(abs(before.blue - after.blue) < 1e-9)
        }
        // The last press went to `outgoing`; its fade ends there, in one drawing.
        let settled = blend.contributions(at: 39 * 0.3 + 1.2)
        #expect(settled.filter { $0.weight > 1e-9 }.count == 1)
        #expect(abs(mixed(settled).red - outgoing.red) < 1e-9)
    }

    @Test func aTransitionToWhereItAlreadyIsChangesNothing() {
        var still = AmbientBlend(scene: outgoing)
        still.transition(to: outgoing, at: 5)
        #expect(still.contributions(at: 5.3).count == 1)
        #expect(still.remaining(at: 5.3) == 0)

        var fading = AmbientBlend(scene: outgoing)
        fading.transition(to: incoming, at: 0)
        fading.transition(to: incoming, at: 0.6)
        #expect(abs(fading.remaining(at: 0.6) - 0.6) < 1e-12)
        #expect(abs(mixed(fading.contributions(at: 0.6)).blue - 0.5) < 1e-12)
    }

    @Test func renderSampleFreezesAndResumesWithoutAProgressJump() {
        let id = UUID()
        let playing = AmbientCrossfade(id: id, progress: 0, duration: 6, rate: 1, sampledAt: 100)
        #expect(playing.progress(at: 99) == 0)
        #expect(playing.progress(at: 103) == 0.5)
        #expect(playing.progress(at: 110) == 1)
        #expect(playing.isAdvancing)

        let paused = AmbientCrossfade(id: id, progress: 0.5, duration: 6, rate: 0, sampledAt: 103)
        #expect(paused.progress(at: 200) == 0.5)
        #expect(!paused.isAdvancing)
        let resumed = AmbientCrossfade(id: id, progress: paused.progress(at: 200), duration: 6, rate: 1, sampledAt: 200)
        #expect(resumed.progress(at: 200) == 0.5)
        #expect(resumed.progress(at: 203) == 1)
    }

    @Test func invalidProgressNeverCreatesInvalidWeights() {
        var blend = AmbientBlend(scene: outgoing)
        blend.transition(to: incoming, at: 0)
        for progress in [Double.nan, .infinity, -.infinity] {
            let contributions = blend.contributions(at: 1, progress: progress)
            #expect(contributions.allSatisfy { $0.weight.isFinite && (0...1).contains($0.weight) })
            #expect(contributions.reduce(0) { $0 + $1.weight } == 1)
        }
    }

    private func mixed(_ contributions: [AmbientBlend<Palette>.Contribution]) -> Palette {
        Palette(
            red: contributions.reduce(0) { $0 + $1.scene.red * $1.weight },
            green: contributions.reduce(0) { $0 + $1.scene.green * $1.weight },
            blue: contributions.reduce(0) { $0 + $1.scene.blue * $1.weight }
        )
    }

    private let card = CGRect(x: 14, y: 180, width: 374, height: 88)
    private let later = Palette(red: 0.5, green: 0.5, blue: 0.5)

    @Test func aSceneThatSpreadsGrowsOutOfItsCardOverWhatWasThere() throws {
        var blend = AmbientBlend(scene: outgoing)
        #expect(blend.spread(at: 100) == nil)
        blend.transition(to: incoming, at: 100, spreadingFrom: card)

        let begun = try #require(blend.spread(at: 100))
        #expect(begun.origin == card)
        #expect(begun.fraction == 0)
        #expect(begun.base.map(\.scene) == [outgoing])
        #expect(begun.base.map(\.weight) == [1])
        #expect(begun.incoming == incoming)
        #expect(abs((blend.spread(at: 100 + AmbientBlend<Palette>.duration / 2)?.fraction ?? 0) - 0.5) < 1e-9)
        #expect(blend.spread(at: 200)?.fraction == 1)

        blend.finish()
        #expect(blend.spread(at: 200) == nil)
        #expect(blend.contributions(at: 200).map(\.scene) == [incoming])
    }

    @Test func aFadeWithNoCardSpreadsNothing() {
        var blend = AmbientBlend(scene: outgoing)
        blend.transition(to: incoming, at: 100)
        #expect(blend.spread(at: 100.5) == nil)
    }

    @Test func aSpreadKeepsGrowingWhenItsSceneIsCompleted() throws {
        // A song's colors and its cover's texture arrive a moment apart; each is a new scene.
        var blend = AmbientBlend(scene: outgoing)
        blend.transition(to: incoming, at: 100, spreadingFrom: card)
        blend.transition(to: later, at: 100.3)
        blend.transition(to: later, at: 100.4, spreadingFrom: card)

        let spread = try #require(blend.spread(at: 100.6))
        #expect(spread.incoming == later)
        #expect(spread.base.map(\.scene) == [outgoing])
        #expect(abs(spread.fraction - 0.5) < 1e-9)
    }

    @Test func aFadeBegunThisInstantCanBeToldToSpread() throws {
        var blend = AmbientBlend(scene: outgoing)
        blend.transition(to: incoming, at: 100)
        blend.spreadFadeJustBegun(from: card, at: 100.01)
        #expect(blend.spread(at: 100.01)?.origin == card)

        // One long under way is left as it is.
        var old = AmbientBlend(scene: outgoing)
        old.transition(to: incoming, at: 100)
        old.spreadFadeJustBegun(from: card, at: 100.6)
        #expect(old.spread(at: 100.6) == nil)
    }

    @Test func aSpreadThatHasFinishedGrowingGivesWayToTheNextChange() throws {
        var blend = AmbientBlend(scene: outgoing)
        blend.transition(to: incoming, at: 100, spreadingFrom: card)
        blend.transition(to: later, at: 100 + AmbientBlend<Palette>.duration + 0.1)
        #expect(blend.spread(at: 102) == nil)
        #expect(blend.contributions(at: 110).map(\.scene) == [incoming, later])
    }
}
