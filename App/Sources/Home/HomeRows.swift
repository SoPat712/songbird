import DesignSystem
import PlaybackEngine
import Player
import SongbirdModels
import SwiftUI

/// An album in one of Home's album rows: its cover, title and artist.
struct HomeAlbumTile: View {
    let album: AlbumSummary
    var cover = ShelfCover.regular

    var body: some View {
        let title = MediaTitleFormatting.album(album.title)
        let artist = MediaTitleFormatting.artist(album.artist)
        NavigationLink(value: AnyHashable(album)) {
            AlbumShelfTile(title: title, caption: artist, cover: cover) {
                ArtworkImage(
                    url: album.artworkURL, item: album.id, cornerRadius: SongbirdRadius.cover, placeholder: .album)
            }
        }
        .buttonStyle(.plain)
        .albumContextMenu(album)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel([title, artist].filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

struct HomeJumpBackInTile: View {
    let item: JumpBackInItem
    let clock: HomeClock
    /// How Jump back in's own page is laid out; nil is Home's small rows.
    var layout: CoverLayout?
    /// The height of Home's small row where it stands beside a song's; nil is its own.
    var height: CGFloat?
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
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(title), \(subtitle)")
        .modifier(SaysPlaying(item: item))
    }

    @ViewBuilder private var label: some View {
        if let layout { coverTile(layout) } else { tile }
    }

    /// What a missing cover shows: a disc for an album, a person for an artist, a note for a playlist.
    private var coverPlaceholder: ArtworkPlaceholder {
        switch item {
        case .album: .album
        case .artist: .person
        case .playlist: .music
        }
    }

    private func coverTile(_ layout: CoverLayout) -> some View {
        CoverTile(
            title: title, subtitle: subtitle, shortSubtitle: detail ?? subtitle, isRound: isArtist, layout: layout
        ) { corner in
            ArtworkImage(url: item.artworkURL, cornerRadius: corner, placeholder: coverPlaceholder)
        }
    }

    private var isArtist: Bool { if case .artist = item { true } else { false } }

    /// Home's small row says only the name. With a line under it and an arrow after it most names were cut off.
    private var tile: some View {
        HStack(spacing: 9) {
            ArtworkImage(url: item.artworkURL, cornerRadius: 0, placeholder: coverPlaceholder)
                .frame(width: artworkSize, height: artworkSize)
                .overlay { HomePlayingMark(item: item) }
            Text(title)
                .font(
                    usesTabletLayout ? .system(size: tabletTitleSize, weight: .semibold) : .footnote.weight(.semibold)
                )
                .foregroundStyle(.primary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 8 : 0)
        }
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, minHeight: artworkSize, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: SongbirdRadius.control))
        .clipShape(.rect(cornerRadius: SongbirdRadius.control))
        .contentShape(.rect(cornerRadius: SongbirdRadius.control))
    }

    private var artworkSize: CGFloat { height ?? (usesTabletLayout ? 60 : 58) }

    private var title: String {
        switch item {
        case .album(let album, _): MediaTitleFormatting.album(album.title)
        case .playlist(let playlist, _): playlist.name
        case .artist(let artist, _): MediaTitleFormatting.artist(artist.name)
        }
    }

    /// What follows the kind on the second line: when an album was played, or how long a playlist is.
    private var detail: String? {
        switch item {
        case .album:
            HomeFormatting.relativeTime(
                item.playedAt, now: clock.now, compact: true, locale: locale, calendar: calendar, timeZone: timeZone)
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
                    "Album · \(HomeFormatting.relativeTime(item.playedAt, now: clock.now, compact: true, locale: locale, calendar: calendar, timeZone: timeZone))"
            )
        case .playlist(let playlist, _):
            String(localized: "Playlist · \(HomeFormatting.songCount(playlist.songCount, locale: locale))")
        case .artist:
            String(localized: "Artist")
        }
    }
}

