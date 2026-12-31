import CryptoKit
import Foundation
import Observation
import Persistence
import PlaybackEngine
import SongbirdModels
import os

/// What the server has said about its mixes and releases, counted, so that two changes a view sees as one still tell it
/// about both.
public struct LibraryRevision: Equatable, Sendable {
    /// News itself.
    public internal(set) var news = 0
    /// Gaps in the event stream, where news may have been missed. A page that loaded moments ago already has it.
    public internal(set) var gaps = 0
}

/// Account-scoped song facts shared by rows, song details and Now Playing.
@MainActor
@Observable
public final class ItemFactsStore {
    /// Identifies the current account and service snapshot; changes when either is replaced.
    public private(set) var generation = UUID()
    /// Changes when mixes, releases, or a reconnect require screen loaders to refresh.
    public private(set) var libraryRevision = LibraryRevision()
    /// How many times each mix, by its mix id and its playlist id, changed while Songbird watched; an open mix or
    /// playlist page reloads when its count moves.
    public private(set) var mixChanges: [String: Int] = [:]
    /// Whether the current connection supports allstarr source facts.
    public private(set) var isEnabled = false
    /// Bumped when allstarr sends a provider icon that differs from the saved copy, so badges crossfade to it.
    public private(set) var providerIconRevision = 0
    /// The listener's adds and requests for the library, newest first, as allstarr last listed them and
    /// its events have moved them since; nil until the first list arrives. Settings › Library requests reads it.
    public private(set) var libraryAdditions: [AllstarrLibraryAddition]?
    /// The latest word of each library add from the server's events, the newest last, for the notice at the top of the
    /// screen. Each add keeps its own: two that end in the same moment are both told.
    public private(set) var additionUpdates: [AllstarrAdditionUpdate] = []
    /// Whether the last list of adds and requests couldn't be loaded.
    public private(set) var libraryAdditionsFailed = false
    /// Whether a list of adds and requests is on its way.
    public private(set) var isLoadingLibraryAdditions = false
    /// The library id each added streaming song or album became, by the `ext-` id it streamed under. It
    /// changes as adds finish, so a page that lists the library can watch it; nothing swaps the old ids for the
    /// new ones yet (see `recordLibraryItem`).
    public private(set) var libraryItemIds: [String: String] = [:]
    private(set) var currentPlayback: PlaybackFacts?
    /// The service the playing song's sound last came from. A song that plays from a copy on this device has no stream
    /// whose service the server could name.
    private(set) var currentOrigin: AllstarrProvider?
    /// Increases when the server says the listener's choice of music libraries changed somewhere.
    public private(set) var librariesPreferenceRevision: UInt64 = 0
    /// Corrections allstarr measured for streamed songs while the app was open, by every id each song answers to,
    /// for the player to ease a playing song to. The revision moves with each one.
    public private(set) var measuredGains: [String: Float] = [:]
    public private(set) var measuredGainsRevision: UInt64 = 0

