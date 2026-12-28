import SongbirdModels
import SwiftUI

private enum LibraryPreviewData {
    static let albums = [
        AlbumSummary(id: "paper-moons", title: "Paper Moons", artist: "Juno Reyes", year: 2026),
        AlbumSummary(id: "fields", title: "Fields", artist: "Paper Harbor", year: 2025),
        AlbumSummary(id: "ember-season", title: "Ember Season", artist: "The Lantern Choir", year: 2026),
        AlbumSummary(id: "halcyon-days", title: "Halcyon Days", artist: "Marlowe Kane", year: 2026),
    ]

    static let detail = AlbumDetail(
        summary: albums[0],
        genres: ["Indie Folk"],
        songCount: 4,
        totalDuration: 864,
        playCount: 45,
        quality: AudioQuality(codec: "flac", isLossless: true, bitDepth: 24, sampleRate: 96_000),
        releaseDate: Date(timeIntervalSince1970: 1_772_798_400),
        label: "Northbound Records",
        tracks: [
            LibraryTrack(
                track: PlayableTrack(
                    id: "lantern-hour", title: "Lantern Hour", artist: "Juno Reyes", trackNumber: 1, duration: 211),
                playCount: 14
            ),
            LibraryTrack(
                track: PlayableTrack(
                    id: "two-moons", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren", trackNumber: 2,
                    duration: 252),
                playCount: 22,
                featuring: ["Ada Mirren"],
                isExplicit: true
            ),
            LibraryTrack(
                track: PlayableTrack(
                    id: "paper-moons-song", title: "Paper Moons", artist: "Juno Reyes", trackNumber: 3, duration: 177),
                playCount: 9
            ),
            LibraryTrack(
                track: PlayableTrack(
                    id: "cartographer", title: "Cartographer", artist: "Juno Reyes", trackNumber: 4, duration: 224)
            ),
        ],
        moreFromArtist: [
            AlbumSummary(id: "earlier-work", title: "Earlier Work", artist: "Juno Reyes", year: 2024, songCount: 11),
            AlbumSummary(id: "night-windows", title: "Night Windows", artist: "Juno Reyes", year: 2022, songCount: 1),
            AlbumSummary(id: "first-light", title: "First Light", artist: "Juno Reyes", year: 2019),
        ]
    )

    static let featuredOn: [AlbumFeature] = [
        .mix(
            AllstarrAppearance(
                kind: .mix, id: "daily-1", title: "Daily Mix 1", subtitle: "Made for you", coverURL: nil, songCount: 4,
                playlistId: nil
            )),
        .playlist(
            PlaylistAppearance(
                playlist: PlaylistSummary(id: "late-night", name: "Late night", songCount: 42, duration: 9_600),
                songCount: 3)),
        .playlist(
            PlaylistAppearance(
                playlist: PlaylistSummary(id: "road-trip", name: "Road trip", songCount: 88, duration: 19_800),
                songCount: 1)),
    ]

    static let suggestions: [AlbumSuggestion] = [
        .allstarr(
            AllstarrSimilarAlbum(
                album: AlbumSummary(
                    id: "ext-northern-glass", title: "Northern Glass", artist: "Vale Static", year: 2024, songCount: 11),
                artistId: nil, source: "stream", isExternal: true,
                provider: AllstarrProvider(id: "stream", name: "Stream", iconURL: nil)
            )),
        .library(AlbumSummary(id: "fields", title: "Fields", artist: "Paper Harbor", year: 2025, songCount: 9)),
        .library(
            AlbumSummary(
                id: "ember-season", title: "Ember Season", artist: "The Lantern Choir", year: 2026, songCount: 14)),
        .library(
            AlbumSummary(
                id: "harbor-lights", title: "Harbor Lights", artist: "Harbor & Vale", year: 2023, songCount: 10)),
    ]
}

#if DEBUG
/// `fixture-covers:albums`: Albums with its button and made-up albums, enough of them to scroll, without a server.
struct DebugAlbumsScreen: View {
    @State private var sort = AlbumSort.recentlyAdded

    private static let albums: [AlbumSummary] = (0..<120).map { index in
        let album = LibraryPreviewData.albums[index % LibraryPreviewData.albums.count]
        return AlbumSummary(
            id: "\(album.id)-\(index)", title: "\(album.title) \(index + 1)", artist: album.artist,
            year: 2026 - index % 30)
    }

    var body: some View {
        NavigationStack {
            LibraryContent(selection: .constant(.albums)) {
                AlbumsContent(
                    albums: sort == .title ? Self.albums.sorted { $0.title < $1.title } : Self.albums,
                    total: Self.albums.count, isLoading: false, hasError: false, refresh: {}, retry: {},
                    loadMore: { _ in })
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    AlbumsLayoutMenu(sort: $sort, choices: AlbumSort.allCases)
                    Button {
                    } label: {
                        Image(systemName: "shuffle").accessibilityHidden(true)
                    }
                    .accessibilityLabel("Shuffle all albums")
                }
            }
        }
    }
}
#endif

#Preview("Library · Albums") {
    NavigationStack {
        LibraryContent(selection: .constant(.albums)) {
            AlbumsContent(
                albums: LibraryPreviewData.albums,
                total: 248,
                isLoading: false,
                hasError: false,
                refresh: {},
                retry: {},
                loadMore: { _ in }
            )
        }
    }
}

#Preview("Album") {
    NavigationStack {
        AlbumContent(
            summary: LibraryPreviewData.albums[0],
            detail: LibraryPreviewData.detail,
            isLoading: false,
            hasError: false,
            currentTrackID: "two-moons",
            isPlaying: false,
            play: { _, _ in },
            retry: {},
            featuredOn: LibraryPreviewData.featuredOn,
            suggestions: LibraryPreviewData.suggestions
        )
    }
}

#Preview("Album · Accessibility") {
    NavigationStack {
        AlbumContent(
            summary: LibraryPreviewData.albums[0],
            detail: LibraryPreviewData.detail,
            isLoading: false,
            hasError: false,
            currentTrackID: "two-moons",
            isPlaying: false,
            play: { _, _ in },
            retry: {}
        )
        .dynamicTypeSize(.accessibility5)
        .preferredColorScheme(.dark)
    }
}

#Preview("Library · Albums · iPad") {
    NavigationStack {
        AlbumsContent(
            albums: LibraryPreviewData.albums,
            total: 248,
            isLoading: false,
            hasError: false,
            refresh: {},
            retry: {},
            loadMore: { _ in }
        )
        .navigationTitle("Albums")
        .hiddenNavigationTitle()
    }
    .measuresWidePage()
    .environment(\.usesTabletLayout, true)
    .frame(width: 870, height: 834)
}
