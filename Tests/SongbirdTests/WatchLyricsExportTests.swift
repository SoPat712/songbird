import Foundation
import LyricsKit
import Testing
import WatchLink

struct WatchLyricsExportTests {
    private static func words(_ start: TimeInterval, _ text: String, step: TimeInterval = 0.4) -> [LyricWord] {
        var time = start
        return text.split(separator: " ").map { word in
            defer { time += step }
            return LyricWord(start: time, end: time + step, text: String(word))
        }
    }

    static let lineTimed = Lyrics(
        timing: .line,
        lines: [
            LyricLine(id: 1, start: 5, end: 8, text: "First line"),
            LyricLine(id: 2, start: 9, end: 12, text: "Second line"),
            LyricLine(id: 3, start: 18, end: 21, text: "Last line"),
        ])

    /// A short intro, back-to-back lines, background vocals, an interlude, a line that ends with punctuation.
    static let wordTimed = Lyrics(
        timing: .word,
        lines: [
            LyricLine(id: 0, start: 1, end: 4, text: "Opening echo", part: .background),
            LyricLine(id: 1, start: 2, end: 4, text: "Meet me by the river", words: words(2, "Meet me by the river")),
            LyricLine(
                id: 2, start: 4, end: 6.4, text: "Watch the evening, turn to gold",
                words: [
                    LyricWord(start: 4, end: 4.4, text: "Watch"), LyricWord(start: 4.4, end: 4.8, text: "the"),
                    LyricWord(start: 4.8, end: 5.2, text: "evening,"), LyricWord(start: 5.2, end: 5.6, text: "turn"),
                    LyricWord(start: 5.6, end: 6, text: "to"), LyricWord(start: 6, end: 6.6, text: "gold"),
                ]),
            LyricLine(id: 3, start: 6.5, end: 9, text: "Two moons over Ohio", part: .background),
            LyricLine(
                id: 4, start: 12, end: 14, text: "We take the long way home",
                words: words(12, "We take the long way home", step: 0.3)),
            LyricLine(
                id: 5, start: 14.2, end: 16, text: "Long lost.",
                words: [
                    LyricWord(start: 14.2, end: 15, text: "Long"), LyricWord(start: 15, end: 16, text: "lost"),
                ]),
        ])

    /// Lines with no gap between them and a long opening silence.
    static let backToBack = Lyrics(
        timing: .word,
        lines: (0..<8).map { index in
            let start = 10 + Double(index) * 2
            return LyricLine(
                id: index, start: start, end: start + 2, text: "Paper moons \(index)",
                words: [
                    LyricWord(start: start, end: start + 1, text: "Paper"),
                    LyricWord(start: start + 1, end: start + 2, text: "moons"),
                    LyricWord(start: start + 2, end: start + 2, text: "\(index)"),
                ])
        })

    private enum Shown: Equatable {
        case line(String, TimeInterval?)
        case gap(String, TimeInterval, TimeInterval)
        case silent
    }

    @Test(arguments: [
        WatchLyricsExportTests.lineTimed, WatchLyricsExportTests.wordTimed, WatchLyricsExportTests.backToBack,
    ])
    func theScheduleMatchesTheMiniPlayerEverywhere(_ lyrics: Lyrics) {
        let timeline = MiniPlayerLyricsTimeline(lyrics: lyrics)
        let watch = WatchLyricsExport.lyrics(lyrics, songID: "s1")
        for step in 0...3_000 {
            let position = Double(step) / 100
            // At a boundary itself the phone's own result depends on rounding; either side is right there.
            guard !timeline.boundaries.contains(where: { abs($0 - position) < 1e-6 }) else { continue }
            let phone: Shown =
                if let lines = timeline.lines(at: position) {
                    .line(lines.current.text, lines.current.start)
                } else if let gap = timeline.gap(at: position) {
                    .gap(gap.next.text, gap.start, gap.end)
                } else {
                    .silent
                }
            let shown: Shown =
                switch watch.moment(at: position) {
                case .line(let index): .line(watch.lines[index].text, watch.lines[index].start)
                case .gap(let gap): .gap(watch.lines[gap.next].text, gap.start, gap.end)
                case .silent: .silent
                }
            #expect(shown == phone, "at \(position)")
        }
    }

    @Test func theNextLineIsTheOneTheMiniPlayerShows() {
        let timeline = MiniPlayerLyricsTimeline(lyrics: Self.wordTimed)
        let watch = WatchLyricsExport.lyrics(Self.wordTimed, songID: "s1")
        for position in stride(from: 0.05, through: 20, by: 0.1) {
            guard let lines = timeline.lines(at: position), case .line(let index) = watch.moment(at: position) else {
                continue
            }
            #expect(watch.line(after: index).map { watch.lines[$0].text } == lines.next?.text, "at \(position)")
        }
    }

