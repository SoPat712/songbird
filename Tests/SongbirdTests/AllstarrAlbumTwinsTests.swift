import Foundation
import SongbirdModels
import Testing

@testable import ServerKit

/// Shapes from Allstarr's client contract for a library album read with `albumTwins`.
struct AllstarrAlbumTwinsTests {
    private let connection = JellyfinConnection(
        baseURL: URL(string: "https://jfm.example.com")!, authorization: "test-authorization", deviceId: "device-1",
        userId: "user-1", isAllstarr: true)

    private static func song(_ id: String, title: String, disc: Int, track: Int, lastPlayed: String = "null") -> String
    {
        #"{"id":"trk_\#(id)","aliases":["ext-spotiflac-deezer-song-\#(id)"],"isExternal":true,"libraryItemId":null,"provider":{"id":"deezer","name":"Deezer","iconUrl":null,"glyphUrl":null},"externalIds":{},"title":"\#(title)","artists":[{"id":"art_1","name":"Ada Mirren","aliases":["ext-spotiflac-deezer-artist-1"]}],"albumArtists":[],"featuring":[],"album":{"id":"alb_service","name":"Number Two","aliases":["ext-spotiflac-deezer-album-77"]},"disc":\#(disc),"track":\#(track),"durationMs":200000,"year":2020,"explicit":false,"artwork":null,"format":null,"trackGainDb":null,"albumGainDb":null,"saved":false,"playCount":null,"lastPlayedAt":\#(lastPlayed),"keep":{"state":"none","progress":null},"match":null,"lyrics":{"available":false,"format":null,"source":null}}"#
    }

