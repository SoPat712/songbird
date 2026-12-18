import ServerKit
import SongbirdModels
import Testing

struct SearchResultOrderTests {
    @Test func untouchedResultsUseTheWholeServerOrder() {
        let shown = order(["a", "b", "c"], ["c", "new", "a"], below: 2, interacting: false)
        #expect(shown == ["c", "new", "a"])
    }

    @Test func touchedResultsKeepTheVisibleRowsAndEverythingAboveThem() {
        let shown = order(["a", "b", "c", "d", "e"], ["e", "c", "new", "b", "d", "a"], below: 3)
        #expect(shown == ["a", "b", "c", "e", "new", "d"])
    }

    @Test func removedVisibleHitsWaitUntilTheOrderIsReleased() {
        let frozen = order(["a", "b", "c", "d"], ["new", "d"], below: 2)
        #expect(frozen == ["a", "b", "new", "d"])
        let released = order(frozen, ["new", "d"], below: 2, interacting: false)
        #expect(released == ["new", "d"])
    }

    @Test func repeatedSnapshotsReplaceOnlyTheUnseenSuffix() {
        let first = order(["a", "b", "c", "d"], ["d", "new", "c", "a", "b"], below: 2)
        let second = order(first, ["c", "latest", "b", "a"], below: 2)
        #expect(second == ["a", "b", "c", "latest"])
    }

    @Test func scrollingBackToTheTopRestoresTheLatestFullOrder() {
        let frozen = order(["a", "b", "c"], ["c", "b", "a"], below: 2)
        let released = order(frozen, ["c", "b", "a"], below: 2, interacting: false)
        #expect(released == ["c", "b", "a"])
    }

    @Test func boundariesAreClampedAndRepeatedIdentitiesAreDropped() {
        #expect(order(["a", "b"], ["b", "b", "new", "a"], below: -1) == ["b", "new", "a"])
        #expect(order(["a", "b"], ["new", "b", "a"], below: 50) == ["a", "b", "new"])
        #expect(order([], ["a", "a", "b"], below: 50) == ["a", "b"])
    }

    @Test func visibleMetadataAndHeightsStayStableUntilRelease() {
        let old = hit("a", title: "Before")
        let replacement = hit("a", title: "After")
        let frozen = SearchResultOrder.shown(
            current: [old], incoming: [replacement], firstBelowViewport: 1, interacting: true)
        #expect(frozen == [old])
        let released = SearchResultOrder.shown(
            current: frozen, incoming: [replacement], firstBelowViewport: 1, interacting: false)
        #expect(released == [replacement])
    }

    @Test func aRetainedServerIdentityCannotAppearAgainAsAnotherKind() {
        let old = hit("shared")
        let replacement = SearchHit.album(AlbumSummary(id: "shared", title: "Album", artist: "Artist"))
        let frozen = SearchResultOrder.shown(
            current: [old], incoming: [replacement], firstBelowViewport: 1, interacting: true)
        #expect(frozen == [old])
    }

    private func order(_ current: [String], _ incoming: [String], below: Int, interacting: Bool = true) -> [String] {
        SearchResultOrder.shown(
            current: current.map { hit($0) }, incoming: incoming.map { hit($0) },
            firstBelowViewport: below, interacting: interacting
        ).map { hit in
            if case .song(let song) = hit { song.id } else { hit.id }
        }
    }

    private func hit(_ id: String, title: String = "Song") -> SearchHit {
        .song(LibraryTrack(track: PlayableTrack(id: id, title: title, artist: "Artist")))
    }
}
