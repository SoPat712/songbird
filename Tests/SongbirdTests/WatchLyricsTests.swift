import Foundation
import Testing
import WatchLink

struct WatchLyricsTests {
    private typealias Piece = WatchLyrics.Piece

    /// An intro, two lines back to back, an interlude, and a last line.
    private let lyrics = WatchLyrics(
        songID: "s1", timing: .word,
        lines: [
            WatchLyrics.Line(
                start: 5,
                pieces: [
                    Piece("Meet", start: 5, end: 5.5), Piece(" "), Piece("me", start: 5.5, end: 6), Piece(" "),
                    Piece("there", start: 6, end: 8), Piece("."),
                ]),
            WatchLyrics.Line(
                start: 9, pieces: [Piece("Paper", start: 9, end: 10), Piece(" "), Piece("moons", start: 10, end: 12)]),
            WatchLyrics.Line(
                start: 18, pieces: [Piece("Long", start: 18, end: 19), Piece(" "), Piece("lost", start: 19, end: 21)]),
        ],
        cues: [
            WatchLyrics.Cue(at: 0, gap: WatchLyrics.Gap(next: 0, start: 0, end: 5)),
            WatchLyrics.Cue(at: 5, line: 0),
            WatchLyrics.Cue(at: 8.75, line: 1),
            WatchLyrics.Cue(at: 12.35, gap: WatchLyrics.Gap(next: 2, start: 12, end: 18)),
            WatchLyrics.Cue(at: 18, line: 2),
            WatchLyrics.Cue(at: 21.35),
        ])
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func introShowsTheDotsOverTheFirstLine() {
        #expect(lyrics.moment(at: 2.5) == .gap(WatchLyrics.Gap(next: 0, start: 0, end: 5)))
        #expect(WatchLyrics.Gap(next: 0, start: 0, end: 5).progress(at: 2.5) == 0.5)
    }

    @Test func aCueOwnsItsExactStart() {
        #expect(lyrics.moment(at: 8.7499) == .line(0))
        #expect(lyrics.moment(at: 8.75) == .line(1))
        #expect(lyrics.line(after: 1) == 2)
        #expect(lyrics.line(after: 2) == nil)
    }

    @Test func interludeShowsTheDotsOverTheLineToCome() {
        guard case .gap(let gap) = lyrics.moment(at: 15) else {
            Issue.record("expected the interlude")
            return
        }
        #expect(gap.next == 2)
        #expect(gap.progress(at: 15) == 0.5)
        #expect(gap.progress(at: 30) == 1)
    }

    @Test func afterTheLastLineTheRowShowsTheTitle() {
        #expect(lyrics.moment(at: 21.34) == .line(2))
        #expect(lyrics.moment(at: 21.35) == .silent)
        #expect(lyrics.moment(at: 400) == .silent)
        #expect(lyrics.moment(at: .nan) == .silent)
    }

    @Test func finishedLinesAreThoseBehindThePlayhead() {
        #expect(lyrics.finishedCount(at: 2) == 0)
        #expect(lyrics.finishedCount(at: 6) == 0)
        #expect(lyrics.finishedCount(at: 10) == 1)
        #expect(lyrics.finishedCount(at: 15) == 2)
        #expect(lyrics.finishedCount(at: 30) == 3)
    }

    @Test func changesListTheNextCuesOnly() {
        #expect(lyrics.changes(after: 6) == [8.75, 12.35, 18, 21.35])
        #expect(lyrics.changes(after: 6, limit: 2) == [8.75, 12.35])
        #expect(lyrics.changes(after: 21.35).isEmpty)
        #expect(lyrics.changes(after: -1) == [0, 5, 8.75, 12.35, 18, 21.35])
    }

    @Test func wordsFillInOrder() {
        let line = lyrics.lines[0]
        // "Meet me there." is 14 characters; "there" starts at 8.
        #expect(line.sungFraction(at: 4) == 0)
        #expect(line.sungFraction(at: 5.25) == 2.0 / 14)
        #expect(line.sungFraction(at: 7) == 10.5 / 14)
    }

    @Test func theEndOfTheLastWordFillsTheWholeLine() {
        let line = lyrics.lines[0]
        #expect(line.sungFraction(at: 7.999) < 1)
        // Including the full stop after it.
        #expect(line.sungFraction(at: 8) == 1)
        #expect(line.sungFraction(at: 60) == 1)
    }

    @Test func untimedLinesNeverFill() {
        let line = WatchLyrics.Line(start: 3, pieces: [Piece("Heavy rotation")])
        #expect(!line.isWordTimed)
        #expect(line.sungFraction(at: 10) == 0)
        #expect(line.text == "Heavy rotation")
    }

    @Test func aWordWithNoLengthLightsAtItsStart() {
        let piece = Piece("oh", start: 4, end: 4)
        #expect(piece.progress(at: 3.9) == 0)
        #expect(piece.progress(at: 4) == 1)
        #expect(Piece(" ").progress(at: 4) == nil)
    }

    @Test func theAnchorDrivesTheLineAndFill() {
        let anchor = WatchPlaybackAnchor(position: 4, date: start, rate: 1)
        let position = anchor.position(at: start + 3)

        #expect(lyrics.moment(at: position) == .line(0))
        #expect(lyrics.lines[0].sungFraction(at: position) == 10.5 / 14)
    }

    @Test func aSeekMovesStraightToItsLine() {
        let playing = WatchPlaybackAnchor(position: 6, date: start, rate: 1)
        let sought = WatchPlaybackAnchor(position: 19.5, date: start + 1, rate: 1)

        #expect(lyrics.moment(at: playing.position(at: start + 1)) == .line(0))
        #expect(lyrics.moment(at: sought.position(at: start + 1)) == .line(2))
        #expect(lyrics.lines[2].sungFraction(at: sought.position(at: start + 1)) == 6.0 / 9)
        #expect(lyrics.finishedCount(at: sought.position(at: start + 1)) == 2)
    }

    @Test func plainLyricsAreAlwaysSilent() {
        let plain = WatchLyrics(
            songID: "s1", timing: .plain, lines: [WatchLyrics.Line(start: nil, pieces: [Piece("Two moons")])])
        #expect(plain.moment(at: 3) == .silent)
        #expect(plain.finishedCount(at: 3) == 0)
        #expect(plain.changes(after: 0).isEmpty)
    }
}
