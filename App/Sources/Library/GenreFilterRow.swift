import DesignSystem
import SwiftUI

/// The genres among a list's songs as chips, right above the songs. Several can be chosen at once. While one is, a line
/// under them says how many songs that leaves and offers to keep them as a playlist.
struct GenreFilterRow: View {
    let filter: GenreFilter
    /// How many songs the chosen genres leave.
    let songCount: Int
    /// The rest of a long list is still on its way, so there may be more of them.
    let isLoadingRest: Bool
    var unselectedFill = Color(.secondarySystemBackground)
    let toggle: (SongGenre.ID) -> Void
    /// Nil where no playlist can be made.
    let save: (() -> Void)?
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            chips
            if filter.isOn {
                result
                    .padding(.horizontal, pageMargin)
                    // Text this large fills its line's height, and stood right against the chips.
                    .padding(.top, dynamicTypeSize.isAccessibilitySize ? SongbirdSpacing.s : 0)
            }
        }
        .padding(.top, SongbirdSpacing.xs)
        .padding(.bottom, filter.isOn ? 0 : SongbirdSpacing.xs)
    }

    private var chips: some View {
        ScrollViewReader { row in
            ScrollView(.horizontal) {
                HStack(spacing: SongbirdSpacing.s) {
                    ForEach(filter.chips) { genre in
                        FilterChip(
                            title: genre.name, isSelected: filter.chosen.contains(genre.id),
                            unselectedFill: unselectedFill
                        ) {
                            toggle(genre.id)
                            // One that the row's end cut off comes into full view.
                            withAnimation(reduceMotion ? nil : SongbirdMotion.small) { row.scrollTo(genre.id) }
                        }
                    }
                }
                .padding(.horizontal, pageMargin)
            }
            .scrollIndicators(.hidden)
        }
    }

    private var result: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: SongbirdSpacing.s))
        return layout {
            HStack(spacing: SongbirdSpacing.s) {
                if isLoadingRest {
                    LoadingDots(size: .small).accessibilityHidden(true)
                    Text("Loading all songs…")
                } else {
                    Text(PlaylistFormatting.songs(songCount))
                }
            }
            .font(.footnote)
            .foregroundStyle(Color.primary.dimmed(0.75))
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            if let save, !isLoadingRest {
                Button(action: save) {
                    Text("Save as Playlist")
                        .font(.subheadline)
                        .foregroundStyle(SongbirdColor.accent)
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