    // Readers observe one song's entry, not these dictionaries, so a write redraws only that song's rows.
    @ObservationIgnored private var items: [String: ItemFacts] = [:]
    @ObservationIgnored private var restoredRows: [String: ItemFacts] = [:]
    @ObservationIgnored private var favorites: [String: Bool] = [:]
    /// Streamed songs of an album the server brings together from several services, whether or not it has matched each.
    @ObservationIgnored private var joinedSongs: Set<String> = []
    @ObservationIgnored private var matches: [String: AllstarrMatch] = [:]
    @ObservationIgnored private var sources: [String: AllstarrLyricsSources] = [:]
    @ObservationIgnored private var entries: [String: ItemFactsEntry] = [:]
    @ObservationIgnored private var entryReads: UInt64 = 0
    @ObservationIgnored private var entryPruneTask: Task<Void, Never>?
    @ObservationIgnored private let entryLimit: Int
    @ObservationIgnored private var iconCacheKeys: [ProviderIconKey: String] = [:]
    @ObservationIgnored private var lastResyncRefresh: ContinuousClock.Instant?
    @ObservationIgnored private var resyncRefreshTask: Task<Void, Never>?
    /// The shortest time between library refreshes caused by reconnects alone.
    @ObservationIgnored var resyncRefreshInterval: Duration = .seconds(300)
    /// How long songs wait for others to join their details request, so rows that show over a scroll's next
    /// moment share one request instead of each asking (allstarr). A full batch goes at once.
    @ObservationIgnored var detailsWindow: Duration = .milliseconds(100)
    /// Waits out a details window; tests replace it to end each window themselves.
    @ObservationIgnored var detailsWait: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    /// How long the event stream stays open after Songbird leaves the foreground, so Control Center, a banner or a
    /// quick trip to another app doesn't close it and reopen it.
    @ObservationIgnored var eventsStopDelay: Duration = .seconds(30)
    /// The time used for how long loaded facts stay fresh; tests move it forward.
    @ObservationIgnored var clock: @Sendable () -> ContinuousClock.Instant = { .now }
    @ObservationIgnored private let eventsSession: URLSession
    @ObservationIgnored private var eventsStopTask: Task<Void, Never>?
    @ObservationIgnored private var inactiveSince: ContinuousClock.Instant?
    @ObservationIgnored private var isLoadingDetails = false
    @ObservationIgnored private var settleWaiters: [CheckedContinuation<Void, Never>] = []
    private static let detailsBatchSize = 100
    private var keepRevision: UInt64 = 0
    @ObservationIgnored private var keepAggregates: [KeepAggregate] = []
    @ObservationIgnored private var aggregateIDs: Set<String> = []
    @ObservationIgnored private var service: AllstarrService?
    @ObservationIgnored private var events: AllstarrEvents?
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var detailsTask: Task<Void, Never>?
    @ObservationIgnored private var restorationTask: Task<Void, Never>?
    @ObservationIgnored private var persistenceTask: Task<Void, Never>?
    @ObservationIgnored private let database: AppDatabase?
    @ObservationIgnored private var restorationInvalidated: Set<String> = []
    /// Songs whose saved service isn't true any more, forgotten while it was being read.
    @ObservationIgnored private var restorationForgotten: Set<String> = []
    @ObservationIgnored private var playbackTask: Task<Void, Never>?
    @ObservationIgnored private var providerRefreshTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var supplementalTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var iconTasks: [ProviderIconKey: Task<Data?, Never>] = [:]
    @ObservationIgnored private var icons: [ProviderIconKey: Data] = [:]
    @ObservationIgnored private var unavailableIcons: [ProviderIconKey: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var revalidatedIcons: Set<ProviderIconKey> = []
    @ObservationIgnored private var loaded: [String: Loaded] = [:]
    @ObservationIgnored private var recency: ItemFactsRecency
    @ObservationIgnored private var needed: ItemFactsRecency
    @ObservationIgnored private var nextRevision: UInt64 = 0
    @ObservationIgnored private var pending: Set<String> = []
    @ObservationIgnored private var prefetched: Set<String> = []
    @ObservationIgnored private var inFlight: Set<String> = []
    @ObservationIgnored private var revisions: [String: UInt64] = [:]
    @ObservationIgnored private var playbackCorrections: [String: PlaybackProviderCorrection] = [:]
    @ObservationIgnored private var supplementalRequested: Set<String> = []
    /// Songs whose match someone asked to see (Song details). allstarr's /match is slow, so Now Playing and the
    /// mini player load only the lyrics sources (allstarr).
    @ObservationIgnored private var matchRequested: Set<String> = []
    @ObservationIgnored private var matchesLoaded: Set<String> = []
    @ObservationIgnored private var sourcesLoaded: Set<String> = []
    @ObservationIgnored private var accountId: UUID?
    @ObservationIgnored private var active = false
    @ObservationIgnored private var currentItemId: String?
    @ObservationIgnored private var playbackRequest = UUID()
    /// The stream request the current playback was read by.
    private var playbackStream: String?
    /// What was known of the current song when it became current. It plays from its file if that came last, and from
    /// a stream that answers later as soon as one does. A file whose service the server named with its link has no
    /// request to ask about.
    @ObservationIgnored private var beginning: (stream: String?, file: String?, isNamed: Bool) = (nil, nil, false)
    /// Whether another file of the current song has come since. Its next play is from that one, so the service noted for
    /// it stays the file's, whatever the stream that is heard says of its own.
    @ObservationIgnored private var hasNewFile = false
    @ObservationIgnored private var fileOrigins: (any NSObjectProtocol)?
    /// Songs whose last file came with its service's name, with the stream each had before: that one says nothing about
    /// a play from the file.
    @ObservationIgnored private var namedFiles: [String: String?] = [:]
    /// The service each song's sound last came from, kept in the database.
    @ObservationIgnored private var origins: [String: AllstarrProvider] = [:]
    /// Files that arrived whole, loaded ahead or downloaded, by song, with the stream request to ask about each.
    @ObservationIgnored private var arrivals: [String: String] = [:]
    @ObservationIgnored private var arrivalsTask: Task<Void, Never>?
    /// The song whose file is being asked about; nil once the listener changed its source meanwhile.
    @ObservationIgnored private var arriving: String?
    /// What was delivered for the song that arrived last, most often the next one to play.
    @ObservationIgnored private var readAhead: (stream: String, playback: PlaybackFacts)?
    /// The id allstarr gave a song's stream (`X-Allstarr-Playback-Request`), when the player has opened one.
    @ObservationIgnored var streamRequestID: @MainActor (String) -> String? = {
        AllstarrPlaybackRequests.latestStream(for: $0)
    }
    /// The id a song's whole file came with, loaded ahead or downloaded, when that has come since its last stream.
    @ObservationIgnored var fileRequestID: @MainActor (String) -> String? = {
        AllstarrPlaybackRequests.latestFile(for: $0)
    }
    /// Where each streaming song or album stands with the library. Readers use `libraryState(for:)`,
    /// which observes that one item, so an add's progress events redraw only that item's menus.
    @ObservationIgnored private(set) var libraryStates: [String: AllstarrLibraryState] = [:]
    /// Both the tapped id and allstarr's canonical id point at the same add or request.
    @ObservationIgnored private var libraryAdditionIds: [String: String] = [:]
    @ObservationIgnored private var libraryAdditionItems: [String: Set<String>] = [:]
    @ObservationIgnored private var libraryRequestIds: Set<String> = []
    @ObservationIgnored private let libraryCache: ResponseCache
    @ObservationIgnored private var libraryRestorationTask: Task<Void, Never>?
    @ObservationIgnored private var libraryPersistenceTask: Task<Void, Never>?
    @ObservationIgnored private var libraryRestorationChangedIds: Set<String> = []
    /// The items a list or event named, so one a newer list leaves out (cancelled on another device, say) can
    /// lose a state that's no longer true.
    @ObservationIgnored private var listedLibraryIds: Set<String> = []
    /// Each add's idempotency key until allstarr answers it, so trying again after a failure counts once.
    @ObservationIgnored private var libraryIdempotencyKeys: [LibraryAddKey: String] = [:]
    @ObservationIgnored private var librarySending: Set<LibraryAddKey> = []
    /// Pending adds outlive a connection snapshot, but a previous account's answers cannot release new adds.
    /// Changes with the account alone, where `generation` also changes with the server's address: a library add
    /// that failed is still this account's to be told.
    @ObservationIgnored public private(set) var libraryAccountGeneration = UUID()
    @ObservationIgnored private var libraryAdditionsTask: Task<Result<[AllstarrLibraryAddition], any Error>, Never>?
    @ObservationIgnored private var libraryAdditionsLoad = UUID()
    /// Asks how the adds on their way are doing when the events have been silent.
    @ObservationIgnored private var additionsCheckTask: Task<Void, Never>?
    @ObservationIgnored private var libraryAdditionsLoadedAt: ContinuousClock.Instant?
    /// The latest event job for each item changed while the current list was loading.
    @ObservationIgnored private var libraryAdditionsChangedJobs: [String: String] = [:]
    /// Whether this account's adds and requests have been asked for since it was set up or last resynced.
    @ObservationIgnored private var libraryAdditionsRequested = false
    @ObservationIgnored private var libraryListRefreshTask: Task<Void, Never>?
    /// Reaches allstarr's library additions routes; tests replace it to answer in memory.
    @ObservationIgnored var librarySession: URLSession = .api
    /// Reaches the read of a playback by its stream's request id; tests replace it the same way.
    @ObservationIgnored var playbackSession: URLSession = .api
    /// Milliseconds before each try at reading a playback.
    @ObservationIgnored var playbackWaits = [0, 250, 500, 1_000, 2_000, 4_000, 8_000]

    private nonisolated static let sharedDatabase = Task.detached { try? AppDatabase.makeShared() }
    #if DEBUG
    private nonisolated static let logger = Logger(subsystem: "me.joshpatra.songbird", category: "facts")
    #endif

    private struct KeepFact: Equatable {
        let isExternal: Bool
        var keep: ItemFacts.Keep

        init(_ facts: ItemFacts) {
            isExternal = facts.isExternal
            keep = facts.keep
        }
    }

    private struct PlaybackProviderCorrection {
        let provider: AllstarrProvider
        let startedAt: Date
        // A stale details response must not schedule the same playback refresh repeatedly.
        var refreshRequested = false
        var isConfirmed = false
    }

    private struct KeepAggregate {
        let selection: [String]
        let ids: Set<String>
        var facts: [String: KeepFact] = [:]

        var keep: ItemFacts.Keep? {
            let external = facts.values.filter(\.isExternal)
            guard !external.isEmpty else { return nil }
            if external.contains(where: { $0.keep.state == .inProgress }) {
                let progress = external.map { $0.keep.state == .kept ? 1 : $0.keep.progress }
                return .init(
                    state: .inProgress,
                    progress: progress.allSatisfy { $0 != nil }
                        ? progress.compactMap { $0 }.reduce(0, +) / Double(external.count) : nil
                )
            }
            guard facts.count == ids.count, external.allSatisfy({ $0.keep.state == .kept }) else { return nil }
            return .init(state: .kept, progress: nil)
        }
    }

    /// When a song's details arrived and whether allstarr returned it.
    private struct Loaded {
        let at: ContinuousClock.Instant
        let found: Bool
    }

    /// One add of one item, so the same add tapped twice is sent once.
    private struct LibraryAddKey: Hashable {
        let itemId: String
        let unit: AllstarrLibraryUnit
    }

    /// Creates a store using an optional account-scoped service and a song cache of at least two entries.
    /// Row facts restore in the background from `database`, or the app database when none is supplied.
    /// The event stream uses `eventsSession`; library state and tapped ids persist in `libraryCache`.
    public init(
        service: AllstarrService? = nil, cacheLimit: Int = 2_048,
        database: AppDatabase? = nil, accountId: UUID? = nil, eventsSession: URLSession = .api,
        libraryCache: ResponseCache = .shared
    ) {
        self.database = database
        self.eventsSession = eventsSession
        self.libraryCache = libraryCache
        self.accountId = accountId
        recency = ItemFactsRecency(limit: max(2, cacheLimit))
        needed = ItemFactsRecency(limit: min(cacheLimit, 256))
        entryLimit = max(4_096, cacheLimit * 2)
        install(service)
        fileOrigins = NotificationCenter.default.addObserver(
            forName: SongFileOrigin.didArrive, object: nil, queue: nil
        ) { [weak self] notification in
            guard let origin = notification.object as? SongFileOrigin else { return }
            MainActor.assumeIsolated { self?.fileArrived(origin) }
        }
    }

    isolated deinit {
        if let fileOrigins { NotificationCenter.default.removeObserver(fileOrigins) }
        events?.stop()
        eventTask?.cancel()
        eventsStopTask?.cancel()
        detailsTask?.cancel()
        restorationTask?.cancel()
        playbackTask?.cancel()
        entryPruneTask?.cancel()
        resyncRefreshTask?.cancel()
        libraryAdditionsTask?.cancel()
        libraryListRefreshTask?.cancel()
        libraryRestorationTask?.cancel()
        additionsCheckTask?.cancel()
        for task in supplementalTasks.values { task.cancel() }
        for task in iconTasks.values { task.cancel() }
    }

    /// Returns cached facts for a song, or nil until its details have loaded.
    public func facts(for itemId: String) -> ItemFacts? {
        access(itemId)
        _ = entry(for: itemId).facts
        return items[itemId] ?? restoredRows[itemId]
    }

    /// The service a streamed song was found on, while the server hasn't matched it to a recording, or has and knows
    /// the recording there alone. Any other matched song can play from each service it is linked to, and so can one from
    /// an album the server joined from several, so a row that named one was wrong as often as not.
    public func unmatchedService(for itemId: String) -> AllstarrProvider? {
        access(itemId)
        guard !entry(for: itemId).isJoined, let facts = facts(for: itemId), facts.isUnmatched else { return nil }
        return facts.provider
    }

    /// Notes the streamed songs of an album the server knows on several services, so they carry one mark on the album's
    /// page, in Up Next and everywhere else. The server matches such songs while the album is open: what was read of
    /// them before is asked for again.
    public func join(_ ids: [String]) {
        let songs = ids.filter { $0.hasPrefix("ext-") }
        let new = songs.filter { joinedSongs.insert($0).inserted }
        for id in new { publish(id) }
        request(songs)
    }

    /// Whether allstarr counts the listener's plays, imported listens included. The media server's own counts leave
    /// those out, so the two never stand in for each other.
    public var countsPlays: Bool {
        _ = generation
        return service?.supports(.playCounts) == true
    }

    /// The listener's plays of a song: allstarr's count when it keeps one, otherwise `fallback`, the media server's
    /// own. Nil until allstarr has answered: the media server's count, shown until then, read "Played 3×" and a
    /// moment later "Played 23×".
    public func playCount(for itemId: String, fallback: Int) -> Int? {
        guard !awaitsPlays(of: itemId) else { return nil }
        guard countsPlays else { return fallback }
        return facts(for: itemId)?.playCount ?? fallback
    }

    /// Whether a song's plays are still to come from allstarr. Rows restored from the last launch carry only a
    /// song's source and explicit mark, so they don't count as an answer.
    public func awaitsPlays(of itemId: String) -> Bool {
        guard countsPlays else { return false }
        return facts(for: itemId) == nil || items[itemId] == nil
    }

    /// The listener's last play of a song, from the same server as `playCount(for:fallback:)`. Nil for a song never
    /// played, and until allstarr has answered.
    public func lastPlayedAt(for itemId: String, fallback: Date?) -> Date? {
        guard !awaitsPlays(of: itemId) else { return nil }
        guard countsPlays, let facts = facts(for: itemId), facts.playCount != nil || facts.lastPlayedAt != nil
        else { return fallback }
        return facts.lastPlayedAt
    }

    /// Returns the latest shared favorite state, falling back to cached song details.
    public func isFavorite(for itemId: String) -> Bool? {
        access(itemId)
        _ = entry(for: itemId).favorite
        return favorites[itemId] ?? items[itemId]?.saved
    }

    /// Shares a successful song save immediately, including on servers without item details.
    public func setFavorite(_ favorite: Bool, for itemId: String) {
        retain(itemId)
        favorites[itemId] = favorite
        items[itemId]?.saved = favorite
        revise(itemId)
        publish(itemId)
    }

    /// Returns the cached effective match and its available candidates.
    public func match(for itemId: String) -> AllstarrMatch? {
        access(itemId)
        _ = entry(for: itemId).match
        return matches[itemId]
    }

    /// Returns the cached lyrics sources and effective selection.
    public func lyricsSources(for itemId: String) -> AllstarrLyricsSources? {
        access(itemId)
        _ = entry(for: itemId).sources
        return sources[itemId]
    }

    /// Combines the keep state of external songs in an album or selection.
    /// Recent selections retain compact summaries independently of the song details cache.
    public func keep(for ids: [String]) -> ItemFacts.Keep? {
        _ = keepRevision
        guard !ids.isEmpty else { return nil }
        retainKeepAggregate(ids)
        for id in ids { access(id) }
        return keepAggregates.last?.keep
    }

    /// Returns playback facts only when they belong to the current song.
    public func playback(for itemId: String) -> PlaybackFacts? {
        guard itemId == currentItemId, currentPlayback?.itemId == itemId else { return nil }
        return currentPlayback
    }

    /// The service the current song is heard from; nil for any other song, and while nobody knows. A song that plays from
    /// its copy on the device has no playback to read that from, only the service that copy came from.
    public func providerHeard(of itemId: String) -> AllstarrProvider? {
        guard itemId == currentItemId else { return nil }
        let source = source(for: facts(for: itemId), playback: playback(for: itemId), itemId: itemId)
        guard !source.isDeliveryUnknown else { return nil }
        return source.showsPlaybackSource ? source.provider : currentOrigin
    }

    /// Whether the song's source is that of the sound that is heard now. After a change of service it still names the
    /// last one, until the new stream's playback is read. A song that plays from its copy on the device has no stream
    /// and no playback; where that copy came from is known.
    public func isSourceOfCurrentStream(for itemId: String) -> Bool {
        guard itemId == currentItemId else { return false }
        return playbackStream == playingRequestID(itemId) || streamRequestID(itemId) == beginning.stream
    }

    /// Resolves a song's source using the connected server's library brand as a fallback.
    /// With the song's id, a library song shows the library's brand while its details load (a slow details call
    /// used to leave Now Playing with no source at all).
    public func source(for facts: ItemFacts?, playback: PlaybackFacts? = nil, itemId: String? = nil) -> ItemFactsSource
    {
        _ = generation
        return ItemFactsSource(
            facts: facts, playback: playback, isAllstarr: isEnabled,
            libraryProvider: service?.capabilities?.library?.provider, itemId: itemId,
            origin: (itemId ?? facts?.id) == currentItemId ? currentOrigin : nil
        )
    }

    /// Resolves catalog source metadata, with a library fallback only for library songs.
    public nonisolated static func sourceProvider(
        for facts: ItemFacts?, isAllstarr: Bool = true, libraryProvider: AllstarrProvider? = nil
    ) -> AllstarrProvider? {
        ItemFactsSource(facts: facts, isAllstarr: isAllstarr, libraryProvider: libraryProvider).provider
    }

    /// Replaces account-scoped state when the account, connection, or capabilities change.
    public func use(accountId: UUID?, connection: JellyfinConnection?, capabilities: AllstarrCapabilities?) {
        let previous = service?.connection
        if self.accountId == accountId,
            previous?.baseURL == connection?.baseURL,
            previous?.userId == connection?.userId,
            previous?.deviceId == connection?.deviceId,
            previous?.authorization == connection?.authorization,
            previous?.credentialGeneration == connection?.credentialGeneration,
            previous?.isAllstarr == connection?.isAllstarr,
            previous?.securityPolicy == connection?.securityPolicy,
            service?.capabilities == capabilities
        {
            return
        }

        AllstarrNowPlayingLoader.shared.reset(accountId: self.accountId, connection: previous)
        // The words about adds outlast a new session of the same account, which a server update brings: an add goes on
        // through it, and its notice went away.
        if self.accountId != accountId || connection == nil { additionUpdates = [] }
        if self.accountId != accountId {
            libraryAccountGeneration = UUID()
            libraryIdempotencyKeys = [:]
            librarySending = []
        }
        self.accountId = accountId
        // The store batches details itself, so its service doesn't wait again.
        let replacement = connection.flatMap { connection in
            connection.isAllstarr && capabilities != nil
                ? AllstarrService(connection: connection, capabilities: capabilities, detailsCoalescing: .zero) : nil
        }
        install(replacement)
    }

    /// Starts or stops foreground event delivery. Leaving the foreground keeps the stream open for a moment,
    /// so Control Center, a banner or a quick trip to another app doesn't close it and open it again.
    public func setActive(_ active: Bool) {
        let wasActive = self.active
        self.active = active
        if active {
            eventsStopTask?.cancel()
            eventsStopTask = nil
            if !wasActive, let inactiveSince, inactiveSince.duration(to: .now) >= eventsStopDelay,
                let events, events.isRunning
            {
                // The stream should have closed while Songbird was away but didn't, so Songbird was suspended with it
                // open and may not have read everything allstarr sent. A fresh connection's ready frame reloads.
                events.stop()
                events.assumeMissedEvents(since: inactiveSince)
            }
            inactiveSince = nil
            startEvents()
            loadLibraryAdditionsIfNeeded()
        } else if wasActive {
            inactiveSince = .now
            scheduleEventsStop()
        }
    }

    /// Requests only unknown or expired songs, retaining a bounded set of recently needed IDs.
    /// The playing song is always included when reconnecting; reads renew other songs' recency.
    public func request(_ ids: [String]) {
        guard let service, service.readsFactsFromTracks else { return }
        for id in ids where !id.isEmpty {
            retain(id)
            if !isLoaded(id), !inFlight.contains(id) {
                pending.insert(id)
            }
        }
        scheduleDetails()
    }

    /// Queues a screen's complete song list in shared batches, skipping fresh and in-flight facts.
    /// Call as soon as an album, mix or playlist exposes its track IDs; rows can still request individually.
    public func prefetch(_ ids: [String]) {
        guard let service, service.readsFactsFromTracks else { return }
        // Keep queued IDs even when a long selection exceeds the in-memory song cache.
        prefetched.formUnion(ids.filter { !$0.isEmpty && !isLoaded($0) })
        request(ids)
    }

    /// Whether a song's details are current. While the event stream is connected it reports every change, and a
    /// reconnect after a gap reloads, so a song allstarr returned stays loaded for the session;
    /// without the stream it's asked for again after ten minutes. A song allstarr didn't return, or
    /// a failed request, is asked for again after ten seconds. No event tells that a service's song was matched, which
    /// often happens moments after it is first shown, so one without a match is asked for again after half a minute.
    private func isLoaded(_ id: String) -> Bool {
        guard let entry = loaded[id] else { return false }
        if entry.found, items[id]?.isUnmatched == true {
            return entry.at.duration(to: clock()) < ItemFacts.unmatchedLifetime
        }
        if entry.found, events?.isConnected == true { return true }
        return entry.at.duration(to: clock()) < .seconds(entry.found ? 600 : 10)
    }

    /// Reloads a song after a successful write without waiting for its event hint. A favorite changes neither the
    /// song's match nor its lyrics sources, so it passes `keepsSupplemental` and those, with any load of them on
    /// its way, are left alone: dropping them gave up the lyrics-sources request in flight and asked again, five
    /// times in six seconds around one heart (allstarr's log). A change of lyrics passes `dropsLyrics`:
    /// the lyrics remembered for the song are from before the change and go with its sources, as they do on
    /// `lyrics.updated`. Kept, the copy remembered without a choice came back on stage, old credit and all, while
    /// the sources were asked again.
    public func refresh(_ ids: [String], keepsSupplemental: Bool = false, dropsLyrics: Bool = false) async {
        guard let service else { return }
        let version = generation
        await service.invalidateDetails(for: ids)
        guard version == generation else { return }
        // In the same step as the sources, so Now Playing starts one lookup, not one for the old choice that it
        // then cancels.
        if dropsLyrics { LyricsPrefetcher.forget(ids, accountId: accountId, connection: service.connection) }
        invalidate(ids, keepsSupplemental: keepsSupplemental)
        request(ids)
    }

    /// Clears previous playback facts and requests facts for the current song.
    public func setCurrentItem(_ itemId: String?) {
        currentItemId = itemId
        currentPlayback = nil
        currentOrigin = itemId.flatMap { origins[$0] }
        let stream = itemId.flatMap { streamRequestID($0) }
        beginning = (
            stream, itemId.flatMap { fileRequestID($0) },
            itemId.flatMap { namedFiles[$0] }.map { $0 == stream } ?? false
        )
        hasNewFile = false
        playbackStream = nil
        playbackTask?.cancel()
        playbackTask = nil
        if let itemId { request([itemId]) }
        refreshPlayback()
    }

    /// The current song's stream has answered (its request id is known now): asks for the playback again while
    /// what is delivered is still unknown, and when the song was opened anew: another service can bring it then, as
    /// after the listener picked one while it played.
    public func streamAnswered(for itemId: String) {
        guard itemId == currentItemId else {
            fileArrived(for: itemId)
            return
        }
        if let file = fileRequestID(itemId), file != beginning.file {
            hasNewFile = true
            fileArrived(for: itemId)
        }
        let isKnown = currentPlayback?.delivered != nil && currentPlayback?.provider != nil
        guard !isKnown || playbackStream != playingRequestID(itemId) else { return }
        refreshPlayback()
    }

    /// The request that brought what is heard of the current song. A download of it can end meanwhile, from another
    /// service: that file is for its next play, and says nothing about this one.
    private func playingRequestID(_ itemId: String) -> String? {
        let stream = streamRequestID(itemId)
        guard stream == beginning.stream else { return stream }
        return beginning.isNamed ? nil : beginning.file ?? stream
    }

    /// The listener changed a song's recording, or which service it plays from: where it came from before says nothing
    /// about its next play. If it plays now, its sound still comes from there until a new stream has answered.
    public func forgetOrigin(of itemId: String) {
        readAhead = nil
        arrivals[itemId] = nil
        if arriving == itemId { arriving = nil }
        if itemId == currentItemId { hasNewFile = false }
        namedFiles[itemId] = nil
        origins[itemId] = nil
        // The saved one may not have been read yet.
        if restorationTask != nil { restorationForgotten.insert(itemId) }
        persistOrigin(nil, for: itemId)
    }

    /// A song has its whole file here, loaded ahead or downloaded, and the server knows by now which service it took it
    /// from. Asked at once: the file can play much later, or without a connection. One question at a time, as a
    /// downloaded playlist brings many.
    private func fileArrived(for itemId: String) {
        guard let service, service.supports(.playbackRequestStatus),
            let stream = fileRequestID(itemId) ?? streamRequestID(itemId)
        else { return }
        namedFiles[itemId] = nil
        arrivals[itemId] = stream
        guard arrivalsTask == nil else { return }
        let version = generation
        let session = playbackSession
        arrivalsTask = Task { [weak self] in
            while let (itemId, stream) = self?.arrivals.popFirst() {
                self?.arriving = itemId
                let served = try? await service.playback(requestId: stream, session: session)
                guard !Task.isCancelled, let self, self.generation == version else { return }
                guard self.arriving == itemId, var served, let provider = served.provider else { continue }
                served.itemId = itemId
                self.readAhead = (stream, served)
                self.remember(provider, for: itemId, by: stream)
            }
            self?.arrivalsTask = nil
        }
    }

    /// A download has ended whose service the server named with its link. It is saved already.
    private func fileArrived(_ origin: SongFileOrigin) {
        guard origin.accountId == accountId else { return }
        if origin.itemId == currentItemId { hasNewFile = true }
        namedFiles[origin.itemId] = .some(streamRequestID(origin.itemId))
        origins[origin.itemId] = origin.provider
    }

    private func remember(_ provider: AllstarrProvider, for itemId: String, by request: String) {
        let isHeard = itemId == currentItemId && request == playingRequestID(itemId)
        if isHeard, currentOrigin != provider { currentOrigin = provider }
        guard !isHeard || !hasNewFile, origins[itemId] != provider else { return }
        origins[itemId] = provider
        persistOrigin(provider, for: itemId)
    }

    private func persistOrigin(_ provider: AllstarrProvider?, for itemId: String) {
        guard let accountId else { return }
        let previous = persistenceTask
        let supplied = database
        persistenceTask = Task {
            await previous?.value
            let database: AppDatabase? = if let supplied { supplied } else { await Self.sharedDatabase.value }
            try? await database?.saveSongOrigin(provider, for: itemId, accountId: accountId)
        }
    }

    // Internal completion barriers let tests await the work they triggered, including
    // requests queued by provider reconciliation, without relying on elapsed time.
    var detailsCompletion: Task<Void, Never>? { detailsTask }
    var playbackCompletion: Task<Void, Never>? { playbackTask }
    var arrivalsCompletion: Task<Void, Never>? { arrivalsTask }

    func finishDetails() async {
        while detailsTask != nil || !providerRefreshTasks.isEmpty {
            let refreshes = Array(providerRefreshTasks.values)
            for task in refreshes { await task.value }
            await detailsTask?.value
        }
    }

    /// Waits for the details request on its way, if any; songs still waiting for their window stay waiting.
    func settleDetails() async {
        while isLoadingDetails {
            await withCheckedContinuation { settleWaiters.append($0) }
        }
    }

    func finishSupplemental() async {
        for task in Array(supplementalTasks.values) { await task.value }
    }

    func finishPersistence() async {
        await persistenceTask?.value
        await libraryPersistenceTask?.value
    }

    func finishLibraryRestoration() async {
        await libraryRestorationTask?.value
    }

    /// Loads authenticated provider artwork, sharing in-flight requests and cached bytes.
    /// - Parameters:
    ///   - glyph: The one-color PNG mark (for tinting) instead of the full-color icon; nil when the server has none.
    ///   - pixelSize: The glyph's edge length in pixels.
    public func providerIcon(_ provider: AllstarrProvider, glyph: Bool = false, pixelSize: Int = 96) async -> Data? {
        guard (glyph ? provider.glyphURL : provider.iconURL) != nil, let service else { return nil }
        let key = ProviderIconKey(provider: provider, glyph: glyph, pixelSize: glyph ? pixelSize : 0)
        if let data = icons[key] { return data }
        if unavailableIcons[key].map({ $0 > .now }) == true { return nil }
        if let task = iconTasks[key] { return await task.value }
        let version = generation
        let storedKey = storedIconKey(provider, glyph: glyph, pixelSize: key.pixelSize)
        // The copy saved last time shows at once; allstarr is asked again in the background.
        if let storedKey, let stored = await ProviderIconStore.shared.data(for: storedKey) {
            guard version == generation else { return nil }
            icons[key] = stored
            revalidateIcon(key, storedKey: storedKey, stored: stored)
            return stored
        }
        let task = Task {
            try? await service.providerIcon(id: provider.id, glyph: glyph, pixelSize: glyph ? pixelSize : nil)
        }
        iconTasks[key] = task
        let data = await task.value
        guard version == generation else { return nil }
        iconTasks[key] = nil
        icons[key] = data
        unavailableIcons[key] = data == nil ? .now.advanced(by: .seconds(30)) : nil
        revalidatedIcons.insert(key)
        if let data, let storedKey { await ProviderIconStore.shared.store(data, for: storedKey) }
        return data
    }

    /// Asks allstarr once per launch (and after a resync) whether a saved icon changed; a different icon
    /// replaces the saved one and bumps `providerIconRevision`. A failed check keeps the saved icon.
    private func revalidateIcon(_ key: ProviderIconKey, storedKey: String, stored: Data) {
        guard let service, !revalidatedIcons.contains(key) else { return }
        revalidatedIcons.insert(key)
        let version = generation
        Task { [weak self] in
            let fresh = try? await service.providerIcon(
                id: key.provider.id, glyph: key.glyph, pixelSize: key.glyph ? key.pixelSize : nil
            )
            guard let self, self.generation == version, let fresh, fresh != stored else { return }
            self.icons[key] = fresh
            await ProviderIconStore.shared.store(fresh, for: storedKey)
            guard self.generation == version else { return }
            self.iconCacheKeys = [:]
            self.providerIconRevision &+= 1
        }
    }

    /// A stable, nonsecret account/provider/variant/size identity for decoded artwork and PNG caches. It
    /// changes when a refreshed icon arrives, so decoded images from the old one aren't reused.
    public func providerIconCacheKey(_ provider: AllstarrProvider, glyph: Bool, pixelSize: Int) -> String? {
        let revision = providerIconRevision
        // Every row asks twice per redraw; hashing once per provider and size is enough.
        let key = ProviderIconKey(provider: provider, glyph: glyph, pixelSize: pixelSize)
        if let cached = iconCacheKeys[key] { return cached }
        guard let stored = storedIconKey(provider, glyph: glyph, pixelSize: pixelSize) else { return nil }
        let value = "\(stored)-\(revision)"
        iconCacheKeys[key] = value
        return value
    }

    private func storedIconKey(_ provider: AllstarrProvider, glyph: Bool, pixelSize: Int) -> String? {
        guard let service else { return nil }
        let parts = [
            accountId?.uuidString ?? "", service.connection.baseURL.absoluteString, service.connection.userId,
            provider.id, (glyph ? provider.glyphURL : provider.iconURL)?.absoluteString ?? "",
            glyph ? "glyph" : "icon", String(pixelSize),
        ]
        return Self.hex(SHA256.hash(data: Data(parts.joined(separator: "\n").utf8)))
    }

    private nonisolated static func hex(_ bytes: some Sequence<UInt8>) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var text: [UInt8] = []
        text.reserveCapacity(64)
        for byte in bytes {
            text.append(digits[Int(byte >> 4)])
            text.append(digits[Int(byte & 0x0f)])
        }
        return String(decoding: text, as: UTF8.self)
    }

