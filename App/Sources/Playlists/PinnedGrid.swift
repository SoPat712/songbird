import DesignSystem
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// The pins at the top of Library, and those of them that are playlists on the Playlists page: covers three across with
/// their names under them, no title and nothing to scroll sideways. Six at most, so two rows.
struct PinnedGridContent: View {
    let pins: [PlaylistPin]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.usesWideContent) private var usesWideContent
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin

    private var columns: [GridItem] {
        if let widePage, !dynamicTypeSize.isAccessibilitySize {
            // All six in one row where each stays large enough to tell, ending where the list under them does.
            let count = WidePage.cardCount(in: widePage.contentWidth, narrowest: 100, spacing: 14)
            return Array(
                repeating: GridItem(.flexible(), spacing: 14, alignment: .top),
                count: min(PlaylistPinStore.limit, count))
        }
        if usesWideContent {
            return [
                GridItem(
                    .adaptive(
                        minimum: dynamicTypeSize.isAccessibilitySize ? 200 : 130,
                        maximum: dynamicTypeSize.isAccessibilitySize ? 280 : 170), spacing: 14, alignment: .top)
            ]
        }
        return Array(
            repeating: GridItem(.flexible(), spacing: 14, alignment: .top),
            count: dynamicTypeSize.isAccessibilitySize ? 2 : 3)
    }

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
            ForEach(pins.prefix(PlaylistPinStore.limit)) { PinnedTile(pin: $0) }
        }
        .padding(.horizontal, pageMargin)
    }
}

extension EnvironmentValues {
    /// The pin a preview draws as the one that plays: there is no song in its player.
    @Entry var previewsPlayingPin: String?
}

/// A pin: its cover with its name centred under it. A tap opens it, or plays it where the listener chose that.
private struct PinnedTile: View {
    let pin: PlaylistPin
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(LibraryPlaybackCoordinator.self) private var coordinator: LibraryPlaybackCoordinator?
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.onPhoneIndex) private var onPhone
    @Environment(\.previewsPlayingPin) private var previewsPlayingPin
    @AppStorage(PinTap.key) private var tap = PinTap.open
    @State private var playback = PinPlayback()

    var body: some View {
        let isSource =
            previewsPlayingPin == pin.id || player.hasCurrentTrack && pin.isSource(of: player.queue.context)
        Group {
            if tap == .play {
                Button {
                    // The one that plays stops and goes on, instead of starting over.
                    if player.hasCurrentTrack, pin.isSource(of: player.queue.context) {
                        player.togglePlayPause()
                    } else {
                        playback.play(pin, accounts: accounts, player: player, coordinator: coordinator)
                    }
                } label: {
                    label(isSource: isSource)
                }
            } else {
                NavigationLink(value: pin.page) { label(isSource: isSource) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(pin.spokenName)
        .accessibilityValue(isSource ? spokenPlayback : "")
        .hoverEffect(.lift, isEnabled: usesTabletLayout)
        .modifier(PinnedTileMenu(pin: pin, opensPage: tap == .play))
        // Offline, a pin that wasn't downloaded keeps its cover, greyed; it opens, and its menu is off.
        .offlineDimmed(onPhone.map { !pin.isHeld(by: $0) } ?? false, opening: pin.page)
        .pinPlaybackAlert(playback)
    }

    private var spokenPlayback: String {
        player.isPlaying ? String(localized: "Now playing") : String(localized: "Paused")
    }

    private func label(isSource: Bool) -> some View {
        PinnedTileLabel(name: pin.title, isSource: isSource) {
            PinCover(pin: pin, isLoading: playback.isLoading)
                .overlay(alignment: .bottomTrailing) {
                    if isSource {
                        // On a round picture the corner is further in, so the mark sits on its edge.
                        PlayingMark(isPlaying: previewsPlayingPin == pin.id || player.isPlaying).padding(
                            pin.isRound ? 9 : 6)
                    }
                }
        }
    }
}

private struct PinnedTileLabel<Cover: View>: View {
    let name: String
    let isSource: Bool
    @ViewBuilder let cover: Cover
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 6) {
            cover
                .aspectRatio(1, contentMode: .fit)
                .shadow(color: .black.opacity(0.1), radius: 6, y: 3)
                .accessibilityHidden(true)
            Text(name)
                .font(.footnote.weight(.medium))
                .foregroundStyle(isSource ? AnyShapeStyle(SongbirdColor.accent) : AnyShapeStyle(.primary))
                .multilineTextAlignment(.center)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
        }
        .contentShape(.rect)
    }
}

/// What a pin shows in the grid and in the sheet where the pins are arranged.
struct PinCover: View {
    let pin: PlaylistPin
    var isLoading = false

    var body: some View {
        picture
            .coverLoading(isLoading)
            .clipShape(pin.isRound ? AnyShape(.circle) : AnyShape(.rect(cornerRadius: SongbirdRadius.cover)))
    }

