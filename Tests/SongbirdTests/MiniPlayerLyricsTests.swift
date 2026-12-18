import Foundation
import LyricsKit
import Testing

struct MiniPlayerLyricsTests {
    private let lyrics = Lyrics(
        timing: .line,
        lines: [
            LyricLine(id: 1, start: 5, end: 8, text: "First line"),
            LyricLine(id: 2, start: 9, end: 12, text: "Second line"),
            LyricLine(id: 3, start: 18, end: 21, text: "Last line"),
        ])

    @Test func plainLyricsHaveNoMiniPlayerLines() {
        var plain = lyrics
        plain.timing = .plain

        #expect(miniPlayerLyricsLines(in: plain, at: 6) == nil)
    }

    @Test(arguments: [0.0, 4.99])
    func beforeFirstLeadLineReturnsMetadata(position: TimeInterval) {
        #expect(miniPlayerLyricsLines(in: lyrics, at: position) == nil)
    }

    @Test(arguments: [5.0, 6.0, 8.0, 8.24])
    func firstLineStaysUntilJustAfterItEnds(position: TimeInterval) throws {
        let lines = try #require(miniPlayerLyricsLines(in: lyrics, at: position))

        #expect(lines.current.id == 1)
        #expect(lines.next?.id == 2)
    }

    @Test(arguments: [8.25, 8.99])
    func nextLineTakesOverEarlyInAShortGap(position: TimeInterval) throws {
        let lines = try #require(miniPlayerLyricsLines(in: lyrics, at: position))

        #expect(lines.current.id == 2)
        #expect(lines.next?.id == 3)
    }

    @Test func followingLineOwnsItsExactStart() throws {
        let lines = try #require(miniPlayerLyricsLines(in: lyrics, at: 9))

        #expect(lines.current.id == 2)
        #expect(lines.next?.id == 3)
    }

    @Test(arguments: [12.0, 12.34])
    func lineStaysFullySungBrieflyBeforeAnInterlude(position: TimeInterval) throws {
        let lines = try #require(miniPlayerLyricsLines(in: lyrics, at: position))

        #expect(lines.current.id == 2)
    }

    @Test(arguments: [12.35, 15.0, 17.99])
    func interludeReturnsMetadata(position: TimeInterval) {
        #expect(miniPlayerLyricsLines(in: lyrics, at: position) == nil)
    }

    @Test(arguments: [18.0, 20.99, 21.34])
    func lastLineHasNoNextLine(position: TimeInterval) throws {
        let lines = try #require(miniPlayerLyricsLines(in: lyrics, at: position))

        #expect(lines.current.id == 3)
        #expect(lines.next == nil)
    }

    @Test(arguments: [21.35, 30.0])
    func afterLastLineReturnsMetadata(position: TimeInterval) {
        #expect(miniPlayerLyricsLines(in: lyrics, at: position) == nil)
    }

    @Test func backgroundVocalsAreSkippedForCurrentAndNext() throws {
        let lyrics = Lyrics(
            timing: .word,
            lines: [
                LyricLine(id: 0, start: 1, end: 4, text: "Opening echo", part: .background),
                LyricLine(id: 1, start: 5, end: 8, text: "Lead"),
                LyricLine(id: 2, start: 6, end: 10, text: "Echo", part: .background),
                LyricLine(id: 3, start: 10, end: 12, text: "Next lead"),
                LyricLine(id: 4, start: 11, end: 15, text: "Last echo", part: .background),
            ])
        let lines = try #require(miniPlayerLyricsLines(in: lyrics, at: 7))

        #expect(miniPlayerLyricsLines(in: lyrics, at: 2) == nil)
        #expect(lines.current.id == 1)
        #expect(lines.next?.id == 3)
        #expect(miniPlayerLyricsLines(in: lyrics, at: 13) == nil)
    }

