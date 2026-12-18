import Foundation
import LyricsKit
import Network
import Observation
import PlaybackEngine
import SongbirdModels

/// The next automatic queue occurrence, including a planned context repeat.
public struct LyricsPrefetchTarget: Hashable, Sendable {
    /// The upcoming occurrence, or the current occurrence anchoring a repeat.
    public let entryId: UUID
    /// The song the engine will play next.
    public let track: PlayableTrack
    /// The song after it, warmed next, so a second quick skip finds its words too.
    public let following: PlayableTrack?
    /// Whether the queue will create fresh occurrences for a context repeat.
    public let startsRepeatCycle: Bool

    /// Uses the engine's planned order without advancing the queue or reshuffling it.
    public init?(queue: PlayQueue) {
        guard let current = queue.current, let track = queue.peekNext() else { return nil }
        self.track = track
        following = queue.peekUpcoming(2).dropFirst().first
        if queue.repeatMode == .one {
            entryId = current.id
            startsRepeatCycle = false
        } else if let entry = queue.playingNext.first ?? queue.continuePlaying.first ?? queue.autoplay.first {
            entryId = entry.id
            startsRepeatCycle = false
        } else {
            // Repeat-all assigns new occurrence IDs only when the current song ends.
            entryId = current.id
            startsRepeatCycle = true
        }
    }
}

/// The playback and account changes that can replace or suspend a lyrics prefetch.
public struct LyricsPrefetchRequest: Hashable {
    /// The account, connection revision and supported lyrics routes.
    public let source: ItemFactsConnectionID
    /// The current play, distinct even for repeat-one handoffs.
    public let playbackId: UUID
    /// The single upcoming occurrence to warm.
    public let target: LyricsPrefetchTarget?
    /// Whether audio has started and is still playing.
    public let isPlaying: Bool
    /// Whether the account's offline policy prevents network requests.
    public let isOffline: Bool
    /// Whether the upcoming song has a complete local audio file.
    public let nextIsDownloaded: Bool
    /// The known effective lyrics choice, if its facts have already loaded.
    public let selection: AllstarrLyricsChosen?
    /// The same two for the song after it (`LyricsPrefetchTarget.following`).
    public let followingIsDownloaded: Bool
    public let followingSelection: AllstarrLyricsChosen?

    /// Creates a snapshot for observation without including authentication headers.
    public init(
        source: ItemFactsConnectionID, playbackId: UUID, target: LyricsPrefetchTarget?,
        isPlaying: Bool, isOffline: Bool, nextIsDownloaded: Bool,
        selection: AllstarrLyricsChosen? = nil,
        followingIsDownloaded: Bool = false, followingSelection: AllstarrLyricsChosen? = nil
    ) {
        self.source = source
        self.playbackId = playbackId
        self.target = target
        self.isPlaying = isPlaying
        self.isOffline = isOffline
        self.nextIsDownloaded = nextIsDownloaded
        self.selection = selection
        self.followingIsDownloaded = followingIsDownloaded
        self.followingSelection = followingSelection
    }
}

/// A successful lyrics lookup, including a song known to have no lyrics.
public struct LyricsCacheEntry: Sendable {
    /// Parsed lyrics, or nil when the server had none.
    public let lyrics: Lyrics?
    let fetchedAt: ContinuousClock.Instant

    /// Whether to refresh while continuing to display this snapshot.
    public var needsRefresh: Bool { needsRefresh(at: .now) }

    func needsRefresh(at now: ContinuousClock.Instant) -> Bool {
        fetchedAt.duration(to: now) > .seconds(600)
    }
}

struct LyricsCacheKey: Hashable, Sendable {
    let itemId: String
    let allstarrRich: Bool
    let selection: AllstarrLyricsChosen?
}

struct LyricsMemoryCache {
    private var entries: [LyricsCacheKey: LyricsCacheEntry] = [:]
    private var recency: [LyricsCacheKey] = []
    private let limit: Int

    init(limit: Int = 12) {
        self.limit = max(1, limit)
    }

    mutating func entry(for key: LyricsCacheKey) -> LyricsCacheEntry? {
        guard let entry = entries[key] else { return nil }
        touch(key)
        return entry
    }

    mutating func store(_ lyrics: Lyrics?, for key: LyricsCacheKey, at now: ContinuousClock.Instant = .now) {
        entries[key] = LyricsCacheEntry(lyrics: lyrics, fetchedAt: now)
        touch(key)
        while recency.count > limit { entries[recency.removeFirst()] = nil }
    }

    mutating func removeAll() {
        entries.removeAll()
        recency.removeAll()
    }

