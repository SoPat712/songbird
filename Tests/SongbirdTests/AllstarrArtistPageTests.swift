import Foundation
import SongbirdModels
@testable import ServerKit
import Testing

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
        #expect(try AllstarrService.artistPage(from: Data(#"{"artist":{"id":"art_1","name":"A"}}"#.utf8), connection: connection) == nil)
    }

    @Test func anArtistsDatesKeepNearbyApartAndOnlyHTTPSLinks() throws {
        let body = #"""
        {"status":"ready","source":"ticketmaster","artist":{"name":"Example Act","state":"ready","url":"https://www.ticketmaster.example/artist"},
         "nearby":[{"id":"c1","name":"Example Act","url":"https://www.ticketmaster.example/1","date":"2027-03-14","time":"20:00","status":"onSale","venue":{"name":"Example Hall","city":"Springfield","region":"IL","countryCode":"US"},"distanceKm":19.3}],
         "other":[{"id":"c2","name":"Example Act","url":"http://insecure.example/2","date":"2027-03-02","time":null,"status":"notYetOnSale","onSaleAt":"2027-01-09T15:00:00Z","venue":{"name":"Far Arena","city":"Shelbyville","countryCode":"US"}},
                  {"id":"c3","name":"Example Act","url":null,"date":null,"time":null,"status":"somethingNew","venue":null}],
         "moreDates":true}
        """#
        let concerts = try #require(try AllstarrService.artistConcerts(from: Data(body.utf8), connection: connection))
        #expect(concerts.nearby.map(\.id) == ["c1"])
        #expect(concerts.nearby.first?.status == .onSale)
        #expect(concerts.other.first?.url == nil)
        #expect(concerts.other.first?.onSaleAt != nil)
        #expect(concerts.other.last?.status == .unknown)
        // Every date, soonest first; a date still to be announced last.
        #expect(concerts.all.map(\.id) == ["c2", "c1", "c3"])
        #expect(concerts.moreDates)
        #expect(concerts.artistURL?.host() == "www.ticketmaster.example")
    }

    @Test func anArtistWithNoDatesShowsNoRow() throws {
        let body = #"{"status":"ready","artist":{"name":"A","state":"notFound"},"nearby":[],"other":[]}"#
        #expect(try AllstarrService.artistConcerts(from: Data(body.utf8), connection: connection) == nil)
    }

    @Test func followedArtistsOpenByTheirLibraryID() throws {
        let body = #"""
        {"status":"ready","artists":[
          {"artist":{"id":"art_1","name":"Near Act","imageUrl":null,"libraryId":"lib-artist-1"},"url":"https://www.ticketmaster.example/a","nearby":[{"id":"c1","name":"Near Act","date":"2027-04-01","status":"onSale"}],"otherCount":3},
          {"artist":{"id":"art_2","name":"Far Act","imageUrl":null,"aliases":["ext-deezer-artist-2"]},"nearby":[],"otherCount":5}],
         "followed":2,"pending":1,"notFound":0}
        """#
        let found = try #require(try AllstarrService.followedConcerts(from: Data(body.utf8), connection: connection))
        #expect(found.nearby.map(\.artist.id) == ["lib-artist-1"])
        #expect(found.artists.last?.artist.id == "ext-deezer-artist-2")
        #expect(found.pending == 1)
    }

    @Test func concertDatesStayOnTheVenuesDay() {
        let concert = AllstarrConcert(id: "c", name: "", date: "2027-03-14", time: "20:00")
        let day = ConcertFormatting.day(concert)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = ConcertFormatting.venueTimeZone
        #expect(day.map { calendar.component(.day, from: $0) } == 14)
        #expect(ConcertFormatting.day(AllstarrConcert(id: "c", name: "")) == nil)
    }

    @Test(arguments: [
        ("https://open.spotify.com/track/abc123", true),
        ("https://music.apple.com/us/album/x/1", true),
        ("https://www.deezer.com/artist/27", true),
        ("https://listen.tidal.com/track/1", true),
        ("https://music.youtube.com/watch?v=x", true),
        ("https://example.com/track/1", false),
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
