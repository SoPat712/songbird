import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

extension View {
    /// Touch and hold an album anywhere it is listed. In the order of a song's menu: Favorite, Add to Library, Play
    /// Next and Play Last as icons, then Play and Shuffle, where the album can go, its pin, and its download in one
    /// row. `opensPage` puts Open before Play, for a pin a tap plays.
    func albumContextMenu(_ album: AlbumSummary, opensPage: Bool = false) -> some View {
        modifier(AlbumContextMenu(album: album, opensPage: opensPage))
    }
}

private struct AlbumContextMenu: ViewModifier {
    let album: AlbumSummary
    let opensPage: Bool
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(BrowseRouter.self) private var router: BrowseRouter?
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @State private var isLoading = false
    @State private var showsError = false
    @State private var showsNotOnPhone = false
    @State private var libraryFailure: LibraryAdditionFailure?
    @State private var showsFavoriteError = false
    @State private var playlistSongs: AlbumPlaylistSongs?

    private var isPresenting: Bool {
        showsError || showsNotOnPhone || showsFavoriteError || libraryFailure != nil || playlistSongs != nil
    }

    func body(content: Content) -> some View {
        content
            .contextMenu { menu }
            .accessibilityActions { accessibilityButtons }
            .rarely(isPresenting) {
                $0
                    .alert("Couldn't load album", isPresented: $showsError) {
                        Button("OK", role: .cancel) {}
                    } message: {
                        Text("Try again.")
                    }
                    .alert("Album isn't downloaded", isPresented: $showsNotOnPhone) {
                        Button("OK", role: .cancel) {}
                    } message: {
                        Text("Connect to your server to play this album, or download it before going offline.")
                    }
                    // Add to Library from a tile: the failure was only announced to VoiceOver, so a sighted listener saw
                    // nothing happen.
                    .libraryFailureAlert($libraryFailure)
                    .alert("Couldn't update Favorites", isPresented: $showsFavoriteError) {
                        Button("OK", role: .cancel) {}
                    } message: {
                        Text("Try again.")
                    }
                    .sheet(item: $playlistSongs) { AddToPlaylistSheet(songs: $0.songs) }
            }
    }

    @ViewBuilder
    private var menu: some View {
        ControlGroup {
            favoriteButton
            libraryItem(.icons)
            queueButtons
        }
        Section { playButtons }
        Section { destinationButtons }
        Section {
            PinMenuItems(pin: .album(album))
            AlbumDownloadMenuItems(album: album, detail: nil)
            libraryItem(.row)
        }
    }

    /// What the menu does, one action each.
    @ViewBuilder
    private var accessibilityButtons: some View {
        playButtons
        favoriteButton
        libraryItem(.actions)
        queueButtons
        destinationButtons
        PinMenuItems(pin: .album(album))
        AlbumDownloadMenuItems(album: album, detail: nil, accessibilityOnly: true)
    }

    @ViewBuilder
    private var playButtons: some View {
        if opensPage { OpenPageMenuItem(page: AnyHashable(album), router: router) }
        Button("Play", systemImage: "play.fill") { perform(.play) }
            .disabled(isLoading)
        Button("Shuffle", systemImage: "shuffle") { perform(.shuffle) }
            .disabled(isLoading)
    }

    @ViewBuilder
    private var queueButtons: some View {
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { perform(.next) }
            .disabled(isLoading)
        Button("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward") { perform(.queue) }
            .disabled(isLoading)
    }

    private var favoriteButton: some View {
        // A list doesn't say whether an album is starred, so the menu says Unfavorite only once it knows: after
        // a star set here. Favorite on an album that is one already changes nothing.
        let isFavorite = factsStore?.isFavorite(for: album.id) == true
        return Button(
            isFavorite ? String(localized: "Unfavorite") : String(localized: "Favorite"),
            systemImage: isFavorite ? "star.slash" : "star"
        ) { setFavorite(!isFavorite) }
    }

    private func libraryItem(_ place: AlbumLibraryMenuItems.Place) -> some View {
        AlbumLibraryMenuItems(album: album, place: place) { failure in
            libraryFailure = failure
            return true
        }
    }

    @ViewBuilder
    private var destinationButtons: some View {
        if accounts.musicFeatures.showsPlaylistEditing {
            // Every song of the album goes to the playlist; a playlist is changed on the server, so offline it is
            // greyed out, as in a song's menu.
            Button("Add to Playlist…", systemImage: "text.badge.plus") { perform(.playlist) }
                .disabled(isLoading || OfflinePages.isOffline(accounts: accounts))
        }
        if router != nil, !OfflinePages.isOffline(accounts: accounts) {
            Button("Go to Artist", systemImage: "person") { perform(.artist) }
                .disabled(isLoading)
        }
        if accounts.musicFeatures.showsRadio, !OfflinePages.isOffline(accounts: accounts) {
            Button("Start Radio", systemImage: "dot.radiowaves.left.and.right") { perform(.radio) }
                .disabled(isLoading)
        }
    }