    /// Loads a song's lyrics sources, and its match when `includesMatch`, once, until an event or refresh
    /// invalidates them.
    public func loadSupplemental(for itemId: String, includesMatch: Bool = false) async {
        guard let service, !itemId.isEmpty else { return }
        retain(itemId)
        supplementalRequested.insert(itemId)
        if includesMatch { matchRequested.insert(itemId) }
        if let task = supplementalTasks[itemId] {
            await task.value
            // A load that started without the match still owes it to whoever asked for it since.
            guard includesMatch, !matchesLoaded.contains(itemId), supplementalTasks[itemId] == nil else { return }
        }
        let needsMatch = matchRequested.contains(itemId) && !matchesLoaded.contains(itemId)
        let needsSources = !sourcesLoaded.contains(itemId)
        guard needsMatch || needsSources else { return }
        let version = generation
        let task = Task { [weak self] in
            let snapshot: NowPlayingBatchSnapshot?
            if service.supports(.tracks), service.supports(.batch) {
                snapshot = await AllstarrNowPlayingLoader.shared.snapshot(for: itemId, connection: service.connection)
            } else {
                snapshot = nil
            }
            async let match = Self.supplementalResult(needed: needsMatch) { () async throws -> AllstarrMatch? in
                if let match = snapshot?.match { return match }
                return try await service.match(itemId: itemId)
            }
            async let lyrics = Self.supplementalResult(needed: needsSources) {
                () async throws -> AllstarrLyricsSources? in
                if let sources = snapshot?.sources { return sources }
                return try await service.lyricsSources(itemId: itemId)
            }
            let (loadedMatch, loadedLyrics) = await (match, lyrics)
            // An invalidation cancels this load. The song's own revision is not asked: a favorite bumps it, and
            // that says nothing about its lyrics or match.
            guard !Task.isCancelled, let self, self.generation == version else { return }
            if let match = snapshot?.match {
                self.matches[itemId] = match
                self.matchesLoaded.insert(itemId)
            }
            if case .success(let value)? = loadedMatch {
                self.matches[itemId] = value
                self.matchesLoaded.insert(itemId)
            }
            if case .success(let value)? = loadedLyrics {
                self.sources[itemId] = value
                self.sourcesLoaded.insert(itemId)
            }
            self.publish(itemId)
        }
        supplementalTasks[itemId] = task
        await task.value
        guard generation == version, supplementalTasks[itemId] == task else { return }
        supplementalTasks[itemId] = nil
    }

