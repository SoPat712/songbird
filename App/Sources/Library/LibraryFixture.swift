#if DEBUG
import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// `fixture-library`: the Library with every kind of pin and no server. After a colon, more than one with commas:
/// `playing` (an artist's pin plays), `offline`, `loading`, `nopins`, `error`, and `pins` for the sheet where the pins
/// are arranged. `long` shows the tiles alone, with German names and counts of six digits.
struct LibraryFixtureScreen: View {
    var query = ""
    @State private var showsPins = false

    private var options: Set<String> { Set(query.split(separator: ",").map(String.init)) }

    var body: some View {
        let options = options
        let isLoading = options.contains("loading")
        NavigationStack {
            if options.contains("long") {
                ScrollView { LongLibraryTiles() }
            } else {
                LibraryLandingContent(
                    counts: isLoading
                        ? LibraryCategoryCounts()
                        : LibraryCategoryCounts(
                            songs: 7_209, albums: 1_111, playlists: 78, artists: 312, savedSongs: 240),
                    genres: isLoading ? nil : 48, downloadedSongs: 56,
                    pins: options.contains("nopins") ? [] : PinnedPlaylists.madeUp,
                    canCreatePlaylist: !options.contains("offline"),
                    recentlyAdded: isLoading ? [] : Self.albums, isLoadingCounts: isLoading,
                    isLoadingAlbums: isLoading, hasError: options.contains("error"), hasAlbumsError: false, refresh: {}
                )
                .measuresWidePage()
            }
        }
        .environment(\.onPhoneIndex, options.contains("offline") ? OnPhoneIndex() : nil)
        .environment(\.previewsPlayingPin, options.contains("playing") ? PinnedPlaylists.madeUp[3].id : nil)
        .sheet(isPresented: $showsPins) { PinnedPlaylistsEditor() }
        .onAppear { showsPins = options.contains("pins") }
    }

    private static let albums = [
        AlbumSummary(
            id: "half-moon-bay", title: "Half Moon Bay", artist: "The Tidelines",
            artworkURL: SampleCovers.url("Half Moon Bay")),
        AlbumSummary(
            id: "paper-moons", title: "Paper Moons", artist: "Juno Reyes",
            artworkURL: SampleCovers.url("Paper Moons")),
        AlbumSummary(
            id: "ember-season", title: "Ember Season", artist: "The Lantern Choir",
            artworkURL: SampleCovers.url("Ember Season")),
    ]
}

private struct LongLibraryTiles: View {
    var body: some View {
        LibraryCategoryGrid {
            LibraryCategoryTile(
                title: "Wiedergabelisten", symbol: "music.note.list", count: 100_078, isLoading: false)
            LibraryCategoryTile(title: "Interpreten", symbol: "person", count: 131_207, isLoading: false)
            LibraryCategoryTile(title: "Alben", symbol: "square.stack", count: 104_112, isLoading: false)
            LibraryCategoryTile(title: "Titel", symbol: "music.note", count: 482_310, isLoading: false)
            LibraryCategoryTile(title: "Musikrichtungen", symbol: "guitars", count: 999_999, isLoading: false)
            LibraryCategoryTile(title: "Lieblingstitel", symbol: "star", count: 240_555, isLoading: false)
            LibraryCategoryTile(
                title: "Auf diesem iPhone", symbol: "arrow.down.circle.fill", count: 123_456, isLoading: false)
        }
    }
}
#endif
