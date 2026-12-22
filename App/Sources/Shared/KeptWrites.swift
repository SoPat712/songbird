import Foundation
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// Shows the hearts kept while the server couldn't be asked, and sends them and the kept follows once it can
/// (`KeptLibraryWrites`): at launch, when the server is found again, when Offline mode is switched off and each
/// time the app comes to the front.
@MainActor
enum KeptWrites {
    /// What decides whether the kept writes are worth another look.
    struct Key: Equatable {
        let accountID: UUID?
        let isOffline: Bool
        let hasConnection: Bool
        let isActive: Bool
    }

    static func key(accounts: AccountManager, isActive: Bool, downloads: DownloadManager = .shared) -> Key {
        Key(
            accountID: accounts.currentAccountId, isOffline: downloads.isOffline,
            hasConnection: accounts.currentMusicConnection != nil, isActive: isActive
        )
    }

    static func sync(accounts: AccountManager, itemFacts: ItemFactsStore, downloads: DownloadManager = .shared) async {
        guard let accountId = accounts.currentAccountId else { return }
        let store = KeptLibraryWrites.shared
        // A heart kept in an earlier launch shows on the song again; the saved pages still say what the server last did.
        for write in await store.writes(for: accountId) where write.kind == .song {
            guard accounts.currentAccountId == accountId else { return }
            if itemFacts.isFavorite(for: write.itemId) != write.isOn {
                itemFacts.setFavorite(write.isOn, for: write.itemId)
            }
        }
        #if DEBUG
        let waiting = await store.writes(for: accountId)
        if !waiting.isEmpty {
            DebugProbeLine.write(
                "KEPTWRITES waiting: \(waiting.map { "\($0.kind.rawValue) \($0.itemId) \($0.isOn)" }.joined(separator: ", "))"
            )
        }
        #endif
        guard accounts.currentAccountId == accountId, downloads.accountId == accountId, !downloads.isOffline,
            let connection = accounts.currentMusicConnection
        else { return }
        let capabilities = accounts.currentCapabilities
        let library = connection.musicLibrary
        var sentSongs: [String] = []
        var sentNewFavorite = false
        var sentFollows = false
        let givenUp = await store.send(accountId: accountId) { write in
            do {
                switch write.kind {
                case .song:
                    try await library.setFavorite(write.isOn, itemId: write.itemId, kind: .song)
                    sentSongs.append(write.itemId)
                    if write.isOn { sentNewFavorite = true }
                case .album:
                    try await library.setFavorite(write.isOn, itemId: write.itemId, kind: .album)
                case .artist:
                    try await library.setFavorite(write.isOn, itemId: write.itemId, kind: .artist)
                case .follow:
                    guard let server = connection.jellyfin else { return .refused }
                    let service = AllstarrService(connection: server, capabilities: capabilities)
                    let followed =
                        write.isOn
                        ? try await service.follow(artistId: write.itemId)
                        : try await service.unfollow(artistId: write.itemId)
                    if followed == nil { return .refused }
                    sentFollows = true
                }
                return .sent
            } catch {
                return KeptLibraryWrites.outcome(of: error)
            }
        }
        #if DEBUG
        if !waiting.isEmpty {
            let left = await store.writes(for: accountId).count
            DebugProbeLine.write(
                "KEPTWRITES sent: \(waiting.count - left - givenUp.count), given up: \(givenUp.count), still waiting: \(left)"
            )
        }
        #endif
        guard accounts.currentAccountId == accountId else { return }
        // A heart the server wouldn't take comes off again.
        for write in givenUp where write.kind == .song { itemFacts.setFavorite(!write.isOn, for: write.itemId) }
        if !sentSongs.isEmpty { await itemFacts.refresh(sentSongs, keepsSupplemental: true) }
        // Where favorites are downloaded by themselves, the look at them on reconnecting may have come before these.
        if sentNewFavorite, downloads.settings.automaticallyDownloadSavedSongs { await downloads.refresh() }
        if sentFollows || givenUp.contains(where: { $0.kind == .follow }) {
            ArtistFollowStore.shared.keptWereSent(accountID: accountId)
        }
    }
}

#if DEBUG
/// A probe's line on the error stream, which isn't held back in a buffer when a check ends the app.
enum DebugProbeLine {
    static func write(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }
}
#endif

/// Runs `KeptWrites.sync` whenever its key changes.
struct KeptWritesSync: ViewModifier {
    let itemFacts: ItemFactsStore
    @Environment(AccountManager.self) private var accounts
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content.task(id: KeptWrites.key(accounts: accounts, isActive: scenePhase == .active)) {
            await KeptWrites.sync(accounts: accounts, itemFacts: itemFacts)
        }
    }
}