    private nonisolated static func supplementalResult<Value: Sendable>(
        needed: Bool, load: @Sendable () async throws -> Value
    ) async -> Result<Value, any Error>? {
        guard needed else { return nil }
        do { return .success(try await load()) } catch { return .failure(error) }
    }

    /// Handles both live events and a resync: a reconnect after a gap long enough to have missed events, whose
    /// history cannot be replayed.
    func receive(_ event: AllstarrEvent) async {
        guard let service else { return }
        // Cached and prefetched lyrics for this account must not outlive a lyrics or match change.
        LyricsPrefetcher.receive(event, accountId: accountId, connection: service.connection)
        if case .lyricsUpdated(let itemId, _) = event { DownloadedLyrics.serverChanged?(itemId, accountId) }
        let version = generation
        switch event {
        case .resync:
            refreshLibraryAfterResync()
            // Library adds and requests may have moved on unheard, too.
            libraryAdditionsRequested = false
            loadLibraryAdditionsIfNeeded()
            // Allstarr may have new provider artwork after a resync; check the icons on screen again.
            revalidatedIcons = []
            for (key, data) in icons {
                guard let storedKey = storedIconKey(key.provider, glyph: key.glyph, pixelSize: key.pixelSize) else {
                    continue
                }
                revalidateIcon(key, storedKey: storedKey, stored: data)
            }
            await service.invalidateAllDetails()
            guard generation == version else { return }
            reloadAfterGap()
        case .keepUpdated(let id, let state, let progress):
            await service.invalidateDetails(for: [id])
            guard generation == version else { return }
            if var facts = items[id] {
                facts.keep = .init(state: state, progress: progress)
                items[id] = facts
                publish(id)
            }
            for index in keepAggregates.indices {
                guard var fact = keepAggregates[index].facts[id] else { continue }
                fact.keep = .init(state: state, progress: progress)
                keepAggregates[index].facts[id] = fact
            }
            keepRevision &+= 1
            invalidate([id])
            if neededIDs.contains(id) { request([id]) }
        case .matchUpdated(let id, _), .lyricsUpdated(let id, _):
            await service.invalidateDetails(for: [id])
            guard generation == version else { return }
            invalidate([id])
            if neededIDs.contains(id) { request([id]) }
        case .playbackUpdated(let id):
            if id == currentItemId { refreshPlayback() }
        case .trackLoudnessUpdated(let id, let gain):
            // Kept small: the player takes each as it comes, and a later play reads the value with the song.
            if measuredGains.count >= 256, measuredGains[id] == nil { measuredGains.removeAll(keepingCapacity: true) }
            measuredGains[id] = gain
            measuredGainsRevision &+= 1
        case .mixUpdated(let mixId, let playlistId):
            // A mix page or its playlist page that's open reloads now, not when it's next opened. allstarr names a
            // mix `mix_<hex>` and the retired API by the same hex as a dashed id; a page may hold either.
            for id in AllstarrMixID.spellings(of: mixId) { mixChanges[id, default: 0] &+= 1 }
            if let playlistId { mixChanges[playlistId, default: 0] &+= 1 }
            resyncRefreshTask?.cancel()
            resyncRefreshTask = nil
            libraryRevision.news += 1
        case .releasesUpdated:
            // A real change refreshes at once and covers any reconnect refresh still waiting.
            resyncRefreshTask?.cancel()
            resyncRefreshTask = nil
            libraryRevision.news += 1
        case .libraryAdditionUpdated(
            let id, let itemId, let state, let progress, let libraryItemId, let reason, let steps):
            // What a notice about the add is drawn from: each step as it comes, on a server that says them.
            if let steps {
                noteAddition(
                    AllstarrAdditionUpdate(
                        id: id, itemId: itemId, state: state, libraryItemId: libraryItemId, reason: reason,
                        steps: steps))
            }
            scheduleLibraryListRefresh()
            let arrived = updateLibrary(
                itemId: itemId, entryId: id, kind: .addition, state: state, progress: progress,
                libraryItemId: libraryItemId, reason: reason
            )
            // Once it's in, the song's details describe a library song; what was loaded for the stream is stale.
            guard arrived else { return }
            await service.invalidateDetails(for: [itemId])
            guard generation == version else { return }
            invalidate([itemId])
            if neededIDs.contains(itemId) { request([itemId]) }
        case .libraryRequestUpdated(let id, let itemId, let state):
            // An admin's answer can come days after the asking, so the listener is told, by the name in the list of
            // adds. One the list doesn't hold, or that only says it still waits, has nothing to tell.
            if state != .requested, let asked = libraryAdditions?.first(where: { $0.id == id }) {
                noteAddition(
                    AllstarrAdditionUpdate(
                        id: id, itemId: itemId, state: state,
                        steps: AllstarrAdditionSteps(title: asked.title, artist: asked.artist, unit: asked.unit)))
            }
            scheduleLibraryListRefresh()
            let arrived = updateLibrary(itemId: itemId, entryId: id, kind: .request, state: state)
            guard arrived else { return }
            await service.invalidateDetails(for: [itemId])
            guard generation == version else { return }
            invalidate([itemId])
            if neededIDs.contains(itemId) { request([itemId]) }
        case .preferencesUpdated(let field):
            // The listener's choice of music libraries, made in another app or the web page, is read again now.
            if field == "libraries" { librariesPreferenceRevision &+= 1 }
        }
    }

    /// Every reconnect, including each return to the foreground, may have missed mix and release
    /// events. Home and For you refresh for that at most once per interval; one deferred refresh
    /// covers the reconnects inside it.
    private func refreshLibraryAfterResync(now: ContinuousClock.Instant = .now) {
        guard let last = lastResyncRefresh, last.duration(to: now) < resyncRefreshInterval else {
            resyncRefreshTask?.cancel()
            resyncRefreshTask = nil
            lastResyncRefresh = now
            libraryRevision.gaps += 1
            return
        }
        guard resyncRefreshTask == nil else { return }
        let version = generation
        let due = last.advanced(by: resyncRefreshInterval)
        resyncRefreshTask = Task { [weak self] in
            do { try await Task.sleep(until: due, clock: .continuous) } catch { return }
            guard let self, self.generation == version else { return }
            self.resyncRefreshTask = nil
            self.lastResyncRefresh = .now
            self.libraryRevision.gaps += 1
        }
    }

    private func install(_ service: AllstarrService?) {
        events?.stop()
        eventTask?.cancel()
        eventsStopTask?.cancel()
        eventsStopTask = nil
        detailsTask?.cancel()
        endDetailsLoad()
        restorationTask?.cancel()
        playbackTask?.cancel()
        resyncRefreshTask?.cancel()
        for task in supplementalTasks.values { task.cancel() }
        for task in iconTasks.values { task.cancel() }
        eventTask = nil
        detailsTask = nil
        restorationTask = nil
        playbackTask = nil
        resyncRefreshTask = nil
        lastResyncRefresh = nil
        supplementalTasks = [:]
        iconTasks = [:]
        icons = [:]
        iconCacheKeys = [:]
        unavailableIcons = [:]
        revalidatedIcons = []
        arrivalsTask?.cancel()
        arrivalsTask = nil
        arrivals = [:]
        readAhead = nil
        namedFiles = [:]
        origins = [:]
        items = [:]
        restoredRows = [:]
        restorationInvalidated = []
        restorationForgotten = []
        favorites = [:]
        joinedSongs = []
        matches = [:]
        sources = [:]
        // Library adds and requests belong to the account, like everything else here.
        libraryAdditionsTask?.cancel()
        libraryAdditionsTask = nil
        libraryListRefreshTask?.cancel()
        libraryListRefreshTask = nil
        libraryAdditionsLoad = UUID()
        libraryAdditionsChangedJobs = [:]
        libraryAdditionsRequested = false
        additionsCheckTask?.cancel()
        additionsCheckTask = nil
        libraryStates = [:]
        libraryAdditionIds = [:]
        libraryAdditionItems = [:]
        libraryRequestIds = []
        libraryRestorationTask?.cancel()
        libraryRestorationTask = nil
        libraryRestorationChangedIds = []
        listedLibraryIds = []
        libraryItemIds = [:]
        libraryAdditions = nil
        libraryAdditionsFailed = false
        isLoadingLibraryAdditions = false
        publishAll()
        keepAggregates = []
        aggregateIDs = []
        keepRevision &+= 1
        loaded = [:]
        recency.removeAll()
        needed.removeAll()
        pending = []
        prefetched = []
        inFlight = []
        revisions = [:]
        playbackCorrections = [:]
        supplementalRequested = []
        matchRequested = []
        matchesLoaded = []
        sourcesLoaded = []
        currentPlayback = nil
        currentOrigin = nil
        generation = UUID()
        libraryRevision.news += 1
        self.service = service?.connection.isAllstarr == true && service?.capabilities != nil ? service : nil
        isEnabled = self.service != nil
        events = self.service.map { AllstarrEvents(service: $0, session: eventsSession) }
        restoreRows()
        restoreLibraryState()
        if active { startEvents() }
        if let currentItemId { request([currentItemId]) }
        refreshPlayback()
        loadLibraryAdditionsIfNeeded()
        if additionUpdates.contains(where: \.isOnItsWay) { checkAdditionsWhileOnTheirWay() }
    }

