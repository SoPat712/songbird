import Foundation
import PlaybackEngine
import SongbirdModels

/// A song kept on this iPhone from listening, which On this iPhone lists beside downloads.
public struct SongCacheItem: Sendable, Equatable {
    public let track: PlayableTrack
    /// When it last played, or was saved ahead of playing.
    public let lastPlayed: Date

    public init(track: PlayableTrack, lastPlayed: Date) {
        self.track = track
        self.lastPlayed = lastPlayed
    }
}

/// Recently played streamed songs kept on this iPhone, per account, so replays and short dead
/// zones don't need the network. The song played longest ago leaves first.
public actor SongCache {
    /// The cache the app's player uses, in Caches/Songs.
    public static let shared = SongCache()

    struct Entry: Sendable {
        var file: URL
        var bytes: Int64
        var lastPlayed: Date
        /// Kept only while its song is playing or next, because the cache is off.
        var isTransient = false
    }

    let directory: URL
    private let limit: @Sendable () -> SongCacheLimit
    private let now: @Sendable () -> Date
    private var startup: Task<[SongCacheKey: Entry], Never>?
    private var entries: [SongCacheKey: Entry] = [:]
    private var retainedAccounts: Set<UUID>?
    private var playingItem: String?
    private var heldItems: Set<String> = []
    /// Songs' details read back from `.tracks`, by account and item.
    private var trackRecords: [TrackRecordKey: PlayableTrack] = [:]
    private var changeListeners: [UUID: AsyncStream<Void>.Continuation] = [:]

    private struct TrackRecordKey: Hashable {
        let accountId: UUID
        let itemId: String
    }

    /// Creates a cache under `directory` that reads its limit and the time from the closures.
    public init(
        directory: URL = URL.cachesDirectory.appending(path: "Songs", directoryHint: .isDirectory),
        limit: @escaping @Sendable () -> SongCacheLimit = { SongCacheLimit.saved() },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.directory = directory
        self.limit = limit
        self.now = now
        startup = Task.detached(priority: .utility) {
            Self.loadEntries(directory)
        }
    }

    // MARK: Playing from the cache

    /// The cached file for this exact variant, counted as a play.
    func source(for key: SongCacheKey) async -> StreamSource? {
        await prepare()
        guard let entry = entries[key] else { return nil }
        guard FileManager.default.fileExists(atPath: entry.file.path(percentEncoded: false)) else {
            // The system can empty Caches when the phone runs low on space; the song leaves the lists too.
            remove(key)
            return nil
        }
        touch(key)
        return .file(url: entry.file, headers: [:], container: SongCacheKey.container(of: entry.file))
    }

    /// The most recently played cached variant of a song, for when there's no network.
    func anySource(accountId: UUID, itemId: String) async -> (key: SongCacheKey, source: StreamSource)? {
        await prepare()
        let candidates = entries.filter { $0.key.accountId == accountId && $0.key.itemId == itemId }
            .sorted { $0.value.lastPlayed > $1.value.lastPlayed }
        for (key, _) in candidates {
            if let source = await source(for: key) { return (key, source) }
        }
        return nil
    }

    /// The file of the variant played last, for looking at it: nothing counts as a play.
    func latestFile(accountId: UUID, itemId: String) async -> URL? {
        await prepare()
        return entries.filter { $0.key.accountId == accountId && $0.key.itemId == itemId }.values
            .sorted { $0.lastPlayed > $1.lastPlayed }
            .first { FileManager.default.fileExists(atPath: $0.file.path(percentEncoded: false)) }?.file
    }

    /// What the server said of the song when its file was kept.
    func details(for key: SongCacheKey) async -> PlayableTrack? {
        await prepare()
        return track(accountId: key.accountId, itemId: key.itemId)
    }

    /// Throws away a cached file that came back empty, short or unplayable, so its song streams.
    func discard(_ key: SongCacheKey) async {
        await prepare()
        remove(key)
    }

    /// Throws away every cached quality of a song, whose recording on the server is another one now.
    func discard(accountId: UUID, itemId: String) async {
        await prepare()
        for key in entries.keys where key.accountId == accountId && key.itemId == itemId { remove(key) }
    }

    /// The account's cached songs, most recently played first: one per song whatever its variants. Songs cached
    /// before their details were kept (or kept only while the cache is off) aren't listed.
    public func cachedSongs(accountId: UUID) async -> [SongCacheItem] {
        await prepare()
        var latest: [String: Date] = [:]
        for (key, entry) in entries where key.accountId == accountId && !entry.isTransient {
            latest[key.itemId] = max(latest[key.itemId] ?? .distantPast, entry.lastPlayed)
        }
        return latest.compactMap { itemId, lastPlayed in
            track(accountId: accountId, itemId: itemId).map { SongCacheItem(track: $0, lastPlayed: lastPlayed) }
        }
        .sorted { $0.lastPlayed != $1.lastPlayed ? $0.lastPlayed > $1.lastPlayed : $0.track.id < $1.track.id }
    }

    /// Yields after songs join, leave or play from the cache, coalescing bursts; ends when the listener stops.
    public func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        changeListeners[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.stopListening(id) }
        }
        return stream
    }

    private func stopListening(_ id: UUID) {
        changeListeners[id] = nil
    }

    private func announceChange() {
        for listener in changeListeners.values { listener.yield() }
    }

    /// The account's cached songs, with or without details: each plays offline.
    public func cachedItemIDs(accountId: UUID) async -> Set<String> {
        await prepare()
        return Set(entries.filter { $0.key.accountId == accountId && !$0.value.isTransient }.map(\.key.itemId))
    }

    /// Drops songs whose files the system removed while the app was away (it empties Caches when space runs low).
    public func pruneMissing() async {
        await prepare()
        for (key, entry) in entries
        where !FileManager.default.fileExists(atPath: entry.file.path(percentEncoded: false)) {
            remove(key)
        }
    }

    /// Whether this exact variant is cached, without counting a play.
    func contains(_ key: SongCacheKey) async -> Bool {
        await prepare()
        guard let entry = entries[key] else { return false }
        return FileManager.default.fileExists(atPath: entry.file.path(percentEncoded: false))
    }

    // MARK: Adding songs

    /// Links a finished stream's file into the cache's staging folder right away, before the stream
    /// can delete it. Returns nil when the cache is off or the file can't be kept.
    nonisolated func stage(_ file: URL) -> URL? {
        guard limit() != .off else { return nil }
        let staged = directory.appending(path: ".incoming", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString)
        do {
            try FileManager.default.createDirectory(
                at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
            do { try FileManager.default.linkItem(at: file, to: staged) } catch {
                try FileManager.default.copyItem(at: file, to: staged)
            }
            return staged
        } catch {
            try? FileManager.default.removeItem(at: staged)
            return nil
        }
    }

    /// Takes ownership of a complete file and keeps it for `key`. A prefetched file is still kept
    /// while the cache is off, until its song has played or left the queue.
    func insert(
        _ file: URL, for key: SongCacheKey, container: String?, prefetched: Bool = false, track: PlayableTrack? = nil
    ) async {
        await prepare()
        let isOff = limit() == .off
        let accountRemoved = retainedAccounts.map { !$0.contains(key.accountId) } ?? false
        guard !accountRemoved, !isOff || (prefetched && heldItems.contains(key.itemId)) else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        let destination = key.file(in: directory, container: container)
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let previous = entries[key]?.file { try? FileManager.default.removeItem(at: previous) }
            try? FileManager.default.removeItem(at: destination)
            do { try FileManager.default.moveItem(at: file, to: destination) } catch {
                try FileManager.default.copyItem(at: file, to: destination)
                try? FileManager.default.removeItem(at: file)
            }
            var excluded = URLResourceValues()
            excluded.isExcludedFromBackup = true
            var stored = destination
            try? stored.setResourceValues(excluded)
        } catch {
            try? FileManager.default.removeItem(at: file)
            entries[key] = nil
            return
        }
        let bytes = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        entries[key] = Entry(file: destination, bytes: bytes, lastPlayed: now(), isTransient: isOff)
        if let track, track.id == key.itemId { saveTrack(track, accountId: key.accountId) }
        persistPlayDate(of: key)
        trim()
        announceChange()
    }

    // MARK: What's playing

    /// Protects the playing song's files and keeps prefetched files of held songs while the cache is off.
    func setActive(playing: String?, held: Set<String>) async {
        await prepare()
        playingItem = playing
        heldItems = held
        for (key, entry) in entries where entry.isTransient && !held.contains(key.itemId) && key.itemId != playing {
            remove(key)
        }
    }

    // MARK: Limit and storage

    /// Trims to the saved limit right away; Off clears everything but the playing song.
    public func applyLimit() async {
        await prepare()
        if limit() == .off {
            for key in entries.keys where key.itemId != playingItem { remove(key) }
        } else {
            for key in entries.keys { entries[key]?.isTransient = false }
            trim()
        }
    }

    /// Bytes the cache holds across accounts.
    public func byteCount() async -> Int64 {
        await prepare()
        return entries.values.reduce(0) { $0 + $1.bytes }
    }

    /// Removes every cached song except the one playing.
    public func removeAll() async {
        await prepare()
        for key in entries.keys where key.itemId != playingItem { remove(key) }
    }

    /// Removes the songs of accounts that signed out, including folders left by an earlier launch.
    public func retainAccounts(_ accountIds: Set<UUID>) async {
        await prepare()
        retainedAccounts = accountIds
        for key in entries.keys where !accountIds.contains(key.accountId) { remove(key) }
        let folders =
            (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            guard let id = UUID(uuidString: folder.lastPathComponent), !accountIds.contains(id) else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
        let trackFolders =
            (try? FileManager.default.contentsOfDirectory(at: tracksDirectory, includingPropertiesForKeys: nil)) ?? []
        for folder in trackFolders {
            guard let id = UUID(uuidString: folder.lastPathComponent), !accountIds.contains(id) else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
        trackRecords = trackRecords.filter { accountIds.contains($0.key.accountId) }
    }

    // MARK: Internals

    private func prepare() async {
        guard let startup else { return }
        let loaded = await startup.value
        guard self.startup != nil else { return }
        self.startup = nil
        // Files added during startup are newer than what's on disk.
        entries = loaded.merging(entries) { _, added in added }
        // A transient file from an earlier launch is no longer held by anything.
        if limit() == .off {
            for key in entries.keys where key.itemId != playingItem { remove(key) }
        } else {
            trim()
        }
    }

    private func touch(_ key: SongCacheKey) {
        entries[key]?.lastPlayed = now()
        persistPlayDate(of: key)
        // Not announced: every seek plays from the cache, and re-listing on each one made every screen reading the
        // cached songs redraw as playback resumed (a 160–380 ms freeze after each lyric tap).
    }

    private func persistPlayDate(of key: SongCacheKey) {
        guard let entry = entries[key] else { return }
        // The modification date carries the play date across launches.
        try? FileManager.default.setAttributes(
            [.modificationDate: entry.lastPlayed], ofItemAtPath: entry.file.path(percentEncoded: false)
        )
    }

    private func trim() {
        let limit = limit()
        guard limit != .off else { return }
        let playing = Set(entries.keys.filter { $0.itemId == playingItem })
        let candidates = entries.map {
            CacheEviction.Entry(id: $0.key, bytes: $0.value.bytes, lastUsed: $0.value.lastPlayed)
        }
        for key in CacheEviction.victims(candidates, fittingIn: limit.bytes, keeping: playing) { remove(key) }
    }

    private func remove(_ key: SongCacheKey) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        try? FileManager.default.removeItem(at: entry.file)
        announceChange()
        // The details go with the song's last variant.
        guard !entries.keys.contains(where: { $0.accountId == key.accountId && $0.itemId == key.itemId }) else {
            return
        }
        trackRecords[TrackRecordKey(accountId: key.accountId, itemId: key.itemId)] = nil
        try? FileManager.default.removeItem(at: trackFile(accountId: key.accountId, itemId: key.itemId))
    }

    // MARK: Songs' details

    /// Beside the account folders; its name isn't an account id, so loading entries skips it.
    private var tracksDirectory: URL { directory.appending(path: ".tracks", directoryHint: .isDirectory) }

    private func trackFile(accountId: UUID, itemId: String) -> URL {
        SongCacheKey(accountId: accountId, itemId: itemId, variant: .original).file(
            in: tracksDirectory, container: "json")
    }

    private func saveTrack(_ track: PlayableTrack, accountId: UUID) {
        let record = TrackRecordKey(accountId: accountId, itemId: track.id)
        guard trackRecords[record] != track else { return }
        let file = trackFile(accountId: accountId, itemId: track.id)
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(track).write(to: file, options: .atomic)
            trackRecords[record] = track
        } catch {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func track(accountId: UUID, itemId: String) -> PlayableTrack? {
        let record = TrackRecordKey(accountId: accountId, itemId: itemId)
        if let known = trackRecords[record] { return known }
        guard let data = try? Data(contentsOf: trackFile(accountId: accountId, itemId: itemId)),
            let track = try? JSONDecoder().decode(PlayableTrack.self, from: data), track.id == itemId
        else { return nil }
        trackRecords[record] = track
        return track
    }

    private static func loadEntries(_ directory: URL) -> [SongCacheKey: Entry] {
        let manager = FileManager.default
        // Staged files belong to streams of an earlier launch that never finished adopting them.
        try? manager.removeItem(at: directory.appending(path: ".incoming", directoryHint: .isDirectory))
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let folders = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var entries: [SongCacheKey: Entry] = [:]
        for folder in folders where UUID(uuidString: folder.lastPathComponent) != nil {
            let files = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
            for file in files {
                guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else {
                    continue
                }
                guard let key = SongCacheKey(file: file), entries[key] == nil else {
                    try? manager.removeItem(at: file)
                    continue
                }
                entries[key] = Entry(
                    file: file, bytes: Int64(values.fileSize ?? 0),
                    lastPlayed: values.contentModificationDate ?? .distantPast
                )
            }
        }
        return entries
    }
}
