import DesignSystem
import SongbirdModels
import SwiftUI

struct AllstarrReleasesDestination: Hashable, Sendable {
    let source: HomeSourceID
    let releases: [AllstarrRelease]
}

struct HomeReleasesSection: View {
    let releases: [AllstarrRelease]
    let followedArtistCount: Int
    let open: @MainActor () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.pageMargin) private var pageMargin

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading
            HomeReleasesCard(releases: releases, open: open)
        }
        .padding(.horizontal, pageMargin)
    }

    /// The name opens the whole list and carries the arrow, as Made for you and Jump back in do: an arrow on a
    /// section's name is a page of everything in it, on Home and on For You alike. "See all" is
    /// kept for a list that grows where it stands (Recently played).
    private var heading: some View {
        SectionHeading(
            title: String(localized: "New releases"),
            detail: followedArtistCount > 0
                ? Text("From ^[\(followedArtistCount) artist](inflect: true) you follow")
                : Text("From artists you follow"),
            opens: open
        )
    }
}

private struct HomeReleasesCard: View {
    let releases: [AllstarrRelease]
    let open: @MainActor () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.widePage) private var widePage
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 19
    @State private var palette: ArtworkPalette?

    private var stageColor: Color { palette?.background ?? Color(.secondarySystemBackground) }
    private var panelText: Color { palette?.primaryText ?? .white }
    private var metadata: String { HomeFormatting.releaseMetadata(releases, locale: locale) }

    var body: some View {
        Button(action: open) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 0) {
                        artwork
                        infoPanel.padding(8)
                    }
                } else if let widePage {
                    coverStrip(on: widePage)
                } else {
                    artwork
                        .overlay(alignment: .bottom) { infoPanel.padding(8) }
                }
            }
            .background(stageColor)
            .clipShape(.rect(cornerRadius: SongbirdRadius.cardLarge))
            .shadow(color: stageColor.opacity(colorScheme == .dark ? 0 : 0.25), radius: 15, y: 14)
            .contentShape(.rect(cornerRadius: SongbirdRadius.cardLarge))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Just Dropped, \(metadata)")
        .accessibilityHint("Open new releases")
        .prefetchExternalAlbum(id: releases.first?.albumId)
        .task(id: releases.first?.coverURL) {
            palette = nil
            let loaded = await ArtworkPalette.load(from: releases.first?.coverURL)
            guard !Task.isCancelled else { return }
            palette = loaded
        }
    }

    /// A wide page's card: the words, and the releases' covers whole beside them, as many as there is room for. One
    /// cover as wide as the page showed a strip of its middle.
    private func coverStrip(on page: WidePage) -> some View {
        let side: CGFloat = 132
        let room = page.contentWidth - 2 * 14 - Self.wordsWidth
        let covers = releases.prefix(max(1, Int(room / (side + 12))))
        // What the covers leave of the page as it will be. While the sidebar closes there are more covers at once, on a
        // page still as narrow as before: the words had what was left, wrapped after each letter, and the card was taller
        // than the screen. Home's height was animated from there, fell short of the screen on the way, and the page went
        // to its top.
        let words = page.contentWidth - 2 * 14 - CGFloat(covers.count) * (side + 12)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Just Dropped")
                    .font(.system(size: titleSize, weight: .heavy))
                Text(metadata)
                    .font(.footnote)
                    .opacity(0.85)
            }
            .foregroundStyle(palette == nil ? Color.primary : panelText)
            .fixedSize(horizontal: false, vertical: true)
            // They stand at once as they will be, also while the sidebar opens and the page is still wider: where the
            // line needs two lines instead of one, it wrapped at the end, and its halves went over each other.
            .frame(width: max(0, words), alignment: .leading)
            .transaction(value: covers.count) { $0.animation = nil }
            .geometryGroup()
            .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(Array(covers)) { release in
                ArtworkImage(url: release.coverURL, cornerRadius: SongbirdRadius.cover, placeholder: .album)
                    .frame(width: side, height: side)
                    .prefetchExternalAlbum(id: release.albumId)
            }
            .accessibilityHidden(true)
        }
        .padding(14)
        // The card ends at the page's margin all the same, and the last covers come in with it.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    /// Room for "Just Dropped" and a line under it, wrapped once.
    private static let wordsWidth: CGFloat = 170

    private var artwork: some View {
        ArtworkImage(url: releases.first?.coverURL, cornerRadius: 0, placeholder: .album)
            .frame(height: 176)
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 6) {
                    ForEach(Array(releases.dropFirst().prefix(3))) { release in
                        ArtworkImage(url: release.coverURL, cornerRadius: SongbirdRadius.coverRow, placeholder: .album)
                            .frame(width: 54, height: 54)
                            .shadow(color: .black.opacity(0.25), radius: 7, y: 6)
                            .prefetchExternalAlbum(id: release.albumId)
                    }
                }
                .padding(14)
            }
            .accessibilityHidden(true)
    }

    private var infoPanel: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        return layout {
            VStack(alignment: .leading, spacing: 0) {
                Text("Just Dropped")
                    .font(.system(size: titleSize, weight: .heavy))
                Text(metadata)
                    .font(.caption)
                    .foregroundStyle(panelText.opacity(0.9))
            }
            .foregroundStyle(panelText)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            // The card opens the list: a play button here opened it too, where the mixes' beside it play.
            Image(systemName: "chevron.forward")
                .font(.body.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(palette?.isDark == false ? .black : palette?.background ?? .black)
                .frame(width: 40, height: 40)
                .glassEffect(.regular.tint(.white.opacity(0.92)), in: .circle)
                .frame(minWidth: 44, minHeight: 44)
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.vertical, 12)
        .glassEffect(
            .regular.tint((palette?.background ?? .black).opacity(colorScheme == .dark ? 0.42 : 0.38)),
            in: .rect(cornerRadius: SongbirdRadius.card)
        )
        .environment(\.colorScheme, palette?.isDark == false ? .light : .dark)
    }
}