    /// The subscription outlives the stream's stops and starts, so nothing waiting in it is lost.
    private func startEvents() {
        guard let events else { return }
        if eventTask == nil {
            let stream = events.events()
            let version = generation
            eventTask = Task { [weak self] in
                for await event in stream {
                    guard !Task.isCancelled, self?.generation == version else { return }
                    await self?.receive(event)
                }
            }
        }
        events.start()
    }

    /// Closes the stream once Songbird has been away for `eventsStopDelay`. What arrives after Songbird left may go
    /// unread if it's suspended first, so the next ready frame reloads.
    private func scheduleEventsStop() {
        eventsStopTask?.cancel()
        eventsStopTask = nil
        guard let events, events.isRunning, let since = inactiveSince else { return }
        let delay = eventsStopDelay
        let version = generation
        eventsStopTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.generation == version, !self.active else { return }
            self.eventsStopTask = nil
            events.stop()
            events.assumeMissedEvents(since: since)
            // The next foreground reconnect refreshes, or defers again, on its own.
            self.resyncRefreshTask?.cancel()
            self.resyncRefreshTask = nil
        }
    }

    private func scheduleDetails() {
        guard detailsTask == nil, !pending.isEmpty, let service else { return }
        let version = generation
        detailsTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let window = self?.nextDetailsWindow(generation: version) else { return }
                await window()
                guard !Task.isCancelled, let batch = self?.nextDetails(generation: version) else { return }
                let ids = batch.ids
                self?.isLoadingDetails = true
                let values = await Self.loadDetails(ids, service: service)
                self?.endDetailsLoad()
                guard !Task.isCancelled, let self, self.generation == version else { return }
                self.inFlight.subtract(ids)
                let needed = self.neededIDs
                var saved: [ItemFacts] = []
                var corrected: [String] = []
                for id in ids {
                    let wasPrefetched = self.prefetched.remove(id) != nil
                    guard self.recency.contains(id) || self.aggregateIDs.contains(id) || wasPrefetched else { continue }
                    guard batch.revisions[id, default: 0] == self.revisions[id, default: 0] else {
                        if wasPrefetched { self.prefetched.insert(id) }
                        if needed.contains(id) { self.pending.insert(id) }
                        continue
                    }
                    let received = values[id]
                    let retainsCorrection = self.playbackCorrections[id]?.isConfirmed == false
                    let facts =
                        received.map { self.applyingPlaybackProvider(to: $0) }
                        ?? (retainsCorrection ? self.items[id] ?? self.restoredRows[id] : nil)
                    if let facts {
                        saved.append(facts)
                        self.restoredRows[id] = nil
                        if self.restorationTask != nil { self.restorationInvalidated.insert(id) }
                        if let received, received.provider != facts.provider { corrected.append(id) }
                    }
                    if let received, received.provider == self.playbackCorrections[id]?.provider {
                        self.playbackCorrections[id]?.isConfirmed = true
                    }
                    self.updateKeepAggregates(for: id, facts: facts)
                    if self.recency.contains(id) {
                        self.items[id] = facts
                        if received != nil { self.favorites[id] = nil }
                        self.loaded[id] = Loaded(at: self.clock(), found: received != nil)
                    }
                    if !self.recency.contains(id), !self.aggregateIDs.contains(id) {
                        self.revisions[id] = nil
                        self.playbackCorrections[id] = nil
                    }
                    self.publish(id)
                }
                self.persist(saved)
                for id in corrected { self.refreshPlaybackDetails(for: id) }
            }
        }
    }

    /// What the next details request waits for: a moment for songs that show next to join it, or nothing once a
    /// full batch is waiting. Nil when no song is waiting, which ends the requests.
    private func nextDetailsWindow(generation: UUID) -> (@Sendable () async -> Void)? {
        guard self.generation == generation else { return nil }
        guard !pending.isEmpty else {
            detailsTask = nil
            return nil
        }
        guard pending.count < Self.detailsBatchSize else { return {} }
        let wait = detailsWait
        let window = detailsWindow
        return { await wait(window) }
    }

    /// Takes up to four of the server's batches; the service sends each request with at most 100 songs.
    private func nextDetails(generation: UUID) -> (ids: [String], revisions: [String: UInt64])? {
        guard self.generation == generation else { return nil }
        let ids = Array(pending.prefix(4 * Self.detailsBatchSize))
        guard !ids.isEmpty else {
            detailsTask = nil
            return nil
        }
        pending.subtract(ids)
        inFlight.formUnion(ids)
        return (ids, revisions)
    }

    private func endDetailsLoad() {
        isLoadingDetails = false
        let waiters = settleWaiters
        settleWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// Marks songs whose details, match or lyrics sources changed for reloading.
    private func invalidate(_ ids: [String], removePersisted: Bool = true, keepsSupplemental: Bool = false) {
        if let service, !keepsSupplemental {
            AllstarrNowPlayingLoader.shared.invalidate(ids, accountId: accountId, connection: service.connection)
        }
        if restorationTask != nil { restorationInvalidated.formUnion(ids) }
        if removePersisted { persistInvalidation(ids) }
        let needed = neededIDs
        for id in ids where recency.contains(id) || aggregateIDs.contains(id) || prefetched.contains(id) {
            loaded[id] = nil
            revise(id)
            guard !keepsSupplemental else {
                publish(id)
                continue
            }
            supplementalTasks[id]?.cancel()
            supplementalTasks[id] = nil
            matchesLoaded.remove(id)
            sourcesLoaded.remove(id)
            matches[id] = nil
            sources[id] = nil
            publish(id)
            if supplementalRequested.contains(id), needed.contains(id) {
                let includesMatch = matchRequested.contains(id)
                Task { [weak self] in await self?.loadSupplemental(for: id, includesMatch: includesMatch) }
            }
        }
    }

    /// A reconnect only says events may have been missed. Answers still on their way were asked for after the
    /// gap, so they stay instead of being cancelled and sent again (allstarr). Badges, album summaries,
    /// matches and lyrics sources already loaded keep showing until their replacements arrive: songs in recent
    /// demand reload now, the rest when next shown, and restored rows always reload on demand. Only the playing
    /// song's lyrics sources reload at once; Song details reloads its own when it opens.
    private func reloadAfterGap() {
        if let service {
            AllstarrNowPlayingLoader.shared.invalidate(nil, accountId: accountId, connection: service.connection)
        }
        let waiting = inFlight.union(pending)
        for id in Set(recency.ids).union(aggregateIDs) {
            if !waiting.contains(id) { loaded[id] = nil }
            guard supplementalTasks[id] == nil else { continue }
            matchesLoaded.remove(id)
            sourcesLoaded.remove(id)
        }
        request(Array(neededIDs))
        if let currentItemId, supplementalRequested.contains(currentItemId), supplementalTasks[currentItemId] == nil {
            let includesMatch = matchRequested.contains(currentItemId)
            Task { [weak self] in await self?.loadSupplemental(for: currentItemId, includesMatch: includesMatch) }
        }
        // A playback lookup on its way answers for after the gap too.
        if playbackTask == nil { refreshPlayback() }
    }

    private var neededIDs: Set<String> {
        var ids = Set(needed.ids).union(aggregateIDs).union(prefetched)
        if let currentItemId { ids.insert(currentItemId) }
        return ids
    }

    private func access(_ id: String) {
        guard recency.contains(id) else { return }
        recency.touch(id)
        needed.touch(id)
    }

    /// The observable entry a reader of `id` depends on, created from the current values.
    private func entry(for id: String) -> ItemFactsEntry {
        entryReads &+= 1
        if let entry = entries[id] {
            entry.lastRead = entryReads
            return entry
        }
        let entry = ItemFactsEntry()
        entry.update(
            facts: items[id] ?? restoredRows[id], favorite: favorites[id] ?? items[id]?.saved,
            match: matches[id], sources: sources[id], library: libraryStates[id], isJoined: joinedSongs.contains(id)
        )
        entry.lastRead = entryReads
        entries[id] = entry
        if entries.count > entryLimit, entryPruneTask == nil {
            // Pruning notifies readers, so it waits until the view update that read this entry ends.
            entryPruneTask = Task { [weak self] in
                self?.pruneEntries()
            }
        }
        return entry
    }

    /// Copies a song's current values into its entry; only values that changed notify its readers.
    private func publish(_ id: String) {
        guard let entry = entries[id] else { return }
        entry.update(
            facts: items[id] ?? restoredRows[id], favorite: favorites[id] ?? items[id]?.saved,
            match: matches[id], sources: sources[id], library: libraryStates[id], isJoined: joinedSongs.contains(id)
        )
    }

    private func publishAll() {
        for id in entries.keys { publish(id) }
    }

    /// Drops the least recently read half of the entries. A row still showing one of those songs is
    /// told to read again, which gives it a fresh entry.
    private func pruneEntries() {
        entryPruneTask = nil
        guard entries.count > entryLimit else { return }
        let retired = entries.sorted { $0.value.lastRead < $1.value.lastRead }.prefix(entries.count - entryLimit / 2)
        for (id, entry) in retired {
            entries[id] = nil
            entry.retire()
        }
    }

    private func retain(_ id: String) {
        guard !id.isEmpty else { return }
        if let currentItemId, recency.contains(currentItemId) { recency.touch(currentItemId) }
        if !recency.contains(id), revisions[id] == nil { revise(id) }
        let evicted = recency.touch(id)
        needed.touch(id)
        if let evicted {
            items[evicted] = nil
            favorites[evicted] = nil
            matches[evicted] = nil
            sources[evicted] = nil
            publish(evicted)
            loaded[evicted] = nil
            if !aggregateIDs.contains(evicted), !prefetched.contains(evicted) {
                pending.remove(evicted)
                inFlight.remove(evicted)
                revisions[evicted] = nil
                playbackCorrections[evicted] = nil
            }
            needed.remove(evicted)
            supplementalRequested.remove(evicted)
            matchRequested.remove(evicted)
            matchesLoaded.remove(evicted)
            sourcesLoaded.remove(evicted)
            supplementalTasks.removeValue(forKey: evicted)?.cancel()
        }
    }

    private func retainKeepAggregate(_ ids: [String]) {
        if let index = keepAggregates.firstIndex(where: { $0.selection == ids }) {
            let aggregate = keepAggregates.remove(at: index)
            keepAggregates.append(aggregate)
            return
        }
        var aggregate = KeepAggregate(selection: ids, ids: Set(ids))
        for id in ids {
            if let facts = items[id] { aggregate.facts[id] = KeepFact(facts) }
        }
        keepAggregates.append(aggregate)
        aggregateIDs.formUnion(aggregate.ids)
        // Bound album summaries while allowing each album to exceed the song cache's capacity.
        if keepAggregates.count > 8 {
            keepAggregates.removeFirst()
            let retained = Set(keepAggregates.flatMap(\.ids))
            for id in aggregateIDs.subtracting(retained) where !recency.contains(id) && !prefetched.contains(id) {
                pending.remove(id)
                inFlight.remove(id)
                revisions[id] = nil
                playbackCorrections[id] = nil
            }
            aggregateIDs = retained
        }
    }

    private func updateKeepAggregates(for id: String, facts: ItemFacts?) {
        let value = facts.map(KeepFact.init)
        var changed = false
        for index in keepAggregates.indices where keepAggregates[index].ids.contains(id) {
            if keepAggregates[index].facts[id] != value {
                keepAggregates[index].facts[id] = value
                changed = true
            }
        }
        if changed { keepRevision &+= 1 }
    }

    private func revise(_ id: String) {
        nextRevision &+= 1
        revisions[id] = nextRevision
    }

    private func restoreRows() {
        guard let accountId, isEnabled else { return }
        let version = generation
        let previous = persistenceTask
        let supplied = database
        restorationTask = Task { [weak self] in
            defer {
                if let self, self.generation == version {
                    self.restorationTask = nil
                    self.restorationInvalidated = []
                    self.restorationForgotten = []
                }
            }
            await previous?.value
            let database: AppDatabase? = if let supplied { supplied } else { await Self.sharedDatabase.value }
            guard !Task.isCancelled, let database,
                let rows = try? await database.itemFacts(accountId: accountId)
            else { return }
            let saved = (try? await database.songOrigins(accountId: accountId)) ?? [:]
            guard let self, self.generation == version, !Task.isCancelled else { return }
            self.origins.merge(saved.filter { !self.restorationForgotten.contains($0.key) }) { latest, _ in latest }
            if !self.hasNewFile { self.currentOrigin = self.currentItemId.flatMap { self.origins[$0] } }
            var corrected: [ItemFacts] = []
            self.restoredRows = Dictionary(
                uniqueKeysWithValues: rows.compactMap { facts in
                    guard self.items[facts.id] == nil, !self.restorationInvalidated.contains(facts.id) else {
                        return nil
                    }
                    let value = self.applyingPlaybackProvider(to: facts)
                    if value.provider != facts.provider { corrected.append(value) }
                    return (facts.id, value)
                })
            self.publishAll()
            self.persist(corrected)
            for facts in corrected { self.refreshPlaybackDetails(for: facts.id) }
            // Restored rows deliberately have no freshness deadline and refresh on demand.
        }
    }

    private func persist(_ facts: [ItemFacts]) {
        guard let accountId, !facts.isEmpty else { return }
        let previous = persistenceTask
        let supplied = database
        persistenceTask = Task {
            await previous?.value
            let database: AppDatabase? = if let supplied { supplied } else { await Self.sharedDatabase.value }
            try? await database?.saveItemFacts(facts, accountId: accountId)
        }
    }

    private func persistInvalidation(_ ids: [String]?) {
        guard let accountId else { return }
        let previous = persistenceTask
        let supplied = database
        persistenceTask = Task {
            await previous?.value
            let database: AppDatabase? = if let supplied { supplied } else { await Self.sharedDatabase.value }
            try? await database?.deleteItemFacts(accountId: accountId, ids: ids)
        }
    }

    private nonisolated static func loadDetails(_ ids: [String], service: AllstarrService) async -> [String: ItemFacts]
    {
        await withTaskGroup(of: [String: ItemFacts].self) { group in
            for offset in stride(from: 0, to: ids.count, by: 100) {
                let batch = Array(ids[offset..<min(offset + 100, ids.count)])
                group.addTask {
                    #if DEBUG
                    let start = ContinuousClock.now
                    #endif
                    var values: [String: ItemFacts] = [:]
                    if service.supports(.tracks), service.supports(.batch) {
                        for id in batch {
                            let snapshot = await AllstarrNowPlayingLoader.shared.snapshot(
                                for: id, connection: service.connection)
                            values[id] = snapshot?.facts
                        }
                    }
                    let missing = batch.filter { values[$0] == nil }
                    if !missing.isEmpty {
                        let individual = await service.details(for: missing)
                        values.merge(individual) { _, latest in latest }
                    }
                    #if DEBUG
                    let elapsed = start.duration(to: .now).components
                    let milliseconds = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
                    logger.debug(
                        "Details batch: \(batch.count) items, \(milliseconds, format: .fixed(precision: 1)) ms including coalescing"
                    )
                    // `-SongbirdDebugFacts`: how the server knows each song, for a count that looks wrong.
                    if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugFacts") {
                        for (id, facts) in values {
                            let recording = facts.canonicalRecordingId ?? "none"
                            print("FACTS \(id) recording=\(recording) plays=\(facts.playCount ?? -1)")
                        }
                    }
                    #endif
                    return values
                }
            }
            var values: [String: ItemFacts] = [:]
            for await batch in group { values.merge(batch) { _, latest in latest } }
            return values
        }
    }

    private func applyingPlaybackProvider(to facts: ItemFacts) -> ItemFacts {
        let correction = playbackCorrections[facts.id]
        let currentProvider =
            facts.id == currentItemId && currentPlayback?.itemId == facts.id
            ? currentPlayback?.provider : nil
        let provider = currentProvider ?? (correction?.isConfirmed == false ? correction?.provider : nil)
        guard let provider, facts.provider != provider else { return facts }
        var value = facts
        value.provider = provider
        return value
    }

    private func reconcilePlaybackProvider() {
        guard let itemId = currentItemId, let playback = currentPlayback, playback.itemId == itemId,
            let provider = playback.provider
        else { return }
        retain(itemId)
        if playbackCorrections[itemId]?.provider != provider
            || playbackCorrections[itemId]?.startedAt != playback.startedAt
        {
            playbackCorrections[itemId] = PlaybackProviderCorrection(provider: provider, startedAt: playback.startedAt)
        }
        guard let facts = items[itemId] ?? restoredRows[itemId], facts.provider != provider else { return }
        let corrected = applyingPlaybackProvider(to: facts)
        if items[itemId] != nil { items[itemId] = corrected }
        if restoredRows[itemId] != nil { restoredRows[itemId] = corrected }
        publish(itemId)
        persist([corrected])
        refreshPlaybackDetails(for: itemId)
    }

    private func refreshPlaybackDetails(for itemId: String) {
        guard var correction = playbackCorrections[itemId], !correction.refreshRequested else { return }
        correction.refreshRequested = true
        playbackCorrections[itemId] = correction
        invalidate([itemId], removePersisted: false)
        let version = generation
        let service = service
        let taskID = UUID()
        providerRefreshTasks[taskID] = Task { [weak self] in
            defer { self?.providerRefreshTasks[taskID] = nil }
            await service?.invalidateDetails(for: [itemId])
            guard let self, self.generation == version else { return }
            self.request([itemId])
        }
    }

    private func refreshPlayback() {
        playbackTask?.cancel()
        let request = UUID()
        playbackRequest = request
        guard let service, service.supports(.playbackRequestStatus), let itemId = currentItemId else { return }
        if let readAhead, readAhead.playback.itemId == itemId, readAhead.playback.delivered != nil,
            readAhead.stream == playingRequestID(itemId)
        {
            currentPlayback = readAhead.playback
            playbackStream = readAhead.stream
            reconcilePlaybackProvider()
            return
        }
        let version = generation
        let session = playbackSession
        let waits = playbackWaits
        playbackTask = Task { [weak self] in
            // The playback is read by its stream's request id, which answers for this playback whatever the song is
            // called, with the stream open or closed (the stream cache closes it within seconds of pulling the file).
            // A song whose stream hasn't answered yet has no playback until it does. A track change can precede the
            // server recording the new stream's route. After three quick tries the song is treated as unreported, but
            // slower tries go on: giving up for good left the scrubber's label with only the service's name for the
            // whole song. An answer that names no service is shown and asked for again: a stream's first bytes can be
            // here before the server has written down which service it went to.
            var hasAnswer = false
            for (attempt, wait) in waits.enumerated() {
                guard !Task.isCancelled else { return }
                if wait > 0 {
                    do { try await Task.sleep(for: .milliseconds(wait)) } catch { return }
                }
                guard !Task.isCancelled, let self, self.generation == version,
                    self.playbackRequest == request, self.currentItemId == itemId
                else { return }
                var playback: PlaybackFacts?
                let stream = self.playingRequestID(itemId)
                if let stream,
                    var served = try? await service.playback(requestId: stream, session: session)
                {
                    guard !Task.isCancelled, self.generation == version,
                        self.playbackRequest == request, self.currentItemId == itemId
                    else { return }
                    served.itemId = itemId
                    playback = served
                }
                if let playback {
                    hasAnswer = true
                    // What the song's last stream was stays for the first tries, so that a jump in the song doesn't
                    // take its mark away until the server has written down the new one.
                    if playback.provider != nil || self.currentPlayback?.provider == nil || attempt >= 2 {
                        if self.currentPlayback != playback { self.currentPlayback = playback }
                        self.playbackStream = stream
                    }
                    if let provider = playback.provider, let stream { self.remember(provider, for: itemId, by: stream) }
                    self.reconcilePlaybackProvider()
                    guard playback.provider == nil else {
                        self.playbackTask = nil
                        return
                    }
                }
                if attempt == 2, !hasAnswer, self.playbackStream == nil {
                    self.currentPlayback = nil
                    self.reconcilePlaybackProvider()
                }
            }
            guard let self, self.generation == version, self.playbackRequest == request,
                self.currentItemId == itemId
            else { return }
            self.playbackTask = nil
            // Delivered by a service nobody names: what is known from before a change of source isn't true of it.
            if self.currentPlayback?.delivered != nil, self.currentPlayback?.provider == nil {
                self.currentOrigin = self.hasNewFile ? nil : self.origins[itemId]
            }
        }
    }
}

