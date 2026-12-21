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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.onPhoneIndex) private var onPhone

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    LibraryPageHeader(
                        title: String(localized: "\(MediaTitleFormatting.artist(artist.name)) · Albums"),
                        count: albums.count, spokenCount: AlbumFormatting.albumCount(albums.count))
                    LazyVGrid(
                        columns: columns(width: geometry.size.width), alignment: .leading, spacing: AlbumGrid.rowSpacing
                    ) {
                        ForEach(albums) { album in
                            NavigationLink(value: AnyHashable(album)) {
                                AlbumTile(album: album)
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
                    .padding(.horizontal, SongbirdSpacing.page)
                }
                .padding(.bottom, 20)
            }
        }
        .background(Color(.systemBackground))
        .navigationTitle("\(MediaTitleFormatting.artist(artist.name)) · Albums")
        .hiddenNavigationTitle()
    }

    private func columns(width: CGFloat) -> [GridItem] {
        if usesTabletLayout {
            return [
                GridItem(
                    .adaptive(
                        minimum: dynamicTypeSize.isAccessibilitySize ? 280 : 168,
                        maximum: dynamicTypeSize.isAccessibilitySize ? 400 : 200), spacing: AlbumGrid.columnSpacing,
                    alignment: .topLeading)
            ]
        }
        let minimumWidth: CGFloat = dynamicTypeSize.isAccessibilitySize ? 280 : 168
        let minimumCount = dynamicTypeSize.isAccessibilitySize ? 1 : 2
        let count = max(
            minimumCount,
            Int(
                (max(0, width - 2 * SongbirdSpacing.page) + AlbumGrid.columnSpacing)
                    / (minimumWidth + AlbumGrid.columnSpacing)))
        return Array(
            repeating: GridItem(.flexible(), spacing: AlbumGrid.columnSpacing, alignment: .topLeading), count: count)
    }
}
