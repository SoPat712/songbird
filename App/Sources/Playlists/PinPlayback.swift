import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// What a tap on a pin does. One choice for all of them, made in the sheet where they are arranged.
enum PinTap: String, CaseIterable {
    static let key = "pins.tap"

    case open, play

    var title: String {
        switch self {
        case .open: String(localized: "Open")
        case .play: String(localized: "Play")
        }
    }
}

extension PlaylistPin {
    /// Where a queue started from the pin says it is from, in the words its own page uses.
    var queueContext: QueueContext {
        switch self {
        case .favorites: QueueContext(kind: .songs, title: String(localized: "Favorites"))
        case .playlist(let playlist): QueueContext(kind: .playlist, id: playlist.id, title: playlist.name)
        case .album(let album): QueueContext(kind: .album, id: album.id, title: album.title)
        case .artist(let artist): QueueContext(kind: .artist, id: artist.id, title: artist.name)
        }
    }

    /// Whether a queue came from the pinned thing, started here or on its page. An artist's page has more than one name
    /// for a queue of theirs, so the name counts only for the favorites, which have no id.
    func isSource(of context: QueueContext?) -> Bool {
        guard let context else { return false }
        let own = queueContext
        return own.id == nil ? context == own : context.kind == own.kind && context.id == own.id
    }
}

/// Plays a pin from its first song, and an artist from a list. The songs start as soon as the first of them are here;
/// the rest of a long list follows.
@MainActor
@Observable
final class PinPlayback {
    struct Failure {
        let title: String
        let message: String
    }

    private(set) var isLoading = false
    var failure: Failure?

    func play(
        _ pin: PlaylistPin, shuffle: Bool = false, accounts: AccountManager, player: PlayerController,
        coordinator: LibraryPlaybackCoordinator?
    ) {
        guard !isLoading else { return }
        let accountID = accounts.currentAccountId
        let libraries = accounts.currentLibrarySource.musicLibraryIDs
        let isOffline = OfflinePages.isOffline(accounts: accounts)
        isLoading = true
        // Taken before the songs load, so something else started meanwhile stays.
        let requestToken = player.beginPlaybackRequest()
        Task {
            defer { isLoading = false }
            do {
                let songs =
                    isOffline
                    ? await Self.onPhone(pin, accountID: accountID, libraries: libraries)
                    : try await Self.onServer(pin, connection: accounts.currentMusicConnection)
                guard accountID == accounts.currentAccountId, player.playbackRequestToken == requestToken else {
                    return
                }
                guard !songs.tracks.isEmpty else {
                    failure = isOffline ? Self.notOnPhone(pin) : Self.empty(pin)
                    return
                }
                player.play(
                    songs.tracks, startingAt: shuffle ? nil : 0, context: pin.queueContext, shuffle: shuffle,
                    requestToken: requestToken)
                guard let rest = songs.rest else { return }
                coordinator?.continueLoading(
                    library: rest.library, artistID: rest.artistID, playlistID: rest.playlistID, offset: rest.offset,
                    total: rest.total, seen: rest.seen, context: pin.queueContext, accounts: accounts, player: player,
                    requestToken: requestToken
                ) { [weak self] in
                    self?.failure = Failure(
                        title: String(localized: "Couldn't load all songs"),
                        message: String(localized: "Try again. Songs already loaded can keep playing."))
                }
            } catch {
                guard accountID == accounts.currentAccountId, player.playbackRequestToken == requestToken else {
                    return
                }
                failure = Self.notLoaded(pin)
            }
        }
    }

    private struct Songs {
        var tracks: [PlayableTrack]
        var rest: Rest?
    }

    /// What the server has after the first songs.
    private struct Rest {
        let library: any MusicLibraryClient
        var artistID: String?
        var playlistID: String?
        let offset: Int
        let total: Int
        let seen: Set<String>
    }

    private static let firstSongs = 200

