import Foundation
import Network
import Player
import ServerKit
import SongbirdModels

/// Saves the whole of the Library's lists while the server answers, so they are whole when it doesn't.
///
/// A list page saves what it has loaded, which is its first page unless the listener scrolled further. Offline
/// that showed Albums, Artists and Songs cut short, and an album downloaded from further down wasn't in Albums at
/// all. Once a day, on a connection that isn't
/// metered, each list is read to its end in the order the listener last chose for it and saved where its page
/// reads it back. A library of a few thousand songs is a handful of requests.
@MainActor
final class OfflineLists {
    static let shared = OfflineLists()

    private static let filledKey = "offline-lists-filled"
    private static let pageSize = 200
    /// How long a filled account is left alone.
    private static let interval: TimeInterval = 20 * 3_600

    private struct Filled: Codable, Sendable {
        var date: Date
        /// The lists as they were asked: the chosen sorts and libraries. A change fills again.
        var shape: String
    }

    private var task: Task<Void, Never>?

    /// What decides whether the lists are worth another look.
    struct Key: Equatable {
        let accountID: UUID?
        let isOffline: Bool
        let hasConnection: Bool
        let libraries: [String]?
    }

    static func key(accounts: AccountManager, downloads: DownloadManager = .shared) -> Key {
        let connection = accounts.currentMusicConnection
        return Key(
            accountID: accounts.currentAccountId, isOffline: downloads.isOffline,
            hasConnection: connection != nil, libraries: connection?.musicLibraryIds
        )
    }

    /// Fills the current account's lists when they are due; a fill under way gives way to the new look.
    func fill(accounts: AccountManager, downloads: DownloadManager = .shared, defaults: UserDefaults = .standard) {
        task?.cancel()
        guard let accountID = accounts.currentAccountId, downloads.accountId == accountID, !downloads.isOffline,
            let connection = accounts.currentMusicConnection
        else { return }
        let source = LibrarySourceID(accountID: accountID, musicConnection: connection)
        let albums = AlbumSort(rawValue: defaults.string(forKey: "library.albums.sort") ?? "") ?? .recentlyAdded
        let artists = ArtistSort(rawValue: defaults.string(forKey: "library.artists.sort") ?? "") ?? .name
        let songs = SongSort(rawValue: defaults.string(forKey: "library.songs.sort") ?? "") ?? .title
        task = Task { [weak self] in
            await self?.run(source: source, connection: connection, albums: albums, artists: artists, songs: songs)
        }
    }

    private func run(
        source: LibrarySourceID, connection: MusicAccountConnection, albums: AlbumSort, artists: ArtistSort,
        songs: SongSort
    ) async {
        guard let accountID = source.accountID else { return }
        let libraries = source.musicLibraryIDs
        let shape =
            "\(albums.rawValue)|\(artists.rawValue)|\(songs.rawValue)|\((libraries ?? []).sorted().joined(separator: ","))"
        let store = SavedPageStore.shared
        if let filled = await store.page(Filled.self, accountID: accountID, key: Self.filledKey).value,
            filled.shape == shape, Date.now.timeIntervalSince(filled.date) < Self.interval
        {
            return
        }
        // The pages come at a quiet moment after launch, and not over a connection the listener pays for by use.
        try? await Task.sleep(for: .seconds(20))
        guard !Task.isCancelled, !DataSaver.isOn, await !Self.isMetered() else { return }
        let library = connection.musicLibrary
        do {
            let allAlbums = try await Self.whole { offset in
                let page = try await library.albums(sort: albums, startIndex: offset, limit: Self.pageSize)
                return (page.albums, page.total)
            }
            await SavedPages.saveList(
                allAlbums.items, total: allAlbums.total, accountID: accountID,
                key: SavedPages.key("albums:\(albums.rawValue)", libraries: libraries)
            )
            let allArtists = try await Self.whole { offset in
                let page = try await library.artists(sort: artists, startIndex: offset, limit: Self.pageSize)
                return (page.artists, page.total)
            }
            await SavedPages.saveList(
                allArtists.items, total: allArtists.total, accountID: accountID,
                key: SavedPages.key("artists:\(artists.rawValue)", libraries: libraries)
            )
            let allSongs = try await Self.whole { offset in
                let page = try await library.songs(sort: songs, startIndex: offset, limit: Self.pageSize)
                return (page.songs, page.total)
            }
            await SavedPages.saveList(
                allSongs.items, total: allSongs.total, accountID: accountID,
                key: SavedPages.key("songs:\(songs.rawValue)", libraries: libraries)
            )
            guard !Task.isCancelled else { return }
            try? await store.save(Filled(date: .now, shape: shape), accountID: accountID, key: Self.filledKey)
        } catch {
            // A server that stopped answering is asked again at the next look.
        }
    }

    /// A list read from its first row to its last, or to the most rows a page saves.
    private static func whole<Item: Identifiable>(
        _ page: (Int) async throws -> (items: [Item], total: Int)
    ) async throws -> (items: [Item], total: Int) where Item.ID: Hashable {
        var items: [Item] = []
        var seen: Set<Item.ID> = []
        var offset = 0
        var total = 0
        while true {
            let answer = try await page(offset)
            try Task.checkCancellation()
            total = answer.total
            items.append(contentsOf: answer.items.filter { seen.insert($0.id).inserted })
            offset += answer.items.count
            if answer.items.isEmpty || offset >= min(total, SavedPages.longestListSaved) { return (items, total) }
        }
    }

    /// Whether the connection in use is one iOS marks as costly (cellular, a hotspot) or as Low Data Mode.
    static func isMetered() async -> Bool {
        let monitor = NWPathMonitor()
        defer { monitor.cancel() }
        let path = await withCheckedContinuation { (continuation: CheckedContinuation<NWPath, Never>) in
            let once = OnceFlag()
            monitor.pathUpdateHandler = { path in
                if once.take() { continuation.resume(returning: path) }
            }
            monitor.start(queue: .global(qos: .utility))
        }
        return path.isExpensive || path.isConstrained
    }
}

/// Lets the first of several callbacks through.
private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false

    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if taken { return false }
        taken = true
        return true
    }
}
