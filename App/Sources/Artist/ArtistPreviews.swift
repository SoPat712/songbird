import ServerKit
import SongbirdModels
import SwiftUI

private enum ArtistPreviewData {
    static let artist = ArtistSummary(id: "juno", name: "Juno Reyes", albumCount: 5, songCount: 64)
    static let artists = [
        ArtistSummary(id: "ada", name: "Ada Mirren", albumCount: 3, songCount: 41),
        ArtistSummary(id: "harbor", name: "Harbor & Vale", albumCount: 2, songCount: 24),
        artist,
        ArtistSummary(id: "paper-harbor", name: "Paper Harbor", albumCount: 1, songCount: 9),
    ]
    static let albums = [
        AlbumSummary(id: "paper-moons", title: "Paper Moons", artist: "Juno Reyes", year: 2026),
        AlbumSummary(id: "glasshouse", title: "Glasshouse Summer", artist: "Juno Reyes", year: 2023),
        AlbumSummary(id: "fields", title: "Fields", artist: "Juno Reyes", year: 2022),
        AlbumSummary(id: "earlier-work", title: "Earlier Work", artist: "Juno Reyes", year: 2020),
        AlbumSummary(id: "night-windows", title: "Night Windows", artist: "Juno Reyes", year: 2018),
    ]
    static let songs = [
        LibraryTrack(
            track: PlayableTrack(
                id: "two-moons", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren",
                artistId: "juno", album: "Paper Moons", albumId: "paper-moons", duration: 252
            ),
            playCount: 95,
            isFavorite: true
        ),
        LibraryTrack(
            track: PlayableTrack(
                id: "glasshouse-song", title: "Glasshouse Summer", artist: "Juno Reyes",
                artistId: "juno", album: "Glasshouse Summer", albumId: "glasshouse", duration: 218
            ),
            playCount: 70,
            isFavorite: true
        ),
        LibraryTrack(
            track: PlayableTrack(
                id: "lantern-hour", title: "Lantern Hour", artist: "Juno Reyes",
                artistId: "juno", album: "Paper Moons", albumId: "paper-moons", duration: 211
            ),
            playCount: 46,
            isFavorite: true
        ),
    ]
    static let detail = ArtistDetail(
        summary: artist,
        genres: ["Indie folk"],
        playCount: 211,
        latestRelease: albums[0],
        topSongs: songs,
        albums: albums,
        isFavorite: true
    )
    static let release = AlbumDetail(
        summary: albums[0], genres: ["Indie folk"], songCount: 12, totalDuration: 2_520,
        playCount: 141, quality: nil, releaseDate: Date(timeIntervalSince1970: 1_772_798_400),
        label: nil, tracks: [songs[0], songs[2]], moreFromArtist: []
    )
}

private struct ArtistsPreview: View {
    @State private var sort = ArtistSort.name

    var body: some View {
        ArtistsContent(
            artists: ArtistPreviewData.artists,
            total: 132,
            isLoading: false,
            hasError: false,
            sort: $sort,
            refresh: {},
            retry: {}
        )
        .navigationTitle("Artists")
        .hiddenNavigationTitle()
    }
}

private struct ArtistPreview: View {
    var body: some View {
        ArtistContent(
            summary: ArtistPreviewData.artist,
            detail: ArtistPreviewData.detail,
            latestReleaseDetail: ArtistPreviewData.release,
            isLoading: false,
            hasError: false,
            isPreparingPlayback: false,
            play: { _ in },
            radio: {},
            playTopSong: { _ in },
            showAll: { _ in },
            retry: {}
        )
    }
}

#Preview("Library · Artists") {
    NavigationStack { ArtistsPreview() }
}

#Preview("Artist · Landscape", traits: .fixedLayout(width: 844, height: 390)) {
    NavigationStack { ArtistPreview() }
        .environment(\.verticalSizeClass, .compact)
}

#Preview("Artists · Accessibility") {
    NavigationStack { ArtistsPreview() }
        .dynamicTypeSize(.accessibility5)
        .preferredColorScheme(.dark)
}

#Preview("Artist") {
    NavigationStack { ArtistPreview() }
}

#Preview("Artist · Accessibility") {
    NavigationStack { ArtistPreview() }
        .dynamicTypeSize(.accessibility5)
        .preferredColorScheme(.dark)
}

#Preview("Artist · All albums") {
    NavigationStack {
        ArtistAlbumsContent(artist: ArtistPreviewData.artist, albums: ArtistPreviewData.albums)
    }
}

#Preview("Artist · All albums · iPad") {
    NavigationStack {
        ArtistAlbumsContent(artist: ArtistPreviewData.artist, albums: ArtistPreviewData.albums)
    }
    .measuresWidePage()
    .environment(\.usesTabletLayout, true)
    .frame(width: 870, height: 834)
}