// MARK: - Files of songs

/// The service a song's whole file came from, as the server named it with the link to that file.
public struct SongFileOrigin: Sendable {
    fileprivate static let didArrive = Notification.Name("SongFileOrigin.didArrive")

    let itemId: String
    let accountId: UUID
    let provider: AllstarrProvider

    public init(itemId: String, accountId: UUID, provider: AllstarrProvider) {
        self.itemId = itemId
        self.accountId = accountId
        self.provider = provider
    }

    /// Tells the songs' facts in memory, so that the next play from the file shows where it came from.
    @MainActor public func announce() {
        NotificationCenter.default.post(name: Self.didArrive, object: self)
    }
}

// MARK: - Library additions

/// Add to Library and Request for Library: where each streaming song or album stands, the listener's list of
/// adds and requests, and the three calls that change them. allstarr's events move states on; a list load sets
/// them when the account starts, and after a reconnect that may have missed events.
///
/// Item details will carry each item's library state too once allstarr sends it; set `libraryStates` from them
/// where details arrive (`scheduleDetails`), through `setLibraryState`, so the menus observe it the same way.
@MainActor
extension ItemFactsStore {
    /// The code of the refusal the store makes itself while the server says adding isn't set up.
    public nonisolated static let setupNeededCode = "setupNeeded"

    /// Where a streaming song or album stands with the library, or nil until allstarr has said. Reading it
    /// observes this one item.
    public func libraryState(for itemId: String) -> AllstarrLibraryState? {
        _ = entry(for: itemId).library
        return libraryStates[itemId]
    }

