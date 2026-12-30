import AVFAudio
import Foundation
import PlaybackEngine
import ServerKit
import SongbirdModels
import Synchronization

/// Keeps a finished stream in the song cache and reports that its song no longer needs the network.
private struct PlayerSongCaching: Sendable {
    let id = UUID()
    let cache: SongCache
    let key: SongCacheKey
    let container: String?
    let sessionId: String
    /// The library's length of the song, which the finished file must reach to be kept.
    let duration: TimeInterval?
    /// Kept with the file so On this iPhone can list the song.
    let track: PlayableTrack
}

private final class PlayerStreamPolicies: Sendable {
    struct Snapshot: Sendable {
        let policy: TransportSecurityPolicy
        let connection: MusicAccountConnection?
        var caching: PlayerSongCaching? = nil
        /// Where the song's first seconds, fetched ahead (`SongHeads`), wait for the first stream that opens it.
        var head: (store: SongHeadStore, key: SongCacheKey)? = nil
    }

    let values = Mutex<[StreamSource: Snapshot]>([:])
    let connection = Mutex<MusicAccountConnection?>(nil)
    let definiteSongFailures = Mutex<Set<String>>([])
    /// Streams the listener chose another source over. They play on until that one is ready, and are not to be kept.
    let superseded = Mutex<Set<UUID>>([])

    func reconnectRequest(_ request: URLRequest, original: MusicAccountConnection?) throws -> URLRequest {
        guard let original, let current = connection.withLock({ $0 }),
            current.userId == original.userId, current.deviceId == original.deviceId,
            current.jellyfin != nil && original.jellyfin != nil && current.authorization == original.authorization
                || current.subsonic != nil && original.subsonic != nil && original.credentialGeneration != nil,
            current.credentialGeneration == original.credentialGeneration,
            let url = request.url,
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let previous = URLComponents(url: original.baseURL, resolvingAgainstBaseURL: false),
            let replacement = URLComponents(url: current.baseURL, resolvingAgainstBaseURL: false),
            components.scheme == previous.scheme, components.host == previous.host,
            components.port == previous.port
        else { return request }
        let prefix = previous.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let basePath = prefix.isEmpty ? "" : "/" + prefix
        let route = original.subsonic == nil ? "/Audio/" : "/rest/"
        guard components.percentEncodedPath.hasPrefix(basePath + route) else { return request }
        let suffix = String(components.percentEncodedPath.dropFirst(basePath.count))
        let nextPrefix = replacement.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.scheme = replacement.scheme
        components.host = replacement.host
        components.port = replacement.port
        components.percentEncodedPath = (nextPrefix.isEmpty ? "" : "/" + nextPrefix) + suffix
        guard let updatedURL = components.url else { throw URLError(.badURL) }
        try current.securityPolicy.validate(updatedURL)
        var updated = request
        updated.url = updatedURL
        return updated
    }
}

@MainActor
final class PlayerStreamSession {
    let id = UUID().uuidString
    /// What the server knows this play by, in the stream's address and in the play reports. It is the session's own
    /// id unless the song was loaded again in the middle of a play (a weak line's smaller stream, a retry after
    /// the connection dropped): then it is carried over, so the server keeps one play and not a skip and a second.
    let playSessionId: String
    let track: PlayableTrack
    var method: MusicPlaybackMethod?
    var format: PlayerStreamFormat?
    var source: StreamSource?
    /// What the copy on this iPhone was found to hold.
    var sound: AudioQuality?
    var connection: MusicAccountConnection?
    var isResolving = false
    /// The song cache entry this play reads or fills.
    var cacheKey: SongCacheKey?
    /// The stream that fills it.
    fileprivate var caching: UUID?
    /// True once the song plays from a local file or its stream has finished downloading.
    var isFullyLoaded = false
    /// The engine already replaced a failed local copy with a fresh stream for this play.
    var discardedLocalCopy = false
    /// No copy on this iPhone is of the source this play is to have, so its first address is the server's.
    var streams = false

    init(track: PlayableTrack, playSessionId: String? = nil) {
        self.track = track
        self.playSessionId = playSessionId ?? id
    }
}

/// What a line that can't carry the chosen quality is asked for instead.
enum WeakLine: Int, Comparable, Sendable {
    /// Audio arrives, but slower than the song plays: 128 kbps.
    case slow
    /// Streams time out or stall: 64 kbps.
    case weak

    var quality: StreamingQuality {
        switch self {
        case .slow: .low
        case .weak: .smallest
        }
    }

    static func < (one: WeakLine, other: WeakLine) -> Bool { one.rawValue < other.rawValue }
}

