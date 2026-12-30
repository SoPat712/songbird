import SongbirdModels
import Testing

struct SameAlbumTests {
    private func song(_ albumID: String?, _ album: String?, by artist: String = "Tate McRae") -> PlayableTrack {
        PlayableTrack(id: "song", title: "Song", artist: artist, album: album, albumId: albumID)
    }

    @Test func anAlbumsSongsFromTheLibraryAndAServiceBelongTogether() {
        let own = song("b1946ac92492d2347c6235b4d2611184", "So Close to What")
        let streamed = song("ext-deezer-album-1", "So Close To What")
        #expect(own.isOnSameAlbum(as: streamed) && streamed.isOnSameAlbum(as: own))
        #expect(own.isOnSameAlbum(as: song("ext-deezer-album-1", "So Close To What", by: "Tate McRae, Flo Milli")))
        #expect(song("ext-deezer-album-1", "One").isOnSameAlbum(as: song("ext-deezer-album-1", "Two")))
        #expect(song(nil, "One").isOnSameAlbum(as: song(nil, "One")))
    }

    @Test func otherAlbumsStayApart() {
        let own = song("b1946ac92492d2347c6235b4d2611184", "Greatest Hits")
        #expect(!own.isOnSameAlbum(as: song("ext-deezer-album-1", "Greatest Hits", by: "Queen")))
        #expect(!own.isOnSameAlbum(as: song("ext-deezer-album-1", "Greatest Hits (Live)")))
        // The library's own word: two editions can have one name.
        #expect(!own.isOnSameAlbum(as: song("591785b794601e212b260e25925636fd", "Greatest Hits")))
        #expect(!song(nil, nil).isOnSameAlbum(as: song(nil, nil)))
        #expect(!song("ext-deezer-album-1", "").isOnSameAlbum(as: song("ext-tidal-album-1", "")))
    }
}
