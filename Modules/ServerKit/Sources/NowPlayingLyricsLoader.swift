import Foundation
import LyricsKit
import Observation
import SongbirdModels

/// The song, effective selection and cache revisions displayed by Now Playing.
public struct NowPlayingLyricsRequest: Hashable {
    /// The current song, or nil when playback has no song.
    public let itemId: String?
    /// The account and connection snapshot, without authentication headers.
    public let source: ItemFactsConnectionID
    /// Whether the server supports the rich lyrics route.
    public let allstarrRich: Bool
    /// The effective lyrics version, if supplemental facts have arrived.
    public let selection: AllstarrLyricsChosen?
    /// The account-scoped facts generation.
    public let generation: UUID?
    /// The prefetcher's content invalidation revision.
    public let revision: UUID?
    /// Whether policy prevents network requests.
    public let isOffline: Bool
    /// Whether cached lyrics accompany a complete local audio file.
    public let isDownloaded: Bool

    /// Captures the inputs that can replace or refresh visible lyrics.
    public init(
        itemId: String?, source: ItemFactsConnectionID, allstarrRich: Bool,
        selection: AllstarrLyricsChosen? = nil, generation: UUID? = nil,
        revision: UUID? = nil, isOffline: Bool = false, isDownloaded: Bool = false
    ) {
        self.itemId = itemId
        self.source = source
        self.allstarrRich = allstarrRich
        self.selection = selection
        self.generation = generation
        self.revision = revision
        self.isOffline = isOffline
        self.isDownloaded = isDownloaded
    }
}

/// Keeps lyrics visible through selection changes and server invalidation.
@MainActor
@Observable
public final class NowPlayingLyricsLoader {
    /// The visible result and whether it is waiting for a replacement.
    public enum State: Equatable, Sendable {
        /// There is no current song.
        case idle
        /// The current song has no lyrics to display yet.
        case loading
        /// Lyrics stay visible while a replacement is fetched.
        case showing(Lyrics, refreshing: Bool)
        /// The lookup finished without lyrics.
        case none
        /// There is no connection to look lyrics up with yet: the device is offline, or the server didn't answer.
        /// The lookup tries again by itself while the song is current, and again when the device comes back online.
        case waiting
        /// The server answered with an error before any lyrics could be displayed.
        case failed
    }

    /// The current presentation; only changing songs clears displayed lyrics.
    public private(set) var state: State = .idle
    @ObservationIgnored private var request: NowPlayingLyricsRequest?
    @ObservationIgnored private var loadId = UUID()
    @ObservationIgnored private(set) var loadTask: Task<Void, Never>?
    /// The request the server lookup on its way was started for.
    @ObservationIgnored private var lookup: NowPlayingLyricsRequest?
    private let cached: @MainActor (NowPlayingLyricsRequest, LyricsPrefetcher?) -> LyricsCacheEntry?
    private let loader:
        @MainActor (NowPlayingLyricsRequest, JellyfinConnection, LyricsPrefetcher?) async throws -> Lyrics?
    /// The lyrics last shown for the request's song, kept on disk so they show at once after a relaunch.
    private let stored: (@MainActor (NowPlayingLyricsRequest) async -> Lyrics?)?
    /// How long a lookup without a connection waits before its next try, by the number of tries so far.
    private let retryDelay: @Sendable (Int) -> Duration
    /// Whether the phone has a network, so a server that doesn't answer isn't taken for being offline.
    private let isOnline: @Sendable () -> Bool
    private let store: @MainActor (Lyrics, NowPlayingLyricsRequest) async -> Void

    /// The song the current lyrics belong to.
    public var itemId: String? { request?.itemId }

    /// Whether the loader has caught up with this song. It is told about a new song by a task, a moment after the
    /// player has moved on, and until then its lyrics and state are still the last song's.
    public func follows(_ itemId: String?) -> Bool { request?.itemId == itemId }

    /// The lyrics currently available to readers, including during refreshes.
    public var lyrics: Lyrics? {
        if case .showing(let lyrics, _) = state { return lyrics }
        return nil
    }

    /// Whether an initial lookup or a refresh is in progress.
    public var isLoading: Bool {
        switch state {
        case .loading: true
        case .showing(_, let refreshing): refreshing
        default: false
        }
    }

