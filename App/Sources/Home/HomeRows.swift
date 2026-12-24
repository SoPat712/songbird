import DesignSystem
import SongbirdModels
import SwiftUI

/// An album in one of Home's album rows: its cover, title and artist.
struct HomeAlbumTile: View {
    let album: AlbumSummary

    var body: some View {
        let title = MediaTitleFormatting.album(album.title)
        let artist = MediaTitleFormatting.artist(album.artist)
        NavigationLink(value: AnyHashable(album)) {
            AlbumShelfTile(title: title, caption: artist) {
                ArtworkImage(
                    url: album.artworkURL, item: album.id, cornerRadius: SongbirdRadius.cover, placeholder: .album)
            }
        }
        .buttonStyle(.plain)
        .albumContextMenu(album)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, artist].filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

struct HomeJumpBackInTile: View {
    let item: JumpBackInItem
    let now: Date
    /// Jump back in's own page has the room to show the cover large, with the words under it.
    /// Home keeps the small rows.
    var showsLargeCover = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @ScaledMetric(relativeTo: .subheadline) private var tabletTitleSize: CGFloat = 14

    var body: some View {
        // Match the value type registered by the browsing stacks.
        Group {
            switch item {
            case .album(let album, _):
                NavigationLink(value: AnyHashable(album)) { label }.albumContextMenu(album)
            case .playlist(let playlist, _):
                NavigationLink(value: AnyHashable(playlist)) { label }
            case .artist(let artist, _):
                NavigationLink(value: AnyHashable(artist)) { label }
            }
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight, isEnabled: usesTabletLayout)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(subtitle)")
    }

    @ViewBuilder private var label: some View {
        if showsLargeCover { coverTile } else { tile }
    }

    /// What a missing cover shows: a disc for an album, a person for an artist, a note for a playlist.
    private var coverPlaceholder: ArtworkPlaceholder {
        switch item {
        case .album: .album
        case .artist: .person
        case .playlist: .music
        }
    }

    private var coverTile: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if case .artist = item {
                    ArtworkImage(url: artworkURL, cornerRadius: 0, placeholder: .person)
                        .aspectRatio(1, contentMode: .fit)
                        .clipShape(.circle)
                } else {
                    ArtworkImage(url: artworkURL, cornerRadius: SongbirdRadius.cover, placeholder: coverPlaceholder)
                        .aspectRatio(1, contentMode: .fit)
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                subtitleLine
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(.rect)
    }

    private var tile: some View {
        HStack(spacing: 10) {
            ArtworkImage(url: artworkURL, cornerRadius: 0, placeholder: coverPlaceholder)
                .frame(width: artworkSize, height: artworkSize)
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(
                        usesTabletLayout
                            ? .system(size: tabletTitleSize, weight: .semibold) : .footnote.weight(.semibold)
                    )
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                subtitleLine
                    .font(usesTabletLayout ? .caption : .caption2)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 8 : 0)
            RowChevron()
        }
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, minHeight: artworkSize, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: SongbirdRadius.control))
        .clipShape(.rect(cornerRadius: SongbirdRadius.control))
        .contentShape(.rect(cornerRadius: SongbirdRadius.control))
    }

    private var artworkSize: CGFloat { usesTabletLayout ? 60 : 56 }

    private var title: String {
        switch item {
        case .album(let album, _): MediaTitleFormatting.album(album.title)
        case .playlist(let playlist, _): playlist.name
        case .artist(let artist, _): MediaTitleFormatting.artist(artist.name)
        }
    }

    private var artworkURL: URL? {
        switch item {
        case .album(let album, _): album.artworkURL
        case .playlist(let playlist, _): playlist.artworkURL
        case .artist(let artist, _): artist.artworkURL
        }
    }

    /// The second line on one line: "Album · Yesterday" where that fits, otherwise what follows the dot. On Home's
    /// narrow tiles it wrapped after "Album ·", leaving the kind on a line of its own.
    @ViewBuilder private var subtitleLine: some View {
        if dynamicTypeSize.isAccessibilitySize {
            Text(subtitle)
        } else if let detail {
            ViewThatFits(in: .horizontal) {
                Text(subtitle).lineLimit(1)
                Text(detail).lineLimit(1)
            }
        } else {
            Text(subtitle).lineLimit(1)
        }
    }

    /// What follows the kind on the second line: when an album was played, or how long a playlist is.
    private var detail: String? {
        switch item {
        case .album:
            HomeFormatting.relativeTime(
                item.playedAt, now: now, compact: true, locale: locale, calendar: calendar, timeZone: timeZone)
        case .playlist(let playlist, _):
            HomeFormatting.songCount(playlist.songCount, locale: locale)
        case .artist:
            nil
        }
    }

    private var subtitle: String {
        switch item {
        case .album:
            String(
                localized:
                    "Album · \(HomeFormatting.relativeTime(item.playedAt, now: now, compact: true, locale: locale, calendar: calendar, timeZone: timeZone))"
            )
        case .playlist(let playlist, _):
            String(localized: "Playlist · \(HomeFormatting.songCount(playlist.songCount, locale: locale))")
        case .artist:
            String(localized: "Artist")
        }
    }
}

