import Foundation
import SongbirdModels
import SubsonicAPI

/// Keeps a whole list of the library, such as every song, and shares one load of it.
///
/// Subsonic pages its lists but can't sort songs or say how many there are, so the app reads them whole. A list
/// stays as long as the server reports the same library as when it was read, up to `longest`; a server that
/// doesn't report that gets its list read again after `unmarked`.
actor SubsonicCatalogCache<Value: Sendable> {
    /// A list and the read or edit it comes from, for what is worked out from it.
    struct Snapshot: Sendable {
        let version: UUID
        let value: Value
    }

    private struct Entry {
        let revision: UUID
        var snapshot: Snapshot
        let mark: String?
        let loaded: ContinuousClock.Instant
        var checked: ContinuousClock.Instant
    }

    private struct Loaded: Sendable {
        /// Nil when the list already here still stands.
        let value: Value?
        let mark: String?
    }

    static var unchecked: Duration { .seconds(15) }
    static var unmarked: Duration { .seconds(120) }
    static var longest: Duration { .seconds(600) }

    private var pending: (id: UUID, revision: UUID, task: Task<Loaded, any Error>)?
    private var cached: Entry?
    /// Changes made while a load was on its way, which its answer may not have.
    private var edits: [@Sendable (Value) -> Value] = []

    /// The list already read for this revision, without asking the server.
    func known(revision: UUID) -> Value? { cached?.revision == revision ? cached?.snapshot.value : nil }

    func value(
        revision: UUID, mark: @escaping @Sendable () async -> String?,
        load: @escaping @Sendable () async throws -> Value
    ) async throws -> Snapshot {
        try Task.checkCancellation()
        let now = ContinuousClock.now
        let kept = cached.flatMap { $0.revision == revision ? $0 : nil }
        if let kept, kept.checked.duration(to: now) < (kept.mark == nil ? Self.unmarked : Self.unchecked) {
            return kept.snapshot
        }
        let id: UUID
        let task: Task<Loaded, any Error>
        if let pending, pending.revision == revision {
            id = pending.id
            task = pending.task
        } else {
            id = UUID()
            let keptMark = kept.flatMap { $0.loaded.duration(to: now) < Self.longest ? $0.mark : nil }
            task = Task {
                let current = await mark()
                if let current, current == keptMark { return Loaded(value: nil, mark: current) }
                return Loaded(value: try await load(), mark: current)
            }
            pending = (id, revision, task)
            edits = []
        }
        do {
            let loaded = try await task.value
            // Every caller of a shared load comes through here; the first one keeps its answer.
            if pending?.id == id {
                pending = nil
                if let value = loaded.value {
                    let snapshot = Snapshot(version: UUID(), value: edits.reduce(value) { $1($0) })
                    cached = Entry(
                        revision: revision, snapshot: snapshot, mark: loaded.mark, loaded: .now, checked: .now)
                } else {
                    cached?.checked = .now
                }
                edits = []
            }
            try Task.checkCancellation()
            if let cached, cached.revision == revision { return cached.snapshot }
            // Another revision took the cache over while this one was on its way.
            guard let value = loaded.value ?? kept?.snapshot.value else { throw CancellationError() }
            return Snapshot(version: UUID(), value: value)
        } catch {
            if pending?.id == id { pending = nil }
            throw error
        }
    }

    /// Changes the list in place, and the one being read, for an edit the server has taken.
    func edit(_ change: @escaping @Sendable (Value) -> Value) {
        if pending != nil { edits.append(change) }
        guard let cached else { return }
        self.cached?.snapshot = Snapshot(version: UUID(), value: change(cached.snapshot.value))
    }
}

/// The order of the songs for the sort last asked for. Sorting tens of thousands of titles takes seconds, and a list
/// asks for its pages one at a time.
actor SubsonicSongOrder {
    private var known: (version: UUID, sort: SongSort, positions: [Int])?

    func positions(of catalog: SubsonicCatalogCache<[Song]>.Snapshot, sort: SongSort) -> [Int] {
        if let known, known.version == catalog.version, known.sort == sort { return known.positions }
        let songs = catalog.value
        let positions = songs.indices.sorted { SubsonicLibrary.songOrder(songs[$0], songs[$1], sort: sort) }
        known = (catalog.version, sort, positions)
        return positions
    }
}
