import SongbirdModels
import Testing

/// What stays on screen when a search fails or is replaced, and when the page has to say it found nothing.
struct SearchFailureTests {
    private let link = "https://open.spotify.com/track/abc123"

    private func album(_ id: String) -> SearchHit {
        .album(AlbumSummary(id: id, title: id, artist: "Artist"))
    }

    @Test func earlierResultsStayWhileTypingButNeverStandInForALink() {
        #expect(searchResultsCanStay(from: "paper", for: "paper m"))
        #expect(searchResultsCanStay(from: "", for: "paper"))
        #expect(!searchResultsCanStay(from: "paper", for: link))
        #expect(!searchResultsCanStay(from: link, for: "paper"))
        #expect(!searchResultsCanStay(from: link, for: link + "4"))
        // The link's own answer is shown.
        #expect(searchResultsCanStay(from: link, for: link))
    }

    @Test func playlistsAloneLeaveAllEmptyUnlessOneIsTheTopResult() {
        let playlist = SearchHit.playlist(PlaylistSummary(id: "p", name: "Evening", songCount: 1, duration: 180))
        #expect(searchAllIsEmpty(top: nil, hits: []))
        #expect(searchAllIsEmpty(top: nil, hits: [playlist]))
        #expect(!searchAllIsEmpty(top: playlist, hits: [playlist]))
        #expect(!searchAllIsEmpty(top: nil, hits: [playlist, album("a")]))
    }
}