    /// Loads the listener's adds and requests, and the state of every item in them. A newer call replaces a load
    /// on its way, so what the page shows is never older than what was last asked for.
    public func refreshLibraryAdditions() async {
        await libraryRestorationTask?.value
        guard let service, service.supports(.libraryAdditions) else { return }
        let routes = libraryAdditionRoutes(service)
        let version = generation
        let load = UUID()
        libraryAdditionsLoad = load
        libraryAdditionsChangedJobs = [:]
        libraryAdditionsTask?.cancel()
        isLoadingLibraryAdditions = true
        let task = Task<Result<[AllstarrLibraryAddition], any Error>, Never> {
            do {
                return .success(try await routes.list())
            } catch {
                return .failure(error)
            }
        }
        libraryAdditionsTask = task
        let result = await task.value
        guard generation == version, libraryAdditionsLoad == load else { return }
        libraryAdditionsTask = nil
        isLoadingLibraryAdditions = false
        let changedJobs = libraryAdditionsChangedJobs
        libraryAdditionsChangedJobs = [:]
        switch result {
        case .success(let additions):
            libraryAdditionsRequested = true
            libraryAdditionsLoadedAt = .now
            applyLibraryAdditions(additions, preserving: changedJobs)
            #if DEBUG
            // `-SongbirdDebugAdditionsProbe`: what the list made, to compare the two APIs' lists.
            if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugAdditionsProbe") {
                let rows = additions.map { addition in
                    let held = addition.itemIds.filter { $0.hasPrefix("ext-") }.sorted().joined(separator: ",")
                    return
                        "\(addition.id)|\(addition.unit.rawValue)|\(addition.state.rawValue)|\(addition.libraryItemId ?? "-")|\(held)"
                }.sorted()
                let line =
                    "ADDITIONSPROBE \(additions.count) rows, \(additions.filter { !$0.aliases.isEmpty }.count) with aliases, "
                    + "\(libraryStates.count) item states; " + rows.joined(separator: ";") + "\n"
                FileHandle.standardError.write(Data(line.utf8))
            }
            #endif
        case .failure:
            // The next return to the foreground tries again.
            libraryAdditionsRequested = false
            libraryAdditionsFailed = true
        }
    }

    /// Keeps an add's latest word as the newest, and the words of the last few dozen adds.
    private func noteAddition(_ update: AllstarrAdditionUpdate) {
        additionUpdates = additionUpdates.filter { $0.id != update.id }.suffix(49) + [update]
        if update.isOnItsWay { checkAdditionsWhileOnTheirWay() }
    }

    /// Reads the list of adds once a minute while one is on its way and nothing else has brought the list: the event
    /// that ends an add can be lost, and its notice would say "Adding" for good.
    private func checkAdditionsWhileOnTheirWay() {
        guard additionsCheckTask == nil else { return }
        let version = generation
        additionsCheckTask = Task { [weak self] in
            while true {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard let self, self.generation == version else { return }
                guard self.additionUpdates.contains(where: \.isOnItsWay) else {
                    self.additionsCheckTask = nil
                    return
                }
                // Out of sight nobody sees the notice; coming back reads the list by itself.
                let isRecent = self.libraryAdditionsLoadedAt.map { $0.duration(to: .now) < .seconds(55) } ?? false
                if self.active, !isRecent { await self.refreshLibraryAdditions() }
            }
        }
    }

    /// Brings what was told about the adds on their way up to a fresh list: how one ended while no events came, or that
    /// it isn't there any more, cancelled on another device say.
    private func followListedAdditions(_ listed: [AllstarrLibraryAddition], except changedItems: Set<String>) {
        for told in additionUpdates where told.isOnItsWay {
            guard let row = listed.first(where: { $0.id == told.id }) else {
                // A list that left before the add was sent doesn't have it yet.
                guard !changedItems.contains(told.itemId), !librarySending.contains(where: { $0.itemId == told.itemId })
                else { continue }
                noteAddition(
                    AllstarrAdditionUpdate(id: told.id, itemId: told.itemId, state: .notAdded, steps: told.steps))
                continue
            }
            guard row.state != .adding, row.state != told.state || row.libraryItemId != told.libraryItemId else {
                continue
            }
            let isShown = row.state != .added || row.libraryItemId != nil
            noteAddition(
                AllstarrAdditionUpdate(
                    id: told.id, itemId: told.itemId, state: row.state, libraryItemId: row.libraryItemId,
                    reason: row.reason,
                    steps: AllstarrAdditionSteps(
                        title: told.steps.title ?? row.title, artist: told.steps.artist ?? row.artist,
                        step: isShown ? nil : .scanning, unit: row.unit)))
        }
    }

    /// Adds a streaming song or album to the library, or asks the server's admin to; allstarr decides which and
    /// says so in its receipt, which the item shows at once. Events carry it on from there. Trying again after
    /// a failure reuses the same idempotency key, so an add that reached allstarr before its answer was lost
    /// counts once. Nil when the server can't add to the library, or the same add is already on its way.
    /// `title` names the item in the notice at the top of the screen until the server's own steps arrive.
    @discardableResult
    public func addToLibrary(
        _ itemId: String, unit: AllstarrLibraryUnit, note: String? = nil, title: String? = nil
    ) async throws -> AllstarrLibraryAdditionReceipt? {
        await libraryRestorationTask?.value
        guard let service, service.supports(.libraryAdditions), !itemId.isEmpty else { return nil }
        // While adding isn't set up the server refuses every add with this sentence, so none is sent: the listener
        // is told what to do instead (adds failed all day on an unconfirmed naming pattern).
        if let setup = service.capabilities?.libraryAdditions?.setupNeeded?.trimmingCharacters(
            in: .whitespacesAndNewlines),
            !setup.isEmpty
        {
            throw AllstarrServiceError.server(statusCode: 409, code: Self.setupNeededCode, message: setup)
        }
        let key = LibraryAddKey(itemId: itemId, unit: unit)
        guard !librarySending.contains(key) else { return nil }
        let idempotencyKey = libraryIdempotencyKeys[key] ?? UUID().uuidString
        libraryIdempotencyKeys[key] = idempotencyKey
        librarySending.insert(key)
        let accountVersion = libraryAccountGeneration
        defer {
            if libraryAccountGeneration == accountVersion { librarySending.remove(key) }
        }
        let version = generation
        let routes = libraryAdditionRoutes(service)
        let receipt: AllstarrLibraryAdditionReceipt
        do {
            receipt = try await routes.add(itemId: itemId, unit: unit, note: note, idempotencyKey: idempotencyKey)
        } catch {
            if generation == version {
                noteLibraryRefusal(error, for: itemId)
            }
            throw error
        }
        guard libraryAccountGeneration == accountVersion else { return nil }
        libraryIdempotencyKeys[key] = nil
        guard generation == version else { return nil }
        if let id = receipt.id {
            rememberLibraryItems([itemId] + receipt.itemIds, entryId: id)
            if receipt.kind == .request { libraryRequestIds.insert(id) }
            // The notice at the top was drawn only from the server's step events, so an add whose events were
            // late, or didn't carry steps, showed nothing and looked like a tap that did nothing. The receipt
            // starts the notice; the events carry it on. One the events already started is left alone.
            // One that failed under the same id is an earlier try's, and this is a new start.
            let told = additionUpdates.last { $0.id == id }?.state
            if let state = receipt.resultingState, told.map({ [.failed, .declined, .needsLook].contains($0) }) ?? true {
                noteAddition(
                    AllstarrAdditionUpdate(
                        id: id, itemId: receipt.itemId ?? itemId, state: state, libraryItemId: receipt.libraryItemId,
                        reason: receipt.reason, steps: AllstarrAdditionSteps(title: title, unit: receipt.unit ?? unit)
                    ))
            }
            if let state = receipt.resultingState {
                updateLibrary(
                    itemId: receipt.itemId ?? itemId, entryId: id,
                    kind: receipt.kind ?? .addition, state: state, progress: receipt.progress,
                    libraryItemId: receipt.libraryItemId, reason: receipt.reason
                )
            }
        } else if let state = receipt.resultingState {
            setLibraryState(
                AllstarrLibraryState(state: state, reason: receipt.reason, progress: receipt.progress), for: itemId)
        }
        if let note = note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty,
            var value = libraryStates[itemId]
        {
            value.note = note
            setLibraryState(value, for: itemId)
        }
        persistLibraryState()
        // The list gains the new row, with its title and artist, from allstarr itself.
        Task { [weak self] in await self?.refreshLibraryAdditions() }
        return receipt
    }

    /// Cancels an add on its way or a request still waiting. Its item, and an album's songs not in yet, go back
    /// to having nothing asked, and the list loads again to show what allstarr kept.
    public func cancelLibraryAddition(_ addition: AllstarrLibraryAddition) async throws {
        await libraryRestorationTask?.value
        guard let service, service.supports(.libraryAdditions) else { return }
        let version = generation
        let receipt: AllstarrLibraryAdditionReceipt
        do {
            receipt = try await libraryAdditionRoutes(service).cancel(id: addition.id)
        } catch AllstarrServiceError.notFound {
            if generation == version { await refreshLibraryAdditions() }
            throw AllstarrServiceError.notFound
        }
        guard generation == version else { return }
        guard let state = receipt.resultingState else {
            Task { [weak self] in await self?.refreshLibraryAdditions() }
            return
        }
        rememberLibraryItems(addition.itemIds + receipt.itemIds, entryId: addition.id)
        updateLibrary(
            itemId: receipt.itemId ?? addition.itemId, entryId: addition.id, kind: addition.kind,
            state: state, progress: receipt.progress,
            libraryItemId: receipt.libraryItemId, reason: receipt.reason
        )
        if state == .notAdded {
            // Its notice said "Adding" until it timed out.
            if additionUpdates.contains(where: { $0.id == addition.id }) {
                noteAddition(
                    AllstarrAdditionUpdate(
                        id: addition.id, itemId: addition.itemId, state: .notAdded,
                        steps: AllstarrAdditionSteps(title: addition.title, unit: addition.unit)))
            }
            libraryAdditions?.removeAll { $0.id == addition.id }
            for song in addition.songs {
                guard var value = libraryStates[song.itemId], value.state != .added, value.state != .inLibrary,
                    value.state != .needsLook
                else { continue }
                value.state = .notAdded
                value.progress = nil
                value.additionId = nil
                value.requestId = nil
                setLibraryState(value, for: song.itemId)
            }
        }
        persistLibraryState()
        Task { [weak self] in await self?.refreshLibraryAdditions() }
    }

    /// Takes in a fresh list: newest first for the page, and every item in it gets its listed state. Where an
    /// item appears more than once (a declined request, then a new one), the newest row wins. Without dates the
    /// server's order is taken as newest first. An item an earlier list had but this one doesn't, cancelled on
    /// another device say, loses a waiting, failed or declined state; one that's in the library stays in, since
    /// allstarr may stop listing finished adds.
    func applyLibraryAdditions(_ additions: [AllstarrLibraryAddition], preserving changedJobs: [String: String] = [:]) {
        func newestFirst(_ additions: [AllstarrLibraryAddition]) -> [AllstarrLibraryAddition] {
            additions.enumerated().sorted { first, second in
                switch (first.element.createdAt, second.element.createdAt) {
                case (let a?, let b?) where a != b: return a > b
                case (_?, nil): return true
                case (nil, _?): return false
                default: return first.offset < second.offset
                }
            }.map(\.element)
        }
        var seen: Set<String> = []
        let unique = additions.filter { seen.insert($0.id).inserted }
        let changedItems = Set(changedJobs.keys)
        // A list started before an event may still describe its old state. Preserve that item's status in
        // its own job while accepting fresh metadata and the other items' listed states.
        let previous = libraryAdditions ?? []
        var reconciled = unique.compactMap { listed -> AllstarrLibraryAddition? in
            var addition = listed
            let old = previous.first { $0.id == addition.id }
            if addition.kind == .request || old?.kind == .request || libraryRequestIds.contains(addition.id) {
                addition.kind = .request
                libraryRequestIds.insert(addition.id)
            }
            addition.requestedItemId = addition.requestedItemId ?? old?.requestedItemId
            // An event names the item by the id the add was asked with, which a row lists among its aliases.
            if let changed = addition.itemIds.first(where: changedItems.contains) {
                if let old {
                    addition.state = old.state
                    addition.progress = old.progress
                    addition.libraryItemId = old.libraryItemId
                    addition.reason = old.reason
                } else if changedJobs[changed] == addition.id, let value = libraryStates[changed] {
                    addition.state = value.state
                    addition.progress = value.progress
                    addition.libraryItemId = value.libraryItemId
                    addition.reason = value.reason
                } else {
                    return nil
                }
            }
            addition.songs = addition.songs.compactMap { song in
                guard changedItems.contains(song.itemId) else { return song }
                if let oldSong = old?.songs.first(where: { $0.itemId == song.itemId }) { return oldSong }
                guard changedJobs[song.itemId] == addition.id, let value = libraryStates[song.itemId] else {
                    return nil
                }
                return .init(
                    itemId: song.itemId, state: value.state, libraryItemId: value.libraryItemId, reason: value.reason)
            }
            let songIds = Set(addition.songs.map(\.itemId))
            addition.songs += (old?.songs ?? []).filter {
                changedItems.contains($0.itemId) && !songIds.contains($0.itemId)
            }
            return addition
        }
        let reconciledIds = Set(reconciled.map(\.id))
        reconciled += previous.filter { addition in
            !reconciledIds.contains(addition.id)
                && (addition.itemIds.contains(where: changedItems.contains)
                    || addition.songs.contains { changedItems.contains($0.itemId) })
        }
        let ordered = newestFirst(reconciled)

        var listed: Set<String> = []
        var states: [String: AllstarrLibraryState] = [:]
        // Oldest first, so a newer row for the same item wins.
        for addition in ordered.reversed() {
            rememberLibraryItems(addition.itemIds, entryId: addition.id)
            for itemId in libraryAdditionItems[addition.id] ?? [addition.itemId] {
                listed.insert(itemId)
                var value = states[itemId] ?? libraryStates[itemId] ?? AllstarrLibraryState(state: addition.state)
                value.state = addition.state
                value.progress = addition.state == .adding ? addition.progress : nil
                value.reason = addition.reason
                if let note = addition.note { value.note = note }
                value.additionId = addition.kind == .addition && addition.state != .notAdded ? addition.id : nil
                value.requestId = addition.kind == .request && addition.state != .notAdded ? addition.id : nil
                if let libraryItemId = addition.libraryItemId { value.libraryItemId = libraryItemId }
                states[itemId] = value
            }
            for song in addition.songs {
                listed.insert(song.itemId)
                var songValue =
                    states[song.itemId] ?? libraryStates[song.itemId] ?? AllstarrLibraryState(state: song.state)
                songValue.state = song.state
                songValue.progress = nil
                songValue.reason = song.reason
                if let libraryItemId = song.libraryItemId { songValue.libraryItemId = libraryItemId }
                states[song.itemId] = songValue
            }
        }
        for (itemId, value) in states where !changedItems.contains(itemId) {
            setLibraryState(value, for: itemId)
            if let libraryItemId = value.libraryItemId { recordLibraryItem(itemId, becomes: libraryItemId) }
        }
        let sending = Set(librarySending.map(\.itemId))
        for itemId in listedLibraryIds.subtracting(listed).subtracting(changedItems) where !sending.contains(itemId) {
            guard let state = libraryStates[itemId]?.state,
                state != .added, state != .inLibrary, state != .needsLook
            else { continue }
            setLibraryState(nil, for: itemId)
        }
        listedLibraryIds = listed.union(changedItems)
        libraryAdditions = newestFirst(reconciled)
        libraryAdditionsFailed = false
        followListedAdditions(reconciled, except: changedItems)
        persistLibraryState()
    }

    private func libraryAdditionRoutes(_ service: AllstarrService) -> AllstarrLibraryAdditions {
        AllstarrLibraryAdditions(connection: service.connection, session: librarySession)
    }

    /// Loads the adds and requests once per account while Songbird is in the foreground, so a song asked for
    /// yesterday shows as requested. A reconnect that may have missed events, or a failed load, loads again.
    private func loadLibraryAdditionsIfNeeded() {
        guard active, !libraryAdditionsRequested, service?.supports(.libraryAdditions) == true else { return }
        libraryAdditionsRequested = true
        Task { [weak self] in await self?.refreshLibraryAdditions() }
    }

    /// Moves an item's state on from an event and, when the list is loaded, its row too. Returns whether the
    /// item has just arrived in the library.
    @discardableResult
    private func updateLibrary(
        itemId: String, entryId: String, kind: AllstarrLibraryAddition.Kind, state: AllstarrLibraryState.State,
        progress: Double? = nil, libraryItemId: String? = nil, reason: String? = nil
    ) -> Bool {
        let listed = libraryAdditions?.first { $0.id == entryId }
        let isSong = listed.map { $0.itemId != itemId && libraryAdditionIds[itemId] != entryId } ?? false
        if !isSong { rememberLibraryItems([itemId], entryId: entryId) }
        if kind == .request { libraryRequestIds.insert(entryId) }
        let kind: AllstarrLibraryAddition.Kind = libraryRequestIds.contains(entryId) ? .request : kind
        let previous = libraryStates[itemId]
        let itemIds: Set<String> = isSong ? [itemId] : libraryAdditionItems[entryId] ?? [itemId]
        for id in itemIds {
            listedLibraryIds.insert(id)
            if isLoadingLibraryAdditions { libraryAdditionsChangedJobs[id] = entryId }
            var value = libraryStates[id] ?? AllstarrLibraryState(state: state)
            value.state = state
            value.progress = state == .adding ? progress : nil
            value.reason = reason
            value.additionId = kind == .addition && state != .notAdded ? entryId : nil
            value.requestId = kind == .request && state != .notAdded ? entryId : nil
            if let libraryItemId { value.libraryItemId = libraryItemId }
            setLibraryState(value, for: id)
            if let libraryItemId { recordLibraryItem(id, becomes: libraryItemId) }
        }
        updateListedAddition(
            entryId: entryId, itemId: itemId, kind: kind, state: state, progress: libraryStates[itemId]?.progress,
            libraryItemId: libraryItemId, reason: reason
        )
        persistLibraryState()
        return state == .added && previous?.state != .added
    }

    /// Keeps a loaded row in step with the event while its debounced list refresh is pending.
    private func updateListedAddition(
        entryId: String, itemId: String, kind: AllstarrLibraryAddition.Kind,
        state: AllstarrLibraryState.State, progress: Double?,
        libraryItemId: String?, reason: String?
    ) {
        guard var additions = libraryAdditions,
            let index = additions.firstIndex(where: { $0.id == entryId })
        else { return }
        if additions[index].itemId == itemId || libraryAdditionIds[itemId] == entryId {
            additions[index].kind = kind
            additions[index].state = state
            additions[index].progress = progress
            if let libraryItemId { additions[index].libraryItemId = libraryItemId }
            additions[index].reason = reason
        } else if let song = additions[index].songs.firstIndex(where: { $0.itemId == itemId }) {
            additions[index].songs[song].state = state
            if let libraryItemId { additions[index].songs[song].libraryItemId = libraryItemId }
            if let reason { additions[index].songs[song].reason = reason }
        } else {
            // One of an album add's songs the list didn't name yet.
            additions[index].songs.append(
                .init(itemId: itemId, state: state, libraryItemId: libraryItemId, reason: reason))
        }
        libraryAdditions = additions
    }

    /// Coalesces allstarr's refresh hints while applying every event's state immediately.
    private func scheduleLibraryListRefresh() {
        guard libraryListRefreshTask == nil else { return }
        let version = generation
        libraryListRefreshTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard let self, self.generation == version else { return }
            self.libraryListRefreshTask = nil
            await self.refreshLibraryAdditions()
        }
    }

    /// allstarr's refusal codes mean the item can't be added at all, so its menus stop offering to.
    private func noteLibraryRefusal(_ error: any Error, for itemId: String) {
        guard case .server(_, let code?, _)? = error as? AllstarrServiceError,
            ["noSource", "notPermitted"].contains(code)
        else { return }
        var value = libraryStates[itemId] ?? AllstarrLibraryState(state: .notAdded)
        value.allowed = .notAllowed
        value.reason = code
        setLibraryState(value, for: itemId)
        persistLibraryState()
    }

    /// Stores an item's state, or clears it, telling only that item's readers.
    private func setLibraryState(_ value: AllstarrLibraryState?, for itemId: String) {
        if libraryRestorationTask != nil { libraryRestorationChangedIds.insert(itemId) }
        guard libraryStates[itemId] != value else { return }
        libraryStates[itemId] = value
        publish(itemId)
    }

    private func rememberLibraryItems(_ itemIds: [String], entryId: String) {
        for itemId in itemIds where !itemId.isEmpty {
            if let previous = libraryAdditionIds[itemId], previous != entryId {
                libraryAdditionItems[previous]?.remove(itemId)
            }
            libraryAdditionIds[itemId] = entryId
            libraryAdditionItems[entryId, default: []].insert(itemId)
        }
    }

    private func restoreLibraryState() {
        guard let accountId, isEnabled else { return }
        let version = generation
        let previous = libraryPersistenceTask
        let cache = libraryCache
        libraryRestorationTask = Task { [weak self] in
            await previous?.value
            let snapshot = await cache.load(LibrarySnapshot.self, accountID: accountId, key: "library-additions")
            guard let self, self.generation == version, !Task.isCancelled else { return }
            let changedIds = self.libraryRestorationChangedIds
            self.libraryRestorationTask = nil
            self.libraryRestorationChangedIds = []
            guard let snapshot else { return }
            for (itemId, entryId) in snapshot.additionIds where self.libraryAdditionIds[itemId] == nil {
                self.rememberLibraryItems([itemId], entryId: entryId)
            }
            self.libraryRequestIds.formUnion(snapshot.requestIds)
            for (itemId, value) in snapshot.states where !changedIds.contains(itemId) {
                self.setLibraryState(value, for: itemId)
                self.listedLibraryIds.insert(itemId)
                if let libraryItemId = value.libraryItemId { self.recordLibraryItem(itemId, becomes: libraryItemId) }
            }
            // Events can arrive while disk is loading, before the saved tapped ids are known.
            for itemId in changedIds {
                guard let entryId = self.libraryAdditionIds[itemId] else { continue }
                let value = self.libraryStates[itemId]
                for alias in self.libraryAdditionItems[entryId] ?? [] where !changedIds.contains(alias) {
                    self.setLibraryState(value, for: alias)
                    self.listedLibraryIds.insert(alias)
                    if let libraryItemId = value?.libraryItemId {
                        self.recordLibraryItem(alias, becomes: libraryItemId)
                    }
                }
            }
            for (itemId, entryId) in self.libraryAdditionIds where self.libraryRequestIds.contains(entryId) {
                guard var value = self.libraryStates[itemId], value.additionId == entryId else { continue }
                value.additionId = nil
                value.requestId = value.state == .notAdded ? nil : entryId
                self.setLibraryState(value, for: itemId)
            }
            self.libraryAdditions = self.libraryAdditions?.map { addition in
                var value = addition
                if self.libraryRequestIds.contains(value.id) { value.kind = .request }
                return value
            }
            self.persistLibraryState()
        }
    }

    private func persistLibraryState() {
        guard let accountId, isEnabled else { return }
        let snapshot = LibrarySnapshot(
            states: libraryStates, additionIds: libraryAdditionIds, requestIds: libraryRequestIds)
        let previous = libraryPersistenceTask
        let restoration = libraryRestorationTask
        let cache = libraryCache
        // Serialize writes so an older event cannot overwrite a newer state on disk.
        libraryPersistenceTask = Task {
            await previous?.value
            await restoration?.value
            try? await cache.save(snapshot, accountID: accountId, key: "library-additions")
        }
    }

    /// Remembers the library id a streaming song or album became. The queue follows it (MainView's
    /// `LibraryCopySwap`); downloads, the lyrics caches and this store's facts still know the item by its `ext-` id,
    /// which allstarr keeps playing from the library file, until they move too.
    private func recordLibraryItem(_ itemId: String, becomes libraryItemId: String) {
        guard !libraryItemId.isEmpty, itemId != libraryItemId, libraryItemIds[itemId] != libraryItemId else { return }
        libraryItemIds[itemId] = libraryItemId
    }
}

