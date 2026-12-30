import CryptoKit
import Foundation
import Persistence
import PlaybackEngine
import ServerKit
import SongbirdModels

/// Why an account can't stream right now.
enum DownloadOfflineReason: Sendable {
    /// The listener turned on Offline mode.
    case chosen
    /// No network path, or the server didn't answer its last check.
    case disconnected
}

actor DownloadEngine {
    private typealias Key = DownloadTrackKey

    private let makeDatabase: @Sendable () throws -> AppDatabase
    private let makeLibrary: @Sendable (JellyfinConnection) -> any MusicLibraryClient
    private let removeFile: @Sendable (URL) throws -> Void
    /// Whether a finished file plays as its whole song, by its container and the song's length.
    private let playsWhole: @Sendable (URL, String?, TimeInterval?) -> Bool
    private let readCapacity: @Sendable (URL) -> DownloadCapacity?
    let directory: URL
    private var database: AppDatabase?
    private var transport: (any DownloadTransport)?
    private var records: [Key: DownloadRecord] = [:] {
        didSet {
            presentationIsDirty = true
            storageIsDirty = true
        }
    }
    private let tracks = DownloadTrackStore()
    /// The latest look at each downloaded playlist on the server.
    private var playlistLooks: [String: UUID] = [:]
    private var collections: [UUID: [DownloadCollectionRecord]] = [:] {
        didSet { presentationIsDirty = true }
    }
    private var presentationIsDirty = true
    private var presentedAccountId: UUID?
    private var presentedItems: [DownloadItem] = []
    private var presentedCollections: [DownloadCollection] = []
    private var itemsRevision = UUID()
    private var presentedDownloadedItems: [DownloadItem] = []
    private var downloadedItemsRevision = UUID()
    private var collectionsRevision = UUID()
    private var snapshotSequence: UInt64 = 0
    private var storage = DownloadStorage()
    private var storageIsDirty = true
    private var storageAccountId: UUID?
    private var active: Set<DownloadTaskID> = []
    // Resume data can contain request headers; keep it in memory, outside the database.
    private var resumeData: [Key: Data] = [:]
    /// Bytes already on the phone when each running try began, to tell a try that moved the song on.
    private var attemptStartBytes: [Key: Int64] = [:]
    /// Latest byte totals, including callbacks skipped by the display and persistence throttles.
    private var attemptReceivedBytes: [Key: Int64] = [:]
    /// A failed try that brought at least this much and can pick up where it stopped doesn't count toward
    /// giving up: on a flaky connection a long song would otherwise fail after three drops, however far it got.
    static let progressRefundBytes: Int64 = 512 * 1024
    /// Transfers running at once.
    static let transferLimit = 3
    /// Transfers at a converted quality running at once. Allstarr converts two songs at a time and answers a third
    /// with a wait; files sent as they are keep all three places.
    static let convertingLimit = 2
    /// A link is asked for again this long before it runs out, so a try never starts on its last seconds.
    static let linkMargin: TimeInterval = 60
    /// With less than this free, no further song is started: a transfer that fills the device fails, and a long queue
    /// would fail song by song until nothing was left of it. About what three lossless songs take.
    static let spaceReserve: Int64 = 200_000_000
    /// How often a queue that waits for room looks again.
    static let spaceCheckInterval: TimeInterval = 60
    /// The shortest and longest wait taken from a server's `Retry-After`.
    static let serverWait: ClosedRange<TimeInterval> = 1...300
    /// How long a refused sign-in holds the queue before one song is tried again.
    static let signInWait: TimeInterval = 300

    /// The link Allstarr's resolver gave for one download. A retry fetches the same link while it is valid, because
    /// only that continues the bytes already here: a new link for a song from a service can name another copy.
    /// Held in memory like the resume data it goes with; after a relaunch a song asks for a new link.
    private struct ResolvedLink {
        let url: URL
        /// Names the copy the link serves; a new link with another key can't continue this one's bytes.
        let cacheKey: String?
        let expiresAt: Date
        /// The record's quality when the link was made.
        let quality: String
        /// The delivered container, to name the file when the answer carries no media type.
        let container: String?
        /// The address the link was asked at, which is the one it points to.
        let server: URL
        /// The service the server takes the song from.
        let provider: AllstarrProvider?
    }
    private var links: [Key: ResolvedLink] = [:]
    private let resolveSession: URLSession
    private var settings = DownloadSettings()
    private var accountId: UUID?
    private var configuration = UUID()
    private var changingAccount: UUID?
    private var connection: MusicAccountConnection?
    private var hasConnection = true
    private var serverReachable = true
    private var cellular = false
    private var started = false
    private var restoring = true
    private var restoredEvents: [DownloadTransportEvent] = []
    private var pumping = false
    private var retryTask: Task<Void, Never>?
    private var observer: (@Sendable (DownloadSnapshot) async -> Void)?
    private var backgroundEvents: (@Sendable () async -> Void)?
    private var errorMessage: String?
    private let retryInterval: TimeInterval
    private let progressInterval: Duration
    private var progressPublishedAt: [Key: ContinuousClock.Instant] = [:]
    private var capacityCheckedAt: ContinuousClock.Instant?
    /// Songs are queued and the device has no room for them.
    private var waitsForSpace = false
    /// Set when the server turned the sign-in down: every song would be refused, so none is started before then, or
    /// before the account is set up again.
    private var refusedSignInUntil: Date?
    /// The latest question for a song's link or address, which a changed song no longer waits for.
    private var questions: [Key: UUID] = [:]
    private var pumpTask: Task<Void, Never>?

    init(
        directory: URL,
        database: @escaping @Sendable () throws -> AppDatabase,
        transport: (any DownloadTransport)? = nil,
        retryInterval: TimeInterval = 2,
        progressInterval: Duration = .milliseconds(250),
        library: @escaping @Sendable (JellyfinConnection) -> any MusicLibraryClient = { $0.musicLibrary },
        removeFile: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) },
        resolveSession: URLSession = .api,
        playsWhole: @escaping @Sendable (URL, String?, TimeInterval?) -> Bool = { _, _, _ in true },
        capacity: @escaping @Sendable (URL) -> DownloadCapacity? = DownloadCapacity.read
    ) {
        self.directory = directory
        readCapacity = capacity
        makeDatabase = database
        makeLibrary = library
        self.removeFile = removeFile
        self.transport = transport
        self.retryInterval = retryInterval
        self.progressInterval = progressInterval
        self.resolveSession = resolveSession
        self.playsWhole = playsWhole
    }

    func observe(_ observer: @escaping @Sendable (DownloadSnapshot) async -> Void) async {
        self.observer = observer
        await start()
        await publish()
    }

    func start() async {
        guard !started else { return }
        restoring = true
        do {
            let database = try makeDatabase()
            try database.migrateDownloads()
            self.database = database
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var excluded = URLResourceValues()
            excluded.isExcludedFromBackup = true
            var folder = directory
            try folder.setResourceValues(excluded)
            for record in try database.downloadRecords() {
                let key = Key(accountId: record.accountId, itemId: record.itemId)
                records[key] = record
                tracks[key] = try? JSONDecoder().decode(PlayableTrack.self, from: record.metadata)
            }
            accountId = try database.currentAccountId
            for id in Set(records.values.map(\.accountId)).union(accountId.map { [$0] } ?? []) {
                collections[id] = try database.downloadCollections(accountId: id)
            }
            if let accountId {
                settings = try database.setting(
                    DownloadSettings.self, forKey: "downloads", accountId: accountId, defaultValue: DownloadSettings())
            }
            let transport = try self.transport ?? BackgroundDownloadTransport(directory: directory)
            self.transport = transport
            let securityPolicies = try database.accounts().map { ($0.id, TransportSecurityPolicy(account: $0)) }
            started = true
            // The background session may deliver restored tasks as soon as its delegate is installed.
            for (id, policy) in securityPolicies {
                await transport.setSecurityPolicy(policy, for: id)
            }
            await transport.setHandler { [weak self] event in await self?.receive(event) }
            let restored = await transport.restore()
            var changed: Set<Key> = []
            for id in restored {
                let key = Key(accountId: id.accountId, itemId: id.itemId)
                if let record = records[key], record.state == "downloading" || record.state == "queued",
                    record.taskId == nil || record.taskId == id.attempt
                {
                    active.insert(id)
                    attemptStartBytes[key] = record.bytes
                    attemptReceivedBytes[key] = record.bytes
                    if record.state != "downloading" || record.taskId != id.attempt { changed.insert(key) }
                    records[key]?.state = "downloading"
                    records[key]?.taskId = id.attempt
                } else {
                    _ = await transport.cancel(id)
                }
            }
            let running = Set(active.map { Key(accountId: $0.accountId, itemId: $0.itemId) })
            for key in Array(records.keys) {
                guard var record = records[key] else { continue }
                if record.state == "downloading", !running.contains(key) {
                    record.state = "queued"
                    changed.insert(key)
                }
                if record.state == "downloaded", localURL(record) == nil {
                    record.state = "queued"
                    record.bytes = 0
                    record.path = nil
                    record.attempts = 0
                    changed.insert(key)
                }
                records[key] = record
            }
            try database.saveDownloads(changed.compactMap { records[$0] })
            restoring = false
            let events = restoredEvents
            restoredEvents = []
            for event in events { await receive(event) }
            await applyNetworkPolicy()
        } catch {
            restoring = false
            errorMessage = "Downloads couldn't be opened. Please try again."
        }
    }

    func activate(accountId: UUID?, connection: JellyfinConnection?) async {
        await activate(accountId: accountId, musicConnection: connection.map(MusicAccountConnection.init))
    }

    func activate(accountId: UUID?, musicConnection connection: MusicAccountConnection?) async {
        let token = UUID()
        configuration = token
        await start()
        guard token == configuration else { return }
        guard let database else {
            await publish()
            return
        }
        changingAccount = token
        let withdrawing = active.filter { $0.accountId != accountId }
        for id in withdrawing {
            let key = Key(accountId: id.accountId, itemId: id.itemId)
            if var record = records[key] {
                record.state = "queued"
                record.taskId = nil
                record.attempts = 0
                records[key] = record
                try? database.saveDownload(record)
            }
        }
        for id in withdrawing {
            let data = await transport?.cancel(id)
            active.remove(id)
            let key = Key(accountId: id.accountId, itemId: id.itemId)
            if records[key]?.state == "queued", records[key]?.taskId == nil {
                resumeData[key] = data
                if data == nil {
                    records[key]?.bytes = 0
                    if let record = records[key] { try? database.saveDownload(record) }
                }
            }
        }
        guard token == configuration else {
            await pump()
            return
        }
        if let accountId, let connection {
            await transport?.setSecurityPolicy(connection.securityPolicy, for: accountId)
        }
        guard token == configuration else {
            await pump()
            return
        }
        changingAccount = nil
        if refusedSignInUntil != nil {
            refusedSignInUntil = nil
            for (key, record) in records where record.state == "queued" && record.retryAt != nil {
                records[key]?.retryAt = nil
            }
        }
        if self.accountId != accountId || self.connection?.baseURL != connection?.baseURL {
            serverReachable = connection != nil
        }
        if accountId != nil, connection == nil { serverReachable = false }
        self.accountId = accountId
        self.connection = connection
        do {
            if let accountId {
                settings = try database.setting(
                    DownloadSettings.self, forKey: "downloads", accountId: accountId, defaultValue: DownloadSettings())
                collections[accountId] = try database.downloadCollections(accountId: accountId)
                if let connection {
                    try database.setSetting(connection.baseURL, forKey: "downloadServer.\(accountId.uuidString)")
                }
            } else {
                settings = DownloadSettings()
            }
        } catch {
            errorMessage = "Download preferences couldn't be opened."
        }
        await applyNetworkPolicy()
        await publish()
        await pump()
    }

    func activatePersistedAccount(connection: JellyfinConnection?) async -> UUID? {
        await activatePersistedAccount(musicConnection: connection.map(MusicAccountConnection.init))
    }

    func activatePersistedAccount(musicConnection connection: MusicAccountConnection?) async -> UUID? {
        await start()
        guard let id = await resolverAccountId(musicConnection: connection) else { return nil }
        await activate(accountId: id, musicConnection: connection)
        return id
    }

    func resolverAccountId(connection: JellyfinConnection?) async -> UUID? {
        await resolverAccountId(musicConnection: connection.map(MusicAccountConnection.init))
    }

    func resolverAccountId(musicConnection connection: MusicAccountConnection?) async -> UUID? {
        await start()
        guard let database, let id = try? database.currentAccountId else { return nil }
        guard let connection else { return id }
        // A resolver snapshot from an old account must never borrow the new account's files.
        guard let account = try? database.accounts().first(where: { $0.id == id }),
            account.userId == connection.userId,
            account.addresses.contains(where: {
                $0.standardized.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    == connection.baseURL.standardized.absoluteString.trimmingCharacters(
                        in: CharacterSet(charactersIn: "/"))
            })
        else { return nil }
        return id
    }

    func backgroundConnection(deviceName: String, version: String) async -> (UUID, MusicAccountConnection)? {
        await start()
        guard let database, let id = try? database.currentAccountId,
            let account = try? database.accounts().first(where: { $0.id == id })
        else { return nil }
        let identity = ClientIdentity(
            version: version, deviceName: deviceName, deviceId: ClientIdentity.persistentDeviceId())
        let manager = await MainActor.run {
            AccountManager(
                database: database, tokens: KeychainTokenStore(), identity: identity,
                auth: JellyfinAuthClient(identity: identity)
            )
        }
        await manager.load(waitForCapabilityRefresh: false)
        return await MainActor.run {
            guard manager.currentAccountId == id, manager.currentAccount?.id == account.id,
                let connection = manager.musicConnection(for: id)
            else { return nil }
            return (id, connection)
        }
    }

    func update(settings: DownloadSettings, for accountId: UUID) async {
        guard let database else { return }
        let changesCellularPolicy =
            self.accountId == accountId && self.settings.allowsCellular != settings.allowsCellular
        do {
            try database.setSetting(settings, forKey: settingsKey(accountId))
            if self.accountId == accountId { self.settings = settings }
            errorMessage = nil
        } catch {
            errorMessage = "Download preferences weren't saved."
        }
        if changesCellularPolicy {
            let running = active.filter { $0.accountId == accountId }
            for id in running {
                let key = Key(accountId: id.accountId, itemId: id.itemId)
                if var record = records[key] {
                    // A task's cellular policy survives termination and cannot be changed in place.
                    record.state = "queued"
                    resumeData[key] = nil
                    record.bytes = 0
                    record.progress = 0
                    record.attempts = 0
                    record.taskId = nil
                    records[key] = record
                    try? database.saveDownload(record)
                }
            }
            for id in running {
                _ = await transport?.cancel(id)
                active.remove(id)
            }
        }
        await applyNetworkPolicy()
        await publish()
        await pump()
    }

    func networkChanged(connected: Bool, cellular: Bool) async {
        hasConnection = connected
        self.cellular = cellular
        await applyNetworkPolicy()
        await publish()
        await pump()
    }

    func setServerReachable(_ reachable: Bool, accountId: UUID) async {
        guard self.accountId == accountId else { return }
        serverReachable = reachable
        await applyNetworkPolicy()
        await publish()
        await pump()
    }

    /// `announces` is false for all but the last of many collections queued in a row (a whole library, album by
    /// album), so the screens are told and the transfers started once, not hundreds of times.
    func enqueue(
        _ tracks: [PlayableTrack], collection: DownloadCollectionRecord, quality: DownloadQuality,
        announces: Bool = true
    ) async {
        await start()
        guard let database else { return }
        do {
            var collection = collection
            let previous = collections[collection.accountId]?.first(where: {
                $0.id == collection.id && $0.kind == collection.kind
            })
            if let previous {
                collection.addedAt = previous.addedAt
                if collection.kind != "playlist" {
                    let previousIds = Set(previous.itemIds)
                    collection.itemIds = previous.itemIds + collection.itemIds.filter { !previousIds.contains($0) }
                }
            }
            var seen: Set<String> = []
            collection.itemIds = collection.itemIds.filter { seen.insert($0).inserted }
            var changed: [Key: DownloadRecord] = [:]
            for track in tracks {
                let key = Key(accountId: collection.accountId, itemId: track.id)
                if var existing = changed[key] ?? records[key] {
                    existing.metadata = try JSONEncoder().encode(track)
                    if collection.kind == "playlist" { existing.playlistId = collection.id }
                    if existing.state == "failed" {
                        existing.state = "queued"
                        existing.retryAt = nil
                        existing.attempts = 0
                    }
                    changed[key] = existing
                } else {
                    let record = DownloadRecord(
                        accountId: collection.accountId, itemId: track.id, state: "queued", quality: quality.rawValue,
                        albumId: track.albumId, playlistId: collection.kind == "playlist" ? collection.id : nil,
                        metadata: try JSONEncoder().encode(track)
                    )
                    changed[key] = record
                }
            }
            try database.saveDownloads(Array(changed.values), collection: collection)
            let removed = removedSongs(accountId: collection.accountId)
            let wantedAgain = removed.intersection(tracks.map(\.id))
            if !wantedAgain.isEmpty {
                setRemovedSongs(removed.subtracting(wantedAgain), accountId: collection.accountId)
            }
            records.merge(changed) { _, new in new }
            for track in tracks {
                self.tracks[Key(accountId: collection.accountId, itemId: track.id)] = track
            }
            var list = collections[collection.accountId] ?? []
            list.removeAll { $0.id == collection.id && $0.kind == collection.kind }
            list.append(collection)
            collections[collection.accountId] = list
            if collection.kind == "playlist", let previous {
                let retained = Set(collection.itemIds)
                try await removeUnreferencedFiles(
                    accountId: collection.accountId, itemIds: previous.itemIds.filter { !retained.contains($0) })
            }
            errorMessage = nil
        } catch {
            errorMessage = "These songs couldn't be queued for download."
        }
        guard announces else { return }
        await publish()
        await pump()
    }

    func refreshCollections(accountId: UUID, connection: JellyfinConnection, settings: DownloadSettings) async {
        await refreshCollections(
            accountId: accountId, musicConnection: MusicAccountConnection(connection), settings: settings)
    }

    func refreshCollections(
        accountId: UUID, musicConnection connection: MusicAccountConnection, settings: DownloadSettings,
        only playlistID: String? = nil
    ) async {
        guard !isOffline, self.accountId == accountId else { return }
        // Downloads keep every music library, whichever one the account browses.
        let library = connection.jellyfin.map { makeLibrary($0.acrossMusicLibraries) } ?? connection.musicLibrary
        let saved = collections[accountId] ?? []
        for collection in saved where collection.kind == "playlist" && (playlistID ?? collection.id) == collection.id {
            // Of two looks at one playlist, the one that began last knows best, whichever is answered first.
            let look = UUID()
            playlistLooks[collection.id] = look
            do {
                let playlist = try await library.playlist(id: collection.id)
                guard self.accountId == accountId, !isOffline, playlistLooks[collection.id] == look,
                    collections[accountId]?.contains(where: { $0.id == collection.id && $0.kind == "playlist" }) == true
                else { continue }
                // A server that is still reading its library, or can't reach its music, lists a playlist with no songs.
                // Following it would delete every file kept for the times the server can't be reached. A playlist the
                // listener emptied stays on the phone until they remove its download.
                guard !playlist.entries.isEmpty else { continue }
                var updated = collection
                updated.title = playlist.summary.name
                updated.artworkURL = playlist.summary.artworkURL
                let removed = removedSongs(accountId: accountId)
                let songs = playlist.entries.map(\.song.track).filter { !removed.contains($0.id) }
                updated.itemIds = songs.map(\.id)
                updated.subtitle = Self.playlistSubtitle(songCount: Set(updated.itemIds).count)
                // Songs added to the playlist since come at the quality it was downloaded at, which one download
                // can choose apart from the account's setting.
                await enqueue(songs, collection: updated, quality: quality(of: collection) ?? settings.quality)
            } catch {
                // Keep the last downloaded membership when a refresh can't reach the server.
            }
        }
        if playlistID == nil, settings.automaticallyDownloadSavedSongs {
            do {
                var index = 0
                while true {
                    let page = try await library.favoriteSongs(startIndex: index, limit: 200)
                    guard self.accountId == accountId, !isOffline,
                        self.settings.automaticallyDownloadSavedSongs
                    else { return }
                    let removed = removedSongs(accountId: accountId)
                    let songs = page.songs.map(\.track).filter { !removed.contains($0.id) }
                    if !songs.isEmpty {
                        await enqueue(
                            songs, collection: Self.savedCollection(accountId: accountId, tracks: songs),
                            quality: settings.quality)
                    }
                    index += page.songs.count
                    if page.songs.isEmpty || index >= page.total { break }
                }
            } catch {
                errorMessage = String(localized: "Couldn't refresh your favorites. Your downloads still play.")
            }
        }
        await publish()
    }

    /// Every account's songs in the download list, whatever their state, and their covers. Nil until the list has been
    /// read whole, so nothing kept for them is cleaned up against an empty or partial one.
    func wantedExtras() async -> DownloadManager.WantedExtras? {
        await start()
        guard started, database != nil else { return nil }
        var wanted = DownloadManager.WantedExtras()
        for key in records.keys {
            guard let track = tracks[key] else { return nil }
            wanted.songs[key.accountId, default: []].insert(key.itemId)
            if let cover = track.artworkURL { wanted.covers.insert(cover) }
        }
        return wanted
    }

    /// Songs whose download was removed one by one, which following their playlist or the favorites leaves out until
    /// the listener downloads them again.
    private func removedSongs(accountId: UUID) -> Set<String> {
        guard let database, let ids = try? database.setting(Set<String>.self, forKey: removedKey(accountId)) else {
            return []
        }
        return ids
    }

    private func setRemovedSongs(_ ids: Set<String>, accountId: UUID) {
        try? database?.setSetting(ids.isEmpty ? nil : ids, forKey: removedKey(accountId))
    }

    /// The quality most of a kept collection's songs were queued at, or nil while none of them is.
    private func quality(of collection: DownloadCollectionRecord) -> DownloadQuality? {
        var counts: [DownloadQuality: Int] = [:]
        for itemId in collection.itemIds {
            guard let record = records[Key(accountId: collection.accountId, itemId: itemId)],
                let quality = DownloadQuality(rawValue: record.quality)
            else { continue }
            counts[quality, default: 0] += 1
        }
        guard !counts.isEmpty else { return nil }
        // Of two equally common, the better one.
        return DownloadQuality.allCases.max { counts[$0, default: 0] < counts[$1, default: 0] }
    }

    /// Queues every song that was given up on again, with all its tries.
    func retryFailed(accountId: UUID) async {
        await start()
        var changed: [DownloadRecord] = []
        for var record in records.values where record.accountId == accountId && record.state == "failed" {
            record.state = "queued"
            record.retryAt = nil
            record.attempts = 0
            changed.append(record)
        }
        guard !changed.isEmpty else { return }
        refusedSignInUntil = nil
        do {
            try database?.saveDownloads(changed)
            for record in changed { records[Key(accountId: accountId, itemId: record.itemId)] = record }
            errorMessage = nil
        } catch {
            errorMessage = String(localized: "These songs couldn't be queued for download.")
        }
        await publish()
        await pump()
    }

    func removeSong(accountId: UUID, itemId: String) async {
        do {
            var changed: [DownloadCollectionRecord] = []
            for var collection in collections[accountId] ?? [] where collection.itemIds.contains(itemId) {
                collection.itemIds.removeAll { $0 == itemId }
                changed.append(collection)
            }
            // The next look at a playlist or the favorites it belongs to downloaded it again.
            if changed.contains(where: { $0.kind == "playlist" || $0.kind == "savedSongs" }) {
                setRemovedSongs(removedSongs(accountId: accountId).union([itemId]), accountId: accountId)
            }
            try database?.saveDownloadCollections(changed)
            for collection in changed { replaceCollection(collection) }
            try await removeFiles(accountId: accountId, itemIds: [itemId])
        } catch {
            errorMessage = "The download couldn't be removed."
        }
        await publish()
        await pump()
    }

    func removeCollection(accountId: UUID, id: String, kind: String) async {
        guard let collection = collections[accountId]?.first(where: { $0.id == id && $0.kind == kind }) else { return }
        do {
            try database?.deleteDownloadCollection(accountId: accountId, id: id, kind: kind)
            collections[accountId]?.removeAll { $0.id == id && $0.kind == kind }
            try await removeUnreferencedFiles(accountId: accountId, itemIds: collection.itemIds)
        } catch {
            errorMessage = "The downloads couldn't be removed."
        }
        await publish()
        await pump()
    }

    func removeAll(accountId: UUID) async {
        do {
            let itemIds = records.keys.filter { $0.accountId == accountId }.map(\.itemId)
            var deleted: [String] = []
            do {
                for itemId in itemIds {
                    try removeLocalFile(records[Key(accountId: accountId, itemId: itemId)])
                    deleted.append(itemId)
                }
                try database?.deleteDownloads(accountId: accountId)
            } catch {
                let deletedItems = Set(deleted)
                let running = active.filter { $0.accountId == accountId && deletedItems.contains($0.itemId) }
                // Reconciliation forgets records even when persistence fails; still cancel their transfers.
                let reconciliation = Result { try removeRecords(accountId: accountId, itemIds: deleted) }
                for id in running {
                    _ = await transport?.cancel(id)
                    active.remove(id)
                }
                try reconciliation.get()
                throw error
            }
            forgetRecords(accountId: accountId, itemIds: itemIds)
            collections[accountId] = []
            let running = active.filter { $0.accountId == accountId }
            for id in running {
                _ = await transport?.cancel(id)
                active.remove(id)
            }
            errorMessage = nil
        } catch {
            errorMessage = "The downloads couldn't all be removed."
        }
        await publish()
        await pump()
    }

    func pruneSignedOutAccounts() async {
        guard let database, let accounts = try? database.accounts() else { return }
        let retained = Set(accounts.map(\.id))
        let downloadedAccounts = Set(records.values.map(\.accountId)).union(collections.keys)
        for id in downloadedAccounts where !retained.contains(id) {
            await removeAll(accountId: id)
            if let pending = try? database.pendingReports(accountId: id) {
                for report in pending { try? database.deletePendingReport(id: report.id) }
            }
            try? database.setSetting(nil as DownloadSettings?, forKey: settingsKey(id))
            setRemovedSongs([], accountId: id)
        }
    }

    func savedAccountIds() async -> Set<UUID>? {
        await start()
        guard let database, let accounts = try? database.accounts() else { return nil }
        return Set(accounts.map(\.id))
    }

    func localSource(accountId: UUID, itemId: String) async -> StreamSource? {
        await start()
        guard let record = records[Key(accountId: accountId, itemId: itemId)],
            record.state == "downloaded", let url = localURL(record)
        else { return nil }
        return .file(url: url, headers: [:], container: url.pathExtension.isEmpty ? nil : url.pathExtension)
    }

    /// A downloaded song's file with what it was downloaded from.
    func keptCopy(accountId: UUID, itemId: String) async -> KeptCopy? {
        await start()
        guard let record = records[Key(accountId: accountId, itemId: itemId)], record.state == "downloaded",
            let url = localURL(record)
        else { return nil }
        return KeptCopy(
            file: url, isOriginal: record.quality == DownloadQuality.original.rawValue,
            details: try? JSONDecoder().decode(PlayableTrack.self, from: record.metadata))
    }

    /// Throws away a downloaded file that came back empty, short or unplayable, and downloads the
    /// song again; until then it streams.
    func discardBrokenFile(accountId: UUID, itemId: String) async {
        await start()
        let key = Key(accountId: accountId, itemId: itemId)
        guard var record = records[key], record.state == "downloaded" else { return }
        try? removeLocalFile(record)
        record.path = nil
        record.state = "queued"
        record.bytes = 0
        record.progress = 0
        record.attempts = 0
        record.retryAt = nil
        resumeData[key] = nil
        attemptReceivedBytes[key] = nil
        records[key] = record
        try? database?.saveDownload(record)
        await publish()
        await pump()
    }

    /// The song has another recording on the server now. A downloaded file is replaced; one still on its way starts
    /// over, since what has arrived, and the link it came from, are the old recording's.
    func replaceRecording(accountId: UUID, itemId: String, with track: PlayableTrack? = nil) async {
        await start()
        let key = Key(accountId: accountId, itemId: itemId)
        guard var record = records[key] else { return }
        // The next copy is of the file `track` speaks of. With the old file's details it was taken for another one's
        // at every play, and fetched again each time.
        if let track, var kept = tracks[key] ?? (try? JSONDecoder().decode(PlayableTrack.self, from: record.metadata)) {
            kept.duration = track.duration ?? kept.duration
            kept.bitrate = track.bitrate ?? kept.bitrate
            // An MP3 replaced by a file iOS can't open has to be asked for converted.
            kept.container = track.container ?? kept.container
            if let metadata = try? JSONEncoder().encode(kept) {
                record.metadata = metadata
                records[key] = record
                tracks[key] = kept
            }
        }
        guard record.state != "downloaded" else {
            await discardBrokenFile(accountId: accountId, itemId: itemId)
            return
        }
        let running = active.filter { $0.accountId == accountId && $0.itemId == itemId }
        links[key] = nil
        questions[key] = nil
        resumeData[key] = nil
        attemptStartBytes[key] = nil
        attemptReceivedBytes[key] = nil
        if record.state == "downloading" || record.state == "queued" {
            record.state = "queued"
            record.taskId = nil
            record.bytes = 0
            record.progress = 0
            record.attempts = 0
            record.retryAt = nil
            records[key] = record
            try? database?.saveDownload(record)
        }
        for id in running {
            _ = await transport?.cancel(id)
            active.remove(id)
        }
        await publish()
        await pump()
    }

    func isOfflineForAccount(_ id: UUID?) -> Bool { offlineReason(forAccount: id) != nil }

    func offlineReason(forAccount id: UUID?) -> DownloadOfflineReason? {
        if id == accountId {
            if settings.offlineMode { return .chosen }
            return hasConnection && serverReachable ? nil : .disconnected
        }
        guard let id, let database else { return hasConnection ? nil : .disconnected }
        let preferences =
            (try? database.setting(
                DownloadSettings.self, forKey: "downloads", accountId: id, defaultValue: DownloadSettings()))
            ?? DownloadSettings()
        if preferences.offlineMode { return .chosen }
        return hasConnection ? nil : .disconnected
    }

    func republish() async { await publish() }

    func onBackgroundEvents(_ handler: @escaping @Sendable () async -> Void) {
        backgroundEvents = handler
    }

    private var isOffline: Bool { settings.offlineMode || !hasConnection || !serverReachable }
    private var canTransfer: Bool { !isOffline && (!cellular || settings.allowsCellular) }
    private var hold: DownloadHold? {
        guard !isOffline else { return nil }
        guard canTransfer else { return .needsWiFi }
        if refusedSignInUntil != nil { return .needsSignIn }
        return waitsForSpace ? .needsSpace : nil
    }

    private func applyNetworkPolicy() async {
        await transport?.setSuspended(!canTransfer)
    }

    private func pump() async {
        guard !pumping, !restoring, changingAccount == nil, canTransfer, let accountId, let connection, let database,
            let transport
        else { return }
        waitsForSpace =
            records.values.contains { $0.accountId == accountId && $0.state == "queued" } && !hasSpace()
        guard !waitsForSpace else {
            // The songs keep their place and their tries; whatever is running may still finish.
            retryTask?.cancel()
            retryTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(Self.spaceCheckInterval)) } catch { return }
                await self?.pump()
            }
            await publish()
            return
        }
        if let until = refusedSignInUntil {
            guard until <= Date() else {
                pumpAgain(at: until)
                await publish()
                return
            }
            refusedSignInUntil = nil
        }
        pumping = true
        // Set when the server couldn't be asked for a link: the queue then waits for that song's next try instead of
        // asking for every other song's link in turn.
        var waitsForServer = false
        defer {
            pumping = false
            if !waitsForServer, changingAccount == nil, canTransfer, active.count < Self.transferLimit,
                let currentAccount = self.accountId
            {
                let convertingFull = convertingIsFull
                let now = Date()
                if records.values.contains(where: {
                    Self.canStart($0, accountId: currentAccount, convertingFull: convertingFull, now: now)
                }) {
                    Task { await pump() }
                }
            }
        }
        retryTask?.cancel()
        retryTask = nil
        // Read on each pass: the account manager saves what the server announces whenever it looks again.
        let resolves = Self.resolvesThroughAllstarr(
            connection, capabilities: connection.isAllstarr ? capabilities(for: accountId) : nil
        )
        while active.count < Self.transferLimit, changingAccount == nil, canTransfer, self.accountId == accountId {
            guard var record = nextQueued(accountId: accountId) else { break }
            let key = Key(accountId: accountId, itemId: record.itemId)
            let question = UUID()
            questions[key] = question
            do {
                let track = try tracks[key] ?? JSONDecoder().decode(PlayableTrack.self, from: record.metadata)
                let quality = DownloadQuality(rawValue: record.quality) ?? .original
                var link: ResolvedLink?
                let request: URLRequest
                if resolves, let server = connection.jellyfin {
                    let resolved = try await self.link(
                        for: record, track: track, quality: quality, key: key, server: server)
                    link = resolved
                    request = try Self.request(
                        link: resolved.url, connection: connection, allowsCellular: settings.allowsCellular)
                } else {
                    request = try await Self.request(
                        track: track, quality: quality, musicConnection: connection,
                        allowsCellular: settings.allowsCellular,
                        playSessionId: Self.transcodeSessionId(for: record)
                    )
                }
                // Resolution suspends this actor; removal and account changes can happen meanwhile. A song removed
                // and added again at another quality, or given another recording, is asked for anew.
                guard let current = records[key], current.state == "queued", current.quality == record.quality,
                    current.addedAt == record.addedAt, questions[key] == question,
                    changingAccount == nil, self.accountId == accountId, canTransfer
                else { continue }
                record = current
                if let link { keep(link, for: key) }
                let id = DownloadTaskID(accountId: accountId, itemId: record.itemId)
                record.state = "downloading"
                record.taskId = id.attempt
                record.progress = -1
                record.attempts += 1
                record.retryAt = nil
                try database.saveDownload(record)
                records[key] = record
                active.insert(id)
                let data = resumeData.removeValue(forKey: key)
                // A try without resume data starts from the first byte.
                let startBytes = data == nil ? 0 : (attemptReceivedBytes[key] ?? record.bytes)
                attemptStartBytes[key] = startBytes
                attemptReceivedBytes[key] = startBytes
                await transport.start(request, id: id, resumeData: data)
                await publish()
            } catch let error where ServerError.refusesSignIn(error) || PlaybackFailureCause.isSignInRefused(error) {
                // Every song would be refused the same way. They all failed one after the other, and stayed failed
                // after the listener had signed in again.
                if var waiting = records[key], waiting.state == "queued" {
                    waiting.retryAt = holdForSignIn()
                    records[key] = waiting
                    try? database.saveDownload(waiting)
                } else {
                    _ = holdForSignIn()
                }
                waitsForServer = true
                break
            } catch let error where Self.isPassingTrouble(error) {
                // The server couldn't be asked: a dropped connection or a server that is busy or restarting, which
                // says nothing about the song. It waits without losing a try. The wait suspended this actor, so the
                // song is looked up again rather than written back.
                if var waiting = records[key], waiting.state == "queued" {
                    waiting.retryAt = Date().addingTimeInterval(retryInterval * 5)
                    records[key] = waiting
                    try? database.saveDownload(waiting)
                }
                waitsForServer = true
                break
            } catch {
                // Asking for a link suspends this actor; a song removed or changed meanwhile stays that way.
                guard let current = records[key], current.state == "queued", current.addedAt == record.addedAt,
                    questions[key] == question
                else { continue }
                record = current
                record.state = "failed"
                records[key] = record
                try? database.saveDownload(record)
                errorMessage = Self.songFailure
            }
        }
        let convertingFull = convertingIsFull
        if let refusedSignInUntil {
            pumpAgain(at: refusedSignInUntil)
        } else if active.count < Self.transferLimit,
            let retryAt = records.values
                .filter({ $0.accountId == accountId && $0.state == "queued" && !(convertingFull && Self.converts($0)) })
                .compactMap(\.retryAt).min()
        {
            pumpAgain(at: retryAt)
        }
        await publish()
    }

    /// Holds the queue after a refused sign-in. Returns when the refused song goes again: just after the others, so that
    /// a server that refuses one song this way doesn't hold them up for good.
    private func holdForSignIn() -> Date {
        let until = Date().addingTimeInterval(Self.signInWait)
        refusedSignInUntil = until
        return until.addingTimeInterval(1)
    }

    private func pumpAgain(at date: Date) {
        let delay = max(0.05, date.timeIntervalSinceNow)
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            await self?.pump()
        }
    }

    /// Starts the next songs apart from the event that made room for them. Events arrive one at a time, and asking for
    /// a song's link can take most of a minute: songs that had arrived meanwhile waited to be recorded.
    private func pumpApart() {
        let previous = pumpTask
        pumpTask = Task {
            await previous?.value
            await pump()
        }
    }

    /// Whether there is room to start another song. A volume that says nothing is given the benefit of the doubt.
    private func hasSpace() -> Bool {
        updateCapacity(within: .seconds(5))
        return storage.capacityBytes == 0 || storage.freeBytes >= Self.spaceReserve
    }

    /// Asking the volume is slow, so an answer younger than `age` stands.
    private func updateCapacity(within age: Duration) {
        let now = ContinuousClock.now
        if let checked = capacityCheckedAt, checked.duration(to: now) < age { return }
        guard let capacity = readCapacity(directory) else { return }
        capacityCheckedAt = now
        storage.capacityBytes = capacity.total
        storage.freeBytes = capacity.free
    }

    /// Whether as many songs at a converted quality are transferring as the server converts at once.
    private var convertingIsFull: Bool {
        active.filter { Self.converts(records[Key(accountId: $0.accountId, itemId: $0.itemId)]) }.count
            >= Self.convertingLimit
    }

    private static func converts(_ record: DownloadRecord?) -> Bool {
        record.flatMap { DownloadQuality(rawValue: $0.quality) }?.converts ?? false
    }

    /// Whether a queued song may start once a transfer place is free: its wait is over and, at a converted quality,
    /// one of the two places the server converts in is free too.
    private static func canStart(_ record: DownloadRecord, accountId: UUID, convertingFull: Bool, now: Date) -> Bool {
        record.accountId == accountId && record.state == "queued" && (record.retryAt ?? .distantPast) <= now
            && !(convertingFull && converts(record))
    }

    /// The oldest queued song that may start now.
    private func nextQueued(accountId: UUID) -> DownloadRecord? {
        guard active.count < Self.transferLimit else { return nil }
        let convertingFull = convertingIsFull
        let now = Date()
        return records.values
            .filter { Self.canStart($0, accountId: accountId, convertingFull: convertingFull, now: now) }
            .sorted { $0.addedAt < $1.addedAt }
            .first
    }

    /// The account's last confirmed Allstarr features, where the account manager keeps them between launches.
    /// Downloads also start from a background wake with no screen to hand them over, so they are read here.
    private func capabilities(for accountId: UUID) -> AllstarrCapabilities? {
        try? database?.setting(AllstarrCapabilities.self, forKey: "allstarrCapabilities.\(accountId.uuidString)")
    }

    /// The link a try fetches: the one the song already has while it is valid, so the try can continue the bytes
    /// already here, else a new one from the server.
    private func link(
        for record: DownloadRecord, track: PlayableTrack, quality: DownloadQuality, key: Key, server: JellyfinConnection
    ) async throws -> ResolvedLink {
        // A link from the home address leads nowhere once the phone has left home.
        if let held = links[key], held.quality == record.quality, held.server == server.baseURL,
            held.expiresAt.timeIntervalSinceNow > Self.linkMargin
        {
            return held
        }
        let resolver = AllstarrPlaybackResolver(connection: server, session: resolveSession)
        let trackId = track.id
        let tier = quality.allstarrTier
        // A screen's task that started this pass can be cancelled while it runs; the link is asked for regardless.
        let answer = try await Task.detached {
            try await resolver.resolve(trackId: trackId, tier: tier, purpose: .download)
        }.value
        let container = answer.delivered?.container?.lowercased()
        return ResolvedLink(
            url: answer.url, cacheKey: answer.cacheKey,
            // The server signs a link for twelve hours; an answer without the time is taken at that.
            expiresAt: answer.expiresAt ?? Date().addingTimeInterval(12 * 3_600),
            quality: record.quality, container: container == "adts" ? "aac" : container, server: server.baseURL,
            provider: answer.provider
        )
    }

    /// Notes which service a finished song came from, for its plays from this iPhone: a link's answer doesn't name its
    /// song, so nobody could ask the server afterwards. A song of the library has no service to show.
    private func note(_ provider: AllstarrProvider?, of key: Key) async {
        guard let provider, key.itemId.hasPrefix("ext-") else { return }
        try? await database?.saveSongOrigin(provider, for: key.itemId, accountId: key.accountId)
        await SongFileOrigin(itemId: key.itemId, accountId: key.accountId, provider: provider).announce()
    }

    /// Remembers the link a try fetches. A new link that names another copy than the one before can't continue the
    /// bytes already here, so that song starts over instead of asking for the rest.
    private func keep(_ link: ResolvedLink, for key: Key) {
        if let held = links[key], held.cacheKey != link.cacheKey {
            resumeData[key] = nil
            attemptReceivedBytes[key] = nil
        }
        links[key] = link
    }

    func receive(_ event: DownloadTransportEvent) async {
        if restoring {
            restoredEvents.append(event)
            return
        }
        switch event {
        case .finishedBackgroundEvents:
            // iOS may put the app to sleep right after, and the next songs have to be started by then.
            await pumpTask?.value
            await publish()
            await backgroundEvents?()
            return
        case .progress(let id, let bytes, let expected):
            guard active.contains(id) else { return }
            let key = Key(accountId: id.accountId, itemId: id.itemId)
            guard var record = records[key], record.taskId == id.attempt, record.state == "downloading" else { return }
            attemptReceivedBytes[key] = max(0, bytes)
            let progress = expected > 0 ? min(1, max(0, Double(bytes) / Double(expected))) : -1
            guard abs(progress - record.progress) >= 0.01 || bytes - record.bytes >= 1_048_576 else { return }
            // A fast transfer reports many times a second. Each song saves and publishes at most a few;
            // skipped bytes count toward the next report, and finishing or failing always publishes.
            let now = ContinuousClock.now
            if let last = progressPublishedAt[key], last.duration(to: now) < progressInterval { return }
            progressPublishedAt[key] = now
            let receivedBytes = max(0, bytes) - record.bytes
            record.progress = progress
            record.bytes = max(0, bytes)
            // Progress is observed per song, independently of list membership and metadata.
            let wasDirty = presentationIsDirty
            let storageWasDirty = storageIsDirty
            records[key] = record
            presentationIsDirty = wasDirty
            storageIsDirty = storageWasDirty
            try? database?.saveDownload(record)
            let update = DownloadProgressUpdate(
                itemId: id.itemId, state: .downloading(progress: progress >= 0 ? progress : nil)
            )
            await publish(
                progress: id.accountId == accountId ? update : nil, receivedBytes: receivedBytes,
                progressAccountId: id.accountId)
            return
        case .completed(let id, let file, let bytes, let contentType):
            let key = Key(accountId: id.accountId, itemId: id.itemId)
            guard var record = records[key], record.taskId == id.attempt,
                record.state == "downloading" || record.state == "queued"
            else {
                try? FileManager.default.removeItem(at: file)
                return
            }
            active.remove(id)
            progressPublishedAt[key] = nil
            attemptStartBytes[key] = nil
            attemptReceivedBytes[key] = nil
            let link = links.removeValue(forKey: key)
            do {
                let track = try tracks[key] ?? JSONDecoder().decode(PlayableTrack.self, from: record.metadata)
                let container: String?
                if link != nil || capabilities(for: id.accountId)?.resolvesDownloads == true {
                    // Allstarr says what it sent, and a converted copy of its is AAC where the stream route's is
                    // MP3. The player opens a file by this name, so it follows the answer, then what the link
                    // promised; the transfer may have finished after a relaunch that forgot the link.
                    container =
                        Self.container(forContentType: contentType) ?? link?.container
                        ?? (Self.converts(record) ? "aac" : track.container)
                } else {
                    if record.quality != "original" {
                        // A Navidrome server sends a small enough M4A as it is.
                        container = Self.container(forContentType: contentType) ?? "mp3"
                    } else if Self.playsAsItIs(track.container) {
                        container = track.container
                    } else {
                        // Converted, to MP3 unless the server chose otherwise.
                        container = Self.container(forContentType: contentType) ?? "mp3"
                    }
                }
                // The player makes the same check before it plays a file, so one that fails it was never going to
                // play offline: an error page sent as audio, or a transfer the server ended early.
                guard playsWhole(file, container, track.duration) else {
                    try? FileManager.default.removeItem(at: file)
                    record.bytes = 0
                    record.progress = 0
                    countFailure(&record, key: key, resumeData: nil, retryable: true)
                    records[key] = record
                    try? database?.saveDownload(record)
                    if record.state == "failed" { errorMessage = Self.songFailure }
                    await publish()
                    pumpApart()
                    return
                }
                let path = Self.relativePath(accountId: id.accountId, itemId: id.itemId, container: container)
                let destination = directory.appending(path: path)
                try FileManager.default.createDirectory(
                    at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.moveItem(at: file, to: destination)
                record.path = path
                record.state = "downloaded"
                record.bytes = bytes
                record.progress = 1
                resumeData[key] = nil
                record.retryAt = nil
                try database?.saveDownload(record)
                records[key] = record
                errorMessage = nil
                await note(link?.provider, of: key)
            } catch {
                try? FileManager.default.removeItem(at: file)
                record.state = "failed"
                records[key] = record
                try? database?.saveDownload(record)
                errorMessage = String(
                    localized: "A downloaded song couldn't be saved. Check your storage and try again.")
            }
        case .failed(let id, let data, let retryable):
            let key = Key(accountId: id.accountId, itemId: id.itemId)
            guard var record = records[key], record.taskId == id.attempt,
                record.state == "downloading" || record.state == "queued"
            else { return }
            active.remove(id)
            progressPublishedAt[key] = nil
            countFailure(&record, key: key, resumeData: data, retryable: retryable)
            records[key] = record
            try? database?.saveDownload(record)
            if record.state == "failed" { errorMessage = Self.songFailure }
        case .stalled(let id, let data):
            let key = Key(accountId: id.accountId, itemId: id.itemId)
            guard var record = records[key], record.taskId == id.attempt,
                record.state == "downloading" || record.state == "queued"
            else { return }
            active.remove(id)
            progressPublishedAt[key] = nil
            attemptStartBytes[key] = nil
            resumeData[key] = data
            // A dead connection is no fault of the song's: it goes again at once, without losing a try.
            record.attempts = max(0, record.attempts - 1)
            record.state = "queued"
            record.retryAt = Date().addingTimeInterval(retryInterval)
            records[key] = record
            try? database?.saveDownload(record)
        case .refused(let id, let status, let retryAfter):
            let key = Key(accountId: id.accountId, itemId: id.itemId)
            guard var record = records[key], record.taskId == id.attempt,
                record.state == "downloading" || record.state == "queued"
            else { return }
            active.remove(id)
            progressPublishedAt[key] = nil
            if status == 503, let retryAfter {
                // The server is busy and said when to ask again (Allstarr converts two songs at a time): a wait, not
                // a failed try. Its answer replaced whatever a resumed try had, so the next one starts the song over.
                resumeData[key] = nil
                attemptStartBytes[key] = nil
                attemptReceivedBytes[key] = nil
                record.attempts = max(0, record.attempts - 1)
                record.state = "queued"
                record.retryAt = Date().addingTimeInterval(
                    min(max(retryAfter, Self.serverWait.lowerBound), Self.serverWait.upperBound)
                )
            } else {
                // A link that ran out, or whose copy the server no longer has, is asked for again; the try still
                // counts, so a song the server really can't send ends as failed.
                var linkIsGone = false
                if [401, 403, 404, 410].contains(status) {
                    // After a relaunch the link itself is forgotten, but the account still says where it came from.
                    let wasHeld = links.removeValue(forKey: key) != nil
                    linkIsGone = wasHeld || capabilities(for: id.accountId)?.resolvesDownloads == true
                }
                if status == 401, !linkIsGone {
                    // The account's sign-in, not this song: it keeps its try and its place.
                    resumeData[key] = nil
                    attemptStartBytes[key] = nil
                    attemptReceivedBytes[key] = nil
                    record.attempts = max(0, record.attempts - 1)
                    record.state = "queued"
                    record.retryAt = holdForSignIn()
                } else {
                    // A proxy says 502 to 504 while the server behind it restarts, which takes longer than three quick
                    // tries did.
                    countFailure(
                        &record, key: key, resumeData: nil,
                        retryable: linkIsGone || status == 408 || status == 429 || status >= 500,
                        waitingLonger: (502...504).contains(status)
                    )
                }
                // A song given up on after the server's errors asks for a new link when the listener tries it again:
                // the server may then send it from somewhere else.
                if record.state == "failed" { links[key] = nil }
            }
            records[key] = record
            try? database?.saveDownload(record)
            if record.state == "failed" { errorMessage = Self.songFailure }
        }
        await publish()
        pumpApart()
    }

    /// Ends a try that brought no file: the song is queued again, later each time, until three tries are spent.
    private func countFailure(
        _ record: inout DownloadRecord, key: Key, resumeData data: Data?, retryable: Bool, waitingLonger: Bool = false
    ) {
        resumeData[key] = data
        let startBytes = attemptStartBytes.removeValue(forKey: key) ?? record.bytes
        if retryable, data != nil, (attemptReceivedBytes[key] ?? record.bytes) - startBytes >= Self.progressRefundBytes
        {
            record.attempts = max(0, record.attempts - 1)
        }
        record.state = retryable && record.attempts < 3 ? "queued" : "failed"
        record.retryAt =
            record.state == "queued"
            ? Date().addingTimeInterval(
                retryInterval * (waitingLonger ? 15 : 1) * pow(2, Double(max(0, record.attempts - 1)))) : nil
    }

    private func removeUnreferencedFiles(accountId: UUID, itemIds: [String]) async throws {
        try await removeFiles(accountId: accountId, itemIds: itemIds, unreferencedOnly: true)
    }

    private func removeFiles(accountId: UUID, itemIds: [String], unreferencedOnly: Bool = false) async throws {
        var referenced = unreferencedOnly ? Set((collections[accountId] ?? []).flatMap(\.itemIds)) : []
        var deleted: [String] = []
        do {
            for itemId in itemIds {
                guard !referenced.contains(itemId) else { continue }
                let key = Key(accountId: accountId, itemId: itemId)
                let running = active.filter { $0.accountId == accountId && $0.itemId == itemId }
                try removeLocalFile(records[key])
                deleted.append(itemId)
                if !running.isEmpty {
                    try removeRecords(accountId: accountId, itemIds: deleted)
                    deleted.removeAll(keepingCapacity: true)
                }
                for id in running {
                    _ = await transport?.cancel(id)
                    active.remove(id)
                }
                if !running.isEmpty, unreferencedOnly {
                    // Cancellation yields; a collection may now retain the next song.
                    referenced = Set((collections[accountId] ?? []).flatMap(\.itemIds))
                }
            }
        } catch {
            // A later failure must not leave earlier deletions advertised as playable offline.
            try removeRecords(accountId: accountId, itemIds: deleted)
            throw error
        }
        try removeRecords(accountId: accountId, itemIds: deleted)
    }

    private func removeLocalFile(_ record: DownloadRecord?) throws {
        guard let path = record?.path, let url = downloadURL(path: path) else { return }
        if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            try removeFile(url)
        }
    }

    private func removeRecords(accountId: UUID, itemIds: [String]) throws {
        defer { forgetRecords(accountId: accountId, itemIds: itemIds) }
        try database?.deleteDownloads(accountId: accountId, itemIds: itemIds)
    }

    private func forgetRecords(accountId: UUID, itemIds: [String]) {
        for itemId in itemIds {
            let key = Key(accountId: accountId, itemId: itemId)
            records[key] = nil
            tracks[key] = nil
            resumeData[key] = nil
            links[key] = nil
            progressPublishedAt[key] = nil
            attemptStartBytes[key] = nil
            attemptReceivedBytes[key] = nil
        }
    }

    private func replaceCollection(_ collection: DownloadCollectionRecord) {
        guard
            let index = collections[collection.accountId]?.firstIndex(where: {
                $0.id == collection.id && $0.kind == collection.kind
            })
        else { return }
        collections[collection.accountId]?[index] = collection
    }

    private func localURL(_ record: DownloadRecord) -> URL? {
        guard let path = record.path, let url = downloadURL(path: path),
            FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
        else { return nil }
        return url
    }

    private func downloadURL(path: String) -> URL? {
        let url = directory.appending(path: path).standardizedFileURL
        let root = directory.standardizedFileURL.pathComponents
        guard url.pathComponents.count > root.count, url.pathComponents.starts(with: root) else { return nil }
        return url
    }

    private func publish(
        progress: DownloadProgressUpdate? = nil, receivedBytes: Int64? = nil, progressAccountId: UUID? = nil
    ) async {
        var snapshot = DownloadSnapshot(accountId: accountId, settings: settings)
        snapshotSequence &+= 1
        snapshot.sequence = snapshotSequence
        snapshot.previousItemsRevision = itemsRevision
        snapshot.isOffline = isOffline
        snapshot.hold = hold
        snapshot.error = errorMessage
        if presentationIsDirty || presentedAccountId != accountId {
            let current = records.values.filter { $0.accountId == accountId }.sorted { $0.addedAt < $1.addedAt }
            let updatedItems = current.compactMap { record -> DownloadItem? in
                guard let track = tracks[Key(accountId: record.accountId, itemId: record.itemId)] else { return nil }
                let state: DownloadState =
                    switch record.state {
                    case "downloaded": .downloaded(bytes: record.bytes)
                    case "downloading": .downloading(progress: record.progress >= 0 ? record.progress : nil)
                    case "failed": .failed
                    default: .queued
                    }
                return DownloadItem(
                    track: track, state: state, quality: DownloadQuality(rawValue: record.quality) ?? .original,
                    addedAt: record.addedAt,
                    container: record.path.map { URL(filePath: $0).pathExtension }.flatMap { $0.isEmpty ? nil : $0 })
            }
            if presentedAccountId != accountId || updatedItems != presentedItems {
                let previous = Dictionary(uniqueKeysWithValues: presentedItems.map { ($0.id, $0) })
                snapshot.itemUpdates = updatedItems.filter { presentedAccountId != accountId || previous[$0.id] != $0 }
                let retained = Set(updatedItems.map(\.id))
                snapshot.removedItemIds = presentedItems.compactMap { retained.contains($0.id) ? nil : $0.id }
                presentedItems = updatedItems
                itemsRevision = UUID()
            }
            let downloaded = presentedItems.filter(\.isDownloaded)
            if presentedAccountId != accountId || downloaded != presentedDownloadedItems {
                presentedDownloadedItems = downloaded
                downloadedItemsRevision = UUID()
            }
            let items = Dictionary(uniqueKeysWithValues: presentedItems.map { ($0.id, $0) })
            let updatedCollections = (accountId.flatMap { collections[$0] } ?? [])
                .filter { !$0.itemIds.isEmpty }.sorted { $0.addedAt < $1.addedAt }.map { collection in
                    var memberIds: [String] = []
                    var bytes: Int64 = 0
                    var artworkURL: URL?
                    for id in collection.itemIds {
                        guard let item = items[id] else { continue }
                        if memberIds.isEmpty { artworkURL = item.track.artworkURL }
                        memberIds.append(id)
                        bytes += item.bytes
                    }
                    return DownloadCollection(
                        itemId: collection.id, kind: DownloadCollection.Kind(rawValue: collection.kind) ?? .songs,
                        title: collection.title,
                        subtitle: collection.kind == "savedSongs" || collection.kind == "songs"
                            ? (memberIds.count == 1 ? "1 song" : "\(memberIds.count) songs") : collection.subtitle,
                        artworkURL: collection.artworkURL ?? artworkURL,
                        itemIds: memberIds, bytes: bytes,
                        accountId: collection.accountId, trackStore: tracks
                    )
                }
            if presentedAccountId != accountId || updatedCollections != presentedCollections {
                presentedCollections = updatedCollections
                collectionsRevision = UUID()
            }
            presentedAccountId = accountId
            presentationIsDirty = false
        }
        snapshot.items = presentedItems
        snapshot.itemsRevision = itemsRevision
        snapshot.downloadedItems = presentedDownloadedItems
        snapshot.downloadedItemsRevision = downloadedItemsRevision
        snapshot.collections = presentedCollections
        snapshot.collectionsRevision = collectionsRevision
        snapshot.progress = progress
        if storageIsDirty || storageAccountId != accountId {
            storage.accountBytes = records.values.filter { $0.accountId == accountId }.reduce(0) { $0 + $1.bytes }
            storage.totalBytes = records.values.reduce(0) { $0 + $1.bytes }
            storageAccountId = accountId
            storageIsDirty = false
        } else if let receivedBytes {
            storage.totalBytes += receivedBytes
            if progressAccountId == accountId { storage.accountBytes += receivedBytes }
        }
        // Progress reports come often and reuse a recent answer.
        updateCapacity(within: receivedBytes == nil ? .zero : .seconds(5))
        snapshot.storage = storage
        await observer?(snapshot)
    }

    private static var songFailure: String {
        String(localized: "A song couldn't be downloaded. Try downloading it again.")
    }

    static func playlistSubtitle(songCount: Int) -> String {
        songCount == 1 ? String(localized: "Playlist · 1 song") : String(localized: "Playlist · \(songCount) songs")
    }

    static func savedCollection(accountId: UUID, tracks: [PlayableTrack]) -> DownloadCollectionRecord {
        DownloadCollectionRecord(
            accountId: accountId, id: "saved-songs", kind: "savedSongs", title: String(localized: "Saved Songs"),
            subtitle: tracks.count == 1 ? String(localized: "1 song") : String(localized: "\(tracks.count) songs"),
            itemIds: tracks.map(\.id))
    }

    private static func transcodeSessionId(for record: DownloadRecord) -> String {
        // The same account, song and quality retain their identity even when a background task is restored.
        let identity = "\(record.accountId.uuidString)/\(record.quality)/\(record.itemId)"
        return SHA256.hash(data: Data(identity.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func request(
        track: PlayableTrack, quality: DownloadQuality, connection: JellyfinConnection, allowsCellular: Bool,
        playSessionId: String = UUID().uuidString, capabilities: AllstarrCapabilities? = nil, session: URLSession = .api
    ) async throws -> URLRequest {
        try await request(
            track: track, quality: quality, musicConnection: MusicAccountConnection(connection),
            allowsCellular: allowsCellular, playSessionId: playSessionId, capabilities: capabilities, session: session
        )
    }

    /// The request one download is made with. On an Allstarr server that converts downloads into whole files
    /// (`capabilities`), the server is asked for a signed link at the quality's tier, and the request is that link
    /// alone. Every other server gets its stream route, as before.
    static func request(
        track: PlayableTrack, quality: DownloadQuality, musicConnection connection: MusicAccountConnection,
        allowsCellular: Bool,
        playSessionId: String = UUID().uuidString, capabilities: AllstarrCapabilities? = nil, session: URLSession = .api
    ) async throws -> URLRequest {
        if resolvesThroughAllstarr(connection, capabilities: capabilities), let server = connection.jellyfin {
            let answer = try await AllstarrPlaybackResolver(connection: server, session: session)
                .resolve(trackId: track.id, tier: quality.allstarrTier, purpose: .download)
            return try Self.request(link: answer.url, connection: connection, allowsCellular: allowsCellular)
        }
        var track = track
        // Force the explicitly requested download format, including efficient originals. An original the player can't
        // open keeps its format, so the server converts it instead of sending a file that never plays.
        if quality != .original || playsAsItIs(track.container) { track.container = nil }
        track.bitrate = nil
        let streaming: StreamingQuality =
            switch quality {
            case .original: .original
            case .high: .high
            case .normal: .normal
            // Only Allstarr's converted downloads go lower; the stream route's smallest stands in for both.
            case .small, .smallest: .low
            }
        let resolver = connection.musicStreamResolver(
            settings: .init(onWiFi: streaming, onCellular: streaming), networkKind: { .wifi },
            playSessionId: { playSessionId }
        )
        let source = try await resolver.source(for: track, startOffset: 0)
        let url: URL
        let headers: [String: String]
        switch source {
        case .file(let resolved, let fields, _), .transcode(let resolved, let fields, _):
            url = resolved
            headers = fields
        }
        try connection.securityPolicy.validate(url)
        var request = URLRequest(url: url)
        request.allHTTPHeaderFields = headers
        request.allowsCellularAccess = allowsCellular
        // A personal hotspot or other metered Wi-Fi counts as cellular here, as it does for pausing transfers.
        request.allowsExpensiveNetworkAccess = allowsCellular
        return request
    }

    /// The request for a link Allstarr signed. The link's token authorizes it, so it carries no account header and
    /// goes out exactly as the server wrote it. A server behind a protected address still asks for the listener's
    /// own headers, which go along when the link is at the server's host and nowhere else.
    static func request(link url: URL, connection: MusicAccountConnection, allowsCellular: Bool) throws -> URLRequest {
        try connection.securityPolicy.validate(url)
        var request = URLRequest(url: url)
        for (name, value) in connection.customHeaderFields(for: url) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.allowsCellularAccess = allowsCellular
        request.allowsExpensiveNetworkAccess = allowsCellular
        return request
    }

    /// Whether an account's downloads are asked of Allstarr's playback resolver.
    static func resolvesThroughAllstarr(
        _ connection: MusicAccountConnection, capabilities: AllstarrCapabilities?
    ) -> Bool {
        connection.isAllstarr && connection.jellyfin != nil && capabilities?.resolvesDownloads == true
    }

    /// Whether asking for a link failed for a reason that says nothing about the song: no connection, a server
    /// that is busy or restarting, or a wait that was cancelled.
    static func isPassingTrouble(_ error: any Error) -> Bool {
        if error is CancellationError || ServerError.isPassing(error) { return true }
        if let error = error as? URLError {
            let ownFault: [URLError.Code] = [.badURL, .unsupportedURL, .appTransportSecurityRequiresSecureConnection]
            return !ownFault.contains(error.code)
        }
        switch error as? AllstarrServiceError {
        case .unavailable?: return true
        case .server(let status, _, _)?: return NetworkRetryPolicy.isTransient(status: status)
        default: return false
        }
    }

    /// Whether the player opens this kind of file itself: the formats the stream resolvers send unconverted. One
    /// that isn't named is identified from its bytes.
    static func playsAsItIs(_ container: String?) -> Bool {
        guard let container = container?.lowercased() else { return true }
        return ["flac", "m4a", "mp4", "alac", "aac", "mp3", "wav", "aiff", "aif", "caf"].contains(container)
    }

    /// The container a media type stands for, in the names the player opens files by; nil for one that says nothing
    /// about the audio.
    static func container(forContentType contentType: String?) -> String? {
        switch contentType?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "audio/aac", "audio/aacp", "audio/x-aac", "audio/vnd.dlna.adts": "aac"
        case "audio/mpeg", "audio/mp3": "mp3"
        case "audio/flac", "audio/x-flac": "flac"
        case "audio/mp4", "audio/m4a", "audio/x-m4a": "m4a"
        case "audio/wav", "audio/x-wav", "audio/wave", "audio/vnd.wave": "wav"
        case "audio/aiff", "audio/x-aiff": "aiff"
        case "audio/ogg", "application/ogg": "ogg"
        case "audio/opus": "opus"
        default: nil
        }
    }

    static func relativePath(accountId: UUID, itemId: String, container: String?) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        let name =
            itemId.unicodeScalars.allSatisfy(safe.contains) && !itemId.isEmpty
            ? itemId : "~" + itemId.utf8.map { String(format: "%02x", $0) }.joined()
        let suffix = container?.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return accountId.uuidString + "/" + name + "." + ((suffix?.isEmpty == false ? suffix : nil) ?? "audio")
    }

    private func settingsKey(_ accountId: UUID) -> String { "downloads.\(accountId.uuidString)" }
    private func removedKey(_ accountId: UUID) -> String { "downloadsRemoved.\(accountId.uuidString)" }
}