// The engine retains this forwarding resolver while its account and quality snapshots change.
@MainActor
final class PlayerStreamResolver: StreamResolving, AlbumGainResolving, LocalCopyDiscarding {
    var onResolved: ((PlayerStreamSession) -> Void)?
    /// The server turned out to have another file for a song whose copy on this iPhone was just opened. The second
    /// argument says whether it was opened a moment ago, so that changing files now is hardly heard.
    var onReplacedCopy: ((_ itemId: String, _ justOpened: Bool) -> Void)?
    private(set) var current: PlayerStreamSession?
    private(set) var next: PlayerStreamSession?
    /// The playing song from the source the listener chose, while that opens and the song plays on as `current`. It
    /// takes the place of `current` when the song goes on from it, and leaves without a trace when it doesn't open.
    private(set) var chosen: PlayerStreamSession?
    private var connection: MusicAccountConnection?
    private var library: (any MusicLibraryClient)?
    private var settings = StreamingQualitySettings()
    /// Until when streams are asked small, because the line couldn't carry the quality the listener chose.
    private var weakLineUntil: ContinuousClock.Instant?
    /// How small, while they are.
    private var weakLine: WeakLine?
    /// How long one slow start or stall keeps streams small; each new one starts the time again.
    static let weakLineHold: Duration = .seconds(600)
    private let networkKind: @Sendable () -> NetworkKind
    private let sourceResolver: (any StreamResolving)?
    private var downloads: DownloadManager?
    private var downloadConfiguration: Task<UUID?, Never>?
    private var tracksPlaybackFailures = false
    private let streamPolicies = PlayerStreamPolicies()
    private var songCache: SongCache?
    private var prefetcher: SongPrefetcher?
    private var heads: SongHeads?
    private var copyChecks: KeptCopyChecks?
    /// The songs after the playing one, whose first seconds `heads` fetches.
    private var upcoming: [PlayableTrack] = []
    private var cacheActivity: Task<Void, Never>?
    /// Songs whose copies on this iPhone are on their way out, which stream until those have gone. One that comes later
    /// is a new one.
    private var streamsOnly: Set<String> = []
    /// Songs that have another recording on the server now, whose copies on this iPhone still have to go.
    private var outdated: Set<String> = []

    /// The running prefetch of the next song, which tests can await.
    var songPrefetch: Task<Void, Never>? { prefetcher?.task }

    /// The running fetches of upcoming songs' first seconds, which tests can await.
    var headFetches: Task<Void, Never>? { heads?.task }

    /// The latest change to the songs kept on this iPhone, which tests can await.
    var cacheChanges: Task<Void, Never>? { cacheActivity }

    /// The copies being compared with the server's files, which tests can await.
    var copyComparisons: [Task<Void, Never>] { copyChecks?.tasks ?? [] }

    /// The upcoming songs whose first seconds are in memory, for tests.
    var headKeys: Set<SongCacheKey> { heads?.keys ?? [] }

    init(networkKind: @escaping @Sendable () -> NetworkKind, downloads: DownloadManager? = nil) {
        self.networkKind = networkKind
        self.downloads = downloads
        sourceResolver = nil
    }

    init(resolver: any StreamResolving) {
        sourceResolver = resolver
        downloads = nil
        networkKind = { .wifi }
    }

    func enableDownloads() {
        if downloads == nil, sourceResolver == nil { downloads = .shared }
    }

    func enablePlaybackFailureTracking() {
        tracksPlaybackFailures = true
    }

    /// Keeps finished streams and prefetches the next song into the song cache, and the first seconds of the
    /// next two into memory (`SongHeads`).
    func enableSongCache(
        _ cache: SongCache = .shared, fetch: @escaping SongPrefetcher.Fetch = SongPrefetcher.download,
        headFetch: @escaping SongHeads.Fetch = SongHeads.download,
        headWait: @escaping SongHeads.Wait = { try await Task.sleep(for: $0) },
        fileLength: @escaping KeptCopyChecks.Length = KeptCopyChecks.askServer, defaults: UserDefaults = .standard
    ) {
        guard songCache == nil, sourceResolver == nil else { return }
        copyChecks = KeptCopyChecks(length: fileLength, defaults: defaults)
        songCache = cache
        prefetcher = SongPrefetcher(cache: cache, fetch: fetch)
        heads = SongHeads(cache: cache, fetch: headFetch, wait: headWait)
    }

    /// The songs after the playing one, in the order they'd play; the first two get their first seconds fetched.
    func setUpcoming(_ tracks: [PlayableTrack]) {
        let tracks = Array(tracks.prefix(2))
        guard tracks != upcoming else { return }
        upcoming = tracks
        headsDidChange()
    }

    func configure(connection: JellyfinConnection?, settings: StreamingQualitySettings) {
        configure(musicConnection: connection.map(MusicAccountConnection.init), settings: settings)
    }

