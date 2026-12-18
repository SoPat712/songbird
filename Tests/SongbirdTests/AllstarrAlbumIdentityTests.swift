import Foundation
import SongbirdModels
import Testing

@testable import ServerKit

/// Shapes as Allstarr sent them from a real library on 183fbf2d, with the ids shortened.
struct AllstarrAlbumIdentityTests {
    /// A proven album: five of fifteen songs are the listener's. One row carries its own library song; the others
    /// are the listener's only through the album's `ownedTracks`, and every row is found by the older id a page holds.
    @Test func aProvenAlbumNamesTheRowsThatAreHis() throws {
        let body = #"""
            {"album":{"id":"alb_service","title":"Smoochies"},
             "libraryAlbum":{"id":"alb_lib","title":"Smoochies","artwork":{"url":"/allstarr/v1/artwork/smoochies"},
               "libraryId":"365075c3","year":2025,"songCount":5,"by":"songs","ownedSongs":3,
               "ownedTracks":[{"id":"trk_liquid","libraryItemId":"lib-liquid"},{"id":"trk_sGirl","libraryItemId":"lib-girl"},
                              {"id":"trk_sChichinya","libraryItemId":"lib-chichinya"},{"id":"trk_bad"}]},
             "tracks":[
               {"id":"trk_sGirl","aliases":["ext-spotiflac-deezer-song-deezer:1"],"libraryItemId":null,"title":"Smoochie Girl"},
               {"id":"trk_liquid","aliases":["ext-allstarr-song-9","ext-spotiflac-deezer-song-deezer:2"],"libraryItemId":"lib-liquid","title":"Liquid"},
               {"id":"trk_sTrinkets","aliases":["ext-spotiflac-deezer-song-deezer:3"],"libraryItemId":null,"title":"Trinkets"},
               {"id":"trk_sChichinya","aliases":["ext-spotiflac-deezer-song-deezer:4"],"title":"Chichinya"}
             ]}
            """#
        let identity = try AllstarrAlbumIdentity(answer: Data(body.utf8))

        let album = try #require(identity.libraryAlbum)
        #expect(album.libraryId == "365075c3" && album.title == "Smoochies" && album.by == "songs")
        #expect(album.year == 2025 && album.songCount == 5 && album.artworkPath == "/allstarr/v1/artwork/smoochies")
        #expect(album.ownedTracks.count == 3 && album.reason == nil)
        #expect(identity.couldBe.isEmpty && identity.ownedRowCount == 3)
        #expect(identity.ownedRows["ext-spotiflac-deezer-song-deezer:1"] == "lib-girl")
        #expect(identity.ownedRows["ext-spotiflac-deezer-song-deezer:2"] == "lib-liquid")
        #expect(
            identity.ownedRows["ext-allstarr-song-9"] == "lib-liquid"
                && identity.ownedRows["trk_liquid"] == "lib-liquid")
        #expect(identity.ownedRows["ext-spotiflac-deezer-song-deezer:4"] == "lib-chichinya")
        #expect(
            identity.ownedRows["ext-spotiflac-deezer-song-deezer:3"] == nil
                && identity.ownedRows["trk_sTrinkets"] == nil)
    }

    /// An album's own count covers that one library album. Songs the listener has as singles carry their own
    /// library song, and a row is counted once however it is known to be the listener's.
    @Test func rowsOwnedAsSinglesCountBesideTheAlbums() throws {
        let body = #"""
            {"album":{"id":"alb_service","title":"Charli"},
             "libraryAlbum":{"id":"alb_lib","title":"Charli","artwork":null,"libraryId":"charli-lib","songCount":2,"by":"titles",
               "ownedSongs":2,"ownedTracks":[{"id":"trk_a","libraryItemId":"lib-a"},{"id":"trk_b","libraryItemId":"lib-b"}]},
             "tracks":[
               {"id":"trk_a","aliases":["ext-a"],"libraryItemId":"lib-a"},
               {"id":"trk_b","aliases":["ext-b"]},
               {"id":"trk_c","aliases":["ext-c"],"libraryItemId":"lib-c-single"},
               {"id":"trk_d","aliases":["ext-d"],"libraryItemId":"lib-d-single"},
               {"id":"trk_e","aliases":["ext-e"]}
             ]}
            """#
        let identity = try AllstarrAlbumIdentity(answer: Data(body.utf8))

        #expect(identity.libraryAlbum?.ownedTracks.count == 2 && identity.libraryAlbum?.artworkPath == nil)
        #expect(identity.ownedRowCount == 4)
        #expect(identity.ownedRows["ext-c"] == "lib-c-single" && identity.ownedRows["ext-b"] == "lib-b")
        #expect(identity.ownedRows["ext-e"] == nil)
    }

    /// Albums it could be: two library albums that both hold it, and one that shares a single song. Each says why,
    /// and the shared rows are marked through their lists.
    @Test func albumsItCouldBeSayWhyAndShareTheirRows() throws {
        let twice = #"""
            {"album":{"id":"alb_service","title":"Lover"},
             "couldBe":[
               {"id":"alb_1","title":"Lover (deluxe album, version 2)","artwork":{"url":"/a/1"},"libraryId":"lover-deluxe","songCount":5,
                "ownedSongs":2,"ownedTracks":[{"id":"trk_1","libraryItemId":"lib-1"},{"id":"trk_2","libraryItemId":"lib-2"}],
                "reason":"Same album. Your library has it more than once."},
               {"id":"alb_2","title":"Lover","artwork":{"url":"/a/2"},"libraryId":"lover","songCount":1,
                "ownedSongs":1,"ownedTracks":[{"id":"trk_3","libraryItemId":"lib-3"}],
                "reason":"Same album. Your library has it more than once."},
               {"id":"alb_3","title":"No library id"}
             ],
             "tracks":[{"id":"trk_1","aliases":["ext-1"]},{"id":"trk_2","aliases":["ext-2"]},{"id":"trk_3","aliases":["ext-3"]},{"id":"trk_4","aliases":["ext-4"]}]}
            """#
        let identity = try AllstarrAlbumIdentity(answer: Data(twice.utf8))
        #expect(identity.libraryAlbum == nil && identity.couldBe.map(\.libraryId) == ["lover-deluxe", "lover"])
        #expect(
            identity.couldBe.allSatisfy {
                $0.by == nil && $0.reason == "Same album. Your library has it more than once."
            })
        #expect(
            identity.ownedRowCount == 3 && identity.ownedRows["ext-3"] == "lib-3" && identity.ownedRows["ext-4"] == nil)

        // Without the rows, the shared songs are known by allstarr's ids only.
        let starboy = #"""
            {"album":{"id":"alb_service","title":"Starboy"},
             "couldBe":[{"id":"alb_lib","title":"Starboy","artwork":{"url":"/a/s"},"libraryId":"7fc51519","year":2023,"songCount":2,"ownedSongs":1,
               "ownedTracks":[{"id":"trk_feel","libraryItemId":"82ee6467"}],"reason":"Same title and artist. Shares 1 of its 2 songs."}]}
            """#
        let bare = try AllstarrAlbumIdentity(answer: Data(starboy.utf8))
        #expect(
            bare.couldBe.first?.reason == "Same title and artist. Shares 1 of its 2 songs."
                && bare.couldBe.first?.year == 2023)
        #expect(bare.ownedRows == ["trk_feel": "82ee6467"] && bare.ownedRowCount == 1)

        // An album that says nothing reads as nothing.
        let none = try AllstarrAlbumIdentity(
            answer: Data(#"{"album":{"id":"alb_x","title":"X"},"tracks":[{"id":"trk_x"}]}"#.utf8))
        #expect(none.libraryAlbum == nil && none.couldBe.isEmpty && none.ownedRows.isEmpty && none.ownedRowCount == 0)
    }

    /// The read asks for the album with its rows, on servers that announce the feature, and says nothing otherwise.
    @Test func theReadAsksForTheAlbumWithItsRows() async throws {
        let server = ServerTestSession { request in
            let url = try #require(request.url)
            #expect(url.path(percentEncoded: false) == "/allstarr/v1/albums/ext-spotiflac-jiosaavn-album-11976406")
            #expect(url.query == "include=tracks")
            let response = try #require(
                HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                ))
            return (
                response,
                Data(
                    #"""
                    {"album":{"id":"alb_p","title":"Padman"},
                     "libraryAlbum":{"id":"alb_lib","title":"Padman","artwork":{"url":"/a/p"},"libraryId":"cfbedf6e","year":2017,"songCount":1,
                       "by":"titles","ownedSongs":1,"ownedTracks":[{"id":"trk_aaj","libraryItemId":"dd87d809"}]},
                     "tracks":[{"id":"trk_aaj","aliases":["ext-spotiflac-jiosaavn-song-tD4RoIPl"]},{"id":"trk_other","aliases":["ext-other"]}]}
                    """#.utf8)
            )
        }
        defer { withExtendedLifetime(server) {} }
        let connection = JellyfinConnection(
            baseURL: server.address, authorization: "token", deviceId: "device", userId: "listener", isAllstarr: true
        )
        let on = AllstarrService(
            connection: connection,
            capabilities: AllstarrCapabilities(
                serverVersion: "2", apiVersion: 2, features: ["albumIdentity": true]
            ))
        let identity = try #require(
            try await on.albumIdentity(
                serviceAlbumID: "ext-spotiflac-jiosaavn-album-11976406", session: server.session
            ))
        #expect(identity.libraryAlbum?.by == "titles" && identity.ownedRowCount == 1)
        #expect(identity.ownedRows["ext-spotiflac-jiosaavn-song-tD4RoIPl"] == "dd87d809")

        let off = AllstarrService(
            connection: connection,
            capabilities: AllstarrCapabilities(
                serverVersion: "2", apiVersion: 2, features: [:]
            ))
        #expect(try await off.albumIdentity(serviceAlbumID: "ext-x", session: server.session) == nil)
    }
}
