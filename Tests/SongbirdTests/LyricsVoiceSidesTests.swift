import LyricsKit
import Testing

struct LyricsVoiceSidesTests {
    private func sides(_ singers: [String?]) -> [Bool] {
        var sides = LyricsVoiceSides()
        return singers.map { sides.isTrailing(for: $0) }
    }

    private func areSeveral(_ singers: [String?]) -> Bool {
        LyricsVoiceSides.areSeveral(
            in: Lyrics(
                timing: .plain,
                lines: singers.enumerated().map { LyricLine(id: $0, start: nil, end: nil, text: "La", singer: $1) }))
    }

    @Test func aChorusNamedInTheSingersPlaceStaysWithTheSinger() {
        #expect(sides(["Juno Reyes", "Chorus", nil, "Juno Reyes", "Chorus"]) == [false, false, false, false, false])
    }

    @Test func aChorusDoesNotCountAsAVoiceOfADuet() {
        #expect(sides(["Juno Reyes", "Chorus", "Ada Mirren", "Chorus"]) == [false, false, true, false])
    }

    @Test(arguments: ["Chorus", "chorus 2", "[Verse 1]", "Pre-Chorus", "Bridge", "Interlude", " Outro "])
    func aPartOfTheSongIsNoName(_ part: String) {
        #expect(LyricsVoiceSides.name(of: part) == nil)
        #expect(!areSeveral(["Juno Reyes", part]))
    }

    @Test(arguments: ["The Chorus Girls", "Versed", "Bridget Moss", "Introvert"])
    func aSingerWhoseNameHoldsSuchAWordKeepsIt(_ singer: String) {
        #expect(LyricsVoiceSides.name(of: singer) == singer)
        #expect(areSeveral(["Juno Reyes", singer]))
    }

    @Test func oneSingerIsNotSeveral() {
        #expect(!areSeveral(["Juno Reyes", nil, "Juno Reyes"]))
        #expect(areSeveral(["v1", "v2"]))
    }
}