    /// Keeps every entry readable but due for a refresh, so lyrics on screen stay while they're checked again.
    mutating func markAllStale(at now: ContinuousClock.Instant = .now) {
        let stale = now.advanced(by: .seconds(-601))
        entries = entries.mapValues { LyricsCacheEntry(lyrics: $0.lyrics, fetchedAt: stale) }
    }

    mutating func remove(itemId: String) {
        entries = entries.filter { $0.key.itemId != itemId }
        recency.removeAll { $0.itemId == itemId }
    }

    private mutating func touch(_ key: LyricsCacheKey) {
        recency.removeAll { $0 == key }
        recency.append(key)
    }
}

/// Shares a small account-scoped lyrics cache between playback prefetching and Now Playing.
@MainActor
@Observable
public final class LyricsPrefetcher {
    /// Changes when cached content is invalidated so visible lyrics can reload.
    public private(set) var revision = UUID()
    private static var instances: [WeakReference] = []
    @ObservationIgnored private var cache = LyricsMemoryCache()
    @ObservationIgnored private var accountId: UUID?
    @ObservationIgnored private var connection: JellyfinConnection?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var request: LyricsPrefetchRequest?
    @ObservationIgnored private(set) var prefetchTask: Task<Void, Never>?
    @ObservationIgnored private var prefetchId = UUID()
    @ObservationIgnored private var attempted: [Attempt] = []
    @ObservationIgnored private var loads: [LyricsCacheKey: Load] = [:]
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var networkAllowsPrefetch = false
    private let delay: Duration
    private let loader: @Sendable (JellyfinConnection, String, Bool) async throws -> Lyrics?

    private struct Load: Sendable {
        let id: UUID
        let task: Task<Lyrics?, Error>
        var waiters: Set<UUID>
    }

    private struct WeakReference {
        weak var value: LyricsPrefetcher?
    }

    private struct Attempt: Equatable {
        let key: LyricsCacheKey
        let target: LyricsPrefetchTarget
    }

    /// Starts monitoring connectivity; prefetching waits three seconds after audio starts.
    public convenience init() {
        self.init(
            loader: { connection, itemId, rich in
                try await connection.musicLibrary.lyrics(itemId: itemId, allstarrRich: rich)
            }, delay: .seconds(3), observesNetwork: true)
    }

    init(
        loader: @escaping @Sendable (JellyfinConnection, String, Bool) async throws -> Lyrics?,
        delay: Duration = .seconds(3), observesNetwork: Bool = false
    ) {
        self.loader = loader
        self.delay = delay
        if observesNetwork {
            let monitor = NWPathMonitor()
            self.monitor = monitor
            monitor.pathUpdateHandler = { [weak self] path in
                let online = path.status == .satisfied
                let cellular = path.usesInterfaceType(.cellular)
                let constrained = path.isConstrained
                Task { @MainActor [weak self] in
                    self?.networkChanged(online: online, cellular: cellular, constrained: constrained)
                }
            }
            monitor.start(queue: DispatchQueue(label: "me.joshpatra.songbird.lyrics-network"))
        }
        Self.instances.removeAll { $0.value == nil }
        Self.instances.append(WeakReference(value: self))
    }

    isolated deinit {
        monitor?.cancel()
        prefetchTask?.cancel()
        for load in loads.values { load.task.cancel() }
    }

    /// Clears cached results and cancels old requests when the account or connection changes.
    public func use(accountId: UUID?, connection: JellyfinConnection?) {
        if matches(accountId: accountId, connection: connection) { return }
        prefetchTask?.cancel()
        prefetchTask = nil
        prefetchId = UUID()
        for load in loads.values { load.task.cancel() }
        loads.removeAll()
        cache.removeAll()
        attempted.removeAll()
        request = nil
        generation = UUID()
        revision = UUID()
        self.accountId = accountId
        self.connection = connection
    }

    /// Invalidates changed lyrics or recording matches using the existing server event stream.
    public func receive(_ event: AllstarrEvent) {
        switch event {
        case .lyricsUpdated(let itemId, _), .matchUpdated(let itemId, _):
            if let connection {
                AllstarrNowPlayingLoader.shared.invalidate([itemId], accountId: accountId, connection: connection)
            }
            invalidate(itemId: itemId)
        case .resync:
            if let connection {
                AllstarrNowPlayingLoader.shared.invalidate(nil, accountId: accountId, connection: connection)
            }
            // A reconnect after a gap doesn't mean anything changed; lyrics stay readable and refresh as they're
            // needed instead of every song loading again.
            invalidate(itemId: nil, keepsStale: true)
        default:
            break
        }
    }

