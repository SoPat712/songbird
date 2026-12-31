import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// A titled row of tiles under an album's songs, scrolling sideways.
struct AlbumShelf<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.pageMargin) private var pageMargin

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeading(title: title, size: .detail)
                .padding(.horizontal, pageMargin)
                .padding(.top, 18)
                .padding(.bottom, 10)

            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    content
                }
                .padding(.horizontal, pageMargin)
            }
            .scrollIndicators(.hidden)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An album on an album page shelf: its cover, title, then "year · N songs". With allstarr the mark of where it
/// comes from stands before the caption, the library's as well as a service's.
struct AlbumShelfAlbumTile: View {
    let album: AlbumSummary
    /// The service as the server names it, for an album whose id doesn't say.
    var provider: AllstarrProvider? = nil
    @Environment(AccountManager.self) private var accounts: AccountManager?

    var body: some View {
        let caption = AlbumFormatting.shelfLine(album, isAllstarr: accounts?.currentMusicConnection?.isAllstarr == true)
        let mark =
            provider ?? DetailServicesRow.albumProvider(itemID: album.id, accounts: accounts, searchOrigin: nil)
        let service = mark?.id == accounts?.currentCapabilities?.library?.provider.id ? nil : mark
        NavigationLink(value: AnyHashable(album)) {
            AlbumShelfTile(title: MediaTitleFormatting.album(album.title), caption: caption, provider: mark) {
                ArtworkImage(
                    url: album.artworkURL, item: album.id, cornerRadius: SongbirdRadius.cover, placeholder: .album)
            }
        }
        .buttonStyle(.plain)
        .albumContextMenu(album)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(
            [
                MediaTitleFormatting.album(album.title), MediaTitleFormatting.artist(album.artist), caption,
                service.map { String(localized: "from \($0.name)", comment: "The music service an album comes from.") }
                    ?? "",
            ]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
        )
    }
}

/// A playlist on the "Featured on" shelf, with how many of its songs come from this album.
struct AlbumShelfPlaylistTile: View {
    let appearance: PlaylistAppearance

    var body: some View {
        let caption = AlbumFormatting.songsFromAlbum(appearance.songCount)
        NavigationLink(value: AnyHashable(appearance.playlist)) {
            AlbumShelfTile(title: appearance.playlist.name, caption: caption) {
                PlaylistMosaic(urls: [appearance.playlist.artworkURL].compactMap { $0 })
                    .clipShape(.rect(cornerRadius: SongbirdRadius.cover))
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(appearance.playlist.name), \(caption)")
    }
}

/// A Made for you mix on the "Featured on" shelf. Its songs load before it opens, as on For you.
struct AlbumShelfMixTile: View {
    let appearance: AllstarrAppearance
    var isOpening = false
    let open: @MainActor () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let caption = AlbumFormatting.songsFromAlbum(appearance.songCount)
        Button(action: open) {
            AlbumShelfTile(title: appearance.title, caption: caption) {
                ZStack {
                    ArtworkImage(url: appearance.coverURL, cornerRadius: SongbirdRadius.cover, placeholder: .album)
                    if isOpening {
                        Group {
                            RoundedRectangle(cornerRadius: SongbirdRadius.cover)
                                .fill(Color(.secondarySystemBackground))
                            LoadingDots(size: .small)
                        }
                        .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isOpening)
            }
        }
        .buttonStyle(.plain)
        .disabled(isOpening)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [appearance.title, appearance.subtitle ?? "", caption].filter { !$0.isEmpty }.joined(separator: ", ")
        )
        .accessibilityValue(isOpening ? String(localized: "Opening") : "")
        .accessibilityAddTraits(.isButton)
    }
}

/// A cover in a shelf with its title and a second line: the one shelf tile.
struct AlbumShelfTile<Artwork: View>: View {
    let title: String
    let caption: String
    var provider: AllstarrProvider? = nil
    var cover = ShelfCover.regular
    @ViewBuilder let artwork: Artwork
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // A source without a mark leaves no empty space before the caption.
        let badge = provider.flatMap { $0.glyphURL != nil || $0.iconURL != nil ? $0 : nil }
        let side = cover.side(at: dynamicTypeSize)
        VStack(alignment: .leading, spacing: 4) {
            artwork
                .frame(width: side, height: side)
                .accessibilityHidden(true)
            // One line, as Apple Music's shelves have, so the captions beside each other line up with no gap: two
            // lines reserved for every title left an empty line under each short one, the caption floating below.
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 99 : 1)
            if !caption.isEmpty || badge != nil {
                HStack(alignment: .center, spacing: 4) {
                    if let badge {
                        SongProviderIcon(provider: badge, size: 16)
                    }
                    if !caption.isEmpty {
                        Text(caption.breakingAfterDots)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    }
                }
                .padding(.top, -2)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: side, alignment: .leading)
        .contentShape(.rect)
    }
}