    @Test func emptyTextIsSkippedForNextLine() throws {
        let lyrics = Lyrics(
            timing: .line,
            lines: [
                LyricLine(id: 1, start: 5, end: 8, text: "Lead"),
                LyricLine(id: 2, start: 8, end: 9, text: " \n"),
                LyricLine(id: 3, start: 9, end: 12, text: "Next lead"),
            ])
        let lines = try #require(miniPlayerLyricsLines(in: lyrics, at: 6))

        #expect(lines.current.id == 1)
        #expect(lines.next?.id == 3)
    }

    @Test func wordEndsRevealInterludesEvenWhenLineEndsAtNextStart() {
        let lyrics = Lyrics(
            timing: .word,
            lines: [
                LyricLine(
                    id: 1, start: 5, end: 15, text: "Lead",
                    words: [
                        LyricWord(start: 5, end: 8, text: "Lead")
                    ]),
                LyricLine(id: 2, start: 15, end: 18, text: "Next lead"),
            ])

        #expect(miniPlayerLyricsLines(in: lyrics, at: 10) == nil)
    }

    @Test func backgroundVocalsDoNotFillLeadInterludes() {
        var withBackground = lyrics
        withBackground.lines.append(LyricLine(id: 4, start: 12, end: 18, text: "Echo", part: .background))

        #expect(miniPlayerLyricsLines(in: withBackground, at: 15) == nil)
    }

    @Test func finalWordEndClosesAnOpenEndedLine() throws {
        let lyrics = Lyrics(
            timing: .word,
            lines: [
                LyricLine(
                    id: 1, start: 5, end: nil, text: "Lead",
                    words: [
                        LyricWord(start: 5, end: 8, text: "Lead")
                    ])
            ])
        let lines = try #require(miniPlayerLyricsLines(in: lyrics, at: 6))

        #expect(lines.current.id == 1)
        #expect(lines.next == nil)
        #expect(miniPlayerLyricsLines(in: lyrics, at: 8.35) == nil)
    }

    @Test func backToBackLineFinishesItsSweepWhenTheNextTakesOver() {
        let lyrics = Lyrics(
            timing: .word,
            lines: [
                LyricLine(
                    id: 1, start: 5, end: 9, text: "First line",
                    words: [
                        LyricWord(start: 5, end: 7, text: "First"),
                        LyricWord(start: 7, end: 9, text: "line"),
                    ]),
                LyricLine(id: 2, start: 9, end: 12, text: "Second line"),
            ])
        let timeline = MiniPlayerLyricsTimeline(lyrics: lyrics)

        // The next line takes over 0.2 s early, so the first line's sweep ends then.
        #expect(abs((timeline.sweepEnd(of: lyrics.lines[0]) ?? 0) - 8.8) < 0.0001)
        #expect(timeline.sweepEnd(of: lyrics.lines[1]) == nil)
        #expect(timeline.lines(at: 8.8)?.current.id == 2)
    }

    @MainActor
    @Test func cachedTimelineFollowsTheLyricsItIsGiven() {
        let cache = MiniPlayerLyricsTimelineCache()
        var changed = lyrics
        changed.lines[0].text = "Changed line"

        #expect(cache.timeline(for: lyrics).lines(at: 6)?.current.text == "First line")
        #expect(cache.timeline(for: lyrics).lines(at: 6)?.current.text == "First line")
        #expect(cache.timeline(for: changed).lines(at: 6)?.current.text == "Changed line")
        #expect(cache.timeline(for: lyrics).lines(at: 6)?.current.text == "First line")
    }

    @Test func introAndInterludeShowTheLineToCome() throws {
        let timeline = MiniPlayerLyricsTimeline(lyrics: lyrics)

        let intro = try #require(timeline.gap(at: 2))
        #expect(intro.next.id == 1)
        #expect(intro.start == 0 && intro.end == 5)
        #expect(intro.progress(at: 2.5) == 0.5)

        let interlude = try #require(timeline.gap(at: 15))
        #expect(interlude.next.id == 3)
        #expect(interlude.start == 12 && interlude.end == 18)
    }