    func configure(musicConnection connection: MusicAccountConnection?, settings: StreamingQualitySettings) {
        self.connection = connection
        streamPolicies.connection.withLock { $0 = connection }
        library = connection.map { $0.musicLibrary }
        self.settings = settings
        downloadConfiguration?.cancel()
        downloadConfiguration = Task { [downloads, songCache] in
            guard !Task.isCancelled else { return nil }
            let id = await downloads?.configure(musicConnection: connection)
            // Like downloads, an account that signed out leaves no cached songs behind.
            if let songCache, let accounts = await downloads?.savedAccountIds() {
                await songCache.retainAccounts(accounts)
            }
            return id
        }
    }

    func update(settings: StreamingQualitySettings) {
        self.settings = settings
    }

    /// `playSessionId` is the id of the play this load goes on with, when the song is loaded again mid-play.
    func prepare(_ track: PlayableTrack, next: PlayableTrack?, playSessionId: String? = nil) {
        current = PlayerStreamSession(track: track, playSessionId: playSessionId)
        chosen = nil
        self.next = next.map { PlayerStreamSession(track: $0) }
        songCacheDidChange()
        headsDidChange()
    }

    func setNext(_ track: PlayableTrack?) {
        guard next?.track != track else { return }
        next = track.map { PlayerStreamSession(track: $0) }
        songCacheDidChange()
    }

    func prepareSeek(next track: PlayableTrack?) {
        current?.isResolving = false
        next = track.map { PlayerStreamSession(track: $0) }
        songCacheDidChange()
    }

    func advance(to track: PlayableTrack) {
        current = next?.track.id == track.id ? next : PlayerStreamSession(track: track)
        chosen = nil
        next = nil
        songCacheDidChange()
        headsDidChange()
    }

    func clear() {
        current = nil
        chosen = nil
        next = nil
        upcoming = []
        streamPolicies.values.withLock { $0.removeAll() }
        streamPolicies.definiteSongFailures.withLock { $0.removeAll() }
        streamPolicies.superseded.withLock { $0.removeAll() }
        songCacheDidChange()
        headsDidChange()
    }

    func source(for track: PlayableTrack) async throws -> StreamSource {
        try Task.checkCancellation()
        let session: PlayerStreamSession
        if let current, current.track.id == track.id, !current.isResolving || next?.track.id != track.id {
            session = current
        } else if let next, next.track.id == track.id,
            !next.isResolving || (next.source != nil && current?.track.id != track.id)
        {
            // Also when the engine opens the prepared song again, after a failure or an output change: a session of its
            // own would leave the play reports and the quality label without the stream that plays.
            session = next
        } else {
            session = PlayerStreamSession(track: track)
        }
        return try await source(for: track, in: session)
    }

    private func source(for track: PlayableTrack, in session: PlayerStreamSession) async throws -> StreamSource {
        session.isResolving = true
        do {
            let source: StreamSource
            if let pinned = session.source, pinned.isLocalFile || !session.isFullyLoaded {
                source = pinned
            } else {
                // Not asked for yet, or all of it has arrived: then the copy on this iPhone plays from here on.
                let resolved = try await resolve(track, sessionId: session.playSessionId, streams: session.streams)
                try Task.checkCancellation()
                source = resolved.source
                session.streams = false
                session.source = source
                session.sound = resolved.sound
                session.connection = resolved.connection
                session.cacheKey = resolved.cacheKey
            }
            try Task.checkCancellation()
            switch source {
            case .transcode: session.method = .transcode
            case .file: session.method = .directPlay
            }
            session.format = PlayerStreamFormat(source: source, track: track, sound: session.sound)
            // What is said about the song is about what is heard: the chosen source is told of once it plays.
            if session !== chosen { onResolved?(session) }
            // Downloads and cached songs need no network from here on.
            if source.isLocalFile { songFinishedLoading(session) }
            let identified = tracksPlaybackFailures ? source.identifyingPlayerSession(session.id) : source
            // A song starting from the network takes its first seconds as its stream opens, if they were fetched ahead.
            let head: (store: SongHeadStore, key: SongCacheKey)? =
                switch source {
                case .file(let url, _, _) where !url.isFileURL:
                    heads.flatMap { heads in session.cacheKey.map { (heads.store, $0) } }
                default: nil
                }
            let caching =
                source.isLocalFile
                ? nil
                : songCache.flatMap { cache in
                    session.cacheKey.map {
                        PlayerSongCaching(
                            cache: cache, key: $0, container: source.container, sessionId: session.id,
                            duration: track.duration, track: track
                        )
                    }
                }
            session.caching = caching?.id
            streamPolicies.values.withLock { policies in
                if policies.count >= 256 { policies.removeAll() }
                policies[identified] = PlayerStreamPolicies.Snapshot(
                    policy: session.connection?.securityPolicy ?? TransportSecurityPolicy(),
                    connection: session.connection,
                    caching: caching,
                    head: head
                )
            }
            return identified
        } catch {
            if session === next, session.source == nil { session.isResolving = false }
            if tracksPlaybackFailures { throw PlayerStreamFailure(sessionId: session.id, underlying: error) }
            throw error
        }
    }

