import CoreGraphics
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
        blend.update(to: prepared)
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
    private let first = UUID()
    private let second = UUID()
    private let third = UUID()
    private let duration = AmbientBlend<Palette>.duration

    @Test func aSceneThatSpreadsGrowsOutOfItsCardOverWhatWasThere() throws {
        var blend = AmbientBlend(scene: outgoing, song: first)
        #expect(blend.layers(at: 100) == nil)
        blend.transition(to: incoming, of: second, at: 100, spreadingFrom: card)
        #expect(blend.song == second)

        let begun = try #require(blend.layers(at: 100))
        #expect(begun.base.map(\.scene) == [outgoing])
        #expect(begun.base.map(\.weight) == [1])
        #expect(begun.ovals.map(\.scene) == [incoming])
        #expect(begun.ovals.map(\.origin) == [card])
        #expect(begun.ovals.map(\.fraction) == [0])
        #expect(abs((blend.layers(at: 100 + duration / 2)?.ovals.first?.fraction ?? 0) - 0.5) < 1e-9)
        #expect(blend.layers(at: 200)?.base.map(\.scene) == [incoming])
        #expect(blend.layers(at: 200)?.ovals.isEmpty == true)

        blend.finish()
        #expect(blend.layers(at: 200) == nil)
        #expect(blend.contributions(at: 200).map(\.scene) == [incoming])
    }

    @Test func aFadeWithNoCardSpreadsNothing() {
        var blend = AmbientBlend(scene: outgoing, song: first)
        blend.transition(to: incoming, of: second, at: 100)
        #expect(blend.layers(at: 100.5) == nil)
    }

    @Test func aSpreadKeepsGrowingWhenItsSceneIsCompleted() throws {
        // A song's colors and its cover's texture arrive a moment apart; each is a new scene.
        var blend = AmbientBlend(scene: outgoing, song: first)
        blend.transition(to: incoming, of: second, at: 100, spreadingFrom: card)
        blend.transition(to: later, of: second, at: 100.4, spreadingFrom: card)

        let layers = try #require(blend.layers(at: 100.6))
        #expect(layers.ovals.map(\.scene) == [later])
        #expect(layers.base.map(\.scene) == [outgoing])
        #expect(abs((layers.ovals.first?.fraction ?? 0) - 0.5) < 1e-9)
    }

    /// Skips that follow one another within a spread each grow their own: the second used to change the colors of the
    /// one still growing, so every other song came without it.
    @Test func eachQuickSkipSpreadsOverTheOneBefore() throws {
        var blend = AmbientBlend(scene: outgoing, song: first)
        blend.transition(to: incoming, of: second, at: 100, spreadingFrom: card)
        blend.transition(to: later, of: third, at: 100.6, spreadingFrom: card)
        #expect(blend.song == third)

        let layers = try #require(blend.layers(at: 100.9))
        #expect(layers.base.map(\.scene) == [outgoing])
        #expect(layers.ovals.map(\.scene) == [incoming, later])
        #expect(abs(layers.ovals[0].fraction - 0.75) < 1e-9)
        #expect(abs(layers.ovals[1].fraction - 0.25) < 1e-9)
        #expect(abs(blend.remaining(at: 100.9) - 0.9) < 1e-9)
        // The first has covered everything: only it is left under the second.
        let after = try #require(blend.layers(at: 101.5))
        #expect(after.base.map(\.scene) == [incoming])
        #expect(after.ovals.map(\.scene) == [later])
    }

    @Test func manyQuickSkipsDrawFewFields() throws {
        var blend = AmbientBlend(scene: outgoing, song: first)
        for skip in 0..<20 {
            let time = 100 + Double(skip) * 0.1
            blend.transition(
                to: Palette(red: Double(skip) / 20, green: 0, blue: 0), of: UUID(), at: time, spreadingFrom: card)
            let layers = try #require(blend.layers(at: time))
            #expect(layers.ovals.count <= AmbientBlend<Palette>.mostOvals)
            #expect(layers.base.count == 1)
            #expect(layers.ovals.last?.fraction == 0)
        }
    }

    @Test func goingBackReturnsTheFieldToItsCard() throws {
        var blend = AmbientBlend(scene: outgoing, song: first)
        blend.transition(to: incoming, of: second, at: 100, spreadingFrom: card)
        blend.finish()
        blend.rewind(to: outgoing, of: first, from: second, at: 200, into: card)
        #expect(blend.song == first)

        let begun = try #require(blend.layers(at: 200))
        #expect(begun.base.map(\.scene) == [outgoing])
        #expect(begun.ovals.map(\.scene) == [incoming])
        #expect(begun.ovals.map(\.fraction) == [1])
        // At an even pace from the first moment.
        #expect(abs((blend.layers(at: 200 + duration / 4)?.ovals.first?.grown ?? 0) - 0.75) < 1e-9)
        #expect(abs((blend.layers(at: 200 + duration / 2)?.ovals.first?.grown ?? 0) - 0.5) < 1e-9)
        // The earlier song's scene is completed under it, without a new fade.
        blend.transition(to: later, of: first, at: 200.1)
        #expect(blend.layers(at: 200.3)?.base.map(\.scene) == [later])
        #expect(blend.layers(at: 200.3)?.ovals.count == 1)
        #expect(blend.layers(at: 200 + duration + 0.01)?.ovals.isEmpty == true)
        blend.finish()
        #expect(blend.contributions(at: 300).map(\.scene) == [later])
    }

    @Test func goingBackDuringASpreadTurnsItRoundWhereItIs() throws {
        var blend = AmbientBlend(scene: outgoing, song: first)
        blend.transition(to: incoming, of: second, at: 100, spreadingFrom: card)
        blend.rewind(to: outgoing, of: first, from: second, at: 100.6, into: card)
        let turned = try #require(blend.layers(at: 100.6)?.ovals.first)
        #expect(abs(turned.fraction - 0.5) < 1e-9)
        #expect(abs((blend.layers(at: 100.9)?.ovals.first?.grown ?? 0) - (turned.grown - 0.25)) < 1e-9)
        #expect(blend.layers(at: 100.9)?.base.map(\.scene) == [outgoing])
        #expect(abs(blend.remaining(at: 100.9) - duration * (turned.grown - 0.25)) < 1e-9)
        let left = try #require(blend.layers(at: 100.9)?.ovals.first?.fraction)

        // And skipped again: it grows on from there.
        blend.transition(to: incoming, of: second, at: 100.9, spreadingFrom: card)
        let layers = try #require(blend.layers(at: 101.2))
        #expect(layers.ovals.map(\.scene) == [incoming])
        #expect(abs((layers.ovals.first?.fraction ?? 0) - (left + 0.25)) < 1e-9)
        #expect(blend.song == second)
    }

    /// Only the field that was there goes back into the card; the song passed over just colors what it uncovers.
    @Test func goingBackTwiceIsOneMovement() throws {
        var blend = AmbientBlend(scene: later, song: third)
        blend.rewind(to: incoming, of: second, from: third, at: 100, into: card)
        blend.rewind(to: outgoing, of: first, from: second, at: 100.3, into: card)
        #expect(blend.song == first)

        // Nothing jumps at the second press.
        let turned = try #require(blend.layers(at: 100.3))
        #expect(turned.base.map(\.scene) == [incoming, outgoing])
        #expect(turned.base.map(\.weight) == [1, 0])
        let layers = try #require(blend.layers(at: 100.6))
        #expect(layers.ovals.map(\.scene) == [later])
        #expect(abs(layers.ovals[0].grown - 0.5) < 1e-9)
        #expect(layers.base.map(\.scene) == [incoming, outgoing])
        // The color is there before the field is back in its card.
        #expect(blend.layers(at: 100.91)?.base.last?.weight == 1)
        #expect(blend.layers(at: 100.91)?.ovals.count == 1)
    }

    @Test func goingBackManySongsDrawsFewFields() throws {
        let scenes = (0..<9).map { Palette(red: Double($0) / 9, green: 0, blue: 0) }
        var blend = AmbientBlend(scene: scenes[0], song: third)
        var time = 100.0
        for scene in scenes.dropFirst() {
            blend.rewind(to: scene, of: UUID(), from: third, at: time, into: card)
            time += 0.12
            let layers = blend.layers(at: time)
            #expect((layers?.ovals.count ?? 0) <= 1)
            #expect((layers?.base ?? blend.contributions(at: time)).count <= 5)
            #expect(abs((layers?.base.reduce(0) { $0 + $1.weight } ?? 1) - 1) < 1e-9)
        }
        #expect(blend.layers(at: 200)?.base.filter { $0.weight > 0 }.map(\.scene) == [scenes[8]])
    }

    @Test func aFadeBegunThisInstantCanBeToldToSpread() throws {
        var blend = AmbientBlend(scene: outgoing, song: first)
        blend.transition(to: incoming, at: 100)
        blend.spreadFadeJustBegun(of: second, at: 100.01, from: card)
        #expect(blend.layers(at: 100.01)?.ovals.map(\.origin) == [card])
        #expect(blend.layers(at: 100.01)?.base.map(\.scene) == [outgoing])
        #expect(blend.song == second)

        // One long under way is left as it is.
        var old = AmbientBlend(scene: outgoing, song: first)
        old.transition(to: incoming, of: second, at: 100)
        old.spreadFadeJustBegun(of: second, at: 100.6, from: card)
        #expect(old.layers(at: 100.6) == nil)
    }

    @Test func aSpreadThatHasFinishedGrowingGivesWayToTheNextChange() throws {
        var blend = AmbientBlend(scene: outgoing, song: first)
        blend.transition(to: incoming, of: second, at: 100, spreadingFrom: card)
        blend.transition(to: later, of: third, at: 100 + duration + 0.1)
        #expect(blend.layers(at: 102) == nil)
        #expect(blend.contributions(at: 110).map(\.scene) == [incoming, later])
    }

    @Test func theAudioSetsThePaceOfTheNewestSpread() throws {
        var blend = AmbientBlend(scene: outgoing, song: first)
        blend.transition(to: incoming, of: second, at: 100, spreadingFrom: card)
        #expect(blend.layers(at: 105, progress: 0.4)?.ovals.map(\.fraction) == [0.4])
        #expect(abs(blend.contributions(at: 105, progress: 0.5).reduce(0) { $0 + $1.weight } - 1) < 1e-12)
    }
}