    /// Uses the shared prefetch cache, falling back to a direct server lookup.
    public convenience init() {
        self.init(
            cached: { request, prefetcher in
                guard let itemId = request.itemId else { return nil }
                return prefetcher?.cachedLyrics(
                    itemId: itemId, allstarrRich: request.allstarrRich, selection: request.selection
                )
            },
            loader: { request, connection, prefetcher in
                guard let itemId = request.itemId else { return nil }
                if let prefetcher {
                    return try await prefetcher.lyrics(
                        itemId: itemId, allstarrRich: request.allstarrRich, selection: request.selection
                    )
                }
                if request.allstarrRich,
                    let snapshot = await AllstarrNowPlayingLoader.shared.snapshot(for: itemId, connection: connection),
                    request.selection == nil || request.selection == snapshot.sources?.chosen
                {
                    if let lyrics = snapshot.lyrics { return lyrics }
                    if snapshot.hasLyrics {
                        return try await connection.musicLibrary.lyrics(itemId: itemId, allstarrRich: false)
                    }
                }
                return try await connection.musicLibrary.lyrics(
                    itemId: itemId, allstarrRich: request.allstarrRich
                )
            },
            stored: { request in
                guard let accountId = request.source.accountId, let key = NowPlayingLyricsLoader.storedKey(request)
                else { return nil }
                if let saved = await ResponseCache.shared.load(Lyrics.self, accountID: accountId, key: key) {
                    return saved
                }
                // Failing the copy saved for this very choice: the one kept with the song's download, which is there
                // for a song that was never played while the server answered.
                guard let itemId = request.itemId else { return nil }
                return await DownloadedLyrics.lyrics(itemId: itemId, accountId: accountId)
            },
            store: { lyrics, request in
                guard let accountId = request.source.accountId, let key = NowPlayingLyricsLoader.storedKey(request)
                else { return }
                try? await ResponseCache.shared.save(lyrics, accountID: accountId, key: key)
                // A downloaded song's lyrics are also kept where iOS doesn't clear them, the newest shown each time.
                if request.isDownloaded, let itemId = request.itemId {
                    await DownloadedLyrics.keep(lyrics, itemId: itemId, accountId: accountId)
                }
            })
    }

    init(
        cached: @escaping @MainActor (NowPlayingLyricsRequest, LyricsPrefetcher?) -> LyricsCacheEntry? = { _, _ in nil
        },
        loader:
            @escaping @MainActor (NowPlayingLyricsRequest, JellyfinConnection, LyricsPrefetcher?) async throws ->
            Lyrics?,
        stored: (@MainActor (NowPlayingLyricsRequest) async -> Lyrics?)? = nil,
        store: @escaping @MainActor (Lyrics, NowPlayingLyricsRequest) async -> Void = { _, _ in },
        retryDelay: @escaping @Sendable (Int) -> Duration = NowPlayingLyricsLoader.retryDelay,
        isOnline: @escaping @Sendable () -> Bool = { NetworkMonitor.shared.isConnected }
    ) {
        self.isOnline = isOnline
        self.cached = cached
        self.loader = loader
        self.stored = stored
        self.store = store
        self.retryDelay = retryDelay
    }

    /// 5 s, 15 s, 30 s, then once a minute: a dead spot usually clears within a song, and each try is one request.
    public static let retryDelay: @Sendable (Int) -> Duration = { tries in
        [.seconds(5), .seconds(15), .seconds(30)].dropFirst(tries).first ?? .seconds(60)
    }

    /// One saved copy per song and lyrics choice.
    static func storedKey(_ request: NowPlayingLyricsRequest) -> String? {
        guard let itemId = request.itemId else { return nil }
        let choice = request.selection.map { "\($0.sourceId)|\($0.layer)" } ?? "-"
        return "now-playing-lyrics:\(itemId):\(request.allstarrRich):\(choice)"
    }

    isolated deinit {
        loadTask?.cancel()
    }