struct HomeRecentSongRow: View {
    let recent: RecentPlay
    let now: Date
    let play: @MainActor () -> Void
    var showsSongContextMenus = true
    /// The time of day, under a heading that says the day; nil says how long ago it was.
    var timeOfDay: String?
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone

    var body: some View {
        HStack(spacing: 0) {
            if showsSongContextMenus {
                playButton.songContextMenu(recent.song, swipes: [])
                    // The row's margin is the page's: centered in it, as on Search and artist pages. The default
                    // 20-point gutter put the star against the screen's edge.
                    .modifier(LovedSongMark(song: recent.song, gutterWidth: SongbirdSpacing.page))
                SongRowMoreButton(song: recent.song)
                    .accessibilityLabel("More actions for \(MediaTitleFormatting.song(recent.song.track.title))")
            } else {
                playButton
                    .modifier(LovedSongMark(song: recent.song, gutterWidth: SongbirdSpacing.page))
                moreActionsLabel.accessibilityHidden(true)
            }
        }
        .padding(.trailing, 3)
        .songSwipes(recent.song, isEnabled: showsSongContextMenus, gutter: SongbirdSpacing.page)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(.separator))
                .frame(height: 0.5)
                .padding(.leading, 56)
                .allowsHitTesting(false)
        }
    }

    private var playButton: some View {
        Button(action: play) {
            SongRowLabel(
                song: recent.song,
                subtitle:
                    "\(MediaTitleFormatting.artist(recent.song.track.artist)) · \(timeOfDay ?? relativeTime(compact: true))",
                showsLength: false, dimsWhenUnavailable: true
            )
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight, isEnabled: usesTabletLayout)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(MediaTitleFormatting.song(recent.song.track.title)), \(recent.song.isExplicit == true ? String(localized: "Explicit, ", comment: "Explicit-content prefix before the artist in an accessibility description.") : "")\(SongRowFormatting.subtitle(MediaTitleFormatting.artist(recent.song.track.artist), duration: recent.song.track.duration)), \(timeOfDay ?? relativeTime(compact: false))"
        )
        .accessibilityHint("Play song. Touch and hold for song actions.")
    }

    private var moreActionsLabel: some View {
        Image(systemName: "ellipsis")
            .font(.body.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(width: 18, height: 18)
            .frame(width: 44, height: 44)
            .contentShape(.rect)
            .accessibilityHidden(true)
    }

    private func relativeTime(compact: Bool) -> String {
        HomeFormatting.relativeTime(
            recent.playedAt, now: now, compact: compact, locale: locale, calendar: calendar, timeZone: timeZone)
    }
}
