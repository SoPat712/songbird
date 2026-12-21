import CryptoKit
import Foundation
import Intents
import ServerKit
import SongbirdModels

/// Tells Siri the current account's playlist names and library size, off the main actor and only
/// when they change, so "play Gym on Songbird" is heard as a playlist and Siri knows Songbird has music.
actor SiriVocabulary {
    static let shared = SiriVocabulary()
    private static let playlistsKey = "siri.vocabulary.playlists"
    private static let accountKey = "siri.vocabulary.account"
    private var librarySize: Int?

    /// Shares freshly loaded playlists without holding up the screen that loaded them.
    static func playlistsLoaded(_ playlists: [PlaylistSummary], accountID: UUID?) {
        guard let accountID else { return }
        let names = playlists.map(\.name)
        Task { await shared.use(playlistNames: names, accountID: accountID) }
    }

    static func librarySizeLoaded(_ songs: Int?) {
        guard let songs else { return }
        Task { await shared.use(librarySize: songs) }
    }

    /// Repeats what Songbird last saw for a newly current account, from its saved screens.
    static func restore(accountID: UUID?, songCount: Int?) {
        librarySizeLoaded(songCount)
        guard let accountID else { return }
        Task { await shared.restorePlaylists(accountID: accountID) }
    }

    private func restorePlaylists(accountID: UUID) async {
        if let cached = await ResponseCache.shared.load([CachedPlaylist].self, accountID: accountID, key: "playlists") {
            use(playlistNames: cached.map(\.name), accountID: accountID)
        } else if UserDefaults.standard.string(forKey: Self.accountKey) != accountID.uuidString {
            // Another account's names would linger until Playlists loads.
            use(playlistNames: [], accountID: accountID)
        }
    }

    private func use(playlistNames: [String], accountID: UUID) {
        var seen: Set<String> = []
        let titles =
            playlistNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        let signature = ([accountID.uuidString] + titles).joined(separator: "\n")
        let digest = SHA256.hash(data: Data(signature.utf8)).map { String(format: "%02x", $0) }.joined()
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: Self.playlistsKey) != digest else { return }
        // Siri weighs earlier names more; the list is newest first, as Playlists shows it.
        INVocabulary.shared().setVocabularyStrings(NSOrderedSet(array: titles), of: .mediaPlaylistTitle)
        defaults.set(digest, forKey: Self.playlistsKey)
        defaults.set(accountID.uuidString, forKey: Self.accountKey)
        // "Play <playlist> in Songbird" knows only the names it was last given, on every kind of server.
        SongbirdShortcuts.updateAppShortcutParameters()
    }

    private func use(librarySize songs: Int) {
        guard songs != librarySize else { return }
        librarySize = songs
        let context = INMediaUserContext()
        context.numberOfLibraryItems = songs
        context.becomeCurrent()
    }
}