    /// Replaces an obsolete lookup without letting its cancellation change the new result.
    public func update(
        _ request: NowPlayingLyricsRequest, connection: JellyfinConnection?, prefetcher: LyricsPrefetcher? = nil
    ) {
        guard self.request != request else { return }
        // A lookup on its way keeps going when only the choice it couldn't know yet arrives, or when the cache
        // moved on without dropping it: its answer is current, and cancelling it would send the same request again.
        if let lookup, loadTask != nil, lookup.continues(into: request),
            prefetcher.map({ lookup.isLoading(in: $0) }) ?? true
        {
            self.request = request
            return
        }
        let changesSong =
            self.request?.itemId != request.itemId
            || self.request?.source.accountId != request.source.accountId
            || self.request?.source.address != request.source.address
            || self.request?.source.userId != request.source.userId
        loadTask?.cancel()
        loadTask = nil
        lookup = nil
        let id = UUID()
        loadId = id
        self.request = request
        if changesSong { state = .idle }
        guard request.itemId != nil else {
            state = .idle
            return
        }

        prefetcher?.use(accountId: request.source.accountId, connection: connection)
        let entry = cached(request, prefetcher)
        if let entry {
            finish(entry.lyrics)
            // Prefetched lyrics are saved too, so whichever song plays last is there on the next launch.
            if let saved = entry.lyrics, !saved.lines.isEmpty {
                Task { [store] in await store(saved, request) }
            }
            guard entry.needsRefresh, !(request.isDownloaded && entry.lyrics != nil) else { return }
        }
        // Without lyrics in memory (as after a relaunch), the copy saved last time shows while the server answers.
        let stored = entry == nil && lyrics == nil ? self.stored : nil
        guard !request.isOffline, let connection else {
            guard let stored else {
                if request.isOffline { waitForConnection() } else { fail() }
                return
            }
            state = .loading
            loadTask = Task { [weak self] in
                let saved = await stored(request)
                guard let self, self.loadId == id, !Task.isCancelled else { return }
                self.loadTask = nil
                if let saved {
                    self.finish(saved)
                } else if request.isOffline {
                    self.waitForConnection()
                } else {
                    self.fail()
                }
            }
            return
        }
        state = lyrics.map { .showing($0, refreshing: true) } ?? .loading
        lookup = request
        loadTask = Task { [weak self, loader, store] in
            defer {
                if let self, self.loadId == id {
                    self.loadTask = nil
                    self.lookup = nil
                }
            }
            if let stored, let saved = await stored(request) {
                guard let self, self.loadId == id, !Task.isCancelled else { return }
                if self.lyrics == nil { self.state = .showing(saved, refreshing: true) }
            }
            var tries = 0
            var invalidations = 0
            while true {
                do {
                    try Task.checkCancellation()
                    let loaded = try await loader(request, connection, prefetcher)
                    try Task.checkCancellation()
                    guard let self, self.loadId == id else { return }
                    // The choice may have become known while the lookup ran; the answer is that choice's lyrics.
                    let current = self.request ?? request
                    if current.selection != request.selection, let itemId = current.itemId {
                        prefetcher?.remember(
                            loaded, itemId: itemId, allstarrRich: current.allstarrRich, selection: current.selection
                        )
                    }
                    self.finish(loaded)
                    if let loaded, !loaded.lines.isEmpty { await store(loaded, current) }
                    return
                } catch {
                    guard let self, self.loadId == id, !Task.isCancelled else { return }
                    // Invalidation cancels the shared fetch, not this song's lookup task.
                    if error is CancellationError, invalidations == 0 {
                        invalidations += 1
                        continue
                    }
                    // Without a connection the lookup waits and tries again instead of ending on "Couldn't load"
                    // (in a dead spot the lyrics failed and never came back).
                    guard Self.isConnectionError(error) else {
                        self.fail()
                        return
                    }
                    // With a network the server was only slow or out of reach: "back online" would be wrong.
                    if self.isOnline() { self.keepTrying(after: tries) } else { self.waitForConnection() }
                    let delay = self.retryDelay(tries)
                    tries += 1
                    do { try await Task.sleep(for: delay) } catch { return }
                }
            }
        }
    }

    /// Shows lyrics the listener just chose for the song on screen, before the server confirms the choice; the
    /// next lookup for the new choice refreshes them in place.
    public func show(_ chosen: Lyrics, for itemId: String) {
        guard request?.itemId == itemId, !chosen.lines.isEmpty else { return }
        // A lookup on its way was asked for before this choice, so its answer no longer applies.
        loadTask?.cancel()
        loadTask = nil
        lookup = nil
        loadId = UUID()
        state = .showing(chosen, refreshing: false)
    }

    private func finish(_ loaded: Lyrics?) {
        let usable = loaded.flatMap { $0.lines.isEmpty ? nil : $0 }
        state = (usable ?? lyrics).map { .showing($0, refreshing: false) } ?? .none
    }

    private func fail() {
        state = lyrics.map { .showing($0, refreshing: false) } ?? .failed
    }

    /// The phone has a network but the server didn't answer: the dots stay through the first retry, then it says
    /// it couldn't load them, and the lookup keeps trying either way.
    private func keepTrying(after tries: Int) {
        if tries > 0 { fail() }
    }

    private func waitForConnection() {
        state = lyrics.map { .showing($0, refreshing: false) } ?? .waiting
    }

    /// Errors that mean the server couldn't be reached, rather than that it answered with an error.
    static func isConnectionError(_ error: any Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return [
            .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost,
            .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff, .callIsActive, .secureConnectionFailed,
        ].contains(error.code)
    }
}

extension NowPlayingLyricsRequest {
    /// Whether this request's lookup also answers `next`: the same song, source and route, where only the cache
    /// revision moved or the choice this lookup couldn't know yet arrived.
    fileprivate func continues(into next: NowPlayingLyricsRequest) -> Bool {
        itemId == next.itemId && source == next.source && allstarrRich == next.allstarrRich
            && generation == next.generation && isOffline == next.isOffline && isDownloaded == next.isDownloaded
            && (selection == nil || selection == next.selection)
    }

    /// Whether the prefetcher still has this request's lookup on its way; an invalidation drops it.
    @MainActor fileprivate func isLoading(in prefetcher: LyricsPrefetcher) -> Bool {
        guard let itemId else { return false }
        return prefetcher.isLoading(itemId: itemId, allstarrRich: allstarrRich, selection: selection)
    }
}
