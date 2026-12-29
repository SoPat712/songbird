import Foundation
import Network
import Observation
import Persistence
import PlaybackEngine
import ServerKit
import SongbirdModels

/// Owns this account's downloads, storage preferences and automatic offline state.
@MainActor
@Observable
public final class DownloadManager {
    /// The app's shared download queue and background session.
    public static let shared = DownloadManager()

    /// The account whose downloads are presented.
    public private(set) var accountId: UUID?
    /// Download preferences for the selected account.
    public private(set) var settings = DownloadSettings()
    /// Queued, active, completed and failed songs; use `state(for:)` for live progress.
    public private(set) var items: [DownloadItem] = []
    /// Completed songs, updated only when their metadata or membership changes.
    public private(set) var downloadedItems: [DownloadItem] = []
    /// Identifies changes to the completed-song list for cached offline browsing.
    public private(set) var downloadedItemsRevision = UUID()
    /// Albums, playlists and saved songs kept by the selected account.
    public private(set) var collections: [DownloadCollection] = []
    /// Current account usage, total usage and device capacity.
    public private(set) var storage = DownloadStorage()
    /// The server check starts unknown, independently of the download engine's connection setup.
    public private(set) var reachability = ReachabilityState()
    /// True only when offline was requested or a server check failed.
    /// Stored so every row reading it redraws only when it flips, not on each 30-second server check.
    public private(set) var isOffline = false
    /// Counts the phone's network changes (Wi-Fi, cellular, none), so the app can look among the account's addresses
    /// again: home and remote addresses answer on different networks.
    public private(set) var networkChanges = 0
    @ObservationIgnored private var networkRoute: NetworkRoute?
    /// Why queued songs aren't downloading right now, with the server in reach.
    public private(set) var hold: DownloadHold?
    /// A short explanation of the most recent download failure.
    public private(set) var lastError: String?
    /// An album or playlist whose songs couldn't be fetched to download them. Its menu has closed by then, so the
    /// app says so from the main screen; rows read `lastError` instead.
    public private(set) var collectionFailure: DownloadCollectionFailure?

    private var downloadedIds: Set<String> = []
    private var itemStates: [String: DownloadItemState] = [:]
    @ObservationIgnored private var itemsRevision: UUID?
    @ObservationIgnored private var completedRevision: UUID?
    @ObservationIgnored private var snapshotSequence: UInt64 = 0
    @ObservationIgnored private var collectionsRevision: UUID?
    @ObservationIgnored private let engine: DownloadEngine
    @ObservationIgnored private let reports: PendingReportQueue
    @ObservationIgnored private var connection: MusicAccountConnection?
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    /// Whether the app is off the screen, where nothing asks after a server that was there a moment ago.
    @ObservationIgnored public private(set) var isInBackground = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var activation = UUID()
    @ObservationIgnored private var desiredAccountId: UUID?
    @ObservationIgnored private var hasDesiredAccount = false
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var needsCollectionRefresh = false
    @ObservationIgnored private var backgroundCompletion: (@MainActor @Sendable () -> Void)?
    @ObservationIgnored private var finishedBackgroundEvents = false
    private let observesNetwork: Bool
    /// Whether this manager's Offline mode switch closes the app's network gate (`OfflineGate`). Only the app's own
    /// manager does: the gate is one for the whole process.
    private let closesOfflineGate: Bool

    private convenience init() {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Downloads", directoryHint: .isDirectory)
        self.init(
            directory: directory, database: { try AppDatabase.makeShared() }, closesOfflineGate: true,
            playsWhole: { AudioFileCheck.holdsWholeSong($0, container: $1, duration: $2) }
        )
    }

    init(
        directory: URL,
        database: @escaping @Sendable () throws -> AppDatabase,
        transport: (any DownloadTransport)? = nil,
        observesNetwork: Bool = true,
        retryInterval: TimeInterval = 2,
        progressInterval: Duration = .milliseconds(250),
        closesOfflineGate: Bool = false,
        playsWhole: @escaping @Sendable (URL, String?, TimeInterval?) -> Bool = { _, _, _ in true }
    ) {
        self.closesOfflineGate = closesOfflineGate
        engine = DownloadEngine(
            directory: directory, database: database, transport: transport,
            retryInterval: retryInterval, progressInterval: progressInterval, playsWhole: playsWhole
        )
        reports = PendingReportQueue(database: database)
        self.observesNetwork = observesNetwork
    }