    @Test func onlyLeadLinesCrossToTheWatch() {
        let watch = WatchLyricsExport.lyrics(Self.wordTimed, songID: "s1")
        #expect(
            watch.lines.map(\.text) == [
                "Meet me by the river", "Watch the evening, turn to gold", "We take the long way home", "Long lost.",
            ])
        #expect(watch.timing == .word)
        #expect(watch.songID == "s1")
    }

    @Test func piecesRebuildEachLine() {
        for lyrics in [Self.lineTimed, Self.wordTimed, Self.backToBack] {
            let watch = WatchLyricsExport.lyrics(lyrics, songID: "s1")
            let leads = lyrics.lines.filter { $0.part == .lead }.map(\.text)
            #expect(watch.lines.map(\.text) == leads)
        }
        let line = WatchLyricsExport.lyrics(Self.wordTimed, songID: "s1").lines[3]
        #expect(line.pieces.map(\.text) == ["Long", " ", "lost", "."])
        #expect(line.pieces.map { $0.start != nil } == [true, false, true, false])
    }

    /// The sweep runs from left to right, against the way these lines are read.
    @Test func aRightToLeftLineCrossesWithoutItsWordTimes() {
        let lyrics = Lyrics(
            timing: .word,
            lines: [
                LyricLine(
                    id: 0, start: 1, end: 3, text: "שלום עולם",
                    words: [LyricWord(start: 1, end: 2, text: "שלום"), LyricWord(start: 2, end: 3, text: "עולם")]),
                LyricLine(
                    id: 1, start: 4, end: 6, text: "Hello world",
                    words: [LyricWord(start: 4, end: 5, text: "Hello"), LyricWord(start: 5, end: 6, text: "world")]),
            ])
        let watch = WatchLyricsExport.lyrics(lyrics, songID: "s1")
        #expect(watch.lines.map(\.text) == ["שלום עולם", "Hello world"])
        #expect(watch.lines.map(\.isWordTimed) == [false, true])
        #expect(lyrics.lines.map(\.readsRightToLeft) == [true, false])
    }

    @Test func aWordStillSungAtTheHandoffHurriesToFinish() throws {
        let watch = WatchLyricsExport.lyrics(Self.wordTimed, songID: "s1")
        let timeline = MiniPlayerLyricsTimeline(lyrics: Self.wordTimed)
        let lead = try #require(Self.wordTimed.lines.first { $0.id == 1 })
        let handoff = try #require(timeline.sweepEnd(of: lead))
        let river = try #require(watch.lines[0].pieces.last { $0.text == "river" })
        // "river" runs to 4, when the next line starts; the next line takes over a little before, so the sweep
        // finishes just before that instead.
        #expect(handoff < 4)
        #expect(river.end == handoff - 0.04)
        let riverStart = try #require(river.start)
        #expect(riverStart <= handoff - 0.12)
        // Words well before the handoff keep their own timing.
        let meet = try #require(watch.lines[0].pieces.first)
        #expect(meet.text == "Meet" && meet.start == 2)
        let meetEnd = try #require(meet.end)
        #expect(abs(meetEnd - 2.4) < 1e-9)
    }

    @Test func shortWordsSweepForAtLeastAnEighthOfASecond() throws {
        let watch = WatchLyricsExport.lyrics(Self.backToBack, songID: "s1")
        // The zero-length last word of the final line has nothing taking over from it.
        let last = try #require(watch.lines.last?.pieces.last)
        let start = try #require(last.start)
        let end = try #require(last.end)
        #expect(end - start >= 0.12)
    }

    @Test func lineTimedLyricsHaveNoWordSweep() {
        let watch = WatchLyricsExport.lyrics(Self.lineTimed, songID: "s1")
        #expect(watch.timing == .line)
        #expect(watch.lines.allSatisfy { !$0.isWordTimed })
        #expect(watch.lines.map(\.start) == [5, 9, 18])
    }

    @Test func wordTimingCanBeLeftOut() {
        let watch = WatchLyricsExport.lyrics(Self.wordTimed, songID: "s1", wordTiming: false)
        #expect(watch.timing == .line)
        #expect(watch.lines.allSatisfy { $0.pieces.count == 1 && !$0.isWordTimed })
        #expect(watch.cues == WatchLyricsExport.lyrics(Self.wordTimed, songID: "s1").cues)
    }

    @Test func plainLyricsHaveNoSchedule() {
        let plain = Lyrics(
            timing: .plain,
            lines: [
                LyricLine(id: 0, start: nil, end: nil, text: "Two moons over Ohio"),
                LyricLine(id: 1, start: nil, end: nil, text: "  "),
                LyricLine(id: 2, start: nil, end: nil, text: "Paper moons"),
            ])
        let watch = WatchLyricsExport.lyrics(plain, songID: "s1")
        #expect(watch.timing == .plain)
        #expect(watch.cues.isEmpty)
        #expect(watch.lines.map(\.text) == ["Two moons over Ohio", "Paper moons"])
        #expect(watch.moment(at: 10) == .silent)
    }

    @Test func aLongSongFitsInOneMessage() throws {
        let lines = (0..<120).map { index in
            let start = Double(index) * 3
            let text = "Line \(index) of a long song with ten words in it"
            return LyricLine(
                id: index, start: start, end: start + 3, text: text, words: Self.words(start, text, step: 0.3))
        }
        let watch = WatchLyricsExport.lyrics(Lyrics(timing: .word, lines: lines), songID: "s1")
        #expect(try WatchWire.encode(WatchReply.lyrics(watch)).count < WatchLink.messageBudget)
    }
}
