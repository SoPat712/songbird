import Foundation
import LyricsKit
import SongbirdModels
import Testing

/// The lyric on the Lock Screen and in the Dynamic Island: what shows at each moment, and the
/// moments it changes, which the app wakes for.
struct LyricsActivityMomentTests {
    private static let lyrics = Lyrics(
        timing: .line,
        lines: [
            LyricLine(id: 1, start: 5, end: 8, text: "First line"),
            LyricLine(id: 2, start: 9, end: 12, text: "Second line"),
            LyricLine(id: 3, start: 18, end: 21, text: "Last line"),
        ])
    private static let timeline = MiniPlayerLyricsTimeline(lyrics: lyrics)

    private static func moment(_ line: String?, _ next: String?, isBreak: Bool = false) -> LyricsActivityMoment {
        LyricsActivityMoment(line: line, next: next, isBreak: isBreak)
    }

    @Test func withoutLyricsTheSongShowsAndNothingIsScheduled() {
        #expect(LyricsActivityMoment.at(10, in: nil) == .song)
        #expect(LyricsActivityMoment.nextChange(after: 10, in: nil) == nil)
    }

    @Test func untimedLyricsShowTheSong() {
        var plain = Self.lyrics
        plain.timing = .plain
        let timeline = MiniPlayerLyricsTimeline(lyrics: plain)
        #expect(LyricsActivityMoment.at(6, in: timeline) == .song)
        #expect(LyricsActivityMoment.nextChange(after: 0, in: timeline) == nil)
    }

    @Test func theIntroShowsDotsWithTheFirstLineToCome() {
        #expect(LyricsActivityMoment.at(0, in: Self.timeline) == Self.moment(nil, "First line", isBreak: true))
        #expect(LyricsActivityMoment.at(4.9, in: Self.timeline) == Self.moment(nil, "First line", isBreak: true))
    }

    @Test func aLineShowsWithTheOneAfterIt() {
        #expect(LyricsActivityMoment.at(6, in: Self.timeline) == Self.moment("First line", "Second line"))
    }