    @Test(arguments: [6.0, 8.5, 12.2, 19.0, 21.2, 30.0])
    func noGapWhileSungOrAfterTheLastLine(position: TimeInterval) {
        #expect(MiniPlayerLyricsTimeline(lyrics: lyrics).gap(at: position) == nil)
    }

    @Test func emptyLyricsAndNonfinitePositionsReturnMetadata() {
        #expect(miniPlayerLyricsLines(in: Lyrics(timing: .line, lines: []), at: 0) == nil)
        #expect(miniPlayerLyricsLines(in: lyrics, at: .nan) == nil)
        #expect(miniPlayerLyricsLines(in: lyrics, at: .infinity) == nil)
    }
}

struct MiniPlayerRowsTests {
    @Test(
        arguments: zip(
            ["off", "current", "currentAndNext", nil, "retired"] as [String?],
            [
                MiniPlayerRows(top: .title, bottom: .artist),
                MiniPlayerRows(top: .currentLyric, bottom: .titleAndArtist),
                MiniPlayerRows(top: .currentLyric, bottom: .nextLyric),
                MiniPlayerRows(top: .title, bottom: .artist),
                MiniPlayerRows(top: .title, bottom: .artist),
            ]
        ))
    func oldLyricsSettingMapsToRows(legacy: String?, expected: MiniPlayerRows) {
        #expect(MiniPlayerRows(legacyValue: legacy) == expected)
    }

    @Test func migrationSavesRowsOnceAndForgetsTheOldSetting() throws {
        let suite = "mini-player-rows-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("currentAndNext", forKey: MiniPlayerRows.legacyKey)

        #expect(MiniPlayerRows.migrate(defaults) == MiniPlayerRows(top: .currentLyric, bottom: .nextLyric))
        #expect(defaults.string(forKey: MiniPlayerRows.topKey) == "currentLyric")
        #expect(defaults.string(forKey: MiniPlayerRows.bottomKey) == "nextLyric")
        #expect(defaults.object(forKey: MiniPlayerRows.legacyKey) == nil)

        defaults.set("album", forKey: MiniPlayerRows.bottomKey)
        #expect(MiniPlayerRows.migrate(defaults) == .standard)
        #expect(defaults.string(forKey: MiniPlayerRows.topKey) == "currentLyric")
        #expect(defaults.string(forKey: MiniPlayerRows.bottomKey) == "album")
    }

    @Test func migrationNeverReplacesSavedRows() throws {
        let suite = "mini-player-rows-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("artist", forKey: MiniPlayerRows.topKey)
        defaults.set("current", forKey: MiniPlayerRows.legacyKey)

        _ = MiniPlayerRows.migrate(defaults)

        #expect(defaults.string(forKey: MiniPlayerRows.topKey) == "artist")
        #expect(defaults.object(forKey: MiniPlayerRows.bottomKey) == nil)
        #expect(defaults.object(forKey: MiniPlayerRows.legacyKey) == nil)
    }

    @Test func withoutAnOldSettingNothingIsSaved() throws {
        let suite = "mini-player-rows-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(MiniPlayerRows.migrate(defaults) == MiniPlayerRows(top: .title, bottom: .artist))
        #expect(defaults.object(forKey: MiniPlayerRows.topKey) == nil)
        #expect(defaults.object(forKey: MiniPlayerRows.bottomKey) == nil)
    }

