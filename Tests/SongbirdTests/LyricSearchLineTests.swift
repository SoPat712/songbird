import Foundation
import LyricsKit
import ServerKit
import SongbirdModels
import Testing

struct LyricSearchLineTests {
    private let lyrics = Lyrics(
        timing: .line,
        lines: [
            LyricLine(id: 0, start: 10, end: 20, text: "The lights are low"),
            LyricLine(id: 1, start: 20.125, end: 30, text: "Floating above the café"),
            LyricLine(id: 2, start: 30, end: 40, text: "Until the morning comes"),
        ])

    @Test func matchInsideSecondLineUsesItsStart() {
        let hit = hit(text: "Floating above the café", highlight: "Floating")

        #expect(LyricSearchLine.startMs(for: hit, in: lyrics) == 20_125)
    }

    @Test(arguments: ["FLOATING ABOVE THE CAFE", "floating above the cafe", "FlOaTiNg AbOvE tHe CaFé"])
    func matchingIgnoresCaseAndAccents(text: String) {
        let hit = hit(text: text, highlight: text)

        #expect(LyricSearchLine.startMs(for: hit, in: lyrics) == 20_125)
    }

    @Test(arguments: ["\n", " "])
    func textSpanningTwoLinesUsesTheHighlightedLine(separator: String) {
        let hit = hit(text: "The lights are low\(separator)Floating above the café", highlight: "Floating")

        #expect(LyricSearchLine.startMs(for: hit, in: lyrics) == 20_125)
    }

    @Test func noSyncedLyricsReturnsNone() {
        let hit = hit(text: "Floating above the café", highlight: "Floating")
        let plain = Lyrics(timing: .plain, lines: lyrics.lines)
        let untimed = Lyrics(timing: .line, lines: [LyricLine(id: 0, start: nil, end: nil, text: hit.text)])

        #expect(LyricSearchLine.startMs(for: hit, in: nil) == nil)
        #expect(LyricSearchLine.startMs(for: hit, in: plain) == nil)
        #expect(LyricSearchLine.startMs(for: hit, in: untimed) == nil)
        #expect(LyricSearchLine.startMs(for: hit, in: Lyrics(timing: .line, lines: [])) == nil)
    }

    @Test func unmatchedHighlightReturnsNone() {
        let hit = hit(text: "Something else entirely", highlight: "else")

        #expect(LyricSearchLine.startMs(for: hit, in: lyrics) == nil)
    }

    @Test func quoteContextDistinguishesRepeatedWords() {
        let lyrics = Lyrics(
            timing: .line,
            lines: [
                LyricLine(id: 0, start: 5, end: 10, text: "Floating out to sea"),
                LyricLine(id: 1, start: 20, end: 30, text: "Floating above the café"),
            ])
        let hit = hit(text: "Floating above the café", highlight: "Floating")

        #expect(LyricSearchLine.startMs(for: hit, in: lyrics) == 20_000)
    }

    @Test(arguments: ["\n", " "])
    func repeatedWordUsesItsHighlightedOccurrence(separator: String) throws {
        let lyrics = Lyrics(
            timing: .line,
            lines: [
                LyricLine(id: 0, start: 5, end: 10, text: "Floating out to sea"),
                LyricLine(id: 1, start: 20, end: 30, text: "Floating above the café"),
            ])
        let text = "Floating out to sea\(separator)Floating above the café"
        let range = try #require(text.range(of: "Floating", options: .backwards))
        var hit = hit(text: text, highlight: "Floating")
        hit.highlights = [NSRange(range, in: text)]

        #expect(LyricSearchLine.startMs(for: hit, in: lyrics) == 20_000)
    }

    private func service(_ id: String, text: String, playable: Bool = true) -> ServiceLyricHit {
        ServiceLyricHit(
            id: id, title: id, artist: "Artist \(id)", text: text, highlights: [],
            provider: AllstarrProvider(id: "lrclib", name: "LRCLIB", iconURL: nil),
            source: AllstarrProvider(id: "deezer", name: "Deezer", iconURL: nil),
            track: playable ? PlayableTrack(id: "ext-\(id)", title: id, artist: "Artist \(id)") : nil,
            trackIDs: ["ext-\(id)"])
    }