    /// Gives the songs kept from earlier plays back to a full iPhone.
    func makeRoom() async {
        await songCache?.removeAll()
    }

    /// Whether the song plays from the song cache or a download, which a stream could replace.
    func playsLocalCopy(of track: PlayableTrack) -> Bool {
        guard sourceResolver == nil,
            let session = [current, next].compactMap({ $0 }).first(where: { $0.track.id == track.id }),
            let source = session.source, source.isLocalFile,
            !streamPolicies.definiteSongFailures.withLock({ $0.contains(session.id) })
        else { return false }
        return session.cacheKey != nil || downloads != nil
    }

    /// Throws away the copy on this iPhone the song just played from, which came back empty, short
    /// or unplayable: a cached file leaves the song cache and a download downloads again. The song's
    /// next resolution streams it.
    func discardLocalCopy(of track: PlayableTrack) async {
        await discardFailedSource(of: track).value
    }

    /// Asks for the playing song again, in a session of its own, so that the one it plays from stays whole: its quality,
    /// its place in the song cache and whether all of it has arrived.
    func chosenSource(for track: PlayableTrack) async throws -> StreamSource {
        try Task.checkCancellation()
        guard let playing = current, playing.track.id == track.id else {
            await discardLocalCopy(of: track)
            return try await source(for: track)
        }
        supersede(chosen)
        let session = PlayerStreamSession(track: track, playSessionId: playing.playSessionId)
        session.discardedLocalCopy = playing.discardedLocalCopy || playing.source?.isLocalFile == true
        session.streams = true
        chosen = session
        heads?.discard(track.id)
        let discarded = discardCopies(of: track.id, played: playing.source, cacheKey: playing.cacheKey)
        supersede(playing)
        // The file it plays from is on its way out; a rebuilt output has to ask for the song again.
        if playing.source?.isLocalFile == true { playing.source = nil }
        songCacheDidChange()
        await discarded.value
        try Task.checkCancellation()
        return try await source(for: track, in: session)
    }

    func chosenSourceSettled(for track: PlayableTrack, isTaken: Bool) {
        guard let session = chosen, session.track.id == track.id else { return }
        chosen = nil
        if isTaken {
            // Opened anew before it had an address, the song asks for one itself.
            session.isResolving = session.source != nil
            current = session
            if session.source != nil { onResolved?(session) }
        } else {
            supersede(session)
        }
        songCacheDidChange()
    }

    /// The session's stream may play on, but what it brings is no longer to be kept: the listener chose another source.
    private func supersede(_ session: PlayerStreamSession?) {
        guard let caching = session?.caching else { return }
        streamPolicies.superseded.withLock { _ = $0.insert(caching) }
    }

    /// Captures the failed source before the controller clears its session for a fresh retry.
    func discardFailedSource(of track: PlayableTrack) -> Task<Void, Never> {
        let session = [current, next].compactMap { $0 }.first { $0.track.id == track.id }
        let source = session?.source
        let cacheKey = session?.cacheKey
        if let session {
            if source?.isLocalFile == true { session.discardedLocalCopy = true }
            session.source = nil
            session.cacheKey = nil
            session.isFullyLoaded = false
            supersede(session)
            session.caching = nil
            // The song's next address is this play's, also while the same song waits to be repeated after it.
            session.isResolving = false
        }
        streamsOnly.insert(track.id)
        let discarded = discardCopies(of: track.id, played: source, cacheKey: cacheKey)
        return Task {
            await discarded.value
            streamsOnly.remove(track.id)
        }
    }

    /// Removes the copy a song played from: the cached file, or the download, which comes again. Of a file the server has
    /// replaced nothing on this iPhone is of use, whichever copy was playing.
    private func discardCopies(
        of itemId: String, played source: StreamSource?, cacheKey: SongCacheKey?
    ) -> Task<Void, Never> {
        let isOutdated = outdated.remove(itemId) != nil
        return Task { [songCache, downloads, connection] in
            if isOutdated, let accountId = await downloads?.resolverAccountId(musicConnection: connection) {
                await self.dropCopies(of: itemId, accountId: accountId, downloads: downloads)
            } else if let cacheKey {
                await songCache?.discard(cacheKey)
            } else if source?.isLocalFile == true, let downloads,
                let accountId = await downloads.resolverAccountId(musicConnection: connection)
            {
                await downloads.discardBrokenDownload(accountId: accountId, itemId: itemId)
            }
        }
    }

    /// The listener picked another recording for a song, and the server plays that one under the same id. The copies
    /// on this iPhone hold the old one, and it played from them until they made room for others: cached files go, and
    /// a download comes again. A song that is playing keeps its file until another song plays.
    func recordingChanged(itemId: String) {
        outdated.insert(itemId)
        discardOutdatedCopies()
    }