    private func perform(_ action: AlbumMenuAction) {
        guard !isLoading else { return }
        // Offline only the album's songs on this iPhone play, and the server isn't asked. Handled before the
        // connection is: opened offline the app has none, and Play did nothing.
        if OfflinePages.isOffline(accounts: accounts),
            action == .play || action == .shuffle || action == .queue || action == .next
        {
            let tracks =
                OnPhoneLibrary.shared.album(id: album.id, accountID: accounts.currentAccountId)?.tracks.map(\.track)
                ?? []
            guard !tracks.isEmpty else {
                showsNotOnPhone = true
                return
            }
            if action == .queue {
                player.playLast(tracks)
                QueueConfirmation.show(next: false)
            } else if action == .next {
                player.playNext(tracks)
                QueueConfirmation.show(next: true)
            } else {
                player.play(
                    tracks, context: QueueContext(kind: .album, id: album.id, title: album.title),
                    shuffle: action == .shuffle
                )
            }
            return
        }
        guard let connection = accounts.currentMusicConnection else { return }
        let source = LibrarySourceID(accountID: accounts.currentAccountId, musicConnection: connection)
        isLoading = true
        // Taken before the songs load, so something else started meanwhile stays: a slow album replaced it.
        let startsPlaying = [.play, .shuffle, .radio].contains(action)
        let requestToken = startsPlaying ? player.beginPlaybackRequest() : nil
        Task { @MainActor in
            defer { isLoading = false }
            do {
                if action == .artist {
                    // An album's summary names its artist without saying which artist that is.
                    let artist = try await connection.musicLibrary.item(id: album.id, kind: .album).albumArtist
                    guard source == currentSource else { return }
                    guard let artist else { throw URLError(.resourceUnavailable) }
                    router?.show(artist)
                    return
                }
                let songs: [LibraryTrack]
                if OfflinePages.isOffline(accounts: accounts) {
                    // Offline only the album's songs on this iPhone play, and the server isn't asked.
                    songs = OnPhoneLibrary.shared.album(id: album.id, accountID: source.accountID)?.tracks ?? []
                } else {
                    songs = try await connection.musicLibrary.album(id: album.id, includesMoreFromArtist: false).tracks
                }
                guard source == currentSource, requestToken == nil || player.playbackRequestToken == requestToken else {
                    return
                }
                guard !songs.isEmpty else { throw URLError(.resourceUnavailable) }
                if action == .playlist {
                    playlistSongs = AlbumPlaylistSongs(id: album.id, songs: songs)
                    return
                }
                let tracks = songs.map(\.track)
                if action == .radio, let first = tracks.first {
                    player.startRadio(albumTitle: album.title, firstSong: first)
                    return
                }
                switch action {
                case .play, .shuffle:
                    player.play(
                        tracks, context: QueueContext(kind: .album, id: album.id, title: album.title),
                        shuffle: action == .shuffle, requestToken: requestToken
                    )
                case .queue:
                    player.playLast(tracks)
                    QueueConfirmation.show(next: false)
                case .next:
                    player.playNext(tracks)
                    QueueConfirmation.show(next: true)
                case .artist, .playlist, .radio: break
                }
            } catch {
                guard source == currentSource, requestToken == nil || player.playbackRequestToken == requestToken else {
                    return
                }
                showsError = true
            }
        }
    }

    /// Shown at once and shared with every page; with no server to ask it is kept on the phone and sent later, as
    /// the album page's own star is (`KeptLibraryWrites`).
    private func setFavorite(_ isOn: Bool) {
        let connection = accounts.currentMusicConnection
        let accountID = accounts.currentAccountId
        let source = currentSource
        factsStore?.setFavorite(isOn, for: album.id)
        Task { @MainActor in
            do {
                guard let connection else { throw URLError(.notConnectedToInternet) }
                try await connection.musicLibrary.setFavorite(isOn, itemId: album.id, kind: .album)
                if let accountID {
                    await KeptLibraryWrites.shared.forget(.album, itemId: album.id, accountId: accountID)
                }
            } catch  where KeptLibraryWrites.isUnreachable(error) && accountID != nil {
                if let accountID {
                    await KeptLibraryWrites.shared.keep(.album, itemId: album.id, isOn: isOn, accountId: accountID)
                }
            } catch {
                guard source == currentSource else { return }
                factsStore?.setFavorite(!isOn, for: album.id)
                showsFavoriteError = true
            }
        }
    }

    private var currentSource: LibrarySourceID {
        accounts.currentLibrarySource
    }
}

private enum AlbumMenuAction { case play, shuffle, queue, next, artist, playlist, radio }

/// The songs of the album touched, for the Add to Playlist sheet.
private struct AlbumPlaylistSongs: Identifiable {
    let id: String
    let songs: [LibraryTrack]
}
