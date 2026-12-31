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
        // The account decides alone, here and below. Leaving home Wi-Fi moves it to its other address, and that
        // reported a star the server had saved as one it hadn't.
        guard let accountId = source.accountID, accounts.currentAccountId == accountId else {
            throw CancellationError()
        }
        guard let connection = accounts.currentMusicConnection else {
            // Opened with no server found yet: there is nobody to ask.
            await keep(favorite, for: track, accountId: accountId, accounts: accounts, factsStore: factsStore)
            return
        }
        do {
            try await connection.musicLibrary.setFavorite(favorite, itemId: track.id, kind: .song)
        } catch  where KeptLibraryWrites.isUnreachable(error) {
            await keep(favorite, for: track, accountId: accountId, accounts: accounts, factsStore: factsStore)
            return
        }
        await KeptLibraryWrites.shared.forget(.song, itemId: track.id, accountId: accountId)
        guard accounts.currentAccountId == accountId else { throw CancellationError() }
        SongFavoriteMemory.shared.noteChange(favorite, songID: track.id, accountID: accountId)
        factsStore?.setFavorite(favorite, for: track.id)
        await factsStore?.refresh([track.id], keepsSupplemental: true)
        guard accounts.currentAccountId == accountId else { throw CancellationError() }
        let downloads = DownloadManager.shared
        await downloads.activate(accountId: accountId, musicConnection: connection)
        guard accounts.currentAccountId == accountId else { throw CancellationError() }
        await downloads.savedSongChanged(track, isSaved: favorite, accountId: accountId)
    }

    private static func keep(
        _ favorite: Bool, for track: PlayableTrack, accountId: UUID, accounts: AccountManager,
        factsStore: ItemFactsStore?
    ) async {
        await KeptLibraryWrites.shared.keep(.song, itemId: track.id, isOn: favorite, accountId: accountId)
        guard accounts.currentAccountId == accountId else { return }
        SongFavoriteMemory.shared.noteChange(favorite, songID: track.id, accountID: accountId)
        factsStore?.setFavorite(favorite, for: track.id)
    }
}