    private func match(_ id: String, text: String, external: Bool = false, score: Double = 0.5) -> LyricSearchHit {
        var found = hit(text: text, highlight: "")
        found.itemId = id
        found.title = id
        found.isExternal = external
        found.score = score
        return found
    }

    @Test func oneListRanksAServiceSongWithTheWholeLineAboveALibrarySongWithSomeWords() {
        let merged = LyricSearchLine.merged(
            [match("library-loose", text: "the night goes on", score: 0.85), match("library-some", text: "night")],
            services: [service("whole", text: "Meet me at the night market"), service("other", text: "nothing here")],
            for: "meet me at the night market", showsAll: false, hasOtherMatches: true)
        #expect(merged.card?.id == "service-whole")
        // A strong library match (the server scored it) leads the services' loose one; the loose library one waits.
        #expect(merged.rows.map(\.id) == ["match-library-loose", "service-other"])
        #expect(merged.hidden == 1)
    }

    @Test func betweenTwoAsGoodTheListenersOwnCopyComesFirst() {
        let merged = LyricSearchLine.merged(
            [
                match("stored", text: "lights are low tonight", external: true),
                match("own", text: "lights are low again"),
            ],
            services: [service("first", text: "when the lights are low")],
            for: "lights are low", showsAll: false, hasOtherMatches: true)
        #expect(merged.card?.id == "match-own")
        #expect(merged.rows.map(\.id) == ["match-stored", "service-first"])
    }

    @Test func theCardKeepsItsSongWhenABetterAnswerComesIn() {
        let library = [match("own", text: "lights are low again")]
        let first = LyricSearchLine.merged(
            library, services: [], for: "lights are low", showsAll: false, hasOtherMatches: true)
        let later = LyricSearchLine.merged(
            library, services: [service("whole", text: "Lights are low")], for: "lights are low", showsAll: false,
            hasOtherMatches: true, keepingCard: first.card?.id)
        #expect(first.card?.id == "match-own" && later.card?.id == "match-own")
        #expect(later.rows.map(\.id) == ["service-whole"])
    }

    @Test func aServiceSongWithNothingToPlayNeverTakesTheCard() {
        let merged = LyricSearchLine.merged(
            [], services: [service("unplayable", text: "lights are low", playable: false)], for: "lights are low",
            showsAll: false, hasOtherMatches: true)
        #expect(merged.card == nil && merged.rows.map(\.id) == ["service-unplayable"])
    }

