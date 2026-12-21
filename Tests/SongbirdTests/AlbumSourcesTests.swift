import Foundation
import ServerKit
import SongbirdModels
import Testing

struct AlbumSourcesTests {
    private static let album = AlbumSummary(id: "album-1", title: "Paper Moons", artist: "Juno Reyes")

    private static func song(_ id: String, track: Int) -> LibraryTrack {
        LibraryTrack(
            track: PlayableTrack(
                id: id, title: id, artist: "Juno Reyes", discNumber: 1, trackNumber: track, duration: 100)
        )
    }

    private static func detail(_ tracks: [LibraryTrack]) -> AlbumDetail {
        AlbumDetail(
            summary: album, genres: [], songCount: tracks.count, totalDuration: Double(tracks.count) * 100,
            playCount: 0, quality: nil, releaseDate: nil, label: nil, tracks: tracks, moreFromArtist: [])
    }

    private static let service = AllstarrAlbumTwins.Twin(
        id: "alb_1", pageID: "ext-deezer-album-1", title: "Paper Moons")

    @Test func missingSongsJoinInAlbumOrder() {
        let twins = AllstarrAlbumTwins(
            serviceAlbum: Self.service, missingSongs: [Self.song("ext-1", track: 1), Self.song("ext-3", track: 3)])
        let whole = twins.wholeAlbum(Self.detail([Self.song("own-2", track: 2)]))
        #expect(whole.tracks.map(\.id) == ["ext-1", "own-2", "ext-3"])
        #expect(whole.songCount == 3)
        #expect(whole.totalDuration == 300)
    }

    /// A song the library already lists was counted twice in the source menu but shown once on the page.
    @Test func theMenuCountsTheSongsThePageShows() {
        let twins = AllstarrAlbumTwins(
            serviceAlbum: Self.service, missingSongs: [Self.song("own-1", track: 1), Self.song("ext-2", track: 2)])
        let library = Self.detail([Self.song("own-1", track: 1)])
        let origin = AlbumSourceOrigin(accountID: nil, summary: Self.album, library: library, twins: twins)
        #expect(origin.librarySongCount == 1)
        #expect(origin.wholeSongCount == 2)
        #expect(origin.wholeSongCount == twins.wholeAlbum(library).tracks.count)
    }

    /// Songs of an album nothing proves aren't shown, so they aren't counted either.
    @Test func songsWithoutAProvenAlbumStayOut() {
        let twins = AllstarrAlbumTwins(missingSongs: [Self.song("ext-2", track: 2)])
        let library = Self.detail([Self.song("own-1", track: 1)])
        #expect(twins.wholeAlbum(library) == library)
        let origin = AlbumSourceOrigin(accountID: nil, summary: Self.album, library: library, twins: twins)
        #expect(origin.wholeSongCount == 1)
    }

    @Test func countsStayUnknownUntilTheLibrarysAlbumLoads() {
        let origin = AlbumSourceOrigin(
            accountID: nil, summary: Self.album, library: nil, twins: AllstarrAlbumTwins(serviceAlbum: Self.service))
        #expect(origin.librarySongCount == nil && origin.wholeSongCount == nil)
    }
}
