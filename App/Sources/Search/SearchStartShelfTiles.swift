import DesignSystem
import SongbirdModels
import SwiftUI

/// A library album on Search's Rediscover shelf: its cover, title and artist, in the look of the album pages'
/// shelves.
struct SearchStartAlbumTile: View {
    let album: AlbumSummary
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let title = MediaTitleFormatting.album(album.title)
        let artist = MediaTitleFormatting.artist(album.artist)
        let side = ShelfCover.regular.side(at: dynamicTypeSize)
        NavigationLink(value: AnyHashable(album)) {
            VStack(alignment: .leading, spacing: 4) {
                ArtworkImage(
                    url: album.artworkURL, item: album.id, cornerRadius: SongbirdRadius.cover, placeholder: .album
                )
                .frame(width: side, height: side)
                .padding(.bottom, 2)
                .accessibilityHidden(true)
                // One line each, so the artist sits right under its album; a second title line left a gap under
                // every short title beside it.
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                Text(artist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: side, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .albumContextMenu(album)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(title), \(artist)")
    }
}

/// A library artist on Search's Artists shelf: a round picture with the name under it.
struct SearchStartArtistTile: View {
    let artist: ArtistSummary
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let name = MediaTitleFormatting.artist(artist.name)
        let side = ShelfCover.artist.side(at: dynamicTypeSize)
        NavigationLink(value: AnyHashable(artist)) {
            VStack(spacing: 6) {
                ArtworkImage(url: artist.artworkURL, cornerRadius: side / 2, placeholder: .person)
                    .frame(width: side, height: side)
                    .clipShape(.circle)
                    .accessibilityHidden(true)
                Text(name)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: side)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(name)
    }
}
