import Foundation
import SongbirdModels
import Testing

@testable import ServerKit

struct AllstarrArtistPageTests {
    private let connection = JellyfinConnection(
        baseURL: URL(string: "https://music.example.com/jellyfin")!,
        authorization: #"MediaBrowser Client="Songbird", Token="test-token""#,
        deviceId: "device", userId: "user", isAllstarr: true
    )

    @Test func thePageSplitsSinglesAndFeaturesFromAlbumsAndOpensEachByItsPageID() throws {
        let body = #"""
            {"artist":{"id":"art_1","name":"Example Act"},"page":{
              "bio":"<p>An example act &amp; band.</p><p>Second line.</p>",
              "albums":[{"id":"alb_1","title":"First Album","artists":[{"id":"art_1","name":"Example Act"}],"year":2021,"isExternal":false,"artwork":null,"libraryId":"lib-album-1"}],
              "eps":[{"id":"alb_2","title":"Small EP","artists":[{"id":"art_1","name":"Example Act"}],"year":2022,"isExternal":true,"artwork":{"url":"/allstarr/v1/covers/x"},"aliases":["ext-deezer-album-2"]}],
              "singles":[{"id":"alb_3","title":"New Single","artists":[],"year":2024,"isExternal":true,"artwork":null,"aliases":["ext-deezer-album-3"]},
                         {"broken":true}],
              "appearsOn":[{"id":"alb_4","title":"A Soundtrack","artists":[{"id":"art_9","name":"Someone Else"}],"year":2020,"isExternal":false,"artwork":null,"libraryId":"lib-album-4"}],
              "similar":[{"id":"art_5","name":"Another Act","isExternal":true,"artwork":null,"aliases":["ext-deezer-artist-5"]}],
              "complete":false}}
            """#
        let page = try #require(try AllstarrService.artistPage(from: Data(body.utf8), connection: connection))
        #expect(page.albums.map(\.id) == ["lib-album-1"])
        // EPs and singles together, newest first; a row that can't be read is left out.
        #expect(page.singles.map(\.id) == ["ext-deezer-album-3", "ext-deezer-album-2"])
        #expect(page.appearsOn.map(\.artist) == ["Someone Else"])
        #expect(page.similar.map(\.id) == ["ext-deezer-artist-5"])
        #expect(page.bio == "An example act & band.\nSecond line.")
        #expect(!page.complete)
        #expect(page.hasShelves)
    }

    @Test func aPageTheServerLeavesOutIsNoPage() throws {
        #expect(
            try AllstarrService.artistPage(
                from: Data(#"{"artist":{"id":"art_1","name":"A"}}"#.utf8), connection: connection) == nil)
    }

    @Test(arguments: [
        ("https://open.spotify.com/track/abc123", true),
        ("https://music.apple.com/us/album/x/1", true),
        ("https://www.deezer.com/artist/27", true),
        ("https://listen.tidal.com/track/1", true),
        ("https://music.youtube.com/watch?v=x", true),
        ("https://example.com/track/1", true),
        ("ftp://example.com/track/1", false),
        ("https://", false),
        ("daft punk", false),
        ("https://open.spotify.com/track/abc another", false),
    ])
    func aPastedLinkIsRecognized(query: String, isLink: Bool) {
        #expect(searchIsLink(query) == isLink)
    }

    @Test func aLinkKeepsTheServersPickAsTheTopResult() {
        let song = SearchHit.artist(ArtistSummary(id: "a", name: "Example Act"))
        // Without a link the words must be in a name; with one the server's proposal stands.
        #expect(searchTopResult(query: "https://www.deezer.com/artist/27", proposed: song, hits: [song]) == song)
        #expect(searchTopResult(query: "unrelated words", proposed: song, hits: [song]) == nil)
    }
}
