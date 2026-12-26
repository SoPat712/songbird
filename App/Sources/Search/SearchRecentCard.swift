import DesignSystem
import SongbirdModels
import SwiftUI

/// Something searched or opened before, on Search's Recent row: its cover and name on a card in the cover's color. All
/// of them share one line, so that the page's own suggestions start near the top.
struct SearchRecentCard: View {
    let entry: SearchRecent
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var palette: ArtworkPalette?
    @ScaledMetric(relativeTo: .subheadline) private var scaledHeight: CGFloat = 56

    /// The cover is as tall as the card, and both stop growing before a card fills the screen's width.
    private var height: CGFloat { min(scaledHeight, 104) }

    init(entry: SearchRecent) {
        self.entry = entry
        _palette = State(initialValue: ArtworkPalette.cached(for: entry.artworkURL))
    }

    var body: some View {
        HStack(spacing: 0) {
            picture
            // A long title ends in dots, so the next card shows that the row goes on.
            WidthCap(width: dynamicTypeSize.isAccessibilitySize ? 240 : 168) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    if let detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(tint.secondary)
                    }
                }
                .lineLimit(1)
            }
            .padding(.leading, entry.kind == .query ? 0 : 12)
            .padding(.trailing, 16)
            .padding(.vertical, 8)
        }
        .frame(minHeight: height)
        .background(background)
        .clipShape(.rect(cornerRadius: SongbirdRadius.control))
        .contentShape(.rect(cornerRadius: SongbirdRadius.control))
        .contentShape(.contextMenuPreview, .rect(cornerRadius: SongbirdRadius.control))
        .task(id: entry.artworkURL) {
            guard palette == nil else { return }
            let loaded = await ArtworkPalette.load(from: entry.artworkURL)
            guard !Task.isCancelled, let loaded else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { palette = loaded }
        }
    }

    @ViewBuilder
    private var picture: some View {
        switch entry.kind {
        case .query:
            Image(systemName: "magnifyingglass")
                .font(.body.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(SongbirdColor.accent)
                .frame(width: 48)
        case .artist:
            ArtworkImage(url: entry.artworkURL, cornerRadius: 20, placeholder: .person)
                .frame(width: 40, height: 40)
                .clipShape(.circle)
                .padding(.leading, 8)
        case .song, .album, .playlist:
            // It fills the card's end, whose corners are the card's own.
            ArtworkImage(url: entry.artworkURL, cornerRadius: 0, placeholder: entry.placeholder)
                .frame(width: height, height: height)
        }
    }

    /// Who a song or an album is by. The cover says that it is one; a search and an artist are told by their pictures.
    private var detail: String? {
        guard let hit = entry.hit else { return nil }
        return switch hit {
        case .song(let song): MediaTitleFormatting.artist(song.track.artist)
        case .album(let album): MediaTitleFormatting.artist(album.artist)
        case .artist: nil
        case .playlist: entry.displaySubtitle
        }
    }

    private var tint: CoverTint { CoverTint(palette, contrast: contrast) }

    private var background: Color {
        entry.kind == .query ? SongbirdColor.accent.opacity(0.14) : tint.background
    }
}

/// As wide as its content, up to a width. A `frame(maxWidth:)` in a sideways scrolling row is offered no width, and its
/// text then runs past it.
private struct WidthCap: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(.unspecified)
        return ideal.width <= width ? ideal : content.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