    /// The song's next play streams, also when its old copies haven't left this iPhone by then.
    func streamsNext(itemId: String) {
        streamsOnly.insert(itemId)
    }

    private func discardOutdatedCopies() {
        let ids = outdated.filter { $0 != current?.track.id }
        guard !ids.isEmpty else { return }
        outdated.subtract(ids)
        for id in ids {
            heads?.discard(id)
            if prefetcher?.itemId == id { prefetcher?.stop() }
            if let next, next.track.id == id {
                self.next = PlayerStreamSession(track: next.track)
                // It may be asked for again before its old copies are gone.
                streamsOnly.insert(id)
            }
        }
        let previous = cacheActivity
        cacheActivity = Task { [downloads, connection] in
            defer { streamsOnly.subtract(ids) }
            await previous?.value
            guard let downloads, let accountId = await downloads.resolverAccountId(musicConnection: connection) else {
                return
            }
            for id in ids { await self.dropCopies(of: id, accountId: accountId, downloads: downloads) }
        }
    }

    /// Every quality of the song leaves this iPhone, since each was made of the old file, and a download comes again.
    /// `track` is what the server says of the new file, where that is known.
    private func dropCopies(
        of itemId: String, accountId: UUID, downloads: DownloadManager?, for track: PlayableTrack? = nil
    ) async {
        await songCache?.discard(accountId: accountId, itemId: itemId)
        await downloads?.replaceRecording(accountId: accountId, itemId: itemId, with: track)
        copyChecks?.didReplace(itemId)
    }

    func albumGain(for track: PlayableTrack) async throws -> Float? {
        if let gain = track.albumGain { return gain }
        if let resolver = sourceResolver as? any AlbumGainResolving {
            return try await resolver.albumGain(for: track)
        }
        let library = library
        let cachedOnly: Bool
        if let downloads, let accountId = await downloads.resolverAccountId(musicConnection: connection) {
            cachedOnly = await downloads.offlineForAccount(accountId)
        } else {
            cachedOnly = false
        }
        return try await library?.albumGain(for: track, cachedOnly: cachedOnly)
    }

    private struct LocalCopy {
        /// It plays as the whole song.
        let isWhole: Bool
        var sound: AudioQuality? = nil
    }

    /// What a copy on this iPhone holds, read off the main actor.
    private static func inspect(_ source: StreamSource, duration: TimeInterval?) async -> LocalCopy {
        guard case .file(let url, _, let container) = source, url.isFileURL else { return LocalCopy(isWhole: true) }
        return await Task.detached(priority: .userInitiated) {
            guard AudioFileCheck.holdsWholeSong(url, container: container, duration: duration) else {
                return LocalCopy(isWhole: false)
            }
            return LocalCopy(isWhole: true, sound: AudioFileCheck.quality(ofFileAt: url, container: container))
        }.value
    }

    private struct Resolution {
        let source: StreamSource
        let connection: MusicAccountConnection?
        var cacheKey: SongCacheKey? = nil
        var sound: AudioQuality? = nil
    }

    /// `streams` leaves the copies on this iPhone out.
    private func resolve(_ track: PlayableTrack, sessionId: String, streams: Bool) async throws -> Resolution {
        let connection = self.connection
        let settings = settingsForTheLine()
        let network = networkKind()
        var cacheAccount: UUID?
        let streams = streams || streamsOnly.contains(track.id)
        if let downloads, let accountId = await downloads.resolverAccountId(musicConnection: connection) {
            if !streams, let source = await downloads.localSource(accountId: accountId, itemId: track.id) {
                let copy = await Self.inspect(source, duration: track.duration)
                var isReplaced = false
                if copy.isWhole, await downloads.offlineReason(for: accountId) == nil,
                    let kept = await downloads.keptCopy(accountId: accountId, itemId: track.id)
                {
                    isReplaced = await self.isReplaced(track, copy: kept, connection: connection)
                }
                if copy.isWhole, !isReplaced {
                    try Task.checkCancellation()
                    return Resolution(source: source, connection: connection, sound: copy.sound)
                }
                // An empty or cut-off download, or one of a file the server has replaced, downloads again, and the
                // song streams meanwhile.
                if isReplaced {
                    await dropCopies(of: track.id, accountId: accountId, downloads: downloads, for: track)
                } else {
                    await downloads.discardBrokenDownload(accountId: accountId, itemId: track.id)
                }
            }
            if let reason = await downloads.offlineReason(for: accountId) {
                // With no way to the server, any cached quality of the song will do.
                if !streams, let cached = await songCache?.anySource(accountId: accountId, itemId: track.id) {
                    let copy = await Self.inspect(cached.source, duration: track.duration)
                    if copy.isWhole {
                        try Task.checkCancellation()
                        return Resolution(
                            source: cached.source, connection: connection, cacheKey: cached.key, sound: copy.sound)
                    }
                    await songCache?.discard(cached.key)
                }
                switch reason {
                case .chosen: throw DownloadPlaybackError.unavailableOffline
                case .disconnected: throw DownloadPlaybackError.noConnection
                }
            }
            cacheAccount = accountId
        }
        let source = try await networkSource(
            for: track, sessionId: sessionId, connection: connection, settings: settings, network: network
        )
        guard let songCache, let cacheAccount, !source.isLocalFile else {
            return Resolution(source: source, connection: connection)
        }
        let quality = network == .cellular ? settings.onCellular : settings.onWiFi
        let variant = SongCacheVariant(
            source: source, fallbackBitrate: connection?.subsonic != nil ? quality.bitrate ?? 320_000 : nil
        )
        let key = SongCacheKey(accountId: cacheAccount, itemId: track.id, variant: variant)
        if !streams, let cached = await songCache.source(for: key) {
            let copy = await Self.inspect(cached, duration: track.duration)
            if copy.isWhole {
                let kept = KeptCopy(
                    file: cached.url, isOriginal: variant == .original, details: await songCache.details(for: key))
                if await !isReplaced(track, copy: kept, connection: connection) {
                    try Task.checkCancellation()
                    return Resolution(source: cached, connection: connection, cacheKey: key, sound: copy.sound)
                }
                await dropCopies(of: track.id, accountId: cacheAccount, downloads: downloads, for: track)
            } else {
                // An empty or cut-off file leaves the cache, and the song streams and fills it again.
                await songCache.discard(key)
            }
        }
        // A prefetch still running gives way, so the song streams instead of waiting for the whole file.
        prefetcher?.yield(track.id)
        return Resolution(source: source, connection: connection, cacheKey: key)
    }