    /// A line followed by a break has the dots beneath it, as Now Playing does, not the line after the break.
    @Test func aLineBeforeABreakHasTheDotsBeneathIt() {
        #expect(
            LyricsActivityMoment.at(10, in: Self.timeline) == Self.moment("Second line", LyricsActivityText.breakMark))
        // Still held, fully sung, a moment into the gap.
        #expect(
            LyricsActivityMoment.at(12.2, in: Self.timeline) == Self.moment("Second line", LyricsActivityText.breakMark)
        )
        // A short gap that hands over early has no dots.
        #expect(LyricsActivityMoment.at(6, in: Self.timeline).next == "Second line")
    }

    @Test func aLongBreakShowsDotsWithTheLineToCome() {
        #expect(LyricsActivityMoment.at(15, in: Self.timeline) == Self.moment(nil, "Last line", isBreak: true))
    }

    @Test func theLastLineHasNothingAfterItAndThenTheSongShows() {
        #expect(LyricsActivityMoment.at(19, in: Self.timeline) == Self.moment("Last line", nil))
        #expect(LyricsActivityMoment.at(40, in: Self.timeline) == .song)
        #expect(LyricsActivityMoment.nextChange(after: 40, in: Self.timeline) == nil)
    }

    /// Walking the song change by change finds every change once, and nothing changes in between, so the app
    /// neither misses a line nor wakes for nothing.
    @Test func everyChangeIsFoundOnceAndNothingChangesBetween() throws {
        var position = 0.0
        var seen = [LyricsActivityMoment.at(position, in: Self.timeline)]
        while let change = LyricsActivityMoment.nextChange(after: position, in: Self.timeline) {
            let before = LyricsActivityMoment.at(position, in: Self.timeline)
            for time in stride(from: position, to: change - 0.002, by: 0.01) {
                #expect(LyricsActivityMoment.at(time, in: Self.timeline) == before, "changed early at \(time)")
            }
            let after = LyricsActivityMoment.at(change + LyricsActivityMoment.epsilon, in: Self.timeline)
            #expect(after != before)
            seen.append(after)
            position = change + LyricsActivityMoment.epsilon
            try #require(seen.count < 20)
        }
        #expect(
            seen == [
                Self.moment(nil, "First line", isBreak: true),
                Self.moment("First line", "Second line"),
                Self.moment("Second line", LyricsActivityText.breakMark),
                Self.moment(nil, "Last line", isBreak: true),
                Self.moment("Last line", nil),
                .song,
            ])
    }

    @Test func backgroundVocalsAndEmptyLinesNeverShow() {
        let lyrics = Lyrics(
            timing: .line,
            lines: [
                LyricLine(id: 1, start: 1, end: 3, text: "Lead"),
                LyricLine(id: 2, start: 1.5, end: 3, text: "(ooh)", part: .background),
                LyricLine(id: 3, start: 3.2, end: 5, text: "   "),
                LyricLine(id: 4, start: 5, end: 7, text: "Next lead"),
            ])
        let timeline = MiniPlayerLyricsTimeline(lyrics: lyrics)
        #expect(LyricsActivityMoment.at(2, in: timeline) == Self.moment("Lead", "Next lead"))
        #expect(LyricsActivityMoment.at(4, in: timeline).line != "   ")
    }

    @Test func positionsThatAreNotTimesShowTheSong() {
        #expect(LyricsActivityMoment.at(.nan, in: Self.timeline) == .song)
        #expect(LyricsActivityMoment.at(.infinity, in: Self.timeline) == .song)
        #expect(LyricsActivityMoment.nextChange(after: .nan, in: Self.timeline) == nil)
        #expect(LyricsActivityMoment.nextChange(after: .infinity, in: Self.timeline) == nil)
    }

    @Test func rightToLeftAndWordTimedLinesShowAsWritten() {
        let lyrics = Lyrics(
            timing: .word,
            lines: [
                LyricLine(
                    id: 1, start: 1, end: 3, text: "שלום עולם",
                    words: [
                        LyricWord(start: 1, end: 2, text: "שלום"), LyricWord(start: 2, end: 3, text: "עולם"),
                    ]),
                LyricLine(id: 2, start: 3.5, end: 5, text: "مرحبا بالعالم"),
            ])
        let timeline = MiniPlayerLyricsTimeline(lyrics: lyrics)
        #expect(LyricsActivityMoment.at(1.5, in: timeline) == Self.moment("שלום עולם", "مرحبا بالعالم"))
    }

    /// A long song with lines every two seconds: the next change is the next line, found from anywhere. Back-to-back
    /// lines hand over a little before the next one starts, as Now Playing's do, never after it.
    @Test func aLongSongFindsEachNextLine() throws {
        let lines = (0..<600).map {
            LyricLine(id: $0, start: Double($0) * 2, end: Double($0) * 2 + 1.9, text: "Line \($0)")
        }
        let timeline = MiniPlayerLyricsTimeline(lyrics: Lyrics(timing: .line, lines: lines))
        for index in [0, 1, 299, 598] {
            let after = Double(index) * 2 + 0.5
            let change = try #require(LyricsActivityMoment.nextChange(after: after, in: timeline))
            #expect(change > after && change <= Double(index + 1) * 2 + 1e-9, "line \(index + 1) at \(change)")
            #expect(LyricsActivityMoment.at(change + 0.01, in: timeline).line == "Line \(index + 1)")
            #expect(LyricsActivityMoment.at(change - 0.01, in: timeline).line == "Line \(index)")
        }
    }

    @Test func textSentToTheLockScreenIsTrimmedAndKeptShort() {
        #expect(LyricsActivityText.clipped(nil) == nil)
        #expect(LyricsActivityText.clipped("   \n") == nil)
        #expect(LyricsActivityText.clipped("  Hello  ") == "Hello")
        let long = String(repeating: "la ", count: 200)
        let clipped = LyricsActivityText.clipped(long)
        #expect(clipped?.count == LyricsActivityText.longest)
        #expect(clipped?.hasSuffix("…") == true)
        // Characters, not bytes: a line of emoji and accents is cut on a character, never inside one.
        let emoji = String(repeating: "👩‍👩‍👧‍👦é", count: 120)
        #expect(LyricsActivityText.clipped(emoji)?.count == LyricsActivityText.longest)
    }

    /// The widget reads only covers the app named, from its own folder: never a path from elsewhere.
    @Test func coverNamesStayInTheirFolder() {
        #expect(
            LyricsActivityFiles.coverName(for: "04a62bd15ac4540f3a813f5faa0fd9f0")
                == "cover-04a62bd15ac4540f3a813f5faa0fd9f0.jpg")
        #expect(LyricsActivityFiles.coverName(for: "ext-deezer:123/../x") == "cover-extdeezer123x.jpg")
        #expect(
            LyricsActivityFiles.coverName(for: String(repeating: "a", count: 300)).count == "cover-".count + 64
                + ".jpg".count)
        for bad in [nil, "", "cover-../../x.jpg", "widget-snapshot.json", "cover-a.png", "../cover-a.jpg"] as [String?]
        {
            #expect(LyricsActivityFiles.cover(named: bad) == nil, "\(bad ?? "nil")")
        }
    }
}

