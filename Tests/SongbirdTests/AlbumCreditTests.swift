import SongbirdModels
import Testing

/// Whose name an album gets when only its songs are known, as offline.
struct AlbumCreditTests {
    private func song(_ artist: String, id: String? = nil) -> PlayableTrack {
        PlayableTrack(
            id: "\(artist)-\(id ?? "")", title: "Song", artist: artist, artistId: id, album: "Album", albumId: "a")
    }

    @Test func anArtistsAlbumCarriesTheArtistWithoutTheGuests() {
        let songs = [song("Juno Reyes & Low Hum", id: "juno"), song("Juno Reyes", id: "juno")]
        #expect(AlbumCredit.artist(of: songs) == "Juno Reyes")
    }

    @Test func aGuestsOwnSongDoesntRenameTheAlbum() {
        let songs = [song("Low Hum", id: "low"), song("Juno Reyes", id: "juno"), song("Juno Reyes", id: "juno")]
        #expect(AlbumCredit.artist(of: songs) == "Juno Reyes")
    }

    @Test func aCompilationBelongsToNobody() {
        let songs = [song("Low Hum", id: "low"), song("Juno Reyes", id: "juno"), song("Marlowe Kane", id: "kane")]
        #expect(AlbumCredit.artist(of: songs) == "Various Artists")
        #expect(AlbumCredit.artist(of: Array(songs.prefix(2))) == "Various Artists")
    }

    @Test func songsWithoutAnArtistsIdAreToldApartByName() {
        #expect(AlbumCredit.artist(of: [song("Beyonc\u{e9}"), song("beyonce")]) != "Various Artists")
        #expect(AlbumCredit.artist(of: [song("Low Hum"), song("Juno Reyes")]) == "Various Artists")
    }

    @Test func oneSongNamesItsAlbum() {
        #expect(AlbumCredit.artist(of: [song("Juno Reyes")]) == "Juno Reyes")
        #expect(AlbumCredit.artist(of: []).isEmpty)
    }
}
