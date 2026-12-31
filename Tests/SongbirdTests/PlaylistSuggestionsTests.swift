import Foundation
import SongbirdModels
import Testing

@MainActor
struct PlaylistSuggestionsTests {
    private func song(
        _ id: String, title: String? = nil, by artist: String? = nil, lasts: Double? = nil
    ) -> PlayableTrack {
        PlayableTrack(id: id, title: title ?? "Title \(id)", artist: artist ?? "Artist \(id)", duration: lasts)
    }

    private func songs(_ range: ClosedRange<Int>, prefix: String = "new") -> [PlayableTrack] {
        range.map { song("\(prefix)-\($0)") }
    }

    @Test func seedsComeFromAllOverTheListAndEveryRoundAsksAboutOthers() {
        let list = songs(1...30, prefix: "own")
        let first = PlaylistSuggestionPicks.seeds(from: list, round: 0).map(\.id)
        #expect(first == ["own-1", "own-11", "own-21"])
        #expect(Set(first).isDisjoint(with: PlaylistSuggestionPicks.seeds(from: list, round: 1).map(\.id)))
    }

    /// Nine songs by one artist at the top don't decide what goes with the list.
    @Test func seedsAreByDifferentArtistsWhereTheListHasThem() {
        let list = (1...9).map { song("own-\($0)", by: "Juno Reyes") } + [song("x", by: "Ada"), song("y", by: "Mira")]
        #expect(
            Set(PlaylistSuggestionPicks.seeds(from: list, round: 0).map(\.artist)) == ["Juno Reyes", "Ada", "Mira"])
        #expect(PlaylistSuggestionPicks.seeds(from: [song("only"), song("only")], round: 4).map(\.id) == ["only"])
        #expect(PlaylistSuggestionPicks.seeds(from: [], round: 0).isEmpty)
    }

    @Test func aSongSuggestedForTwoSeedsComesFirst() {
        let blended = PlaylistSuggestionPicks.blend([
            [song("a"), song("b"), song("both")], [song("c"), song("both")],
        ])
        #expect(blended.map(\.id) == ["both", "a", "c", "b"])
    }

    @Test func nothingFromTheListAndNoRecordingTwice() {
        let list = PlaylistSongSet([song("own", title: "Paper Boats", by: "Juno Reyes")])
        let found = [
            song("own"), song("other-copy", title: "Paper Boats - 2012 Remaster", by: "Juno Reyes"),
            song("a", title: "Harbor", by: "Mira Lund"), song("b", title: "Harbor (Live)", by: "Mira Lund, Ada Mirren"),
            song("c", title: "Harbor", by: "Someone Else"),
        ]
        let fresh = PlaylistSuggestionPicks.fresh(found, besides: list, offered: PlaylistSongSet())
        #expect(fresh.map(\.id) == ["a", "c"])
    }

    @Test func atMostTwoByOneArtistStandTogether() {
        let found = (1...6).map { song("j\($0)", by: "Juno Reyes") } + [song("a"), song("b"), song("c")]
        #expect(PlaylistSuggestionPicks.page(from: found, count: 5).map(\.id) == ["j1", "j2", "a", "b", "c"])
        #expect(
            PlaylistSuggestionPicks.page(from: found, count: 1, beside: Array(found.prefix(2))).map(\.id) == ["a"])
    }

    @Test func refreshingBringsOthersFirstFromWhatIsThere() async {
        let suggestions = PlaylistSuggestions()
        var requests = 0
        let source: PlaylistSuggestions.Source = { _, _ in
            requests += 1
            return songs(1...12)
        }
        let list = songs(1...20, prefix: "own")
        await suggestions.load(for: list, from: source)
        #expect(suggestions.shown.map(\.id) == ["new-1", "new-2", "new-3", "new-4", "new-5"])
        await suggestions.showOthers(for: list, from: source)
        #expect(suggestions.shown.map(\.id) == ["new-6", "new-7", "new-8", "new-9", "new-10"])
        #expect(requests == 1)
    }

    /// A server that always gives the same answer runs out; then the round begins again, without the ones on screen.
    @Test func whenEverythingWasShownTheRoundBeginsAgain() async {
        let suggestions = PlaylistSuggestions()
        let list = songs(1...20, prefix: "own")
        let source: PlaylistSuggestions.Source = { _, _ in songs(1...10) }
        await suggestions.load(for: list, from: source)
        await suggestions.showOthers(for: list, from: source)
        await suggestions.showOthers(for: list, from: source)
        #expect(suggestions.shown.map(\.id) == ["new-1", "new-2", "new-3", "new-4", "new-5"])
    }

    @Test func theServerIsToldWhatItNeedNotSuggest() async {
        let suggestions = PlaylistSuggestions()
        let list = songs(1...3, prefix: "own")
        var excluded: [[String]] = []
        let source: PlaylistSuggestions.Source = {
            excluded.append($1)
            return songs(1...5)
        }
        await suggestions.load(for: list, from: source)
        await suggestions.showOthers(for: list, from: source)
        #expect(excluded.first == ["own-1", "own-2", "own-3"])
        #expect(excluded.last == ["new-1", "new-2", "new-3", "new-4", "new-5", "own-1", "own-2", "own-3"])
    }

    @Test func anAddedSongMakesWayForTheNext() async {
        let suggestions = PlaylistSuggestions()
        await suggestions.load(for: songs(1...3, prefix: "own")) { _, _ in songs(1...6) }
        suggestions.makeWay("new-2")
        #expect(suggestions.shown.map(\.id) == ["new-1", "new-6", "new-3", "new-4", "new-5"])
        suggestions.makeWay("new-1")
        #expect(suggestions.shown.map(\.id) == ["new-6", "new-3", "new-4", "new-5"])
    }

    @Test func aFailureLeavesTheSongsOnScreen() async {
        let suggestions = PlaylistSuggestions()
        let list = songs(1...3, prefix: "own")
        await suggestions.load(for: list) { _, _ in songs(1...5) }
        await suggestions.showOthers(for: list) { _, _ in throw URLError(.timedOut) }
        #expect(suggestions.hasError && !suggestions.isLoading)
        #expect(suggestions.shown.count == 5)
    }

    /// The end of the list comes on screen again and again; a server with nothing to say is asked once.
    @Test func aListNothingGoesWithIsAskedAboutOnce() async {
        let suggestions = PlaylistSuggestions()
        var requests = 0
        let source: PlaylistSuggestions.Source = { _, _ in
            requests += 1
            return []
        }
        let list = songs(1...3, prefix: "own")
        await suggestions.load(for: list, from: source)
        await suggestions.load(for: list, from: source)
        #expect(requests == 1 && suggestions.shown.isEmpty)
        await suggestions.load(for: list + [song("own-4")], from: source)
        #expect(requests == 2)
        await suggestions.load(for: [], from: source)
        #expect(requests == 2)
    }

    /// Two files of the listener's own are two songs; a streamed one is the same song under any of its ids.
    @Test func aSongIsKnownByItsRecordingOnlyWhereItIsStreamed() {
        let own = PlaylistSongSet([song("file-1", title: "Harbor", by: "Mira Lund", lasts: 200)])
        #expect(own.holds(song("file-1")))
        #expect(!own.holds(song("file-2", title: "Harbor", by: "Mira Lund", lasts: 200)))
        #expect(own.holds(song("ext-example-song-1", title: "Harbor", by: "Mira Lund", lasts: 201)))
        #expect(!own.holds(song("ext-example-song-2", title: "Harbor (Live)", by: "Mira Lund", lasts: 260)))
        #expect(!own.holds(song("ext-example-song-3", title: "Harbor (Live)", by: "Mira Lund")))
    }
}