/// The bridge's timing (`LyricsActivityPlan`): when it wakes, and how long the lyric may stay before it counts as stale.
struct LyricsActivityPlanTests {
    private static let timeline = MiniPlayerLyricsTimeline(
        lyrics: Lyrics(
            timing: .line,
            lines: [
                LyricLine(id: 1, start: 5, end: 8, text: "First line"),
                LyricLine(id: 2, start: 9, end: 12, text: "Second line"),
                LyricLine(id: 3, start: 18, end: 21, text: "Last line"),
            ]))

    @Test func playingWakesJustAfterTheNextChangeReadALittleEarly() throws {
        let plan = LyricsActivityPlan.make(
            position: 6, isPlaying: true, rate: 1, duration: 200, timeline: Self.timeline)
        #expect(plan.moment.line == "First line")
        // Line two takes over at 8.25 (a short gap hands over early); read 0.15 s early, from 6.15.
        let wake = try #require(plan.wakeIn)
        #expect(abs(wake - (8.25 + 0.01 - 6.15)) < 0.02)
        #expect(abs(plan.staleAfter - (8.25 - 6.15 + LyricsActivityPlan.staleGrace)) < 0.02)
        // Woken then, it shows the next line.
        let next = LyricsActivityPlan.make(
            position: 6 + wake, isPlaying: true, rate: 1, duration: 200, timeline: Self.timeline)
        #expect(next.moment.line == "Second line")
    }

    @Test func pausedNeverWakesAndStaysTenMinutes() {
        let plan = LyricsActivityPlan.make(
            position: 6, isPlaying: false, rate: 0, duration: 200, timeline: Self.timeline)
        #expect(plan.wakeIn == nil)
        #expect(plan.staleAfter == LyricsActivityPlan.pausedLimit)
        // Paused, the position is read as it is, not early.
        let atTheEdge = LyricsActivityPlan.make(
            position: 8.2, isPlaying: false, rate: 1, duration: 200, timeline: Self.timeline)
        #expect(atTheEdge.moment.line == "First line")
    }

    @Test func withoutTimedLyricsItStaysUntilTheSongEnds() {
        let plan = LyricsActivityPlan.make(position: 50, isPlaying: true, rate: 1, duration: 200, timeline: nil)
        #expect(plan.moment == .song && plan.wakeIn == nil)
        #expect(abs(plan.staleAfter - (150 + LyricsActivityPlan.staleGrace)) < 1e-9)
        let noLength = LyricsActivityPlan.make(position: 50, isPlaying: true, rate: 1, duration: nil, timeline: nil)
        #expect(noLength.staleAfter == LyricsActivityPlan.unknownLength + LyricsActivityPlan.staleGrace)
        let pastTheEnd = LyricsActivityPlan.make(position: 250, isPlaying: true, rate: 1, duration: 200, timeline: nil)
        #expect(pastTheEnd.staleAfter == LyricsActivityPlan.staleGrace)
    }

    @Test func afterTheLastLineNothingIsScheduled() {
        let plan = LyricsActivityPlan.make(
            position: 40, isPlaying: true, rate: 1, duration: 200, timeline: Self.timeline)
        #expect(plan.moment == .song && plan.wakeIn == nil)
    }

    @Test func aFasterRateWakesSoonerAndABrokenOneCountsAsNormal() throws {
        let normal = try #require(
            LyricsActivityPlan.make(position: 6, isPlaying: true, rate: 1, duration: 200, timeline: Self.timeline)
                .wakeIn)
        let double = try #require(
            LyricsActivityPlan.make(position: 6, isPlaying: true, rate: 2, duration: 200, timeline: Self.timeline)
                .wakeIn)
        #expect(abs(double - normal / 2) < 1e-9)
        for broken in [0, -1, .nan, .infinity] {
            let plan = LyricsActivityPlan.make(
                position: 6, isPlaying: true, rate: broken, duration: 200, timeline: Self.timeline)
            #expect(plan.wakeIn == normal, "rate \(broken)")
        }
    }

    @Test func aChangeRightNowStillWaitsAMoment() throws {
        // 8.1 reads as 8.25, the hand-over itself: the next change is the one after, never a wait of zero.
        for position in stride(from: 8.0, through: 8.2, by: 0.01) {
            let plan = LyricsActivityPlan.make(
                position: position, isPlaying: true, rate: 1, duration: 200, timeline: Self.timeline)
            let wake = try #require(plan.wakeIn)
            #expect(wake >= LyricsActivityPlan.shortestWait)
        }
    }

    @Test func positionsThatAreNotTimesReadAsTheStart() {
        let plan = LyricsActivityPlan.make(
            position: .nan, isPlaying: true, rate: 1, duration: 200, timeline: Self.timeline)
        #expect(plan.moment.isBreak && plan.moment.next == "First line")
        #expect(plan.wakeIn != nil)
    }
}
