import ServerKit
import SongbirdModels
import Testing

struct PagePinsTests {
    private func album(_ id: String) -> PlaylistPin {
        .album(AlbumSummary(id: id, title: "Paper Moons", artist: "Juno Reyes"))
    }

    @Test func aPageIsPinnedUnderTheIDItWasOpenedWith() {
        let page = PagePins(album("answered"), openedAs: album("opened"))
        #expect(page.pinned(among: [album("other"), album("opened")]).map(\.id) == ["opened"])
        #expect(page.pinned(among: [album("answered"), album("opened")]).map(\.id) == ["answered", "opened"])
        #expect(page.pinned(among: [album("other")]).isEmpty)
    }

    @Test func anArtistWithTheSameIDIsAnotherPin() {
        let artist = PlaylistPin.artist(ArtistSummary(id: "opened", name: "Juno Reyes"))
        #expect(PagePins(album("opened")).pinned(among: [artist]).isEmpty)
    }

    @Test func pinsTheIDThatOpensAgainAfterARestart() {
        #expect(PagePins(album("answered"), openedAs: album("opened")).toPin?.id == "answered")
        #expect(PagePins(album("alb_1"), openedAs: album("ext-service-album-1")).toPin?.id == "ext-service-album-1")
        #expect(PagePins(album("alb_1")).toPin == nil)
    }
}