    /// A slower answer comes over a line that can't be trusted with the song a copy is playing well.
    private static let changesFilesWithin: Duration = .seconds(5)

    /// Whether the server has another file for the song than the one on this iPhone. Its details tell at once, and
    /// the server is asked before the old copy plays; with nothing against the copy it plays without waiting, and is
    /// compared meanwhile: another file takes its place as soon as the server names it.
    private func isReplaced(_ track: PlayableTrack, copy: KeptCopy, connection: MusicAccountConnection?) async -> Bool {
        // A streamed song's file comes from whichever service answers, each with its own.
        guard let copyChecks, let connection, !track.id.hasPrefix("ext-"), !track.id.hasPrefix("trk_"),
            !lineIsWeak(), !copyChecks.isSettled(track.id)
        else { return false }
        let differs = copy.details.map { KeptCopyChecks.differ($0, track, isOriginal: copy.isOriginal) } ?? false
        // A smaller file the server made has a length of its own, which tells nothing without other details.
        guard differs || copy.isOriginal else { return false }
        // Asking where the file is can take a server's answer of its own, so nothing here waits for it: a song on this
        // iPhone was silent for up to twenty seconds where the line had just gone.
        let server: KeptCopyChecks.Server = {
            try await connection.musicStreamResolver(
                settings: StreamingQualitySettings(onWiFi: .original, onCellular: .original), networkKind: { .wifi }
            ).source(for: track, startOffset: 0)
        }
        if differs {
            return await copyChecks.isReplaced(track.id, copy: copy, on: server, policy: connection.securityPolicy)
        }
        let opened = ContinuousClock.now
        copyChecks.check(track.id, copy: copy, on: server, policy: connection.securityPolicy) { [weak self] in
            guard let self else { return }
            guard let onReplacedCopy else { return recordingChanged(itemId: track.id) }
            onReplacedCopy(track.id, opened.duration(to: .now) < Self.changesFilesWithin)
        }
        return false
    }

    // MARK: Weak line

    /// The line can't carry the quality the listener chose: a stream timed out or stalled while the server was
    /// answering (`.weak`), or a song kept running out of audio while its stream was still coming (`.slow`). For
    /// the next ten minutes songs are asked smaller, at 64 kbps or at 128, and nothing is fetched ahead, so music
    /// plays on a line that could only fail or stutter at full quality.
    /// A line already noted keeps the lower of the two. Returns false when streams were that
    /// small already, so there is nothing lower to try.
    @discardableResult
    func noteWeakLine(_ level: WeakLine = .weak, now: ContinuousClock.Instant = .now) -> Bool {
        let wasWeak = lineIsWeak(now: now)
        let before = settingsForTheLine(now: now)
        weakLine = wasWeak ? max(weakLine ?? level, level) : level
        weakLineUntil = now + Self.weakLineHold
        if !wasWeak { prefetcher?.update(next: nil, playingIsLoaded: false) { _ in nil } }
        return settingsForTheLine(now: now) != before
    }

    func lineIsWeak(now: ContinuousClock.Instant = .now) -> Bool {
        guard let weakLineUntil else { return false }
        return now < weakLineUntil
    }