    /// The All tab's Lyrics section: only for a typed line, and only songs that
    /// really have its words together.
    @Test func theAllTabShowsLyricsOnlyForATypedLineThatASongReallyHas() {
        var real = hit(text: "Something in the way that you walk", highlight: "Something")
        real.itemId = "walk"
        var second = real
        second.itemId = "dreamstate"
        second.title = "Dreamstate"
        var third = real
        third.itemId = "higher"
        third.title = "Higher"
        var loose = hit(text: "The way that I believe in you", highlight: "way")
        loose.itemId = "loose"
        loose.title = "Believe"
        loose.score = 0.65

        #expect(LyricSearchLine.readsAsLine("something in the way") && !LyricSearchLine.readsAsLine("charli xcx"))
        // Two at most, the strong ones, in the server's order.
        let shown = LyricSearchLine.allTabSection(
            [real, loose, second, third], for: "something in the way that you walk")
        #expect(shown.map(\.itemId) == ["walk", "dreamstate"])
        // A name-sized search asks for nothing, whatever the lyrics hold.
        #expect(LyricSearchLine.allTabSection([real], for: "walk").isEmpty)
        // Only loose matches: no section.
        #expect(LyricSearchLine.allTabSection([loose], for: "something in the way that you walk").isEmpty)
        // The same song held twice, once for each service it was streamed from, is listed once.
        var again = real
        again.itemId = "walk-again"
        again.artist = real.artist.uppercased()
        #expect(
            LyricSearchLine.allTabSection([real, again, second], for: "something in the way that you walk").map(
                \.itemId) == ["walk", "dreamstate"])
        #expect(
            LyricSearchLine.readsAsSentence("i just wanna make a lot")
                && !LyricSearchLine.readsAsSentence("taylor swift cruel summer"))
    }

    @Test func theLargeCardIsForALineThatHoldsTheWholePhrase() {
        let real = hit(text: "Something in the way that you walk", highlight: "Something")
        #expect(LyricSearchLine.holdsPhrase("something in the way that you walk", in: real))
        #expect(LyricSearchLine.holdsPhrase("In the way, that YOU", in: real))
        // Shares some of the words, in another order: a loose match.
        let loose = hit(text: "You walk the way that something told you in", highlight: "walk")
        #expect(!LyricSearchLine.holdsPhrase("something in the way that you walk", in: loose))
        #expect(!LyricSearchLine.holdsPhrase("   ", in: real))
        // One word typed: any line with that word holds it.
        #expect(LyricSearchLine.holdsPhrase("way", in: real))
        // The server's score decides too: 1 is the whole phrase, lower only some of the words.
        var scored = loose
        scored.score = 0.48
        #expect(!LyricSearchLine.isStrong(scored, for: "something in the way that you walk"))
        scored.score = 1
        #expect(LyricSearchLine.isStrong(scored, for: "something in the way that you walk"))
    }

    @Test func aServicesMatchFindsItsLineInTheSongsOwnLyrics() throws {
        let playable = ServiceLyricHit(
            id: "1", title: "Café", artist: "Juno Reyes", text: "Floating above the café",
            highlights: [NSRange(location: 0, length: 8)],
            provider: AllstarrProvider(id: "neteaselyrics", name: "NetEase", iconURL: nil),
            track: PlayableTrack(id: "ext-deezer-song-1", title: "Café", artist: "Juno Reyes"),
            trackIDs: ["ext-deezer-song-1"]
        )
        let lookup = try #require(LyricSearchLine.lookupHit(for: playable))
        #expect(lookup.itemId == "ext-deezer-song-1")
        #expect(LyricSearchLine.needsLookup(for: lookup))
        #expect(LyricSearchLine.startMs(for: lookup, in: lyrics) == 20_125)

        // Nothing playable was matched: there is no song whose lyrics could place the line.
        var unmatched = playable
        unmatched.track = nil
        #expect(LyricSearchLine.lookupHit(for: unmatched) == nil)
    }

    @Test func highlightsUseUTF16Offsets() {
        let hit = hit(text: "🌙 Floating above the café", highlight: "Floating")

        #expect(LyricSearchLine.startMs(for: hit, in: lyrics) == 20_125)
    }

    @Test func invalidHighlightRangesAreIgnored() {
        var hit = hit(text: "Floating above the café", highlight: "Floating")
        hit.highlights = [NSRange(location: -1, length: 3), NSRange(location: 1, length: Int.max)]

        #expect(LyricSearchLine.startMs(for: hit, in: lyrics) == 20_125)
    }

    @Test(arguments: [-1.0, Double.nan, Double.infinity, Double(Int64.max)])
    func unusableTimestampsReturnNone(start: Double) {
        let hit = hit(text: "Floating", highlight: "Floating")
        let lyrics = Lyrics(timing: .line, lines: [LyricLine(id: 0, start: start, end: nil, text: "Floating")])

        #expect(LyricSearchLine.startMs(for: hit, in: lyrics) == nil)
    }

    private func hit(text: String, highlight: String) -> LyricSearchHit {
        LyricSearchHit(
            itemId: "song", title: "Song", artist: "Artist", album: nil, albumId: nil, isExternal: false,
            text: text, startMs: nil, endMs: nil, before: nil, after: nil,
            highlights: text.range(of: highlight).map { [NSRange($0, in: text)] } ?? [],
            score: 1, source: .init(id: "stored", name: "Stored lyrics")
        )
    }
}
