import Foundation
import Testing

@testable import LyricsKit

struct LyricsWordSpacingTests {
    /// Lines as Jellyfin answers for a file with word times: each word trimmed, the line their sum.
    private func trimmed(_ lines: [[String]]) -> [LyricsParser.JellyfinLine] {
        lines.enumerated().map { index, words in
            var position = 0
            let cues = words.enumerated().map { place, word in
                defer { position += word.utf16.count }
                let start = Int64(index * 10 + place) * 10_000_000
                return LyricsParser.JellyfinCue(
                    position: position, endPosition: position + word.utf16.count, startTicks: start,
                    endTicks: start + 5_000_000)
            }
            return .init(text: words.joined(), startTicks: Int64(index) * 100_000_000, cues: cues)
        }
    }

    @Test func wordsAServerTrimmedGetTheirSpacesBack() {
        let lyrics = LyricsParser.jellyfin(
            lines: trimmed([
                ["(You", "know)", "you", "know", "it"], ["That's", "'ight,", "ha-", "ha"],
                ["It", "'s", "over", "now!"], ["L’", "amour", "toujours"], ["Junior", "M.", "A.", "F.", "is", "here"],
                ["Hey"],
            ]))
        #expect(
            lyrics.lines.map(\.text) == [
                "(You know) you know it", "That's 'ight, ha-ha", "It's over now!", "L’amour toujours",
                "Junior M.A.F. is here",
                "Hey",
            ])
        #expect(lyrics.lines[0].words.map(\.text) == ["(You ", "know) ", "you ", "know ", "it"])
        #expect(lyrics.lines[0].words.map(\.start) == [0, 1, 2, 3, 4])
        #expect(lyrics.timing == .word)
    }

    @Test func aSongWithSpacesKeepsItsSyllables() {
        let lines = [["Hal", "le", "lu", "jah "], ["Sing ", "it"], ["O", "ver ", "again"]]
        let lyrics = LyricsParser.jellyfin(lines: trimmed(lines))
        #expect(lyrics.lines.map(\.text) == ["Hallelujah ", "Sing it", "Over again"])
    }

    @Test func scriptsWithoutSpacesStayTogether() {
        let lyrics = LyricsParser.jellyfin(
            lines: trimmed([["君の", "名は", "Baby", "I"], ["เพลง", "รัก"], ["夢", "を", "見て"]]))
        #expect(lyrics.lines.map(\.text) == ["君の名はBaby I", "เพลงรัก", "夢を見て"])
    }

    @Test func piecesOfOneLetterAreNotTakenForWords() {
        let lines = [["사", "랑", "해"], ["보", "고", "싶", "어"], ["안", "녕"]]
        #expect(LyricsParser.jellyfin(lines: trimmed(lines)).lines.map(\.text) == ["사랑해", "보고싶어", "안녕"])
    }

    @Test func aFewWordsAloneSayNothing() {
        let lyrics = LyricsParser.jellyfin(lines: trimmed([["Hal", "lelujah"], ["Amen"]]))
        #expect(lyrics.lines.map(\.text) == ["Hallelujah", "Amen"])
    }

    @Test func theBrailleBlankIsASpace() {
        let lyrics = LyricsParser.jellyfin(lines: trimmed([["We\u{2800}", "bring\u{2800}", "it"]]))
        #expect(lyrics.lines[0].text == "We bring it")
        #expect(lyrics.lines[0].words.map(\.text) == ["We ", "bring ", "it"])
    }
}
