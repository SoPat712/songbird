import SongbirdModels
import Testing

@MainActor
struct SongSelectionTests {
    private func song(_ id: String) -> LibraryTrack {
        LibraryTrack(track: PlayableTrack(id: id, title: "Song \(id)", artist: "The Tidelines"))
    }

    @Test func picksKeepThePagesOrderAndASongTwiceIsOnePick() {
        let selection = SongSelection()
        selection.pageSongs = [song("a"), song("b"), song("c"), song("b")]
        selection.begin(with: song("c"))
        #expect(selection.isSelecting && selection.count == 1)
        selection.toggle(song("a"))
        selection.toggle(song("b"))
        #expect(selection.songs.map(\.track.id) == ["a", "b", "c"])
        selection.toggle(song("a"))
        #expect(selection.songs.map(\.track.id) == ["b", "c"])
    }

    @Test func selectAllThenDeselectAll() {
        let selection = SongSelection()
        selection.pageSongs = [song("a"), song("b")]
        selection.begin(with: song("a"))
        #expect(!selection.allArePicked)
        selection.toggleAll()
        #expect(selection.allArePicked && selection.count == 2)
        selection.toggleAll()
        #expect(selection.count == 0 && selection.isSelecting)
        selection.end()
        #expect(!selection.isSelecting)
    }

    @Test func aPickTheReloadedPageNoLongerListsStaysLast() {
        let selection = SongSelection()
        selection.pageSongs = [song("a"), song("b")]
        selection.begin(with: song("b"))
        selection.toggle(song("a"))
        selection.pageSongs = [song("a")]
        #expect(selection.songs.map(\.track.id) == ["a", "b"])
        #expect(selection.allArePicked)
    }
}