    @ViewBuilder
    private var picture: some View {
        switch pin {
        case .favorites:
            Color(.secondarySystemBackground)
                .overlay {
                    GeometryReader { proxy in
                        Image(systemName: "star.fill")
                            .font(.system(size: proxy.size.width * 0.46))
                            .foregroundStyle(SongbirdColor.accent)
                            .frame(width: proxy.size.width, height: proxy.size.height)
                    }
                }
        case .playlist(let playlist):
            PlaylistMosaic(urls: [playlist.artworkURL].compactMap { $0 })
        case .album(let album):
            ArtworkImage(url: album.artworkURL, item: album.id, placeholder: .album)
        case .artist(let artist):
            // More than half of any size, so the hairline around the picture is a circle.
            ArtworkImage(url: artist.artworkURL, item: artist.id, cornerRadius: 1_000, placeholder: .person)
        }
    }
}

/// The song in the player was started from here: the mark CarPlay has on a cover. It stands still, since a moving one
/// draws the page for as long as music plays, and is dimmed while the song is paused.
private struct PlayingMark: View {
    let isPlaying: Bool

    var body: some View {
        Image(systemName: "waveform")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(.white.opacity(isPlaying ? 1 : 0.5))
            .frame(width: 28, height: 28)
            .background(.black.opacity(0.65), in: .circle)
    }
}

/// The menu the pinned thing has everywhere.
private struct PinnedTileMenu: ViewModifier {
    let pin: PlaylistPin
    let opensPage: Bool

    @ViewBuilder func body(content: Content) -> some View {
        switch pin {
        case .favorites:
            content
                .contentShape(.contextMenuPreview, .rect(cornerRadius: SongbirdRadius.cover))
                .favoritesContextMenu(opensPage: opensPage)
        case .playlist(let playlist): content.playlistContextMenu(playlist, opensPage: opensPage)
        case .album(let album): content.albumContextMenu(album, opensPage: opensPage)
        case .artist(let artist): content.artistContextMenu(artist, opensPage: opensPage)
        }
    }
}

/// A pin's page as the root of its row in the iPad's sidebar.
struct PinPage: View {
    let pin: PlaylistPin

    var body: some View {
        switch pin {
        case .favorites: LibraryListPageView(page: .favorites)
        case .playlist(let playlist): PlaylistView(summary: playlist, showsBackButton: false)
        case .album(let album): AlbumView(summary: album)
        case .artist(let artist): ArtistView(summary: artist)
        }
    }
}

extension PlaylistPin {
    /// Its name as its own page writes it.
    @MainActor var title: String {
        switch self {
        case .favorites: String(localized: "Favorites")
        case .playlist(let playlist): playlist.name
        case .album(let album): MediaTitleFormatting.album(album.title)
        case .artist(let artist): MediaTitleFormatting.artist(artist.name)
        }
    }

    /// What tells it from another of the same name: nothing for the favorites.
    @MainActor var subtitle: String {
        switch self {
        case .favorites: ""
        case .playlist(let playlist): PlaylistFormatting.songs(playlist.songCount)
        case .album(let album): MediaTitleFormatting.artist(album.artist)
        case .artist: String(localized: "Artist")
        }
    }

    @MainActor var spokenName: String { [title, subtitle].filter { !$0.isEmpty }.joined(separator: ", ") }

    var artworkURL: URL? {
        switch self {
        case .favorites: nil
        case .playlist(let playlist): playlist.artworkURL
        case .album(let album): album.artworkURL
        case .artist(let artist): artist.artworkURL
        }
    }

    var isRound: Bool { if case .artist = self { true } else { false } }

    /// The value its page is opened with (`browseDestinations`).
    var page: AnyHashable {
        switch self {
        case .favorites: AnyHashable(LibraryListPage.favorites)
        case .playlist(let playlist): AnyHashable(playlist)
        case .album(let album): AnyHashable(album)
        case .artist(let artist): AnyHashable(artist)
        }
    }

    /// The pin a page opened by value belongs to.
    static func id(ofPage page: AnyHashable) -> String? {
        switch page.base {
        case let playlist as PlaylistSummary: playlist.id
        case let album as AlbumSummary: album.id
        case let artist as ArtistSummary: artist.id
        default: nil
        }
    }

    /// Where only a symbol has room, as in the iPad's sidebar.
    var symbol: String {
        switch self {
        case .favorites: "star"
        case .playlist: "music.note.list"
        case .album: "square.stack"
        case .artist: "person"
        }
    }

    fileprivate func isHeld(by index: OnPhoneIndex) -> Bool {
        switch self {
        case .favorites: true
        case .playlist(let playlist): index.holds(playlistID: playlist.id)
        case .album(let album): index.holds(album: album)
        case .artist(let artist): index.holds(artist: artist)
        }
    }
}
