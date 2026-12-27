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

/// An album on an album page shelf: its cover, title, then "year · N songs". Albums from a music service show
/// the service's mark before the caption.
struct AlbumShelfAlbumTile: View {
    let album: AlbumSummary
    var provider: AllstarrProvider? = nil
    /// An album in the listener's own library: with allstarr it shows the library's mark like the services' albums
    /// beside it show theirs.
    var isFromLibrary = false
    @Environment(AccountManager.self) private var accounts: AccountManager?

    var body: some View {
        let caption = AlbumFormatting.yearAndSongs(album)
        let mark = isFromLibrary ? accounts?.currentCapabilities?.library?.provider : provider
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
                provider.map { String(localized: "from \($0.name)", comment: "The music service an album comes from.") }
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
    @ViewBuilder let artwork: Artwork
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // A source without a mark leaves no empty space before the caption.
        let badge = provider.flatMap { $0.glyphURL != nil || $0.iconURL != nil ? $0 : nil }
        let side = ShelfCover.regular.side(at: dynamicTypeSize)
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