    /// The listener's qualities; in low data mode no better than that mode's own; no better than the line's while
    /// the line is weak.
    private func settingsForTheLine(now: ContinuousClock.Instant = .now) -> StreamingQualitySettings {
        Self.settings(
            settings, saver: DataSaver.isOn ? StreamingQuality(rawValue: DataSaver.quality) : nil,
            line: lineIsWeak(now: now) ? weakLine ?? .weak : nil
        )
    }

    /// `settings` held to low data mode's quality and to what a weak line carries, whichever is on.
    nonisolated static func settings(
        _ settings: StreamingQualitySettings, saver: StreamingQuality?, line: WeakLine?
    ) -> StreamingQualitySettings {
        let limits = [saver, line?.quality].compactMap { $0 }
        guard !limits.isEmpty else { return settings }
        var held = settings
        for limit in limits {
            held.onWiFi = smaller(held.onWiFi, limit)
            held.onCellular = smaller(held.onCellular, limit)
        }
        held.preferOriginalOnWiFi = false
        held.preferOriginalOnCellular = false
        return held
    }

    /// The one of two qualities that takes less data; the original file counts as the most.
    nonisolated static func smaller(_ one: StreamingQuality, _ other: StreamingQuality) -> StreamingQuality {
        (one.bitrate ?? .max) <= (other.bitrate ?? .max) ? one : other
    }

    private func networkSource(
        for track: PlayableTrack, sessionId: String, connection: MusicAccountConnection?,
        settings: StreamingQualitySettings, network: NetworkKind
    ) async throws -> StreamSource {
        let source: StreamSource
        if let sourceResolver {
            source = try await sourceResolver.source(for: track)
        } else if let connection {
            source = try await connection.musicStreamResolver(
                settings: settings, networkKind: { network },
                playSessionId: { sessionId }
            ).source(for: track, startOffset: 0)
        } else {
            throw URLError(.userAuthenticationRequired)
        }
        try Task.checkCancellation()
        if let connection, !source.isLocalFile { try connection.securityPolicy.validate(source.url) }
        return source
    }

    // MARK: Song cache

    // Mirrors the playing and next songs into the cache, and prefetches the next song once the
    // playing one no longer needs the network.
    private func songCacheDidChange() {
        discardOutdatedCopies()
        guard let songCache, let prefetcher else { return }
        let playing = current?.track.id
        let held = Set([current?.track.id, next?.track.id].compactMap { $0 })
        let previous = cacheActivity
        cacheActivity = Task {
            await previous?.value
            await songCache.setActive(playing: playing, held: held)
        }
        // A source that is opening for the playing song has the line to itself.
        let playingIsLoaded = current?.isFullyLoaded == true && chosen == nil
        prefetcher.update(next: next?.track, playingIsLoaded: playingIsLoaded) { [weak self] track in
            try await self?.prefetchRequest(for: track)
        }
    }

    // Keeps the first seconds of the upcoming songs, and of the one starting until its stream opens with them.
    private func headsDidChange() {
        heads?.update(upcoming: upcoming, playing: current?.track.id) { [weak self] track in
            try await self?.prefetchRequest(for: track)
        }
    }

    private func songFinishedLoading(_ session: PlayerStreamSession) {
        guard !session.isFullyLoaded else { return }
        session.isFullyLoaded = true
        songCacheDidChange()
    }

    /// All of a stream has arrived. A session given another stream since then still waits for that one.
    private func songFinishedLoading(sessionId: String, caching: UUID) {
        let isSuperseded = streamPolicies.superseded.withLock { $0.contains(caching) }
        for session in [current, chosen, next].compactMap({ $0 })
        where session.id == sessionId && (!isSuperseded || session.caching == caching) {
            songFinishedLoading(session)
        }
    }

    /// The next song at the quality it would stream at now, or nil when it's downloaded or offline.
    private func prefetchRequest(for track: PlayableTrack) async throws -> SongPrefetcher.Request? {
        let connection = self.connection
        let settings = settingsForTheLine()
        let network = networkKind()
        guard let downloads, let connection,
            let accountId = await downloads.resolverAccountId(musicConnection: connection)
        else { return nil }
        let downloaded = await downloads.localSource(accountId: accountId, itemId: track.id) != nil
        let offline = await downloads.offlineForAccount(accountId)
        // On a weak line the song that is playing needs all of it; the next one waits its turn.
        guard !downloaded, !offline, !lineIsWeak(), !DataSaver.isOn else { return nil }
        // Its own play session, so the server doesn't tie this download to the later play.
        let source = try await networkSource(
            for: track, sessionId: UUID().uuidString, connection: connection, settings: settings, network: network
        )
        guard !source.isLocalFile else { return nil }
        let quality = network == .cellular ? settings.onCellular : settings.onWiFi
        let variant = SongCacheVariant(
            source: source, fallbackBitrate: connection.subsonic != nil ? quality.bitrate ?? 320_000 : nil
        )
        return SongPrefetcher.Request(
            key: SongCacheKey(accountId: accountId, itemId: track.id, variant: variant),
            source: source, container: source.container, policy: connection.securityPolicy, duration: track.duration
        )
    }

