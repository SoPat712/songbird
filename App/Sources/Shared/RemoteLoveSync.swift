import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// Keeps the favorite button beside the lock screen's player in step with the playing song, and favorites or unfavorites
/// it from there, like Apple Music's star.
struct RemoteLoveSync: ViewModifier {
    @Environment(PlayerController.self) private var player
    @Environment(AccountManager.self) private var accounts
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    /// The answer shown while a tap from the lock screen is saving.
    @State private var pending: Pending?
    /// The server's own saved flag for songs allstarr's facts don't cover (plain Jellyfin and Navidrome, or before
    /// the facts arrive), as Now Playing's star reads from the song's details.
    @State private var libraryFavorites: [String: Bool] = [:]

    private struct Pending: Equatable {
        let itemId: String
        let loved: Bool
        let request: UUID
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: loved, initial: true) { _, loved in player.setRemoteLoved(loved) }
            .onAppear { player.onRemoteLove = toggle }
            .onChange(of: accounts.currentAccountId) {
                pending = nil
                libraryFavorites = [:]
            }
            .task(
                id: RemoteFavoriteRequest(
                    itemID: player.currentTrack?.id,
                    source: accounts.currentLibrarySource
                )
            ) {
                let source = accounts.currentLibrarySource
                guard let track = player.currentTrack, factsStore?.isFavorite(for: track.id) == nil else { return }
                if let known = libraryFavorites[track.id] { return share(known, songID: track.id) }
                guard let connection = accounts.currentMusicConnection,
                    let detail = try? await connection.musicLibrary.songDetail(id: track.id)
                else { return }
                guard !Task.isCancelled,
                    source
                        == LibrarySourceID(
                            accountID: accounts.currentAccountId, musicConnection: accounts.currentMusicConnection
                        ), player.currentTrack?.id == track.id
                else { return }
                libraryFavorites[track.id] = detail.song.isFavorite
                share(detail.song.isFavorite, songID: track.id)
            }
    }

    /// Lets the player bar's star show the same answer without asking the server again. A star set elsewhere in the
    /// meantime is newer than this one.
    private func share(_ isFavorite: Bool, songID: String) {
        guard let accountID = accounts.currentAccountId,
            SongFavoriteMemory.shared.songs(of: accountID)[songID] == nil
        else { return }
        SongFavoriteMemory.shared.note(isFavorite, songID: songID, accountID: accountID)
    }

    /// Nil hides the button: no song, or no server to save to.
    private var loved: Bool? {
        guard let track = player.currentTrack, accounts.currentMusicConnection != nil else { return nil }
        if let pending, pending.itemId == track.id { return pending.loved }
        // As Now Playing's star decides: allstarr's facts, else the song's own saved flag from the server.
        return factsStore?.isFavorite(for: track.id) ?? libraryFavorites[track.id] ?? false
    }

    private func toggle() {
        guard pending == nil, let track = player.currentTrack, let accountId = accounts.currentAccountId,
            let current = loved
        else { return }
        let change = Pending(itemId: track.id, loved: !current, request: UUID())
        pending = change
        // A tap from the lock screen arrives while Songbird is in the background, where views don't update, so
        // the button can't wait for `onChange`: it shows the answer now and the saved one when it lands.
        player.setRemoteLoved(change.loved)
        let source = LibrarySourceID(accountID: accountId, musicConnection: accounts.currentMusicConnection)
        Task { @MainActor in
            var saved = true
            do {
                try await SongFavorites.setFavorite(
                    change.loved, for: track, source: source, accounts: accounts, factsStore: factsStore
                )
            } catch {
                saved = false
            }
            // Another address of the same server is no other account: with its tap still pending the button would take
            // no other.
            guard accounts.currentAccountId == accountId else { return }
            if pending == change { pending = nil }
            if saved { libraryFavorites[track.id] = change.loved }
            if player.currentTrack?.id == track.id { player.setRemoteLoved(saved ? change.loved : current) }
        }
    }
}

private struct RemoteFavoriteRequest: Hashable {
    let itemID: String?
    let source: LibrarySourceID
}
