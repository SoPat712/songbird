import Foundation
import SongbirdModels
import Testing

struct AlbumShelfCaptionTests {
    @Test func albumTilesShowTheYearAndHowManySongs() {
        #expect(AlbumFormatting.yearAndSongs(album(year: 2024, songs: 1)) == "2024 · 1 song")
        #expect(AlbumFormatting.yearAndSongs(album(year: 2019, songs: 12)) == "2019 · 12 songs")
    }

    /// A self-released album's tags carry MusicBrainz's "[no label]", which the page printed as a label.
    @Test func theReleaseLineLeavesOutTheNoLabelPlaceholder() {
        #expect(AlbumFormatting.releaseLine(date: nil, label: "[no label]") == nil)
        #expect(AlbumFormatting.releaseLine(date: nil, label: " [No Label] ") == nil)
        #expect(AlbumFormatting.releaseLine(date: nil, label: "Atlantic") == "Atlantic")
    }

    /// A server that counts albums but not songs sends 0, and the row said "1 album · 0 songs".
    @Test func anArtistsZeroSongCountIsLeftOut() {
        #expect(ArtistFormatting.counts(ArtistSummary(id: "a", name: "A", albumCount: 1, songCount: 0)) == "1 album")
        #expect(
            ArtistFormatting.counts(ArtistSummary(id: "a", name: "A", albumCount: 2, songCount: 7))
                == "2 albums · 7 songs")
    }

    @Test func anUnknownCountLeavesTheYearAlone() {
        #expect(AlbumFormatting.yearAndSongs(album(year: 2024, songs: nil)) == "2024")
        #expect(AlbumFormatting.yearAndSongs(album(year: 2024, songs: 0)) == "2024")
        #expect(AlbumFormatting.yearAndSongs(album(year: nil, songs: 8)) == "8 songs")
        #expect(AlbumFormatting.yearAndSongs(album(year: nil, songs: nil)).isEmpty)
    }

    @Test func playlistTilesSayHowMuchOfTheAlbumTheyHold() {
        #expect(AlbumFormatting.songsFromAlbum(1) == "1 song from this album")
        #expect(AlbumFormatting.songsFromAlbum(3) == "3 songs from this album")
    }

    private func album(year: Int?, songs: Int?) -> AlbumSummary {
        AlbumSummary(id: "paper-moons", title: "Paper Moons", artist: "Juno Reyes", year: year, songCount: songs)
    }
}
