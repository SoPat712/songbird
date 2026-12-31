import Foundation
import Testing

@testable import LyricsKit

/// Every word in these files is invented.
struct LyricsfileReaderTests {
    private func read(_ text: String, length: TimeInterval = 60) -> Lyrics? {
        LyricsParser.lyricsfile(text, length: length, sourceName: "LRCLIB")
    }

    /// A file of one line with these words, in the shape LRCLIB sends.
    private func file(line: String = "text: blue kettle", words: String) -> String {
        """
        version: '1.0'
        lines:
        - \(line)
          start_ms: 1000
          end_ms: 3000
          words:
        \(words)
        """
    }

    @Test func readsTheTimeOfEveryWord() throws {
        let lyrics = try #require(
            read(
                """
                version: '1.0'
                metadata:
                  title: 'Kettle: a song'
                  artist: Nobody & Sons
                  duration_ms: 60000
                  instrumental: false
                lines:
                - text: blue kettle hums
                  start_ms: 1000
                  end_ms: 2600
                  words:
                  - text: 'blue '
                    start_ms: 1000
                    end_ms: 1400
                  - text: 'kettle '
                    start_ms: 1400
                  - text: hums
                    start_ms: 2100
                    end_ms: 2600
                - text: ''
                  start_ms: 3000
                - text: "it's \\"warm\\""
                  start_ms: 5000
                  words:
                  - text: "it's "
                    start_ms: 5000
                  - text: "\\"warm\\""
                    start_ms: 5500
                plain: |-
                  blue kettle hums
                  it's "warm"
                """))
        #expect(lyrics.timing == .word)
        #expect(lyrics.sourceName == "LRCLIB")
        let sung = lyrics.lines.filter { !$0.words.isEmpty }
        #expect(sung.map(\.text) == ["blue kettle hums", "it's \"warm\""])
        #expect(sung[0].words.map(\.text) == ["blue ", "kettle ", "hums"])
        #expect(sung[0].words.map(\.start) == [1, 1.4, 2.1])
        #expect(sung[1].words.map(\.text) == ["it's ", "\"warm\""])
    }

    /// Their site writes lists further in than their API's converter does, and the words before the line's own times.
    @Test func readsTheOtherIndentAndOrder() throws {
        let lyrics = try #require(
            read(
                """
                version: "1.0"
                lines:
                  - words:
                      - start_ms: 1000
                        text: "blue "
                      - start_ms: 1500
                        text: "kettle"
                    end_ms: 2000
                    start_ms: 1000
                    text: "blue kettle"
                """))
        #expect(lyrics.lines.first?.words.map(\.text) == ["blue ", "kettle"])
    }

    @Test func readsTheSameFileAsJSON() throws {
        let lyrics = try #require(
            read(
                #"{"version":"1.0","metadata":{"title":"x"},"lines":[{"text":"blue kettle","start_ms":1000,"words":[{"text":"blue ","start_ms":1000},{"text":"kettle","start_ms":1500}]}]}"#
            ))
        #expect(lyrics.lines.first?.words.map(\.start) == [1, 1.5])
    }

    @Test func syllablesAndLanguagesWithoutSpacesStayTogether() throws {
        let syllables = try #require(
            read(
                file(
                    line: "text: Tou-lou moka",
                    words: """
                          - text: Tou-
                            start_ms: 1000
                          - text: 'lou '
                            start_ms: 1300
                          - text: mo
                            start_ms: 1600
                          - text: ka
                            start_ms: 1900
                        """)))
        #expect(syllables.lines[0].words.map(\.text) == ["Tou-", "lou ", "mo", "ka"])

        let japanese = try #require(
            read(
                file(
                    line: "text: 青いやかん",
                    words: """
                          - text: 青い
                            start_ms: 1000
                          - text: やかん
                            start_ms: 1500
                        """)))
        #expect(japanese.lines[0].words.map(\.text) == ["青い", "やかん"])
    }

    /// Some files leave the spaces out of the words; the line itself says where they go.
    @Test func spacesComeFromTheLine() throws {
        let lyrics = try #require(
            read(
                file(
                    words: """
                          - text: blue
                            start_ms: 1000
                          - text: kettle
                            start_ms: 1500
                        """)))
        #expect(lyrics.lines[0].words.map(\.text) == ["blue ", "kettle"])
    }

    @Test func escapesAreRead() {
        #expect(LyricsfileReader.scalar(#""a\u00e9\x41\"\\ \ud83c\udfb5""#) == "aéA\"\\ 🎵")
        #expect(LyricsfileReader.scalar("'it''s'") == "it's")
        #expect(LyricsfileReader.scalar("-la la") == "-la la")
        for odd in [
            #""open"#, "'open", "'it's'", #""\ud83c""#, #""\q""#, #""\n""#, "&anchor x", "*alias", "!!str x", "|", ">-",
            "[a, b]", "{a: b}", "a # note", "a: b", "~", "null", "- a", "@a", "`a", "%a",
        ] {
            #expect(LyricsfileReader.scalar(Substring(odd)) == nil, "\(odd)")
        }
    }

    /// Whatever isn't exactly their shape is refused as a whole, and the line times are used.
    @Test(arguments: [
        // Another version, or none.
        "version: '2.0'\nlines:\n- text: a\n  start_ms: 1\n  words:\n  - text: a\n    start_ms: 1",
        "lines:\n- text: a\n  start_ms: 1\n  words:\n  - text: a\n    start_ms: 1",
        // The same key twice.
        "version: '1.0'\nlines:\n- text: a\n  text: b\n  start_ms: 1\n  words:\n  - text: a\n    start_ms: 1",
        "version: '1.0'\nversion: '1.0'\nlines:\n- text: a\n  start_ms: 1\n  words:\n  - text: a\n    start_ms: 1",
        // An anchor, a tag, a list on one line, a text over several lines.
        "version: '1.0'\nlines: &x\n- text: a\n  start_ms: 1\n  words:\n  - text: a\n    start_ms: 1",
        "version: '1.0'\nlines:\n- text: !!str a\n  start_ms: 1\n  words:\n  - text: a\n    start_ms: 1",
        "version: '1.0'\nlines: [{text: a, start_ms: 1}]",
        "version: '1.0'\nlines:\n- text: |\n    a\n  start_ms: 1\n  words:\n  - text: a\n    start_ms: 1",
        // Times that are missing, negative, no whole number, or run backwards.
        "version: '1.0'\nlines:\n- text: a\n  words:\n  - text: a\n    start_ms: 1",
        "version: '1.0'\nlines:\n- text: a\n  start_ms: -1\n  words:\n  - text: a\n    start_ms: 1",
        "version: '1.0'\nlines:\n- text: a\n  start_ms: 1.5\n  words:\n  - text: a\n    start_ms: 1",
        "version: '1.0'\nlines:\n- text: a b\n  start_ms: 1\n  words:\n  - text: 'a '\n    start_ms: 9\n  - text: b\n    start_ms: 2",
        "version: '1.0'\nlines:\n- text: a\n  start_ms: 9\n  end_ms: 2\n  words:\n  - text: a\n    start_ms: 9",
        // Words that aren't the line's.
        "version: '1.0'\nlines:\n- text: a b\n  start_ms: 1\n  words:\n  - text: a\n    start_ms: 1",
        "version: '1.0'\nlines:\n- text: a\n  start_ms: 1\n  words:\n  - text: b\n    start_ms: 1",
        // Words after the song's end.
        "version: '1.0'\nlines:\n- text: a\n  start_ms: 90000\n  words:\n  - text: a\n    start_ms: 90000",
        // An offset nobody has defined.
        "version: '1.0'\nmetadata:\n  offset_ms: 500\nlines:\n- text: a\n  start_ms: 1\n  words:\n  - text: a\n    start_ms: 1",
        // No words at all, which the line times already say.
        "version: '1.0'\nlines:\n- text: a\n  start_ms: 1",
        "version: '1.0'\nlines: []", "", "{", "{}", "<html></html>", "\u{0}\u{1}",
    ])
    func refusesWhatIsOdd(_ text: String) {
        #expect(read(text) == nil)
    }

    @Test func refusesWhatIsTooLarge() {
        let word = "      - text: a\n        start_ms: 1000\n"
        #expect(
            read(file(line: "text: \(String(repeating: "a", count: 400))", words: String(repeating: word, count: 400)))
                == nil)
        let line = "- text: a\n  start_ms: 1000\n  words:\n  - text: a\n    start_ms: 1000\n"
        #expect(read("version: '1.0'\nlines:\n" + line) != nil)
        #expect(read("version: '1.0'\nlines:\n" + String(repeating: line, count: 2_000)) == nil)
        #expect(
            read("version: '1.0'\nlines:\n" + line + "plain: |\n" + String(repeating: "  a\n", count: 200_000)) == nil)
    }

    /// The last line's end, noted as an empty line, often lies past the song.
    @Test func anEmptyLinePastTheEndIsLeftOut() throws {
        let lyrics = try #require(
            read(
                "version: '1.0'\nlines:\n- text: a\n  start_ms: 1000\n  words:\n  - text: a\n    start_ms: 1000\n- text: ''\n  start_ms: 90000\n"
            ))
        #expect(lyrics.lines.allSatisfy { ($0.start ?? 0) < 60 })
    }
}
