import Foundation
import LyricsKit
import Testing

struct LyricsPictureLineTests {
    private func line(
        _ index: Int, _ text: String, start: TimeInterval? = nil, part: LyricLine.Part = .lead, singer: String? = nil
    ) -> LyricLine {
        LyricLine(id: index, start: start, end: start.map { $0 + 2 }, text: text, part: part, singer: singer)
    }

    private func lines(_ lines: [LyricLine], timing: Lyrics.Timing = .plain) -> [LyricsPictureLine] {
        LyricsPictureLine.lines(of: Lyrics(timing: timing, lines: lines))
    }

    @Test func emptyLinesAndNotesSeparateStanzas() {
        let picked = lines([
            line(0, "♪"), line(1, "Paper boats along the curb"), line(2, ""), line(3, "Two moons over Ohio"),
            line(4, "♪ ♪"), line(5, "One for you"), line(6, "One for me"),
        ])
        #expect(picked.map(\.id) == [1, 3, 5, 6])
        #expect(picked.map(\.startsStanza) == [false, true, true, false])
    }

    @Test func aLongBreakInTheSingingSeparatesStanzas() {
        let picked = lines(
            [line(0, "One for you", start: 1), line(1, "One for me", start: 4), line(2, "Two moons", start: 30)],
            timing: .line)
        #expect(picked.map(\.startsStanza) == [false, false, true])
    }

    @Test func backgroundVocalsGoWithTheirLine() {
        let picked = lines([
            line(0, "Two moons over Ohio"), line(1, "(over Ohio)", part: .background), line(2, "One for you"),
        ])
        #expect(picked.map { $0.parts.map(\.text) } == [["Two moons over Ohio", "(over Ohio)"], ["One for you"]])
    }

    @Test func spacesAndLineBreaksInsideALineAreOneSpace() {
        #expect(lines([line(0, "  Two  moons\nover Ohio ")]).first?.lead.text == "Two moons over Ohio")
    }

    @Test func theVoicesOfADuetTakeSides() {
        let picked = lines([
            line(0, "Meet me", singer: "Juno Reyes"), line(1, "I'll be there", singer: "Ada Mirren"),
            line(2, "Both of us"), line(3, "Bring the map", singer: "Juno Reyes"),
        ])
        #expect(picked.map(\.isTrailing) == [false, true, true, false])
    }

    @Test(arguments: ["v1", "Voice 2", " 3 ", "", nil] as [String?])
    func aNumberedVoiceHasNoName(_ singer: String?) {
        #expect(LyricsVoiceSides.name(of: singer) == nil)
    }

    @Test func aHeldLineIsFoundAmongTheOnesToPick() {
        let picked = lines([
            line(0, "Meet me"), line(1, "(meet me)", part: .background), line(2, ""), line(3, "Two moons"),
            line(4, "♪"),
        ])
        #expect((0...4).map { LyricsPictureLine.position(of: $0, in: picked) } == [0, 0, 1, 1, 1])
    }

    @Test func theMenuStartsWithTheLineBeingSung() {
        let lyrics = Lyrics(
            timing: .line, lines: [line(0, "Meet me", start: 5), line(1, "", start: 8), line(2, "Two moons", start: 9)])
        let picked = LyricsPictureLine.lines(of: lyrics)
        #expect([0, 6, 8.5, 60].map { LyricsPictureLine.position(at: $0, of: lyrics, in: picked) } == [0, 0, 0, 1])
        let plain = Lyrics(timing: .plain, lines: [line(0, "Meet me")])
        #expect(LyricsPictureLine.position(at: 5, of: plain, in: LyricsPictureLine.lines(of: plain)) == nil)
    }

    @Test func aTranslationStandsWithTheLineItBelongsTo() {
        let picked = lines([line(0, ""), line(1, "Zwei Monde"), line(2, "(zwei)", part: .background)])
        let translated = picked[0].translated(by: [1: "Two moons", 2: "(two)"])
        #expect(translated.parts.map(\.translation) == ["Two moons", "(two)"])
    }
}