    @Test func nextLyricWithoutTheCurrentLyricBecomesTitleAndArtist() {
        #expect(
            MiniPlayerRows(top: .nextLyric, bottom: .title).resolved
                == MiniPlayerRows(top: .titleAndArtist, bottom: .title))
        #expect(
            MiniPlayerRows(top: .album, bottom: .nextLyric).resolved
                == MiniPlayerRows(top: .album, bottom: .titleAndArtist))
        #expect(
            MiniPlayerRows(top: .nextLyric, bottom: .nextLyric).resolved
                == MiniPlayerRows(top: .titleAndArtist, bottom: .titleAndArtist))
    }

    @Test func theSameLyricInBothRowsKeepsItOnTop() {
        #expect(
            MiniPlayerRows(top: .currentLyric, bottom: .currentLyric).resolved
                == MiniPlayerRows(top: .currentLyric, bottom: .titleAndArtist))
    }

    @Test func validPairsResolveToThemselves() {
        let pairs = [
            MiniPlayerRows(top: .currentLyric, bottom: .nextLyric),
            MiniPlayerRows(top: .nextLyric, bottom: .currentLyric),
            MiniPlayerRows(top: .title, bottom: .currentLyric),
            MiniPlayerRows(top: .artist, bottom: .album),
            MiniPlayerRows(top: .title, bottom: .title),
        ]
        for rows in pairs {
            #expect(rows.resolved == rows)
        }
    }

    @Test func lyricsAreNeededOnlyWithACurrentLyricRow() {
        #expect(MiniPlayerRows(top: .currentLyric, bottom: .titleAndArtist).needsLyrics)
        #expect(MiniPlayerRows(top: .title, bottom: .currentLyric).needsLyrics)
        #expect(MiniPlayerRows(top: .currentLyric, bottom: .nextLyric).needsLyrics)
        #expect(MiniPlayerRows(top: .nextLyric, bottom: .currentLyric).needsLyrics)
        #expect(!MiniPlayerRows(top: .title, bottom: .artist).needsLyrics)
        #expect(!MiniPlayerRows(top: .album, bottom: .titleAndArtist).needsLyrics)
        #expect(!MiniPlayerRows(top: .nextLyric, bottom: .title).needsLyrics)
    }

    @Test func onlyTheCurrentLyricOverTheNextStacks() {
        #expect(MiniPlayerRows(top: .currentLyric, bottom: .nextLyric).stacksLyrics)
        #expect(!MiniPlayerRows(top: .nextLyric, bottom: .currentLyric).stacksLyrics)
        #expect(!MiniPlayerRows(top: .currentLyric, bottom: .titleAndArtist).stacksLyrics)
    }

    @Test func nextLyricIsOfferedOnlyBesideTheCurrentLyric() {
        let rows = MiniPlayerRows(top: .currentLyric, bottom: .titleAndArtist)

        #expect(rows.choices(for: .bottom) == MiniPlayerRow.allCases)
        #expect(rows.choices(for: .top) == MiniPlayerRow.allCases.filter { $0 != .nextLyric })
        #expect(!MiniPlayerRows.standard.choices(for: .top).contains(.nextLyric))
        #expect(!MiniPlayerRows.standard.choices(for: .bottom).contains(.nextLyric))
    }

    @Test func choosingARowKeepsThePairValid() {
        let stacked = MiniPlayerRows(top: .currentLyric, bottom: .nextLyric)

        #expect(stacked.choosing(.title, for: .top) == MiniPlayerRows(top: .title, bottom: .titleAndArtist))
        #expect(
            stacked.choosing(.currentLyric, for: .bottom)
                == MiniPlayerRows(top: .titleAndArtist, bottom: .currentLyric))
        #expect(stacked.choosing(.currentLyric, for: .top) == stacked)
        #expect(
            MiniPlayerRows(top: .title, bottom: .currentLyric).choosing(.currentLyric, for: .top)
                == MiniPlayerRows(top: .currentLyric, bottom: .titleAndArtist))
        #expect(
            MiniPlayerRows(top: .currentLyric, bottom: .titleAndArtist).choosing(.nextLyric, for: .bottom)
                == stacked)
        #expect(
            MiniPlayerRows(top: .titleAndArtist, bottom: .currentLyric).choosing(.nextLyric, for: .top)
                == MiniPlayerRows(top: .nextLyric, bottom: .currentLyric))
        #expect(MiniPlayerRows.standard.choosing(.album, for: .bottom) == MiniPlayerRows(top: .title, bottom: .album))
    }
}
