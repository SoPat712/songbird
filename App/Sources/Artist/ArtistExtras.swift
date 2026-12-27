import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// What allstarr adds to an artist's page beyond the media server: singles and EPs, what the artist appears on,
/// similar artists and a biography. Read only when the page is open, and only from a server that announces it.
@MainActor
@Observable
final class ArtistExtrasModel {
    private(set) var page: AllstarrArtistPage?
    private var loadedKey: ArtistExtrasRequest?

    func load(
        _ request: ArtistExtrasRequest, connection: JellyfinConnection?, capabilities: AllstarrCapabilities?
    ) async {
        if loadedKey?.artistID != request.artistID || loadedKey?.source != request.source {
            page = nil
        }
        loadedKey = request
        guard !request.isOffline, let connection, connection.isAllstarr else { return }
        let service = AllstarrService(connection: connection, capabilities: capabilities)
        await loadPage(request, service: service)
    }

    private func loadPage(_ request: ArtistExtrasRequest, service: AllstarrService) async {
        // The library's part comes at once; the services' fill in once they answer, so an incomplete page is read
        // again a few times.
        for attempt in 0..<4 {
            guard let loaded = try? await service.artistPage(id: request.artistID) else { return }
            guard !Task.isCancelled, loadedKey == request else { return }
            if page != loaded { page = loaded }
            guard !loaded.complete, attempt < 3 else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
        }
    }
}

struct ArtistExtrasRequest: Hashable {
    let artistID: String
    let source: LibrarySourceID
    let isOffline: Bool
    let artistPages: Bool
}

// MARK: Shelves

/// Singles & EPs, Appears on, Similar artists and About, below the page's albums.
struct ArtistPageShelves: View {
    let page: AllstarrArtistPage
    let showAll: @MainActor (ArtistShelf) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsWholeBio = false
    /// How tall the biography is as shown and as a whole: one that fits has nothing more to show.
    @State private var bioHeight: CGFloat = 0
    @State private var wholeBioHeight: CGFloat = 0
    @Environment(\.onPhoneIndex) private var onPhone
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !page.singles.isEmpty {
                albumShelf(.singles, albums: page.singles) { album in
                    album.year.map { String($0) } ?? ""
                }
            }
            if !page.appearsOn.isEmpty {
                // The lead artist alone: a soundtrack's full credit ran past the tile.
                albumShelf(.appearsOn, albums: page.appearsOn) { album in
                    let lead = album.artist.components(separatedBy: ", ").first ?? album.artist
                    return [MediaTitleFormatting.artist(lead), album.year.map { String($0) }]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                }
            }
            if !page.similar.isEmpty {
                let side = ShelfCover.artist.side(at: dynamicTypeSize)
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeading(title: String(localized: "Similar artists"), size: .detail)
                        .padding(.horizontal, pageMargin)
                    ScrollView(.horizontal) {
                        ShelfStack(spacing: 14) {
                            ForEach(page.similar) { artist in
                                NavigationLink(value: AnyHashable(artist)) {
                                    VStack(spacing: 6) {
                                        ArtworkImage(
                                            url: artist.artworkURL, item: artist.id, cornerRadius: 0,
                                            placeholder: .person
                                        )
                                        .frame(width: side, height: side)
                                        .clipShape(.circle)
                                        Text(MediaTitleFormatting.artist(artist.name))
                                            .font(.footnote.weight(.medium))
                                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                                            .multilineTextAlignment(.center)
                                            .frame(width: side)
                                    }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(MediaTitleFormatting.artist(artist.name))
                            }
                        }
                        .padding(.horizontal, pageMargin)
                    }
                    .scrollIndicators(.hidden)
                    .shelfHeight()
                }
            }
            if let bio = page.bio {
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeading(title: String(localized: "About"), size: .detail)
                    Text(bio)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(showsWholeBio ? nil : 4)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            bioHeight = $0
                        }
                        .background(alignment: .top) {
                            Text(bio)
                                .font(.subheadline)
                                .fixedSize(horizontal: false, vertical: true)
                                .onGeometryChange(for: CGFloat.self) {
                                    $0.size.height
                                } action: {
                                    wholeBioHeight = $0
                                }
                                .hidden()
                                .accessibilityHidden(true)
                        }
                    if showsWholeBio || wholeBioHeight > bioHeight + 1 {
                        Button {
                            withAnimation(reduceMotion ? nil : SongbirdMotion.large) { showsWholeBio.toggle() }
                        } label: {
                            Text(showsWholeBio ? String(localized: "Less") : String(localized: "More"))
                                .font(.subheadline.weight(.semibold))
                                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                                .contentShape(.rect)
                        }
                        .accessibilityLabel(
                            showsWholeBio ? Text("Show less of the biography") : Text("Show the whole biography"))
                    }
                }
                // Prose across a whole tablet makes lines too long to follow from one to the next.
                .frame(maxWidth: widePage == nil ? nil : 760, alignment: .leading)
                .padding(.horizontal, pageMargin)
            }
        }
    }

    private func albumShelf(
        _ shelf: ArtistShelf, albums: [AlbumSummary], caption: @escaping (AlbumSummary) -> String
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // The name opens them all and carries the arrow, as Albums does above.
            SectionHeading(title: shelf.title, size: .detail) { showAll(shelf) }
                .padding(.horizontal, pageMargin)
            ScrollView(.horizontal) {
                ShelfStack(spacing: 12) {
                    ForEach(albums) { album in
                        NavigationLink(value: AnyHashable(album)) {
                            AlbumShelfTile(title: MediaTitleFormatting.album(album.title), caption: caption(album)) {
                                ArtworkImage(
                                    url: album.artworkURL, item: album.id, cornerRadius: SongbirdRadius.cover,
                                    placeholder: .album)
                            }
                        }
                        .buttonStyle(.plain)
                        .albumContextMenu(album)
                        .accessibilityLabel(
                            "\(MediaTitleFormatting.album(album.title)), \(AlbumFormatting.artistAndYear(album))"
                        )
                        .prefetchExternalAlbum(id: album.id)
                        .offlineDimmed(onPhone.map { !$0.holds(album: album) } ?? false, opening: AnyHashable(album))
                    }
                }
                .padding(.horizontal, pageMargin)
            }
            .scrollIndicators(.hidden)
            .shelfHeight()
        }
    }
}
