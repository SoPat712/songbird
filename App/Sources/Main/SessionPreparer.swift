import DesignSystem
import Foundation
import Player
import ServerKit
import SongbirdModels

/// What an account needs before anything asks the server for it: cover credentials, the account's response
/// snapshots, and its downloads, kept songs and offline state. Owned by the app session, not a screen. CarPlay had
/// its own copy for when it starts Songbird without the phone's window, but the Watch can wake Songbird in the
/// background too, and then nothing set these: covers on servers that need a header failed, and the Watch never
/// saw the phone go offline, because the downloads hadn't been told which account they belong to.
@MainActor
final class SessionPreparer {
    private struct Key: Equatable, Sendable {
        let isLoaded: Bool
        let accountID: UUID?
        let address: URL?
        let scope: MusicLibraryScope?
        let authorization: ArtworkAuthorization?
        let reachability: ServerReachability
    }

    private let accounts: AccountManager
    private let downloads: DownloadManager
    private var observation: CarPlayObservation<Key>?
    private var prepared: (accountID: UUID?, scope: MusicLibraryScope?)?

    init(accounts: AccountManager, downloads: DownloadManager = .shared) {
        self.accounts = accounts
        self.downloads = downloads
    }

    func start() {
        guard observation == nil else { return }
        observation = CarPlayObservation({ [accounts] in
            let connection = accounts.currentMusicConnection
            return Key(
                isLoaded: accounts.isLoaded, accountID: accounts.currentAccountId, address: connection?.baseURL,
                scope: connection?.scope,
                authorization: ArtworkAuthorization.current(accounts),
                reachability: accounts.currentReachability
            )
        }) { [weak self] key in
            self?.prepare(key)
        }
    }

    private func prepare(_ key: Key) {
        if ArtworkPipeline.shared.authorizer != key.authorization {
            ArtworkPipeline.shared.authorizer = key.authorization
        }
        guard key.isLoaded else { return }
        let connection = accounts.currentMusicConnection
        let activates = prepared.map { $0.accountID != key.accountID || $0.scope != key.scope } ?? true
        prepared = (key.accountID, key.scope)
        Task { [accounts, downloads] in
            await AccountResponseCache.shared.use(accounts)
            guard accounts.currentAccountId == key.accountID, accounts.currentMusicConnection?.scope == key.scope else {
                return
            }
            if activates {
                await downloads.activate(accountId: key.accountID, musicConnection: connection)
                // Songs kept from listening play offline too; without this only downloads counted as on the phone.
                await CachedSongsIndex.shared.activate(accountId: key.accountID)
            }
            guard let accountID = key.accountID, accounts.currentAccountId == accountID,
                downloads.reachability.phase == .unknown
            else { return }
            downloads.useReachability(key.reachability, accountId: accountID)
        }
    }
}
