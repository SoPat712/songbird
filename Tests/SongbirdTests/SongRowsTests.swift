import SongbirdModels
import Testing

struct SongRowsTests {
    private func songs(_ titles: [String]) -> [LibraryTrack] {
        titles.map { LibraryTrack(track: PlayableTrack(id: $0, title: $0, artist: "Artist", album: "", duration: 1)) }
    }

    private func titles(_ rows: SongRows) -> [String] { rows.listed.map(\.track.title) }

    /// Rows may only be added below the ones there are.
    private func expectAppends(_ rows: SongRows, to earlier: SongRows) {
        #expect(titles(rows).starts(with: titles(earlier)))
    }

    @Test func titlesWithoutALetterWaitForTheEndOfTheLetters() {
        var rows = SongRows(isByTitle: true)
        rows.append(songs(["99 Problems", "About", "Adore"]), total: 7)
        #expect(titles(rows) == ["About", "Adore"])
        #expect(rows.waiting.map(\.id) == ["99 Problems"])
        #expect(!rows.holds("#"))

        var further = rows
        further.append(songs(["After", "Bad Idea"]), total: 7)
        expectAppends(further, to: rows)
        rows = further
        further.append(songs(["Zoom", "夜に駆ける"]), total: 7)
        expectAppends(further, to: rows)
        #expect(
            titles(further) == ["About", "Adore", "After", "Bad Idea", "Zoom", "99 Problems", "夜に駆ける"])
        #expect(further.sections.map(\.id) == ["A", "B", "Z", "#"])
        #expect(further.waiting.isEmpty)
        #expect(!further.hasMore)
    }

    @Test func aBracketedTitleStandsWhereTheServerHasIt() {
        var rows = SongRows(isByTitle: true)
        rows.append(songs(["99 Problems", "Jolene", "(Just One) Touch"]), total: 5)
        rows.append(songs(["'Justify'", "Kite"]), total: 5)
        #expect(rows.sections.map(\.id) == ["J", "K", "#"])
        #expect(rows.sections[0].songs.map(\.id) == ["Jolene", "(Just One) Touch", "'Justify'"])

        // A server that keeps punctuation puts them all first.
        rows = SongRows(isByTitle: true)
        rows.append(songs(["'Justify'", "(Just One) Touch", "99 Problems", "Jolene", "Kite"]), total: 5)
        #expect(rows.sections.last?.songs.map(\.id) == ["'Justify'", "(Just One) Touch", "99 Problems"])
    }

    @Test func aWindowThatStartsAtALetterEndsWithWhatComesBeforeTheLetters() {
        var rows = SongRows(isByTitle: true, start: 500)
        rows.append(songs(["Mars", "Zoom"]), total: 502)
        #expect(rows.reachesEnd)
        #expect(rows.hasMore)
        #expect(rows.hasEarlier)
        let before = rows
        rows.appendOpening(songs(["1 Thing", "2 Things"]), of: 3)
        expectAppends(rows, to: before)
        #expect(rows.hasMore)
        rows.appendOpening(songs(["3 Things"]), of: 3)
        #expect(titles(rows) == ["Mars", "Zoom", "1 Thing", "2 Things", "3 Things"])
        #expect(!rows.hasMore)

        rows.prepend(songs(["Lamp", "Maple"]), from: 498, total: 502)
        #expect(titles(rows) == ["Lamp", "Maple", "Mars", "Zoom", "1 Thing", "2 Things", "3 Things"])
        #expect(rows.start == 498)
        #expect(rows.end == 502)
    }

    @Test func aListFromItsLettersOnHasNothingEarlier() {
        var rows = SongRows(isByTitle: true, start: 260, openingCount: 260)
        rows.append(songs(["About", "Bad Idea"]), total: 900)
        #expect(!rows.hasEarlier)
        #expect(rows.hasMore)
        #expect(titles(rows) == ["About", "Bad Idea"])
        // What plays from here goes on with the ones before the letters, as the page lists them.
        #expect(rows.missingOpening == .init(loaded: 0, count: 260))
        rows.appendOpening(songs(["1 Thing", "2 Things"]), of: 260)
        #expect(rows.missingOpening == .init(loaded: 2, count: 260))
        rows.appendOpening([], of: 260)
        #expect(rows.missingOpening == nil)
        #expect(SongRows(isByTitle: true, start: 500).missingOpening == .init(loaded: 0, count: nil))
        #expect(SongRows(isByTitle: true).missingOpening == nil)
        #expect(SongRows(isByTitle: false, start: 500).missingOpening == nil)
    }

    @Test func aPageWithoutLettersAfterOnesWithThemIsTheEnd() {
        var rows = SongRows(isByTitle: true)
        rows.append(songs(["99 Problems", "Zoom"]), total: 900)
        #expect(rows.sections.map(\.id) == ["Z"])
        let before = rows
        rows.append(songs(["夜に駆ける", "群青"]), total: 900)
        expectAppends(rows, to: before)
        #expect(rows.sections.map(\.id) == ["Z", "#"])
        #expect(rows.hasMore)
    }

    @Test func onlyTitlesWithoutALetterShowAtOnce() {
        var rows = SongRows(isByTitle: true)
        rows.append(songs(["1 Thing", "2 Things"]), total: 900)
        #expect(titles(rows) == ["1 Thing", "2 Things"])
    }

    @Test func repeatedSongsComeOnceAndASavedListIsWhole() {
        var rows = SongRows(isByTitle: true)
        rows.append(songs(["99 Problems", "About"]), count: 3, total: 900)
        rows.append(songs(["About", "Adore"]), total: 900)
        #expect(rows.end == 5)
        #expect(rows.songs.map(\.id) == ["99 Problems", "About", "Adore"])
        rows.finish()
        #expect(!rows.hasMore)
        #expect(titles(rows) == ["About", "Adore", "99 Problems"])
    }

    @Test func anotherOrderKeepsTheServersRows() {
        var rows = SongRows(isByTitle: false)
        rows.append(songs(["Zoom", "99 Problems", "About"]), total: 4)
        #expect(titles(rows) == ["Zoom", "99 Problems", "About"])
        #expect(rows.sections.isEmpty)
        #expect(rows.waiting.isEmpty)
        #expect(rows.isNearEnd("Zoom"))
        rows.append([], total: 4)
        #expect(!rows.hasMore)
    }
}
