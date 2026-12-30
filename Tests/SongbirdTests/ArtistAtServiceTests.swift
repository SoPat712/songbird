import Foundation
import ServerKit
import SongbirdModels
import Testing

struct ArtistAtServiceTests {
    private func place(_ id: String, _ provider: String) -> ArtistAtService {
        let artist = ArtistSummary(id: id, name: "Artist", artworkURL: nil)
        return ArtistAtService(
            artist: artist, provider: AllstarrProvider(id: provider, name: provider, iconURL: nil),
            whole: ArtistSummary(id: "a1b2", name: "Artist", artworkURL: nil))
    }

    private func detail(albums: [String], songs: [String] = []) -> ArtistDetail {
        let albums = albums.map { AlbumSummary(id: $0, title: $0, artist: "Artist") }
        return ArtistDetail(
            summary: ArtistSummary(id: "a1b2", name: "Artist", artworkURL: nil, albumCount: 28), genres: [],
            playCount: 0,
            latestRelease: albums.first,
            topSongs: songs.map {
                LibraryTrack(track: PlayableTrack(id: $0, title: $0, artist: "Artist", duration: 180))
            }, albums: albums, isFavorite: false)
    }

    /// A service artist's list from the server also has the artist's albums at other services.
    @Test func aServicesPageHasOnlyItsOwnAlbums() {
        let all = detail(
            albums: ["ext-orbit-relay-album-1", "ext-orbit-album-2", "ext-orbit-album-3", "ext-sable-album-4"],
            songs: ["ext-orbit-song-1", "c3d4"])
        let shown = place("ext-orbit-artist-9", "orbit").only(all)
        #expect(shown.albums.map(\.id) == ["ext-orbit-album-2", "ext-orbit-album-3"])
        #expect(shown.latestRelease?.id == "ext-orbit-album-2")
        #expect(shown.topSongs.count == 2)
        #expect(shown.summary.albumCount == 2)
        #expect(
            place("ext-orbit-relay-artist-9", "orbit-relay").only(all).albums.map(\.id) == ["ext-orbit-relay-album-1"])
    }

    @Test func theLibrarysPageHasNothingOfAService() {
        let library = place("a1b2", "jellyfin")
        let shown = library.only(
            detail(albums: ["ext-orbit-album-2", "e5f6", "alb_7"], songs: ["ext-orbit-song-1", "c3d4", "trk_8"]))
        #expect(shown.albums.map(\.id) == ["e5f6"])
        #expect(shown.latestRelease?.id == "e5f6")
        #expect(shown.topSongs.map(\.id) == ["c3d4"])
        #expect(library.service == nil)
        #expect(place("ext-orbit-artist-9", "orbit").service?.source == "orbit")
    }
}