    static func receive(_ event: AllstarrEvent, accountId: UUID?, connection: JellyfinConnection) {
        instances.removeAll { $0.value == nil }
        for reference in instances {
            guard let prefetcher = reference.value,
                prefetcher.matches(accountId: accountId, connection: connection)
            else { continue }
            prefetcher.receive(event)
        }
    }

    /// Drops what every prefetcher of this account and connection remembers for songs whose lyrics the listener
    /// just changed. Their `lyrics.updated` event does the same, but a write doesn't wait for it.
    static func forget(_ itemIds: [String], accountId: UUID?, connection: JellyfinConnection) {
        instances.removeAll { $0.value == nil }
        for reference in instances {
            guard let prefetcher = reference.value,
                prefetcher.matches(accountId: accountId, connection: connection)
            else { continue }
            for itemId in itemIds { prefetcher.invalidate(itemId: itemId) }
        }
    }

    static func rememberBatch(
        _ snapshots: [String: NowPlayingBatchSnapshot], accountId: UUID?, connection: JellyfinConnection
    ) {
        instances.removeAll { $0.value == nil }
        for reference in instances {
            guard let prefetcher = reference.value,
                prefetcher.matches(accountId: accountId, connection: connection)
            else { continue }
            for (itemId, snapshot) in snapshots {
                guard let lyrics = snapshot.lyrics else { continue }
                prefetcher.remember(lyrics, itemId: itemId, allstarrRich: true, selection: nil)
                if let selection = snapshot.sources?.chosen {
                    prefetcher.remember(lyrics, itemId: itemId, allstarrRich: true, selection: selection)
                }
                guard let accountId else { continue }
                let request = NowPlayingLyricsRequest(
                    itemId: itemId,
                    source: ItemFactsConnectionID(accountId: accountId, connection: connection, capabilities: nil),
                    allstarrRich: true, selection: snapshot.sources?.chosen
                )
                if let key = NowPlayingLyricsLoader.storedKey(request) {
                    Task { try? await ResponseCache.shared.save(lyrics, accountID: accountId, key: key) }
                }
            }
        }
    }

    /// Returns cached lyrics synchronously so opening Now Playing does not show a spinner.
    public func cachedLyrics(
        itemId: String, allstarrRich: Bool, selection: AllstarrLyricsChosen? = nil
    ) -> LyricsCacheEntry? {
        cache.entry(for: LyricsCacheKey(itemId: itemId, allstarrRich: allstarrRich, selection: selection))
    }

    /// Loads missing or stale lyrics, sharing requests with any prefetch for the same choice.
    public func lyrics(
        itemId: String, allstarrRich: Bool, selection: AllstarrLyricsChosen? = nil
    ) async throws -> Lyrics? {
        try Task.checkCancellation()
        let key = LyricsCacheKey(itemId: itemId, allstarrRich: allstarrRich, selection: selection)
        if let entry = cache.entry(for: key), !entry.needsRefresh { return entry.lyrics }
        guard let connection else { throw URLError(.notConnectedToInternet) }
        let version = generation
        let waiter = UUID()
        let load: Load
        if var existing = loads[key] {
            existing.waiters.insert(waiter)
            loads[key] = existing
            load = existing
        } else {
            let task = Task { [loader] () async throws -> Lyrics? in
                if allstarrRich,
                    let snapshot = await AllstarrNowPlayingLoader.shared.snapshot(for: itemId, connection: connection),
                    selection == nil || selection == snapshot.sources?.chosen
                {
                    if let lyrics = snapshot.lyrics { return lyrics }
                    if snapshot.hasLyrics { return try await loader(connection, itemId, false) }
                }
                return try await loader(connection, itemId, allstarrRich)
            }
            load = Load(id: UUID(), task: task, waiters: [waiter])
            loads[key] = load
        }
        return try await withTaskCancellationHandler {
            defer { release(key, loadId: load.id, waiter: waiter) }
            do {
                let lyrics = try await load.task.value
                try Task.checkCancellation()
                guard version == generation, loads[key]?.id == load.id else { throw CancellationError() }
                cache.store(lyrics, for: key)
                return lyrics
            } catch {
                try Task.checkCancellation()
                // Invalidated transports can report URL errors instead of cancellation.
                guard version == generation, loads[key]?.id == load.id else { throw CancellationError() }
                throw error
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.release(key, loadId: load.id, waiter: waiter) }
        }
    }

    /// Replaces the one-song prefetch when playback, the queue, or offline policy changes.
    public func update(_ request: LyricsPrefetchRequest, connection: JellyfinConnection?) {
        use(accountId: request.source.accountId, connection: connection)
        guard self.request != request else { return }
        self.request = request
        schedule()
    }

