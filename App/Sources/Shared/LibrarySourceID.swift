import Foundation
import ServerKit
import SongbirdModels

// Account, address and music library changes invalidate requests without putting authorization in view identity.
struct LibrarySourceID: Hashable, Sendable {
    let accountID: UUID?
    let address: URL?
    let userID: String?
    let isAllstarr: Bool?
    let musicLibraryIDs: [String]?
    let credentialGeneration: UUID?

    init(accountID: UUID?, connection: JellyfinConnection?) {
        self.init(accountID: accountID, musicConnection: connection.map(MusicAccountConnection.init))
    }

    init(accountID: UUID?, musicConnection connection: MusicAccountConnection?) {
        self.accountID = accountID
        address = connection?.baseURL
        userID = connection?.userId
        isAllstarr = connection?.isAllstarr
        musicLibraryIDs = connection?.musicLibraryIds
        credentialGeneration = connection?.credentialGeneration
    }

    /// The account and music libraries alone. What a tap started goes on while these stay the same: the server's
    /// other address, taken when the phone leaves home, doesn't undo it.
    var library: Library { Library(accountID: accountID, musicLibraryIDs: musicLibraryIDs) }

    struct Library: Hashable, Sendable {
        let accountID: UUID?
        let musicLibraryIDs: [String]?
    }
}

extension AccountManager {
    /// The current account's library as pages key their loads by it.
    var currentLibrarySource: LibrarySourceID {
        LibrarySourceID(accountID: currentAccountId, musicConnection: currentMusicConnection)
    }

    /// allstarr's capabilities, and nil on a plain server even when the account had them before.
    var currentAllstarrCapabilities: AllstarrCapabilities? {
        currentServerKind == .allstarr ? currentCapabilities : nil
    }
}
