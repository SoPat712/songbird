import Foundation
import Player
import ServerKit
import SongbirdModels

/// Saves a song for the current account and updates its shared facts and download policy.
@MainActor
enum SongFavorites {
    /// With no server to ask (no connection, Offline mode, a dead spot) the heart is kept on the phone, shown, and
    /// sent when the server answers again (`KeptLibraryWrites`); it throws only when the server refuses.
    static func setFavorite(
        _ favorite: Bool,
        for track: PlayableTrack,
        source: LibrarySourceID,
        accounts: AccountManager,
        factsStore: ItemFactsStore?
    ) async throws {
        guard let accountId = source.accountID, accounts.currentAccountId == accountId,
            source == LibrarySourceID(accountID: accountId, musicConnection: accounts.currentMusicConnection)
        else {
            throw CancellationError()
        }
        let generation = factsStore?.generation
        guard let connection = accounts.currentMusicConnection else {
            // Opened with no server found yet: there is nobody to ask.
            await keep(
                favorite, for: track, accountId: accountId, accounts: accounts, factsStore: factsStore,
                generation: generation)
            return
        }
        do {
            try await connection.musicLibrary.setFavorite(favorite, itemId: track.id, kind: .song)
        } catch  where KeptLibraryWrites.isUnreachable(error) {
            await keep(
                favorite, for: track, accountId: accountId, accounts: accounts, factsStore: factsStore,
                generation: generation)
            return
        }
        await KeptLibraryWrites.shared.forget(.song, itemId: track.id, accountId: accountId)
        guard accounts.currentAccountId == accountId,
            source == accounts.currentLibrarySource,
            factsStore?.generation == generation
        else { throw CancellationError() }
        factsStore?.setFavorite(favorite, for: track.id)
        await factsStore?.refresh([track.id], keepsSupplemental: true)
        guard accounts.currentAccountId == accountId, factsStore?.generation == generation else {
            throw CancellationError()
        }
        let downloads = DownloadManager.shared
        await downloads.activate(accountId: accountId, musicConnection: connection)
        guard accounts.currentAccountId == accountId, factsStore?.generation == generation else {
            throw CancellationError()
        }
        await downloads.savedSongChanged(track, isSaved: favorite, accountId: accountId)
    }

    private static func keep(
        _ favorite: Bool, for track: PlayableTrack, accountId: UUID, accounts: AccountManager,
        factsStore: ItemFactsStore?, generation: UUID?
    ) async {
        await KeptLibraryWrites.shared.keep(.song, itemId: track.id, isOn: favorite, accountId: accountId)
        guard accounts.currentAccountId == accountId, factsStore?.generation == generation else { return }
        factsStore?.setFavorite(favorite, for: track.id)
    }
}