    /// Every library song is on one Deezer album: the songs the library lacks come with their place on it, and the
    /// album opens by the older id its songs name, since the album itself sends only allstarr's.
    @Test func aProvenAlbumBringsItsMissingSongsInAlbumOrder() throws {
        let body = #"""
            {"album":{"id":"alb_lib","title":"Number Two"},"tracks":[],
             "serviceAlbum":{"id":"alb_service","title":"Number Two","artwork":{"url":"/allstarr/v1/artwork/77"},
               "provider":{"id":"deezer","name":"Deezer","iconUrl":"/allstarr/v1/providers/deezer/icon","glyphUrl":null},
               "year":2020,"songCount":4,"by":"songs"},
             "missingSongs":[\#(Self.song("2", title: "Second", disc: 1, track: 2)),
                             \#(Self.song("4", title: "Fourth", disc: 1, track: 4, lastPlayed: "\"2026-12-01T10:00:00Z\""))]}
            """#
        let twins = try #require(try AllstarrAlbumTwins.decode(Data(body.utf8), connection: connection))

        let album = try #require(twins.serviceAlbum)
        #expect(album.id == "alb_service" && album.pageID == "ext-spotiflac-deezer-album-77")
        #expect(album.provider?.name == "Deezer" && album.year == 2020 && album.songCount == 4)
        #expect(twins.missingSongs.map(\.track.title) == ["Second", "Fourth"])
        #expect(twins.missingSongs.map(\.id) == ["ext-spotiflac-deezer-song-2", "ext-spotiflac-deezer-song-4"])
        #expect(twins.missingSongs.map(\.track.trackNumber) == [2, 4])
        #expect(twins.couldBe.isEmpty)
    }

    /// A single that is in the library belongs to an album that isn't: the album's own list names the song by its
    /// recording, the missing songs by the library's copy, and the page showed it twice.
    @Test func aSongNamedByAnotherOfItsIDsIsntMissing() throws {
        let single = Self.song("libraryCopy", title: "First", disc: 1, track: 1)
            .replacing(#""libraryItemId":null"#, with: #""libraryItemId":"library-1""#)
            .replacing(
                #""aliases":["ext-spotiflac-deezer-song-libraryCopy"]"#,
                with: #""aliases":["trk_0123456789abcdef0123456789abcdef"]"#)
        let body = #"""
            {"album":{"id":"alb_lib","title":"Number Two"},
             "serviceAlbum":{"id":"alb_service","title":"Number Two","aliases":["ext-spotiflac-deezer-album-77"]},
             "missingSongs":[\#(single),\#(Self.song("2", title: "Second", disc: 1, track: 2))]}
            """#
        let twins = try #require(try AllstarrAlbumTwins.decode(Data(body.utf8), connection: connection))
        #expect(twins.missingSongs.map(\.id) == ["library-1", "ext-spotiflac-deezer-song-2"])

        func missing(from own: String...) -> [String] {
            let songs = own.map { LibraryTrack(track: PlayableTrack(id: $0, title: "First", artist: "Ada Mirren")) }
            return twins.songsMissing(from: songs).map(\.track.title)
        }
        #expect(missing(from: "ext-allstarr-song-01234567-89ab-cdef-0123-456789abcdef") == ["Second"])
        #expect(missing(from: "library-1") == ["Second"])
        #expect(missing(from: "ext-allstarr-song-ffffffff-89ab-cdef-0123-456789abcdef") == ["First", "Second"])
        #expect(missing(from: "library-1", "ext-spotiflac-deezer-song-2").isEmpty)
    }

    /// Nothing proven: the albums it could be, each with the server's reason. One that names only allstarr's id
    /// is kept, without a page to open.
    @Test func unprovenAlbumsComeWithTheirReasons() throws {
        let body = #"""
            {"album":{"id":"alb_lib","title":"Number Two"},
             "couldBe":[{"id":"alb_a","title":"Number Two (Deluxe)","artwork":null,"aliases":["ext-spotiflac-deezer-album-9"],
                         "provider":{"id":"deezer","name":"Deezer"},"songCount":14,"reason":"Same title and artist. Has 1 of the 2 songs here."},
                        {"id":"alb_b","title":"Number Two","artwork":null,"reason":""},
                        {"title":"broken"}]}
            """#
        let twins = try #require(try AllstarrAlbumTwins.decode(Data(body.utf8), connection: connection))

        #expect(twins.serviceAlbum == nil && twins.missingSongs.isEmpty)
        #expect(twins.couldBe.map(\.id) == ["alb_a", "alb_b"])
        #expect(twins.couldBe.map(\.pageID) == ["ext-spotiflac-deezer-album-9", nil])
        #expect(twins.couldBe[0].reason == "Same title and artist. Has 1 of the 2 songs here.")
        #expect(twins.couldBe[1].reason == nil)
    }

    /// Every service the album is on, in the server's order: the album being viewed and a second copy of one
    /// service are left out, and a resting service stays listed but unavailable.
    @Test func everyServiceTheAlbumIsOnIsListedOnce() throws {
        let body = #"""
            {"album":{"id":"alb_lib","title":"Unbroken"},
             "serviceAlbum":{"id":"alb_t","title":"Unbroken","provider":{"id":"tidal","name":"Tidal"},"aliases":["ext-tidal-album-5"]},
             "versions":[{"id":"alb_lib","title":"Unbroken","libraryId":"lib-1","current":true},
                         {"id":"alb_am","title":"Unbroken","provider":{"id":"applemusic","name":"Apple Music"},
                          "aliases":["ext-spotiflac-apple-music-album-3"],"songCount":15,"available":false},
                         {"id":"alb_t","title":"Unbroken","provider":{"id":"tidal","name":"Tidal"},"aliases":["ext-tidal-album-5"],"songCount":15},
                         {"id":"alb_t2","title":"Unbroken","provider":{"id":"tidal","name":"Tidal"},"aliases":["ext-tidal-album-6"]},
                         {"id":"alb_x","title":"Unbroken","provider":{"id":"deezer","name":"Deezer"}}]}
            """#
        let twins = try #require(try AllstarrAlbumTwins.decode(Data(body.utf8), connection: connection))

        #expect(twins.serviceSources.map(\.id) == ["alb_am", "alb_t"])
        #expect(twins.serviceSources.map(\.isAvailable) == [false, true])
        // The songs streamed for the library's album are then on both, and carry neither's mark.
        #expect(twins.isOnSeveralServices)
    }

    @Test func twoServicesOfOneNameAreBothListed() throws {
        let body = #"""
            {"versions":[{"id":"alb_a","title":"Unbroken","provider":{"id":"tidal","name":"Tidal"},"aliases":["ext-tidal-album-5"]},
                         {"id":"alb_b","title":"Unbroken","provider":{"id":"spotiflac-tidal","name":"Tidal"},
                          "aliases":["ext-spotiflac-tidal-album-5"]}]}
            """#
        let twins = try #require(try AllstarrAlbumTwins.decode(Data(body.utf8), connection: connection))
        #expect(twins.serviceSources.map(\.id) == ["alb_a", "alb_b"])
        #expect(!twins.isOnSeveralServices)
    }

    /// An older server's single proven album is the only source.
    @Test func withoutAListTheProvenAlbumStandsAlone() throws {
        let body = #"""
            {"serviceAlbum":{"id":"alb_t","title":"Unbroken","provider":{"id":"tidal","name":"Tidal"},"aliases":["ext-tidal-album-5"]}}
            """#
        let twins = try #require(try AllstarrAlbumTwins.decode(Data(body.utf8), connection: connection))
        #expect(twins.serviceSources.map(\.pageID) == ["ext-tidal-album-5"])
        #expect(!twins.isOnSeveralServices)
    }

    /// A service's album that is one of the library's lists the library's album apart, and itself among the services
    /// under the id its page was opened with.
    @Test func aServiceAlbumNamesTheLibraryAlbumItIs() throws {
        let body = #"""
            {"versions":[{"id":"alb_lib","title":"Unbroken","libraryId":"lib-1","songCount":1,
                          "provider":{"id":"jellyfin","name":"Jellyfin"},"current":false},
                         {"id":"alb_am","title":"Unbroken","provider":{"id":"applemusic","name":"Apple Music"},
                          "aliases":["ext-apple-music-album-3"],"songCount":15,"current":true},
                         {"id":"alb_d","title":"Unbroken","provider":{"id":"deezer","name":"Deezer"},
                          "aliases":["ext-deezer-album-7"],"songCount":15}]}
            """#
        let twins = try #require(
            try AllstarrAlbumTwins.decode(
                Data(body.utf8), connection: connection, serviceAlbumID: "ext-spotiflac-apple-music-album-3"))
        #expect(twins.libraryAlbum?.pageID == "lib-1" && twins.libraryAlbum?.songCount == 1)
        #expect(
            twins.serviceSources.map(\.pageID) == ["ext-spotiflac-apple-music-album-3", "ext-deezer-album-7"])
        // A service's own page keeps that service's mark on its songs. Opened by itself, as from search, it is allstarr's.
        #expect(!twins.isOnSeveralServices)
        #expect(twins.hasSeveralServices && twins.hasOtherSources && !twins.joinsServices)

        let origin = try #require(AlbumSourceOrigin(accountID: nil, artist: "Ada Mirren", twins: twins))
        #expect(origin.summary.id == "lib-1" && origin.summary.artist == "Ada Mirren")
        #expect(origin.librarySongCount == 1 && origin.wholeSongCount == 15)
    }

    /// One that isn't in the library has no other sources, whatever else the answer says.
    @Test func aServiceAlbumOutsideTheLibraryHasNoSources() throws {
        let body = #"""
            {"versions":[{"id":"alb_am","title":"25","provider":{"id":"applemusic","name":"Apple Music"},"current":true}],
             "couldBe":[{"id":"alb_x","title":"25","libraryId":"lib-2"}]}
            """#
        let twins = try #require(
            try AllstarrAlbumTwins.decode(Data(body.utf8), connection: connection, serviceAlbumID: "ext-am-album-1"))
        #expect(twins.serviceSources.isEmpty && twins.libraryAlbum == nil && !twins.isRecognized)
        #expect(AlbumSourceOrigin(accountID: nil, artist: "Ada Mirren", twins: twins) == nil)
    }

    /// One that other services have too is allstarr's album, with every service's release to pick from.
    @Test func aServiceAlbumOutsideTheLibraryListsEveryServiceThatHasIt() throws {
        let body = #"""
            {"versions":[
               {"id":"alb_d","title":"Number Two (Deluxe)","provider":{"id":"orbit","name":"Orbit"},"songCount":14,
                "aliases":["ext-orbit-album-7"],"by":"songs","current":false},
               {"id":"alb_a","title":"Number Two","provider":{"id":"comet","name":"Comet"},"songCount":13,
                "aliases":["ext-comet-album-2"],"current":true},
               {"id":"alb_b","title":"Number Two","provider":{"id":"nova","name":"Nova"},"songCount":13,
                "aliases":["ext-nova-album-3"],"current":false,"available":false}]}
            """#
        let twins = try #require(
            try AllstarrAlbumTwins.decode(Data(body.utf8), connection: connection, serviceAlbumID: "ext-comet-album-9"))

        #expect(twins.joinsServices && twins.isRecognized && !twins.isPending && twins.libraryAlbum == nil)
        // The page's own release goes by the id the page was opened with.
        #expect(
            twins.serviceSources.map(\.pageID) == ["ext-orbit-album-7", "ext-comet-album-9", "ext-nova-album-3"])
        #expect(twins.serviceSources.map(\.isAvailable) == [true, true, false])
        // Nothing of the library's to have come from.
        #expect(AlbumSourceOrigin(accountID: nil, artist: "Ada Mirren", twins: twins) == nil)
    }

    /// The services are asked behind the first answer, which says so; the page asks again only while it does.
    @Test func aServiceAlbumSaysThatItsServicesAreStillBeingAsked() throws {
        func twins(_ body: String) throws -> AllstarrAlbumTwins? {
            try AllstarrAlbumTwins.decode(Data(body.utf8), connection: connection, serviceAlbumID: "ext-comet-album-2")
        }
        let asking = try #require(try twins(#"{"album":{"id":"alb_a","title":"Number Two"},"versionsPending":true}"#))
        #expect(asking.isPending && !asking.isRecognized && !asking.joinsServices)
        #expect(try twins(#"{"album":{"id":"alb_a","title":"Number Two"},"versionsPending":false}"#) == nil)
        #expect(try twins(#"{"album":{"id":"alb_a","title":"Number Two"},"versionsPending":"soon"}"#) == nil)
    }

    /// A service's album of the same name as one in the library, with nothing to prove it: the library's is offered to
    /// decide about, and isn't one of the page's sources.
    @Test func aServiceAlbumOffersTheLibraryAlbumItCouldBe() throws {
        let body = #"""
            {"album":{"id":"alb_a","title":"Number Two"},
             "couldBe":[{"id":"alb_lib","title":"Number Two","libraryId":"lib-1","songCount":3,"reason":"Same title and artist."},
                        {"id":"alb_x","title":"Number Two"}]}
            """#
        let twins = try #require(
            try AllstarrAlbumTwins.decode(
                Data(body.utf8), connection: connection, serviceAlbumID: "ext-orbit-album-1"))

        #expect(twins.libraryCouldBe.map(\.pageID) == ["lib-1"])
        #expect(twins.libraryAlbum == nil && twins.couldBe.isEmpty && twins.serviceSources.isEmpty)
    }

    /// A service album, nothing found, or a slow service: none of the three fields, so nothing to show.
    @Test func anAnswerWithoutTwinsIsNil() throws {
        let body = #"{"album":{"id":"alb_lib","title":"Number Two"},"tracks":[]}"#
        #expect(try AllstarrAlbumTwins.decode(Data(body.utf8), connection: connection) == nil)
    }

    /// The page of an album that search found on several services opens as the joined album, before the server's answer.
    @Test func aSearchedAlbumOnSeveralServicesIsJoinedFromTheStart() throws {
        let album = AlbumSummary(id: "ext-deezer-album-1", title: "Number Two", artist: "Ada Mirren", year: 2020)
        func provider(_ source: SearchResultSource) -> AllstarrProvider {
            AllstarrProvider(id: source.id, name: source.name ?? source.id, iconURL: nil, glyphURL: nil)
        }
        let tidal = SearchResultSource(id: "tidal", name: "Tidal", itemID: "ext-tidal-album-2")
        let qobuz = SearchResultSource(id: "qobuz", name: "Qobuz", itemID: "alb_3")
        let relay = SearchResultSource(id: "relay-deezer", name: "Deezer", itemID: "ext-relay-album-4")
        let deezer = SearchResultSource(id: "deezer", name: "Deezer", alsoOn: [tidal, relay, qobuz])

        let twins = try #require(AllstarrAlbumTwins(searched: deezer, album: album, provider: provider))
        #expect(twins.joinsServices && twins.isPending)
        #expect(twins.versions.map(\.provider?.name) == ["Deezer", "Tidal", "Qobuz"])
        // Only a service's own id opens a page.
        #expect(twins.serviceSources.map(\.pageID) == ["ext-deezer-album-1", "ext-tidal-album-2"])

        // One service alone joins nothing, and an album the library has belongs to the library's page.
        let alone = SearchResultSource(id: "deezer", name: "Deezer")
        #expect(AllstarrAlbumTwins(searched: alone, album: album, provider: provider) == nil)
        let library = SearchResultSource(id: "jellyfin", name: "Jellyfin", itemID: "0123456789abcdef")
        let inLibrary = SearchResultSource(id: "deezer", name: "Deezer", alsoOn: [tidal, library])
        #expect(AllstarrAlbumTwins(searched: inLibrary, album: album, provider: provider) == nil)
    }
}