    isolated deinit {
        monitor?.cancel()
        refreshTask?.cancel()
    }

    /// Reattaches the background session and restores persisted download state.
    public func start() async {
        guard !started else { return }
        started = true
        await engine.onBackgroundEvents { [weak self] in await self?.backgroundEventsDidFinish() }
        await engine.observe { [weak self] snapshot in await self?.apply(snapshot) }
        guard observesNetwork else { return }
        let monitor = NWPathMonitor()
        self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let route = NetworkRoute(path)
            Task { await self?.networkReported(route) }
        }
        monitor.start(queue: DispatchQueue(label: "me.joshpatra.songbird.download-network"))
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                await self?.refresh(refreshCollections: false, trustsRecentAnswer: true)
            }
        }
    }

    /// Off the screen the playing song's own reports, at least one a minute, stand in for the routine check. Coming
    /// back, the server is asked at once unless it answered just now.
    public func setInBackground(_ inBackground: Bool) {
        guard inBackground != isInBackground else { return }
        isInBackground = inBackground
        guard !inBackground, started, observesNetwork else { return }
        Task { await refresh(refreshCollections: false, trustsRecentAnswer: true) }
    }

    /// Restores authentication from the app's Keychain when the system wakes a background download.
    public func resumeBackgroundDownloads(deviceName: String, version: String) async {
        await start()
        let token = activation
        guard let (id, connection) = await engine.backgroundConnection(deviceName: deviceName, version: version) else {
            return
        }
        guard token == activation else { return }
        await activate(accountId: id, musicConnection: connection)
    }

    /// Switches presentation and preferences to an account without sharing its files.
    public func activate(accountId: UUID?, connection: JellyfinConnection?) async {
        await activate(accountId: accountId, musicConnection: connection.map(MusicAccountConnection.init))
    }

    /// Switches downloads to an account's native backend without sharing its files.
    public func activate(accountId: UUID?, musicConnection connection: MusicAccountConnection?) async {
        let token = UUID()
        activation = token
        desiredAccountId = accountId
        hasDesiredAccount = true
        let connectionChanged = self.accountId != accountId || self.connection?.baseURL != connection?.baseURL
        if connectionChanged { updateReachability { $0 = ReachabilityState() } }
        if self.accountId != accountId {
            items = []
            downloadedItems = []
            downloadedItemsRevision = UUID()
            downloadedIds = []
            itemStates = [:]
            itemsRevision = nil
            completedRevision = nil
            collectionsRevision = nil
            collections = []
            settings = DownloadSettings()
            updateOffline()
            if storage.accountBytes != 0 { storage.accountBytes = 0 }
        }
        self.accountId = accountId
        self.connection = connection
        await start()
        guard activation == token else { return }
        await engine.activate(accountId: accountId, musicConnection: connection)
        guard activation == token else { return }
        if let accountId, let connection {
            let online = !isOffline
            Task { await reports.configure(accountId: accountId, musicConnection: connection, online: online) }
        }
        // The address was just chosen by a check of its own, so an answer from it moments ago stands.
        if connectionChanged, observesNetwork {
            Task { await refresh(refreshCollections: true, trustsRecentAnswer: true) }
        }
    }

    func configure(connection: JellyfinConnection?) async -> UUID? {
        await configure(musicConnection: connection.map(MusicAccountConnection.init))
    }

    func configure(musicConnection connection: MusicAccountConnection?) async -> UUID? {
        let token = UUID()
        activation = token
        await start()
        guard activation == token else { return nil }
        if observesNetwork { await engine.pruneSignedOutAccounts() }
        guard activation == token else { return nil }
        let id = await engine.activatePersistedAccount(musicConnection: connection)
        guard activation == token else { return nil }
        if let id {
            if accountId != id || self.connection?.baseURL != connection?.baseURL {
                updateReachability { $0 = ReachabilityState() }
            }
            desiredAccountId = id
            hasDesiredAccount = true
            self.connection = connection
            await engine.republish()
            if let connection {
                let online = !isOffline
                Task { await reports.configure(accountId: id, musicConnection: connection, online: online) }
            }
            if observesNetwork { Task { await refresh(refreshCollections: true, trustsRecentAnswer: true) } }
        } else if connection == nil {
            desiredAccountId = nil
            hasDesiredAccount = true
            self.connection = nil
            await engine.activate(accountId: nil, connection: nil)
            Task { await reports.setOnline(false) }
        }
        return id
    }

    /// Saves this account's download preferences and applies its transfer policy.
    public func update(settings: DownloadSettings) async {
        guard let accountId else { return }
        let shouldRefresh = settings.automaticallyDownloadSavedSongs && !self.settings.automaticallyDownloadSavedSongs
        let returnsOnline = self.settings.offlineMode && !settings.offlineMode
        // Before the engine is asked, so nothing goes out between the flip of the switch and its saving.
        if closesOfflineGate { OfflineGate.setOfflineMode(settings.offlineMode, for: accountId) }
        await engine.update(settings: settings, for: accountId)
        await reports.setOnline(!isOffline)
        if shouldRefresh || returnsOnline { await refresh() }
    }

    /// Uses the account manager's completed launch probe without interpreting a missing address as offline.
    public func useReachability(_ phase: ServerReachability, accountId: UUID) {
        guard self.accountId == accountId, phase.isResolved else { return }
        updateReachability { $0.resolve(phase) }
    }

    /// Queues one song at `quality`, or at the account's download quality when none is chosen for this download.
    /// A song already queued or downloaded keeps the quality it has.
    public func download(_ track: PlayableTrack, quality: DownloadQuality? = nil) async {
        guard let accountId else { return }
        let collection = DownloadCollectionRecord(
            accountId: accountId, id: track.albumId ?? "song-\(track.id)",
            kind: track.albumId == nil ? "songs" : "album",
            title: track.album ?? track.title,
            subtitle: track.albumId == nil ? track.artist : "Album · \(track.artist)",
            artworkURL: track.artworkURL, itemIds: [track.id]
        )
        await engine.enqueue([track], collection: collection, quality: quality ?? settings.quality)
    }

    /// Every song of the listener's own library, read from the server a page at a time: what downloading the whole
    /// library would bring. Songs that only a service offers aren't part of it.
    public func librarySongs() async throws -> [PlayableTrack] {
        guard let accountId, let connection else { return [] }
        let library = connection.musicLibrary
        var songs: [PlayableTrack] = []
        var seen: Set<String> = []
        var offset = 0
        while true {
            let page = try await library.songs(startIndex: offset, limit: 200)
            try Task.checkCancellation()
            guard self.accountId == accountId else { throw CancellationError() }
            songs.append(contentsOf: page.songs.map(\.track).filter { seen.insert($0.id).inserted })
            offset += page.songs.count
            if page.songs.isEmpty || offset >= page.total { return songs }
        }
    }

    /// Queues `songs` album by album, the way single songs are kept, at `quality` or else the account's. A song
    /// already queued or downloaded keeps the copy it has.
    public func download(songs: [PlayableTrack], quality: DownloadQuality? = nil) async {
        guard let accountId else { return }
        var order: [String] = []
        var albums: [String: [PlayableTrack]] = [:]
        for track in songs {
            let key = track.albumId ?? "song-\(track.id)"
            if albums[key] == nil { order.append(key) }
            albums[key, default: []].append(track)
        }
        let quality = quality ?? settings.quality
        for (index, key) in order.enumerated() {
            guard self.accountId == accountId, let tracks = albums[key], let first = tracks.first else { continue }
            let collection = DownloadCollectionRecord(
                accountId: accountId, id: key, kind: first.albumId == nil ? "songs" : "album",
                title: first.album ?? first.title,
                subtitle: first.albumId == nil ? first.artist : "Album · \(AlbumCredit.artist(of: tracks))",
                artworkURL: first.artworkURL, itemIds: tracks.map(\.id)
            )
            await engine.enqueue(tracks, collection: collection, quality: quality, announces: index == order.count - 1)
        }
    }

    /// Downloads every song in a loaded album without refetching its track list, at `quality` when one is chosen for
    /// this download.
    public func download(album: AlbumDetail, quality: DownloadQuality? = nil) async {
        guard let accountId else { return }
        let collection = DownloadCollectionRecord(
            accountId: accountId, id: album.id, kind: "album", title: album.summary.title,
            subtitle: "Album · \(album.summary.artist)", artworkURL: album.summary.artworkURL,
            itemIds: album.tracks.map(\.id)
        )
        await engine.enqueue(album.tracks.map(\.track), collection: collection, quality: quality ?? settings.quality)
    }

    /// Fetches an album's songs and queues them for download, at `quality` when one is chosen for this download.
    public func download(album: AlbumSummary, quality: DownloadQuality? = nil) async {
        guard let accountId, let connection else { return }
        do {
            let detail = try await connection.musicLibrary.album(id: album.id)
            guard self.accountId == accountId else { return }
            await download(album: detail, quality: quality)
        } catch {
            guard self.accountId == accountId, !(error is CancellationError) else { return }
            lastError = String(localized: "This album couldn't be downloaded. Try again.")
            collectionFailure = DownloadCollectionFailure(title: album.title, kind: .album)
        }
    }

    /// Downloads a playlist and keeps new songs in it downloaded on subsequent refreshes. With `quality`, this
    /// playlist comes at that quality instead of the account's, and so do the songs added to it later.
    public func download(playlist: PlaylistDetail, quality: DownloadQuality? = nil) async {
        guard let accountId else { return }
        let collection = DownloadCollectionRecord(
            accountId: accountId, id: playlist.summary.id, kind: "playlist", title: playlist.summary.name,
            subtitle: DownloadEngine.playlistSubtitle(songCount: playlist.entries.count),
            artworkURL: playlist.summary.artworkURL,
            itemIds: playlist.entries.map(\.song.id)
        )
        await engine.enqueue(
            playlist.entries.map(\.song.track), collection: collection, quality: quality ?? settings.quality)
    }

    /// Fetches a playlist's complete track list before downloading it, at `quality` when one is chosen for this
    /// download.
    public func download(playlist: PlaylistSummary, quality: DownloadQuality? = nil) async {
        guard let accountId, let connection else { return }
        do {
            let detail = try await connection.musicLibrary.playlist(id: playlist.id)
            guard self.accountId == accountId else { return }
            await download(playlist: detail, quality: quality)
        } catch {
            guard self.accountId == accountId, !(error is CancellationError) else { return }
            lastError = String(localized: "This playlist couldn't be downloaded. Try again.")
            collectionFailure = DownloadCollectionFailure(title: playlist.name, kind: .playlist)
        }
    }

    /// Queues a newly saved song when automatic downloads are enabled for its account.
    public func savedSongChanged(_ track: PlayableTrack, isSaved: Bool, accountId: UUID) async {
        guard self.accountId == accountId, settings.automaticallyDownloadSavedSongs, isSaved else { return }
        await engine.enqueue(
            [track], collection: DownloadEngine.savedCollection(accountId: accountId, tracks: [track]),
            quality: settings.quality)
    }

    /// Tries every song that couldn't be downloaded again.
    public func retryFailed() async {
        guard let accountId else { return }
        await engine.retryFailed(accountId: accountId)
    }

    /// Removes a song's local file and its membership in downloaded collections.
    public func remove(_ track: PlayableTrack) async {
        guard let accountId else { return }
        await engine.removeSong(accountId: accountId, itemId: track.id)
    }

    /// Removes a collection, retaining files that belong to another downloaded collection. Removed favorites are no
    /// longer downloaded by themselves: the next look at them would have brought every one back.
    public func remove(_ collection: DownloadCollection) async {
        guard let accountId else { return }
        if collection.kind == .savedSongs { await stopDownloadingFavorites() }
        await engine.removeCollection(accountId: accountId, id: collection.itemId, kind: collection.kind.rawValue)
    }

    /// Removes an album's downloads, retaining songs kept by another downloaded collection.
    public func remove(albumId: String) async {
        guard let accountId else { return }
        await engine.removeCollection(accountId: accountId, id: albumId, kind: "album")
    }

    /// Stops keeping a playlist downloaded and removes its otherwise unreferenced files.
    public func remove(playlistId: String) async {
        guard let accountId else { return }
        await engine.removeCollection(accountId: accountId, id: playlistId, kind: "playlist")
    }

    /// Removes every download for the current account, and stops downloading its favorites by themselves.
    public func removeAll() async {
        guard let accountId else { return }
        await stopDownloadingFavorites()
        await engine.removeAll(accountId: accountId)
    }

    /// Turned off before the files go, so a look at the favorites already under way queues no more of them.
    private func stopDownloadingFavorites() async {
        guard settings.automaticallyDownloadSavedSongs else { return }
        var settings = settings
        settings.automaticallyDownloadSavedSongs = false
        await update(settings: settings)
    }

    /// What is kept besides the audio for the songs in the download list, of every account.
    public struct WantedExtras: Sendable {
        public var covers: Set<URL> = []
        public var songs: [UUID: Set<String>] = [:]
    }

    /// The covers and songs still wanted, or nil while the download list can't be read.
    public func wantedExtras() async -> WantedExtras? { await engine.wantedExtras() }

    /// The current account's state for a song, or nil when it has not been queued.
    public func state(for itemId: String) -> DownloadState? { itemStates[itemId]?.state }

    /// Whether a complete local file exists in the current account's download list.
    public func isDownloaded(_ itemId: String) -> Bool { downloadedIds.contains(itemId) }

    /// Whether the song can be played under the current offline policy.
    public func canPlay(_ itemId: String) -> Bool { !isOffline || isDownloaded(itemId) }

    /// A downloaded playlist that was just changed on this phone is followed at once. Otherwise it waits for the next
    /// look at every playlist, and a song added right before going offline wasn't there.
    public func playlistChanged(_ id: String) {
        guard !isOffline, let accountId, let connection,
            collections.contains(where: { $0.kind == .playlist && $0.itemId == id })
        else { return }
        let settings = settings
        Task {
            await engine.refreshCollections(
                accountId: accountId, musicConnection: connection, settings: settings, only: id)
        }
    }

    /// Rechecks the server, updates downloaded playlists and saved songs, and flushes reports.
    public func refresh() async {
        await refresh(refreshCollections: true)
    }

    /// `trustsRecentAnswer` lets another answer from the server in the last 25 s stand in for the check: the routine
    /// check every 30 s, and the ones when an account's address is set. A check after a failure (a song waiting for
    /// its connection, a pull, Retry) or after the network changed must ask, or an answer from just before the line
    /// dropped would hide the outage.
    private func refresh(refreshCollections: Bool, trustsRecentAnswer: Bool = false) async {
        guard !settings.offlineMode, let accountId, let connection else { return }
        if isRefreshing {
            needsCollectionRefresh = needsCollectionRefresh || refreshCollections
            return
        }
        isRefreshing = true
        defer {
            isRefreshing = false
            if needsCollectionRefresh {
                needsCollectionRefresh = false
                Task { await refresh() }
            }
        }
        let token = activation
        let wasOffline = isOffline
        let probeID = updateReachability { $0.beginChecking() }
        // A server that answered something else moments ago is there: asking it again only costs a round trip.
        // A cancelled check says nothing about the server; keep the current state.
        let answeredLately =
            trustsRecentAnswer
            && ServerAnswers.shared.answered(
                connection.baseURL, within: isInBackground ? Self.recentAnswerInBackground : Self.recentAnswer)
        var result = answeredLately ? true : await Self.canReach(connection)
        guard token == activation else { return }
        // One failed check on a phone on the move (a cell handoff, a dead spot) isn't an outage: ask once more
        // before treating a server that was answering as gone.
        if result == false, !wasOffline {
            try? await Task.sleep(for: .seconds(3))
            guard token == activation else { return }
            result = await Self.canReach(connection)
            guard token == activation else { return }
        }
        updateReachability { $0.complete(result, probeID: probeID) }
        guard let reachable = result else { return }
        await engine.setServerReachable(reachable, accountId: accountId)
        guard token == activation else { return }
        await reports.setOnline(reachable && !isOffline)
        guard token == activation else { return }
        if reachable, refreshCollections || wasOffline {
            await engine.refreshCollections(accountId: accountId, musicConnection: connection, settings: settings)
        }
    }

    /// Keeps the system's background wake completion until all download events are persisted.
    public func handleBackgroundEvents(identifier: String, completion: @escaping @MainActor @Sendable () -> Void) {
        guard identifier == BackgroundDownloadTransport.identifier else {
            completion()
            return
        }
        backgroundCompletion = completion
        Task {
            await start()
            if finishedBackgroundEvents { backgroundEventsDidFinish() }
        }
    }

    func localSource(accountId: UUID, itemId: String) async -> StreamSource? {
        await engine.localSource(accountId: accountId, itemId: itemId)
    }

    /// A downloaded song's file with what it was downloaded from.
    func keptCopy(accountId: UUID, itemId: String) async -> KeptCopy? {
        await engine.keptCopy(accountId: accountId, itemId: itemId)
    }

    /// A downloaded file that came back empty, short or unplayable downloads again.
    func discardBrokenDownload(accountId: UUID, itemId: String) async {
        await engine.discardBrokenFile(accountId: accountId, itemId: itemId)
    }

    /// A song whose recording was corrected on the server downloads again, also when it was still on its way.
    func replaceRecording(accountId: UUID, itemId: String, with track: PlayableTrack? = nil) async {
        await engine.replaceRecording(accountId: accountId, itemId: itemId, with: track)
    }

    func resolverAccountId(connection: JellyfinConnection?) async -> UUID? {
        await resolverAccountId(musicConnection: connection.map(MusicAccountConnection.init))
    }

    func resolverAccountId(musicConnection connection: MusicAccountConnection?) async -> UUID? {
        await engine.resolverAccountId(musicConnection: connection)
    }

    func offlineForAccount(_ id: UUID?) async -> Bool { await engine.isOfflineForAccount(id) }

    func offlineReason(for id: UUID?) async -> DownloadOfflineReason? { await engine.offlineReason(forAccount: id) }

    /// The accounts still signed in, or nil when they can't be read.
    func savedAccountIds() async -> Set<UUID>? { await engine.savedAccountIds() }

    func playbackReporter(accountId: UUID?, connection: JellyfinConnection) -> (any PlaybackReporting)? {
        playbackReporter(accountId: accountId, musicConnection: MusicAccountConnection(connection))
    }

    func playbackReporter(
        accountId: UUID?, musicConnection connection: MusicAccountConnection
    ) -> (any PlaybackReporting)? {
        accountId.map { DownloadPlaybackReporter(accountId: $0, musicConnection: connection, queue: reports) }
    }

    /// The reporter for an account whose server isn't known right now, as when the app was opened with no
    /// connection: it keeps each play on the phone, and they are sent once the server is found again.
    func playbackReporterKeepingPlays(accountId: UUID?) -> (any PlaybackReporting)? {
        accountId.map { DownloadPlaybackReporter(accountId: $0, musicConnection: nil, queue: reports) }
    }

    private func apply(_ snapshot: DownloadSnapshot) {
        guard snapshot.sequence > snapshotSequence else { return }
        snapshotSequence = snapshot.sequence
        guard !hasDesiredAccount || snapshot.accountId == desiredAccountId else {
            var device = storage
            device.totalBytes = snapshot.storage.totalBytes
            device.freeBytes = snapshot.storage.freeBytes
            device.capacityBytes = snapshot.storage.capacityBytes
            if storage != device { storage = device }
            return
        }
        let accountChanged = accountId != snapshot.accountId
        accountId = snapshot.accountId
        settings = snapshot.settings
        updateOffline()
        if closesOfflineGate, let accountId { OfflineGate.setOfflineMode(settings.offlineMode, for: accountId) }
        if accountChanged || itemsRevision != snapshot.itemsRevision {
            items = snapshot.items
            // A skipped publication needs a full restore instead of an incomplete delta.
            let replacesItems =
                accountChanged || itemsRevision == nil || itemsRevision != snapshot.previousItemsRevision
            // Every row reads these; they're assigned once, and only when membership changes.
            var states = replacesItems ? [:] : itemStates
            var downloaded = replacesItems ? [] : downloadedIds
            var statesChanged = replacesItems && !itemStates.isEmpty
            for id in snapshot.removedItemIds {
                if states.removeValue(forKey: id) != nil { statesChanged = true }
                downloaded.remove(id)
            }
            for item in replacesItems ? snapshot.items : snapshot.itemUpdates {
                if let value = states[item.id] {
                    if value.state != item.state { value.state = item.state }
                } else {
                    states[item.id] = DownloadItemState(state: item.state)
                    statesChanged = true
                }
                if item.isDownloaded { downloaded.insert(item.id) } else { downloaded.remove(item.id) }
            }
            if statesChanged { itemStates = states }
            if downloaded != downloadedIds { downloadedIds = downloaded }
            itemsRevision = snapshot.itemsRevision
        }
        if accountChanged || completedRevision != snapshot.downloadedItemsRevision {
            downloadedItems = snapshot.downloadedItems
            completedRevision = snapshot.downloadedItemsRevision
            downloadedItemsRevision = snapshot.downloadedItemsRevision
        }
        if accountChanged || collectionsRevision != snapshot.collectionsRevision {
            collections = snapshot.collections
            collectionsRevision = snapshot.collectionsRevision
        }
        if let progress = snapshot.progress, let value = itemStates[progress.itemId], value.state != progress.state {
            value.state = progress.state
        }
        if storage != snapshot.storage { storage = snapshot.storage }
        if hold != snapshot.hold { hold = snapshot.hold }
        lastError = snapshot.error
    }

    /// Writes the server check only when it changed, then the offline state derived from it.
    @discardableResult
    private func updateReachability<Result>(_ change: (inout ReachabilityState) -> Result) -> Result {
        var next = reachability
        let result = change(&next)
        if next != reachability { reachability = next }
        updateOffline()
        return result
    }

    private func updateOffline() {
        // Not the phase alone: each check of a server that is gone, every 30 seconds, ended "offline" until it had
        // failed too, and the offline pages came and went with it.
        let offline = settings.offlineMode || reachability.isUnreachable
        if isOffline != offline { isOffline = offline }
    }

    func networkReported(_ route: NetworkRoute) async {
        guard route != networkRoute else { return }
        // The monitor's first report is the network the app started on, not a change: the launch's own checks
        // already look for the server, and treating it as a change sent another check and a full account refresh.
        let isFirstReport = networkRoute == nil
        networkRoute = route
        if !isFirstReport { networkChanges &+= 1 }
        await engine.networkChanged(connected: route.isConnected, cellular: route.isCellular)
        await reports.setOnline(route.isConnected && !isOffline)
        if !isFirstReport { await refresh() }
    }

    private func backgroundEventsDidFinish() {
        finishedBackgroundEvents = true
        guard let completion = backgroundCompletion else { return }
        backgroundCompletion = nil
        finishedBackgroundEvents = false
        completion()
    }

    /// How recent another answer from the server must be to stand in for the routine check: under the 30 s between
    /// checks, so a server that stopped answering is still checked at the next one.
    static let recentAnswer: Duration = .seconds(25)
    /// The same off the screen, where a song may report only once a minute. A song that finds no server says so itself.
    static let recentAnswerInBackground: Duration = .seconds(75)

    /// Whether the server answers, or nil when the check was cancelled before it could tell.
    private nonisolated static func canReach(_ connection: MusicAccountConnection) async -> Bool? {
        if connection.subsonic != nil {
            do {
                _ = try await connection.musicLibrary.musicLibraries()
                return true
            } catch is CancellationError {
                return nil
            } catch let error as URLError where error.code == .cancelled {
                return nil
            } catch { return false }
        }
        let url = connection.baseURL.appending(path: "System/Info/Public")
        guard (try? connection.securityPolicy.validate(url)) != nil else { return false }
        var request = URLRequest(url: url)
        request.allHTTPHeaderFields = connection.headers
        request.timeoutInterval = 8
        do {
            let (_, response) = try await connection.securityPolicy.data(for: request)
            return (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
        } catch is CancellationError {
            return nil
        } catch let error as URLError where error.code == .cancelled {
            return nil
        } catch { return false }
    }
}

@MainActor
@Observable
private final class DownloadItemState {
    var state: DownloadState

    init(state: DownloadState) { self.state = state }
}

/// An album or playlist download that never started because its songs couldn't be fetched.
public struct DownloadCollectionFailure: Equatable, Identifiable, Sendable {
    public enum Kind: Sendable { case album, playlist }
    public let id = UUID()
    public let title: String
    public let kind: Kind
}