    private static func onServer(_ pin: PlaylistPin, connection: MusicAccountConnection?) async throws -> Songs {
        guard let library = connection?.musicLibrary else { throw URLError(.notConnectedToInternet) }
        switch pin {
        case .favorites:
            return Songs(tracks: try await FavoriteSongs.all(in: library).map(\.track))
        case .playlist(let playlist):
            let detail = try await library.playlist(id: playlist.id, entryLimit: firstSongs)
            return Songs(
                tracks: detail.entries.map(\.song.track),
                rest: Rest(
                    library: library, playlistID: playlist.id, offset: detail.entries.count,
                    total: detail.summary.songCount, seen: Set(detail.entries.map(\.id))))
        case .album(let album):
            return Songs(
                tracks: try await library.album(id: album.id, includesMoreFromArtist: false).tracks.map(\.track))
        case .artist(let artist):
            let page = try await library.artistSongs(id: artist.id, startIndex: 0, limit: firstSongs)
            var seen: Set<String> = []
            let tracks = page.songs.map(\.track).filter { seen.insert($0.id).inserted }
            return Songs(
                tracks: tracks,
                rest: Rest(
                    library: library, artistID: artist.id, offset: page.songs.count, total: page.total, seen: seen))
        }
    }

    private static func onPhone(_ pin: PlaylistPin, accountID: UUID?, libraries: [String]?) async -> Songs {
        let library = OnPhoneLibrary.shared
        switch pin {
        case .favorites:
            let songs = await FavoriteSongs.saved(accountID: accountID, libraries: libraries)
            return Songs(tracks: library.index(accountID: accountID).playable(songs.map(\.track)))
        case .playlist(let playlist):
            let saved = library.playlist(id: playlist.id, summary: playlist, accountID: accountID)
            let here = OfflinePages.onPhone(
                saved?.entries.map(\.song.track) ?? [], startingAt: nil, accountID: accountID)
            return Songs(tracks: here?.tracks ?? [])
        case .album(let album):
            return Songs(tracks: library.album(id: album.id, accountID: accountID)?.tracks.map(\.track) ?? [])
        case .artist(let artist):
            return Songs(tracks: library.songs(by: artist, accountID: accountID))
        }
    }

    private static func notLoaded(_ pin: PlaylistPin) -> Failure {
        let title =
            switch pin {
            case .favorites: String(localized: "Couldn't load favorites")
            case .playlist: String(localized: "Couldn't load playlist")
            case .album: String(localized: "Couldn't load album")
            case .artist: String(localized: "Couldn't load artist")
            }
        return Failure(title: title, message: String(localized: "Try again."))
    }

    private static func empty(_ pin: PlaylistPin) -> Failure {
        switch pin {
        case .favorites: Failure(title: String(localized: "No favorites yet"), message: "")
        case .playlist:
            Failure(
                title: String(localized: "No songs yet"),
                message: String(localized: "Add songs to this playlist to play it."))
        case .album: notLoaded(pin)
        case .artist: Failure(title: String(localized: "No songs are available for this artist."), message: "")
        }
    }

    private static func notOnPhone(_ pin: PlaylistPin) -> Failure {
        switch pin {
        case .favorites: Failure(title: String(localized: "No favorites on this \(ThisDevice.name)"), message: "")
        case .playlist:
            Failure(
                title: String(localized: "Playlist isn't downloaded"),
                message: String(
                    localized: "Connect to your server to play this playlist, or download it before going offline."))
        case .album:
            Failure(
                title: String(localized: "Album isn't downloaded"),
                message: String(
                    localized: "Connect to your server to play this album, or download it before going offline."))
        case .artist: Failure(title: String(localized: "No songs are available for this artist."), message: "")
        }
    }
}

extension View {
    /// Says why a pin or an artist didn't play.
    func pinPlaybackAlert(_ playback: PinPlayback) -> some View {
        rarely(playback.failure != nil) {
            $0.alert(
                playback.failure?.title ?? "",
                isPresented: Binding(get: { playback.failure != nil }, set: { if !$0 { playback.failure = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                if let message = playback.failure?.message, !message.isEmpty { Text(message) }
            }
        }
    }
}