    func sourceFactory(using sources: PCMSourceFactory = .downloadedFiles) -> PCMSourceFactory {
        let policies = streamPolicies
        // The engine's local-copy recovery must not retry a definite refusal or unsupported format.
        let factory = sources.trackingPlayerFailures { sessionId, error in
            guard PlaybackFailureCause(error) == .song, !PlaybackFailureCause.isDecodeFailure(error) else { return }
            policies.definiteSongFailures.withLock { _ = $0.insert(sessionId) }
        }
        let finished: @Sendable (PlayerSongCaching) -> Void = { [weak self] caching in
            guard let self else { return }
            Task { @MainActor in self.songFinishedLoading(sessionId: caching.sessionId, caching: caching.id) }
        }
        return PCMSourceFactory { source, startTime in
            let snapshot = policies.values.withLock { $0[source] }
            let policy = snapshot?.policy ?? TransportSecurityPolicy()
            let open = {
                try StreamCache.withTransportValidation({ try policy.validate($0) }) {
                    try StreamCache.withReconnectRequest({ request in
                        try policies.reconnectRequest(request, original: snapshot?.connection)
                    }) {
                        // A head belongs to the start of the song; a stream opened part way in doesn't need it.
                        try StreamCache.withHead(
                            startTime == 0 ? snapshot?.head.flatMap { $0.store.take($0.key) } : nil
                        ) {
                            try factory.open(source, startTime)
                        }
                    }
                }
            }
            guard let caching = snapshot?.caching else { return try open() }
            return try StreamCache.withCompletion(
                { file in
                    // The song has arrived, but not from where it is to come the next time.
                    if policies.superseded.withLock({ $0.contains(caching.id) }) { return finished(caching) }
                    // Linked before the stream can delete its file, and only when it plays as the whole song:
                    // a server can end a stream early without saying so. The song finishes loading either way.
                    let staged = file.flatMap { file in
                        SongPrefetcher.isComplete(file, container: caching.container, duration: caching.duration)
                            ? caching.cache.stage(file) : nil
                    }
                    Task {
                        if let staged {
                            await caching.cache.insert(
                                staged, for: caching.key, container: caching.container, track: caching.track)
                        }
                        finished(caching)
                    }
                }, operation: open)
        }
    }
}

enum DownloadPlaybackError: LocalizedError {
    /// The listener turned on Offline mode, so only downloaded songs play.
    case unavailableOffline
    /// The phone lost its connection or can't reach the server; the song waits for it.
    case noConnection

    var errorDescription: String? {
        switch self {
        case .unavailableOffline: "This song isn't downloaded. Connect to your server to play it."
        case .noConnection: "There's no connection. Try again once you're online."
        }
    }
}

extension AudioPlayer {
    // The concrete resolver selects the local-file factory for the app's player.
    convenience init(resolver: PlayerStreamResolver, settings: PlaybackSettings) {
        resolver.enableDownloads()
        resolver.enablePlaybackFailureTracking()
        resolver.enableSongCache()
        self.init(resolver: resolver as any StreamResolving, settings: settings, sources: resolver.sourceFactory())
    }
}

extension PCMSourceFactory {
    static let downloadedFiles = PCMSourceFactory { source, startTime in
        if case .file(let url, _, let container) = source, url.isFileURL {
            let bytes = try DownloadFileBytes(url: url)
            let decoder = try StreamDecoder(source: bytes, typeHint: StreamDecoder.typeHint(forContainer: container))
            if startTime > 0 {
                try decoder.seek(to: AVAudioFramePosition((startTime * decoder.processingFormat.sampleRate).rounded()))
            }
            return decoder
        }
        return try PCMSourceFactory.live.open(source, startTime)
    }
}

private final class DownloadFileBytes: ByteSource, Sendable {
    private let handle: Mutex<FileHandle>
    private let byteCount: Int64

    init(url: URL) throws {
        let file = try FileHandle(forReadingFrom: url)
        byteCount = Int64(try file.seekToEnd())
        handle = Mutex(file)
    }

    deinit { handle.withLock { try? $0.close() } }

    func length() throws -> Int64 { byteCount }

    func read(into buffer: UnsafeMutableRawPointer, offset: Int64, count: Int) throws -> Int {
        guard offset >= 0, count >= 0 else { throw URLError(.cannotDecodeContentData) }
        return try handle.withLock { file in
            try file.seek(toOffset: UInt64(offset))
            let data = try file.read(upToCount: count) ?? Data()
            data.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: data.count)
            return data.count
        }
    }
}
