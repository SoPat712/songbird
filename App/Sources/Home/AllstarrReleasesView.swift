import DesignSystem
import SongbirdModels
import SwiftUI

struct AllstarrReleasesDestination: Hashable, Sendable {
    let source: HomeSourceID
    let releases: [AllstarrRelease]
}

struct AllstarrReleasesView: View {
    let releases: [AllstarrRelease]

    var body: some View {
        List {
            BrowseContentTitle(title: String(localized: "New releases"))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            ForEach(releases) { release in
                NavigationLink(
                    value: AnyHashable(
                        AlbumSummary(
                            id: release.albumId, title: release.title, artist: release.artist.name,
                            artworkURL: release.coverURL
                        ))
                ) {
                    HStack(spacing: 12) {
                        ArtworkImage(url: release.coverURL, cornerRadius: SongbirdRadius.coverRow, placeholder: .album)
                            .frame(width: 52, height: 52)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(MediaTitleFormatting.album(release.title))
                                .font(.body.weight(.medium))
                            Text(MediaTitleFormatting.artist(release.artist.name))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text([release.kind.capitalized, release.date].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(minHeight: 44)
                }
                .accessibilityLabel(
                    "\(MediaTitleFormatting.album(release.title)), \(MediaTitleFormatting.artist(release.artist.name)), \(release.kind)"
                )
                .accessibilityHint("Open album")
                .prefetchExternalAlbum(id: release.albumId)
            }
        }
        .listStyle(.plain)
        .phoneLandscapeReadingWidth()
        .navigationTitle("New releases")
        .hiddenNavigationTitle()
        .overlay {
            if releases.isEmpty {
                ContentUnavailableView(
                    "No new releases", systemImage: "music.note.list",
                    description: Text("New music from artists you follow will appear here."))
            }
        }
        .tint(SongbirdColor.accent)
    }
}

struct HomeReleasesSection: View {
    let releases: [AllstarrRelease]
    let followedArtistCount: Int
    let open: @MainActor () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading
            HomeReleasesCard(releases: releases, open: open)
        }
        .padding(.horizontal, SongbirdSpacing.page)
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
