import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

struct ArtistAlbumsPage: Hashable {
    let artist: ArtistSummary
    let albums: [AlbumSummary]
    let source: LibrarySourceID
}

struct ArtistAlbumsView: View {
    let page: ArtistAlbumsPage
    @Environment(AccountManager.self) private var accounts
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let source = accounts.currentLibrarySource
        ArtistAlbumsContent(artist: page.artist, albums: page.albums)
            .environment(
                \.onPhoneIndex,
                OfflinePages.isOffline(accounts: accounts)
                    ? OnPhoneLibrary.shared.index(accountID: source.accountID) : nil
            )
            .task(id: source) {
                // A new address or music library is the same artist's page; another account's isn't.
                if source.accountID != page.source.accountID { dismiss() }
            }
    }
}

struct ArtistAlbumsContent: View {
    let artist: ArtistSummary
    let albums: [AlbumSummary]
    /// The same choice as on Albums: these are its covers, for one artist.
    @AppStorage(CoverLayout.albumsKey) private var chosenLayout = CoverLayout.large
    @State private var place = CoverPlace()
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.onPhoneIndex) private var onPhone

    private var layout: CoverLayout {
        chosenLayout.drawn(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { scroll in
                page(width: geometry.size.width - 2 * pageMargin)
                    .keepsCoverPlace(place, layout: layout, ids: { albums.map(\.id) }, scroll: scroll)
            }
        }
        .background(Color(.systemBackground))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { CoverLayoutMenu("View", layout: $chosenLayout) }
        }
        .navigationTitle("\(MediaTitleFormatting.artist(artist.name)) · Albums")
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
    }

    private func page(width: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LibraryPageHeader(
                    title: String(localized: "\(MediaTitleFormatting.artist(artist.name)) · Albums"),
                    count: albums.count, spokenCount: AlbumFormatting.albumCount(albums.count))
                LazyVGrid(
                    columns: layout.columns(
                        width: width, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize),
                    alignment: .leading, spacing: layout.rowSpacing
                ) {
                    ForEach(albums) { album in
                        NavigationLink(value: AnyHashable(album)) {
                            AlbumTile(album: album, layout: layout)
                        }
                        .buttonStyle(.plain)
                        .albumContextMenu(album)
                        .accessibilityLabel(
                            "\(MediaTitleFormatting.album(album.title)), \(AlbumFormatting.artistAndYear(album))"
                        )
                        .prefetchExternalAlbum(id: album.id)
                        .offlineDimmed(
                            onPhone.map { !$0.holds(album: album) } ?? false, opening: AnyHashable(album))
                    }
                }
                .scrollTargetLayout()
                .animation(reduceMotion ? nil : SongbirdMotion.large, value: layout)
                .padding(.horizontal, pageMargin)
            }
            .padding(.bottom, 20)
        }
    }
}
