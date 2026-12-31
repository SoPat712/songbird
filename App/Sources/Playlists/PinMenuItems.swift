import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// "Pin to Top", or "Unpin" and "Edit Pins" for what is pinned already: the same in every menu that has them.
struct PinMenuItems: View {
    let page: PagePins
    @Environment(AccountManager.self) private var accounts
    @Environment(PinnedPlaylists.self) private var pins: PinnedPlaylists?

    init(pin: PlaylistPin) { page = PagePins(pin) }
    init(page: PagePins) { self.page = page }

    var body: some View {
        if let pins, let pin = page.toPin, page.isOffered(by: accounts) {
            let pinned = page.pinned(among: pins.pins)
            let isPinned = !pinned.isEmpty
            Button(
                isPinned ? String(localized: "Unpin") : String(localized: "Pin to Top"),
                systemImage: isPinned ? "pin.slash" : "pin"
            ) {
                if isPinned { pinned.forEach { pins.unpin($0.id) } } else { pins.pin(pin) }
            }
            if isPinned {
                Button("Edit Pins", systemImage: "arrow.up.arrow.down") { pins.showsEditor = true }
            }
        }
    }
}

extension PagePins {
    /// Whether a menu offers to pin it: where the server keeps pins, and where its page opens again after a restart.
    @MainActor
    func isOffered(by accounts: AccountManager) -> Bool { accounts.musicFeatures.showsPlaylistPins && toPin != nil }
}

/// The artist page's "…" where Follow has taken the place of Favorite and only the pin is left for it.
struct ArtistPinMenu: View {
    let page: PagePins

    var body: some View {
        Menu {
            PinMenuItems(page: page)
        } label: {
            Image(systemName: "ellipsis")
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityHidden(true)
        }
        // The page's accent would color the dots, as it would the other buttons in the bar.
        .tint(nil)
        .accessibilityLabel("More artist actions")
    }
}

/// "Open", first in a pin's menu while a tap on it plays.
struct OpenPageMenuItem: View {
    let page: AnyHashable
    let router: BrowseRouter?

    var body: some View {
        Button("Open", systemImage: "arrow.forward.circle") { router?.show(page) }
    }
}

extension View {
    /// Touch and hold an artist in a list: Play and Shuffle as on the artist's page, and the pin. `opensPage` adds
    /// Open, for a pin a tap plays.
    func artistContextMenu(_ artist: ArtistSummary, opensPage: Bool = false) -> some View {
        modifier(PlayedPinMenu(pin: .artist(artist), opensPage: opensPage))
    }

    /// The favorite songs' menu, where they are pinned.
    func favoritesContextMenu(opensPage: Bool) -> some View {
        modifier(PlayedPinMenu(pin: .favorites, opensPage: opensPage))
    }
}

/// The menu of what is played by `PinPlayback`: an artist and the favorite songs. Playlists and albums have their own.
private struct PlayedPinMenu: ViewModifier {
    let pin: PlaylistPin
    let opensPage: Bool
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(LibraryPlaybackCoordinator.self) private var coordinator: LibraryPlaybackCoordinator?
    @Environment(BrowseRouter.self) private var router: BrowseRouter?
    @State private var playback = PinPlayback()

    func body(content: Content) -> some View {
        content
            .contextMenu {
                Section { playButtons }
                Section { PinMenuItems(pin: pin) }
            }
            .accessibilityActions {
                playButtons
                PinMenuItems(pin: pin)
            }
            .pinPlaybackAlert(playback)
    }

    @ViewBuilder
    private var playButtons: some View {
        if opensPage { OpenPageMenuItem(page: pin.page, router: router) }
        Button("Play", systemImage: "play.fill") { play(shuffle: false) }
            .disabled(playback.isLoading)
        Button("Shuffle", systemImage: "shuffle") { play(shuffle: true) }
            .disabled(playback.isLoading)
    }

    private func play(shuffle: Bool) {
        playback.play(pin, shuffle: shuffle, accounts: accounts, player: player, coordinator: coordinator)
    }
}
