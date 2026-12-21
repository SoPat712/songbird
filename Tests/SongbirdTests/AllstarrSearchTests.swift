import Foundation
import SongbirdModels
import Testing

@testable import ServerKit

struct AllstarrSearchTests {
    private let connection = JellyfinConnection(
        baseURL: URL(string: "https://music.example")!, authorization: "token", deviceId: "device", userId: "listener",
        isAllstarr: true
    )
    private let library = SearchResultSource(id: "jellyfin", name: "Jellyfin")

    private static let track = #"""
        {"id":"trk_sWalk","aliases":["ext-spotiflac-tidal-web-song-tidal:187750592"],"libraryItemId":null,"canonicalRecordingId":null,
         "isExternal":true,"provider":{"id":"spotiflac-tidal-web","name":"Tidal","iconUrl":null,"glyphUrl":null},"externalIds":{"isrc":"GBAHS2100001"},
         "title":"Walk","artists":[{"id":"art_griff","name":"Griff","libraryId":"lib-griff"},{"id":null,"name":"Guest"}],
         "album":{"id":"alb_one","name":"One Foot In Front Of The Other","aliases":["ext-spotiflac-tidal-web-album-tidal:1"]},
         "disc":1,"track":7,"durationMs":152000,"artwork":{"url":"/allstarr/v1/artwork/walk"},
         "format":{"container":"flac","codec":"flac","bitrate":900000,"sampleRate":44100,"bitDepth":16},
         "trackGainDb":-7.5,"albumGainDb":null,"explicit":false,"saved":true,"playCount":3,"lastPlayedAt":null,
         "keep":{"state":"none","progress":null},"match":null,"lyrics":{"available":true,"format":"synced","source":"lrclib"}}
        """#

    /// A snapshot's hits become what the search screen shows, each under the id its page opens by: the media
    /// server's where the item is in the library, else its older service id; allstarr's own ids open nothing.
    @Test func hitsOpenByTheIdsPagesTake() throws {
        let line = #"""
            {"revision":2,"done":true,"providers":["jellyfin","deezer"],"late":["qobuz"],
             "top":{"id":"art_ash","kind":"artist","score":1,"source":"allstarr","sourceName":"Allstarr",
               "artist":{"id":"art_ash","name":"Ashnikko","isExternal":false,"artwork":{"url":"/Items/lib-ash/Images/Primary"},"libraryId":"lib-ash",
                 "alsoOn":[{"source":"jellyfin","sourceName":"Jellyfin","id":"art_ash","libraryId":"lib-ash"},
                           {"source":"deezer","sourceName":"Deezer","id":"art_dz","aliases":["ext-deezer-artist-5254662"]},
                           {"source":"deezer","sourceName":"Deezer","id":"art_dz2","aliases":["ext-deezer-artist-2"]}],
                 "namesakes":[]}},
             "items":[
               {"id":"trk_sWalk","kind":"song","score":0.9,"source":"spotiflac-tidal-web","sourceName":"Tidal","track":\#(Self.track),
                "alsoOn":[{"source":"spotiflac-tidal-web","sourceName":"Tidal","id":"trk_sWalk","aliases":["ext-spotiflac-tidal-web-song-tidal:187750592"]},
                          {"source":"deezer","sourceName":"Deezer","id":"trk_dz","aliases":["ext-deezer-song-9"]}]},
               {"id":"alb_one","kind":"album","score":0.8,"source":"deezer","sourceName":"Deezer",
                "album":{"id":"alb_one","title":"Smoochies","artists":[{"id":"art_ash","name":"Ashnikko","libraryId":"lib-ash"}],"year":2025,
                         "isExternal":true,"artwork":{"url":"/allstarr/v1/artwork/smoochies"},"aliases":["ext-spotiflac-deezer-album-deezer:833088501"]}},
               {"id":"art_jio","kind":"artist","score":0.7,"source":"spotiflac-jiosaavn","sourceName":"JioSaavn",
                "artist":{"id":"art_jio","name":"Ashnikko","isExternal":true,"artwork":null,"aliases":["ext-spotiflac-jiosaavn-artist-1550595"],
                          "alsoOn":[],"namesakes":[{"id":"art_ash","name":"Ashnikko","libraryId":"lib-ash"}]}},
               {"id":"pl_1","kind":"playlist","score":0.6,"source":"jellyfin","sourceName":"Jellyfin",
                "playlist":{"id":"pl_1","name":"Road trip","curator":null,"trackCount":42,"isExternal":false,"artwork":null,"libraryId":"lib-playlist"}},
               {"id":"art_ash","kind":"artist","score":1,"source":"allstarr","sourceName":"Allstarr",
                "artist":{"id":"art_ash","name":"Ashnikko","isExternal":false,"artwork":null,"libraryId":"lib-ash","alsoOn":[],"namesakes":[]}},
               {"id":"bad","kind":"song","track":{"id":"trk_incomplete"}}
             ],
             "sections":{"songs":[],"albums":[],"artists":[{"id":"art_jio","kind":"artist","score":0.7,"source":"spotiflac-jiosaavn",
                "artist":{"id":"art_jio","name":"Ashnikko","isExternal":true,"artwork":null,"aliases":["ext-spotiflac-jiosaavn-artist-1550595"]}}],"playlists":[]}}
            """#
        let snapshot = try AllstarrSearch.snapshot(from: Data(line.utf8), connection: connection, library: library)

        #expect(
            snapshot.revision == 2 && snapshot.done && snapshot.providers == ["jellyfin", "deezer"]
                && snapshot.late == ["qobuz"])
        #expect(snapshot.top?.id == "artist-lib-ash")
        #expect(
            snapshot.items.map(\.id) == [
                "song-ext-spotiflac-tidal-web-song-tidal:187750592",
                "album-ext-spotiflac-deezer-album-deezer:833088501",
                "artist-ext-spotiflac-jiosaavn-artist-1550595", "playlist-lib-playlist", "artist-lib-ash",
            ])
        #expect(snapshot.sections.artists.map(\.id) == ["artist-ext-spotiflac-jiosaavn-artist-1550595"])

        guard case .song(let song)? = snapshot.items.first else {
            Issue.record("no song")
            return
        }
        #expect(song.track.title == "Walk" && song.track.artist == "Griff, Guest" && song.track.artistId == "lib-griff")
        #expect(
            song.track.album == "One Foot In Front Of The Other"
                && song.track.albumId == "ext-spotiflac-tidal-web-album-tidal:1")
        #expect(song.track.duration == 152 && song.track.trackNumber == 7 && song.track.trackGain == -7.5)
        #expect(song.track.artworkURL?.path == "/allstarr/v1/artwork/walk")
        #expect(song.playCount == 3 && song.isFavorite && song.isExplicit == false)
        guard case .album(let album)? = snapshot.items.dropFirst().first else {
            Issue.record("no album")
            return
        }
        #expect(album.title == "Smoochies" && album.artist == "Ashnikko" && album.year == 2025)
        guard case .playlist(let playlist)? = snapshot.items.dropFirst(3).first else {
            Issue.record("no playlist")
            return
        }
        #expect(playlist.name == "Road trip" && playlist.songCount == 42)

        // The top artist's copy carries its places, each service once and by the id its page opens with; the
        // second copy in the list adds nothing and takes nothing away.
        let top = try #require(snapshot.sources["artist-lib-ash"])
        #expect(top.id == "allstarr" && top.name == "Allstarr")
        #expect(top.alsoOn.map(\.id) == ["jellyfin", "deezer"])
        #expect(top.alsoOn.map(\.itemID) == ["lib-ash", "ext-deezer-artist-5254662"])
        // A song's own copy is not listed among its other places.
        #expect(snapshot.sources["song-ext-spotiflac-tidal-web-song-tidal:187750592"]?.alsoOn.map(\.id) == ["deezer"])
        // An unproven namesake names the library artist it could be, by the id the Same Artist call takes.
        let jio = try #require(snapshot.sources["artist-ext-spotiflac-jiosaavn-artist-1550595"])
        #expect(jio.id == "spotiflac-jiosaavn" && jio.namesakes == [SearchNamesake(id: "lib-ash", name: "Ashnikko")])
        #expect(snapshot.sources["playlist-lib-playlist"]?.id == "jellyfin")
    }

    /// A service album's artist often has no id there: the name still shows under the album.
    @Test func aServiceAlbumsArtistWithoutAnIdStillNamesTheAlbum() throws {
        let line = #"""
            {"revision":1,"done":true,"providers":["deezer"],"late":[],"top":null,
             "items":[
               {"id":"alb_bunny","kind":"album","score":0.8,"source":"deezer","sourceName":"Deezer",
                "album":{"id":"alb_bunny","title":"Bunny","artists":[{"id":null,"name":"Willie J Healey"}],"year":2023,
                         "isExternal":true,"artwork":null,"aliases":["ext-deezer-album-1"]}}
             ],
             "sections":{"songs":[],"albums":[],"artists":[],"playlists":[]}}
            """#
        let snapshot = try AllstarrSearch.snapshot(from: Data(line.utf8), connection: connection, library: library)
        guard case .album(let album)? = snapshot.items.first else {
            Issue.record("no album")
            return
        }
        #expect(album.title == "Bunny" && album.artist == "Willie J Healey")
    }

    /// The request names every kind the stream returns.
    @Test func theRequestAsksForEveryKind() throws {
        let request = try AllstarrSearch.request(term: "charli xcx", limit: 40, connection: connection)
        let url = try #require(request.url)
        #expect(url.path(percentEncoded: false) == "/allstarr/v1/search")
        let query = Dictionary(
            uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map {
                ($0.name, $0.value ?? "")
            })
        #expect(query == ["q": "charli xcx", "limit": "40", "types": "songs,albums,artists,playlists"])
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/x-ndjson")
    }
}