    func networkChanged(online: Bool, cellular: Bool, constrained: Bool) {
        let allowed = online && !(cellular && constrained)
        guard networkAllowsPrefetch != allowed else { return }
        networkAllowsPrefetch = allowed
        schedule()
    }

    private func schedule() {
        prefetchTask?.cancel()
        prefetchTask = nil
        let id = UUID()
        prefetchId = id
        guard networkAllowsPrefetch, !DataSaver.isOn, let request, request.isPlaying, !request.isOffline,
            request.source.accountId != nil, connection != nil,
            let target = request.target
        else { return }
        let rich = request.source.capabilities?.supports(.lyricsRich) == true
        // The next song, then the one after it, so a second quick skip finds its words too.
        var songs = [(track: target.track, downloaded: request.nextIsDownloaded, selection: request.selection)]
        if let following = target.following, following.id != target.track.id {
            songs.append(
                (track: following, downloaded: request.followingIsDownloaded, selection: request.followingSelection))
        }
        let wanted = songs.compactMap { song -> Attempt? in
            let key = LyricsCacheKey(itemId: song.track.id, allstarrRich: rich, selection: song.selection)
            if song.downloaded, cache.entry(for: key)?.lyrics != nil { return nil }
            let attempt = Attempt(key: key, target: target)
            return attempted.contains(attempt) ? nil : attempt
        }
        guard !wanted.isEmpty else { return }
        prefetchTask = Task { [weak self, delay] in
            defer {
                if let self, self.prefetchId == id { self.prefetchTask = nil }
            }
            do { try await Task.sleep(for: delay) } catch { return }
            for attempt in wanted {
                guard let self, self.prefetchId == id, !Task.isCancelled else { return }
                do {
                    _ = try await self.lyrics(
                        itemId: attempt.key.itemId, allstarrRich: rich, selection: attempt.key.selection)
                    guard !Task.isCancelled, self.prefetchId == id else { return }
                    self.attempted.append(attempt)
                    if self.attempted.count > 24 { self.attempted.removeFirst() }
                } catch {
                    // Failed lookups remain eligible when connectivity changes.
                    guard !Task.isCancelled else { return }
                }
            }
        }
    }

    private func invalidate(itemId: String?, keepsStale: Bool = false) {
        if let itemId {
            cache.remove(itemId: itemId)
            attempted.removeAll { $0.key.itemId == itemId }
        } else if keepsStale {
            cache.markAllStale()
            attempted.removeAll()
        } else {
            cache.removeAll()
            attempted.removeAll()
        }
        // A reconnect keeps the lookups on their way: they were asked for after the gap, so their answers are
        // current, and cancelling them would only send them again.
        let invalidated = keepsStale ? [:] : loads.filter { itemId == nil || $0.key.itemId == itemId }
        for (key, load) in invalidated {
            loads[key] = nil
            load.task.cancel()
        }
        revision = UUID()
        if keepsStale {
            if prefetchTask == nil { schedule() }
        } else if itemId == nil || request?.target?.track.id == itemId || request?.target?.following?.id == itemId {
            schedule()
        }
    }

    /// Whether a lookup for this song and choice is on its way.
    func isLoading(itemId: String, allstarrRich: Bool, selection: AllstarrLyricsChosen?) -> Bool {
        loads[LyricsCacheKey(itemId: itemId, allstarrRich: allstarrRich, selection: selection)] != nil
    }

    /// Keeps a lookup's lyrics under the choice that became known while they loaded.
    func remember(_ lyrics: Lyrics?, itemId: String, allstarrRich: Bool, selection: AllstarrLyricsChosen?) {
        cache.store(lyrics, for: LyricsCacheKey(itemId: itemId, allstarrRich: allstarrRich, selection: selection))
    }

    private func matches(accountId: UUID?, connection: JellyfinConnection?) -> Bool {
        self.accountId == accountId
            && self.connection?.baseURL == connection?.baseURL
            && self.connection?.userId == connection?.userId
            && self.connection?.deviceId == connection?.deviceId
            && self.connection?.authorization == connection?.authorization
            && self.connection?.credentialGeneration == connection?.credentialGeneration
            && self.connection?.isAllstarr == connection?.isAllstarr
            && self.connection?.securityPolicy == connection?.securityPolicy
    }

    private func release(_ key: LyricsCacheKey, loadId: UUID, waiter: UUID) {
        guard var load = loads[key], load.id == loadId else { return }
        load.waiters.remove(waiter)
        if load.waiters.isEmpty {
            load.task.cancel()
            loads[key] = nil
        } else {
            loads[key] = load
        }
    }
}