private struct LibrarySnapshot: Codable, Sendable {
    var states: [String: AllstarrLibraryState]
    var additionIds: [String: String]
    var requestIds: Set<String>
}

extension ItemFacts {
    /// A service's song the server hasn't matched to a recording, or not yet, or whose recording it knows there alone.
    var isUnmatched: Bool { isExternal && (canonicalRecordingId == nil || isOnlyAtProvider) }
    /// How long that stays believed.
    static let unmatchedLifetime = Duration.seconds(30)
}

/// One song's observed values, so a write for one song never redraws another song's rows.
@MainActor
@Observable
private final class ItemFactsEntry {
    private(set) var facts: ItemFacts?
    private(set) var favorite: Bool?
    private(set) var match: AllstarrMatch?
    private(set) var sources: AllstarrLyricsSources?
    private(set) var library: AllstarrLibraryState?
    private(set) var isJoined = false
    @ObservationIgnored var lastRead: UInt64 = 0

    func update(
        facts: ItemFacts?, favorite: Bool?, match: AllstarrMatch?, sources: AllstarrLyricsSources?,
        library: AllstarrLibraryState?, isJoined: Bool
    ) {
        if self.isJoined != isJoined { self.isJoined = isJoined }
        if self.facts != facts { self.facts = facts }
        if self.favorite != favorite { self.favorite = favorite }
        if self.match != match { self.match = match }
        if self.sources != sources { self.sources = sources }
        if self.library != library { self.library = library }
    }

    /// Tells this entry's readers to read again; the store has stopped updating it.
    func retire() {
        withMutation(keyPath: \.facts) {}
        withMutation(keyPath: \.favorite) {}
        withMutation(keyPath: \.match) {}
        withMutation(keyPath: \.sources) {}
        withMutation(keyPath: \.library) {}
        withMutation(keyPath: \.isJoined) {}
    }
}