extension JumpBackInItem {
    var artworkURL: URL? {
        switch self {
        case .album(let album, _): album.artworkURL
        case .playlist(let playlist, _): playlist.artworkURL
        case .artist(let artist, _): artist.artworkURL
        }
    }

    /// Whether the player's queue was started from it.
    fileprivate func isSource(of context: QueueContext?) -> Bool {
        switch self {
        case .album(let album, _): context?.kind == .album && context?.id == album.id
        case .playlist(let playlist, _): context?.kind == .playlist && context?.id == playlist.id
        case .artist(let artist, _): context?.kind == .artist && context?.id == artist.id
        }
    }
}

/// Says with VoiceOver what the bars show.
private struct SaysPlaying: ViewModifier {
    let item: JumpBackInItem
    @Environment(PlayerController.self) private var player: PlayerController?

    func body(content: Content) -> some View {
        let isPlaying = player?.isPlaying == true && item.isSource(of: player?.queue.context)
        content.accessibilityValue(isPlaying ? String(localized: "Now playing") : "")
    }
}

/// The bars over the cover of what is playing. A view of its own, so that a song starting or pausing doesn't draw the
/// tiles again.
private struct HomePlayingMark: View {
    let item: JumpBackInItem
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isPlaying = player?.isPlaying == true && item.isSource(of: player?.queue.context)
        ZStack {
            if isPlaying {
                Image(systemName: "waveform")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black.opacity(0.45))
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isPlaying)
        .accessibilityHidden(true)
    }
}

/// What a played song says behind its artist.
enum HomePlayTime {
    /// The time of day, under a heading that says the day.
    case ofDay(String)
    /// How long ago it was.
    case since(HomeClock)
}

struct HomeRecentSongRow: View {
    let recent: RecentPlay
    let time: HomePlayTime
    let play: @MainActor () -> Void
    var showsSongContextMenus = true
    var keepsToOneLine = false
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone

    var body: some View {
        HStack(spacing: 0) {
            if showsSongContextMenus {
                playButton.songContextMenu(recent.song, swipes: [])
                    // The row's margin is the page's: centered in it, as on Search and artist pages. The default
                    // 20-point gutter put the star against the screen's edge.
                    .modifier(LovedSongMark(song: recent.song, gutterWidth: pageMargin))
                SongRowMoreButton(song: recent.song)
            } else {
                playButton
                    .modifier(LovedSongMark(song: recent.song, gutterWidth: pageMargin))
                SongRowMoreLabel().reachesIntoMargin().accessibilityHidden(true)
            }
        }
        .songRowEnd()
        .songSwipes(recent.song, isEnabled: showsSongContextMenus, gutter: pageMargin)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(.separator))
                .frame(height: 0.5)
                .padding(.leading, 56)
                .songRowEnd()
                .allowsHitTesting(false)
        }
    }

    private var playButton: some View {
        let subtitle =
            "\(MediaTitleFormatting.artist(recent.song.track.artist)) · \(playedAt(compact: true))"
        return Button(action: play) {
            SongRowLabel(
                song: recent.song, subtitle: subtitle, showsLength: false, keepsToOneLine: keepsToOneLine,
                dimsWhenUnavailable: true, besideAlbum: subtitle
            )
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight, isEnabled: usesTabletLayout)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(
            "\(MediaTitleFormatting.song(recent.song.track.title)), \(recent.song.isExplicit == true ? String(localized: "Explicit, ", comment: "Explicit-content prefix before the artist in an accessibility description.") : "")\(SongRowFormatting.subtitle(MediaTitleFormatting.artist(recent.song.track.artist), duration: recent.song.track.duration)), \(playedAt(compact: false))"
        )
        .saysWhilePlaying(recent.song.track)
        .accessibilityHint("Play song. Touch and hold for song actions.")
    }

    private func playedAt(compact: Bool) -> String {
        switch time {
        case .ofDay(let time): time
        case .since(let clock):
            HomeFormatting.relativeTime(
                recent.playedAt, now: clock.now, compact: compact, locale: locale, calendar: calendar,
                timeZone: timeZone)
        }
    }
}
