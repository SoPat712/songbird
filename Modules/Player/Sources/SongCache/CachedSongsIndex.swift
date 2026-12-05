import SongbirdModels
import Foundation
import Observation

/// The current account's songs in the song cache, on the main actor, so a row can tell a song that plays offline
/// from one that needs the server, and On this iPhone can list them beside downloads.
@MainActor
@Observable
public final class CachedSongsIndex {
    /// The index of the cache the app's player uses.
    public static let shared = CachedSongsIndex(cache: .shared)

    /// The account the songs belong to.
    public private(set) var accountId: UUID?
    /// Most recently played first.
    public private(set) var songs: [SongCacheItem] = []
    private var ids: Set<String> = []

    @ObservationIgnored private let cache: SongCache
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    init(cache: SongCache) {
        self.cache = cache
    }

    /// Whether the account's song is in the cache, so it plays without the server. Songs cached before their details
    /// were kept count too; they just aren't listed.
    public func contains(_ itemId: String) -> Bool { ids.contains(itemId) }

    /// Checks the files again, as the system may have emptied Caches while the app was away.
    public func refresh() async {
        guard let accountId else { return }
        let generation = generation
        await cache.pruneMissing()
        await reload(accountId, generation: generation)
    }

    /// Follows an account's cached songs, as they join, leave and play, until another account is activated.
    public func activate(accountId: UUID?) async {
        guard accountId != self.accountId || watch == nil else { return }
        generation += 1
        let generation = generation
        watch?.cancel()
        watch = nil
        self.accountId = accountId
        apply([])
        guard let accountId else { return }
        let changes = await cache.changes()
        guard self.generation == generation else { return }
        watch = Task { [weak self] in
            for await _ in changes {
                guard !Task.isCancelled else { return }
                await self?.reload(accountId, generation: generation)
            }
        }
        await reload(accountId, generation: generation)
    }

    private func reload(_ accountId: UUID, generation: Int) async {
        let songs = await cache.cachedSongs(accountId: accountId)
        let ids = await cache.cachedItemIDs(accountId: accountId)
        guard self.generation == generation else { return }
        apply(songs, ids: ids)
    }

    /// Publishes only when songs join or leave, not when one moves up the play order: views reading the list redraw.
    private func apply(_ songs: [SongCacheItem], ids: Set<String> = []) {
        if songs.map(\.track) != self.songs.map(\.track) { self.songs = songs }
        if ids != self.ids { self.ids = ids }
    }
}
