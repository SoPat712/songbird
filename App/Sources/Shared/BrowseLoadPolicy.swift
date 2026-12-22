import Foundation
import ServerKit

/// Skips refetching a page that finished loading moments ago, as Home does, so going back to it
/// doesn't reload everything. Pull to refresh always reloads.
struct ReloadThrottle<Key: Hashable & Sendable>: Sendable {
    var interval: Duration = .seconds(60)
    private var key: Key?
    private var loadedAt: ContinuousClock.Instant?

    /// Whether `key` loaded within the interval and nothing has changed it since.
    func isFresh(_ key: Key, changedAt: ContinuousClock.Instant? = nil, now: ContinuousClock.Instant = .now) -> Bool {
        guard self.key == key, let loadedAt else { return false }
        if let changedAt, changedAt >= loadedAt { return false }
        return loadedAt.duration(to: now) < interval
    }

    /// Records a load that finished without an error, timed from when it started.
    mutating func markLoaded(_ key: Key, startedAt start: ContinuousClock.Instant) {
        self.key = key
        loadedAt = start
    }

    mutating func reset() {
        key = nil
        loadedAt = nil
    }
}

/// When songs were last added to each playlist, so an open playlist reloads when it's shown again.
@MainActor
enum PlaylistChanges {
    private static var changes: [String: ContinuousClock.Instant] = [:]

    static func record(_ playlistID: String, at now: ContinuousClock.Instant = .now) {
        changes[playlistID] = now
    }

    static func lastChange(_ playlistID: String) -> ContinuousClock.Instant? { changes[playlistID] }
}

/// A playlist made, renamed, deleted or added to somewhere else than in the Playlists list. The list loads once per
/// account, so it listens here to drop a deleted playlist at once and to read the names and song counts again.
@MainActor
@Observable
final class PlaylistListChanges {
    static let shared = PlaylistListChanges()
    private(set) var revision = 0
    private(set) var deletedIDs: Set<String> = []

    func changed() { revision += 1 }

    func deleted(_ playlistID: String) {
        deletedIDs.insert(playlistID)
        revision += 1
    }
}

/// The songs whose facts a long list asks for ahead of its rows: a window around the rows on screen,
/// not every song, so a long playlist doesn't push its first rows' badges out of the facts cache.
enum FactsPrefetchWindow {
    static let size = 400
    /// Rows this close together share a window, so scrolling asks again only every `step` rows.
    static let step = 100

    /// The rows to prefetch when the row at `index` shows in a list of `count` rows.
    static func range(around index: Int, count: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let anchor = min(max(0, index), count - 1) / step * step
        let lower = max(0, min(anchor - (size - step) / 2, count - size))
        return lower..<min(count, lower + size)
    }
}

/// Asks the facts store for a list's current window, once per window.
@MainActor
final class FactsPrefetcher {
    private(set) var index = 0
    private var requested: (range: Range<Int>, count: Int, first: String, last: String)?

    func prefetch(count: Int, around index: Int, into store: ItemFactsStore?, id: (Int) -> String) {
        self.index = index
        let range = FactsPrefetchWindow.range(around: index, count: count)
        guard let store, !range.isEmpty else { return }
        let first = id(range.lowerBound)
        let last = id(range.upperBound - 1)
        if let requested, requested.range == range, requested.count == count,
            requested.first == first, requested.last == last
        {
            return
        }
        requested = (range, count, first, last)
        store.prefetch(range.map(id))
    }

    /// Forgets the last window, so the next call asks again around the same rows.
    func reset() { requested = nil }
}
