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

    @Test func onlyAFewOfTheLibrarysMatchesShowUntilAsked() {
        let hits = (1...8).map { index -> LyricSearchHit in
            var hit = hit(text: "line \(index)", highlight: "line")
            hit.itemId = "song-\(index)"
            return hit
        }
        // Every match strong (one word typed): the card and two rows, the rest under Show all.
        let strong = LyricSearchLine.listing(hits, for: "line", showsAll: false, hasOtherMatches: false)
        #expect(strong.card?.itemId == "song-1" && strong.cardIsLibrary)
        #expect(
            strong.library.map(\.itemId) == ["song-2", "song-3"] && strong.hiddenLibrary == 5
                && strong.libraryTotal == 8)
        #expect(LyricSearchLine.listing(hits, for: "line", showsAll: true, hasOtherMatches: false).library.count == 7)
        #expect(
            LyricSearchLine.listing(Array(hits.prefix(3)), for: "line", showsAll: false, hasOtherMatches: false).hidden
                == 0)

        // One real match and loose ones after it: only the real one shows.
        var mixed = hits
        for index in mixed.indices.dropFirst() { mixed[index].score = 0.48 }
        let one = LyricSearchLine.listing(
            mixed, for: "a phrase that isn't in them", showsAll: false, hasOtherMatches: false)
        #expect(one.card?.itemId == "song-1" && one.library.isEmpty && one.hidden == 7)

        // Nothing strong anywhere: no card, the first three, the rest under Show all.
        mixed[0].score = 0.6
        let loose = LyricSearchLine.listing(
            mixed, for: "a phrase that isn't in them", showsAll: false, hasOtherMatches: false)
        #expect(loose.card == nil)
        #expect(loose.library.map(\.itemId) == ["song-1", "song-2", "song-3"] && loose.hiddenLibrary == 5)
        // Nothing strong in the library while the services have matches: the loose ones wait, all of them.
        let waiting = LyricSearchLine.listing(
            mixed, for: "a phrase that isn't in them", showsAll: false, hasOtherMatches: true)
        #expect(waiting.library.isEmpty && waiting.hiddenLibrary == 8)
    }

    /// The server's stored-lyrics search also finds songs that aren't in the library (streamed before). Seen on
    /// 2026-11-17: the best match and two more rows stood under "In your library" and none was a library song.
    @Test func aSongThatIsNotInTheLibraryIsNotListedAsTheLibrarys() {
        func found(_ id: String, external: Bool, score: Double) -> LyricSearchHit {
            var hit = hit(text: "something in the way that you walk", highlight: "something")
            hit.itemId = id
            hit.isExternal = external
            hit.score = score
            if score < 0.8 { hit.text = "the way that I believe in you" }
            return hit
        }
        let hits = [
            found("ext-walk", external: true, score: 1), found("ext-dreamstate", external: true, score: 1),
            found("ext-next", external: true, score: 0.7), found("library-loose", external: false, score: 0.65),
        ]
        let listing = LyricSearchLine.listing(
            hits, for: "something in the way that you walk", showsAll: false, hasOtherMatches: true)
        // The best match keeps the card, wherever it is from, and says so by the group it stands in.
        #expect(listing.card?.itemId == "ext-walk" && !listing.cardIsLibrary)
        #expect(listing.stored.map(\.itemId) == ["ext-dreamstate"])
        #expect(listing.library.isEmpty)
        #expect(listing.hiddenLibrary == 1 && listing.libraryTotal == 1 && listing.hiddenStored == 1)

        let all = LyricSearchLine.listing(
            hits, for: "something in the way that you walk", showsAll: true, hasOtherMatches: true)
        #expect(
            all.stored.map(\.itemId) == ["ext-dreamstate", "ext-next"] && all.library.map(\.itemId) == ["library-loose"]
        )
        #expect(all.hidden == 0)
    }

    @Test func aStrongLibraryMatchTakesTheCardAheadOfAHigherScoredServiceMatch() {
        func found(_ id: String, external: Bool, score: Double) -> LyricSearchHit {
            var hit = hit(text: "maybe I'll get over you detour", highlight: "detour")
            hit.itemId = id
            hit.isExternal = external
            hit.score = score
            return hit
        }
        let hits = [
            found("ext-autobahn", external: true, score: 1), found("library-detour", external: false, score: 0.9),
            found("library-night", external: false, score: 0.85),
        ]
        let listing = LyricSearchLine.listing(hits, for: "detour", showsAll: false, hasOtherMatches: true)
        #expect(listing.card?.itemId == "library-detour" && listing.cardIsLibrary)
        #expect(listing.library.map(\.itemId) == ["library-night"])
        #expect(listing.stored.map(\.itemId) == ["ext-autobahn"])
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
