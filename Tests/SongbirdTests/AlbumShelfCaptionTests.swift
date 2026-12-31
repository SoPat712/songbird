import Foundation
import SongbirdModels
import Testing

struct AlbumShelfCaptionTests {
    @Test func albumTilesShowTheYearAndHowManySongs() {
        #expect(AlbumFormatting.yearAndSongs(album(year: 2024, songs: 1)) == "2024 · 1 song")
        #expect(AlbumFormatting.yearAndSongs(album(year: 2019, songs: 12)) == "2019 · 12 songs")
    }

    /// With allstarr an album's page also has the songs the library lacks, so the library's count would be wrong.
    @Test func withAllstarrAShelfNamesTheYearAlone() {
        #expect(AlbumFormatting.shelfLine(album(year: 2025, songs: 5), isAllstarr: true) == "2025")
        #expect(AlbumFormatting.shelfLine(album(year: nil, songs: 5), isAllstarr: true).isEmpty)
        #expect(AlbumFormatting.shelfLine(album(year: 2025, songs: 5), isAllstarr: false) == "2025 · 5 songs")
    }

    /// A self-released album's tags carry MusicBrainz's "[no label]", which the page printed as a label.
    @Test func theReleaseLineLeavesOutTheNoLabelPlaceholder() {
        #expect(AlbumFormatting.releaseLine(date: nil, label: "[no label]") == nil)
        #expect(AlbumFormatting.releaseLine(date: nil, label: " [No Label] ") == nil)
        #expect(AlbumFormatting.releaseLine(date: nil, label: "Atlantic") == "Atlantic")
    }

    /// Release dates are days kept as midnight UTC, and the page said the day before in every American time zone.
    @Test func releaseDaysDoNotDependOnTheTimeZone() {
        let english = Locale(identifier: "en_US")
        let friday = Date(timeIntervalSince1970: 1_794_528_000)
        #expect(
            AlbumFormatting.releaseLine(date: friday, label: "Atlantic", locale: english)
                == "Released November 13, 2026 · Atlantic")
        let christmas = friday.addingTimeInterval(42 * 86_400)
        #expect(heading(friday, now: christmas, locale: english) == "LATEST RELEASE · NOV 13")
    }

    @Test func anOlderLatestReleaseSaysItsYear() {
        let english = Locale(identifier: "en_US")
        let july = Date(timeIntervalSince1970: 1_309_824_000)
        #expect(
            heading(july, now: Date(timeIntervalSince1970: 1_798_000_000), locale: english)
                == "LATEST RELEASE · JUL 5, 2011")
    }

    private func heading(_ released: Date, now: Date, locale: Locale) -> String {
        let summary = album(year: nil, songs: nil)
        let detail = AlbumDetail(
            summary: summary, genres: [], songCount: 0, totalDuration: 0, playCount: 0, quality: nil,
            releaseDate: released, label: nil, tracks: [], moreFromArtist: [])
        return ArtistFormatting.releaseHeading(summary, detail: detail, locale: locale, now: now)
    }

    /// A server that counts albums but not songs sends 0, and the row said "1 album · 0 songs".
    @Test func anArtistsZeroSongCountIsLeftOut() {
        #expect(ArtistFormatting.counts(ArtistSummary(id: "a", name: "A", albumCount: 1, songCount: 0)) == "1 album")
        #expect(
            ArtistFormatting.counts(ArtistSummary(id: "a", name: "A", albumCount: 2, songCount: 7))
                == "2 albums · 7 songs")
    }

    /// The server counts singles and releases of others too: "4 albums" stood over a shelf of three.
    @Test func anArtistsLineCountsTheAlbumsThePageLists() {
        func line(_ shown: Int?) -> String {
            ArtistFormatting.subtitle(
                summary: ArtistSummary(id: "a", name: "A", albumCount: 4), detail: nil, shownAlbums: shown,
                showsPlays: false)
        }
        #expect(line(nil) == "4 albums")
        #expect(line(3) == "3 albums")
        #expect(line(0).isEmpty)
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
