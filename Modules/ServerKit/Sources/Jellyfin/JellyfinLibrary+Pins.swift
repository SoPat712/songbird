import Foundation
import JellyfinAPI
import Observation
import SongbirdModels

extension JellyfinLibrary {
    /// The listener's ordered playlist pins in Songbird's per-user display preferences.
    public func pinnedPlaylistIds() async throws -> [String] {
        let pins = try await storedPins(id: "songbird-pins", client: "Songbird")
        guard pins.isEmpty else { return pins }
        // Pins saved before the rename to Songbird live under Aloud's names; they move over once.
        let legacy = try await storedPins(id: "aloud-pins", client: "Aloud")
        if !legacy.isEmpty { try await setPinnedPlaylistIds(legacy) }
        return legacy
    }

    private func storedPins(id: String, client clientName: String) async throws -> [String] {
        let response = try await client.getDisplayPreferences(
            .init(
                path: .init(displayPreferencesId: id),
                query: .init(userId: connection.userId, client: clientName)
            ))
        let preferences = try response.ok.body.json
        let value = preferences.customPrefs?.additionalProperties["pinnedPlaylists"] ?? nil
        var seen: Set<String> = []
        return (value ?? "").split(separator: ",").map(String.init).filter {
            !$0.isEmpty && seen.insert($0).inserted
        }
    }

    /// Replaces only the playlist pin preference, preserving the other display preferences.
    public func setPinnedPlaylistIds(_ ids: [String]) async throws {
        invalidateReads()
        defer { invalidateReads() }
        let response = try await client.getDisplayPreferences(
            .init(
                path: .init(displayPreferencesId: "songbird-pins"),
                query: .init(userId: connection.userId, client: "Songbird")
            ))
        var preferences = try response.ok.body.json
        var custom = preferences.customPrefs ?? .init()
        var seen: Set<String> = []
        custom.additionalProperties["pinnedPlaylists"] = ids.filter {
            !$0.isEmpty && seen.insert($0).inserted
        }.joined(separator: ",")
        preferences.customPrefs = custom
        let updated = try await client.updateDisplayPreferences(
            .init(
                path: .init(displayPreferencesId: "songbird-pins"),
                query: .init(userId: connection.userId, client: "Songbird"),
                body: .json(.init(value1: preferences))
            ))
        _ = try updated.noContent
    }
}

/// One thing pinned to the top of Library: a playlist, or the listener's favorite songs.
public enum PlaylistPin: Identifiable, Hashable, Sendable {
    case favorites
    case playlist(PlaylistSummary)

    public var id: String {
        switch self {
        case .favorites: PlaylistPinStore.favoritesID
        case .playlist(let playlist): playlist.id
        }
    }
}

/// Account-scoped, immediately cached playlist pins with ordered, debounced server writes.
@MainActor
@Observable
public final class PlaylistPinStore {
    /// How many pins show, and so how many can be made.
    public static let limit = 6
    /// The id the favorite songs' pin is saved under, in the same ordered list as the playlists'.
    public nonisolated static let favoritesID = "songbird-favorites"

    /// The pins in the listener's chosen order, available before the network responds. Pins the music library
    /// filter hides stay pinned without showing, so choosing all libraries again brings them back.
    public var pins: [PlaylistPin] {
        shown.map { $0.id == Self.favoritesID ? .favorites : .playlist($0) }
    }
    /// The pinned playlists alone, for the places that list playlists (the sidebar, the Watch, CarPlay, widgets).
    public var playlists: [PlaylistSummary] { shown.filter { $0.id != Self.favoritesID } }
    /// Whether another pin would be one too many.
    public var isFull: Bool { shown.count >= Self.limit }
    private var shown: [PlaylistSummary] { pinned.filter { !filteredIDs.contains($0.id) } }
    /// Every resolved pin, in order, including filtered ones. The favorite songs' pin is kept here as a playlist
    /// with its own id and nothing else, so it is ordered, cached and written with the rest.
    private var pinned: [PlaylistSummary] = []
    private var filteredIDs: Set<String> = []
    /// The last sync failure; local pins remain available for offline use.
    public private(set) var errorMessage: String?
    private let defaults: UserDefaults
    private let now: () -> ContinuousClock.Instant
    private var accountID: UUID?
    private var library: (any MusicLibraryClient)?
    private var generation = UUID()
    private var refreshRequest = UUID()
    private var refreshTask: Task<Void, Never>?
    private var refreshedAt: ContinuousClock.Instant?
    private var revision = 0
    private var pendingWriteID: UUID?
    private var hasPendingWrite: Bool { pendingWriteID != nil }
    private var queuedRevision: Int?
    private var debounce: Task<Void, Never>?
    private var writeTail: Task<Void, Never>?

    /// Creates a pin store using the supplied device cache.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        now = { .now }
    }

    init(defaults: UserDefaults, now: @escaping () -> ContinuousClock.Instant) {
        self.defaults = defaults
        self.now = now
    }

    /// Switches accounts synchronously, displaying that account's cached pins immediately.
    /// Equivalent connection snapshots retain shared refreshes; a changed connection discards them.
    public func use(accountID: UUID?, library: (any MusicLibraryClient)?) {
        let accountChanged = self.accountID != accountID
        let connectionChanged = self.library?.scope != library?.scope
        if accountChanged || connectionChanged {
            debounce?.cancel()
            enqueuePendingWrite()
            invalidateRefresh()
            generation = UUID()
            queuedRevision = nil
        }
        if accountChanged {
            self.accountID = accountID
            revision = 0
            errorMessage = nil
            let cached = accountID.flatMap { cachedPins(for: $0) }
            pinned = cached?.playlists.map(\.summary) ?? []
            filteredIDs = Set(cached?.filteredIDs ?? [])
            pendingWriteID = cached?.pendingWriteID
            if cached != nil { cache() }
        }
        self.library = library
        // Pins kept from before the limit: the first six stay, the rest are unpinned.
        if accountChanged, trimToLimit() { changed() }
    }

    /// Pins a playlist after the ones already pinned, so the order the listener arranged stays as it is (a new pin
    /// used to go to the front). One that is already pinned keeps its place. False when six are
    /// pinned already and this would be a seventh: nothing changes.
    @discardableResult
    public func pin(_ playlist: PlaylistSummary) -> Bool {
        guard accountID != nil else { return false }
        if let index = pinned.firstIndex(where: { $0.id == playlist.id }) {
            // One the library filter hides comes back into view, which counts against the limit like a new pin.
            guard !filteredIDs.contains(playlist.id) || !isFull else { return false }
            pinned[index] = playlist
        } else {
            guard !isFull else { return false }
            pinned.append(playlist)
        }
        filteredIDs.remove(playlist.id)
        changed()
        return true
    }

    /// Pins the listener's favorite songs, as `pin(_:)` does a playlist.
    @discardableResult
    public func pinFavorites() -> Bool { pin(Self.favorites) }

    /// Removes a playlist pin.
    public func unpin(_ id: String) {
        guard pinned.contains(where: { $0.id == id }) else { return }
        pinned.removeAll { $0.id == id }
        filteredIDs.remove(id)
        changed()
    }

    /// Applies a move in the shown pins without changing the relative order of the remaining pins. Filtered
    /// pins keep their places.
    public func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let playlists = shown
        guard source.allSatisfy({ playlists.indices.contains($0) }),
            (0...playlists.count).contains(destination), !source.isEmpty
        else { return }
        let moved = source.sorted().map { playlists[$0] }
        let remaining = playlists.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let insertion = destination - source.filter { $0 < destination }.count
        var reordered = (Array(remaining.prefix(insertion)) + moved + Array(remaining.dropFirst(insertion)))
            .makeIterator()
        pinned = pinned.compactMap { filteredIDs.contains($0.id) ? $0 : reordered.next() }
        changed()
    }

    /// Shares launch refreshes inside `operation`, including calls through a pin-store wrapper.
    /// Explicit refreshes outside this scope continue to read the server immediately.
    public static func sharingRefreshes(_ operation: @MainActor () async -> Void) async {
        await PlaylistPinRefreshContext.$sharesRefreshes.withValue(true, operation: operation)
    }

    /// Reconciles with the server, preserving pin order and removing deleted playlists and ones hidden from
    /// Library on this device. Pass `false` to share an in-flight refresh or a success from the last five
    /// seconds. The default forces a refresh, except within `sharingRefreshes(_:)`.
    public func refresh(force: Bool? = nil) async {
        guard let library, !Task.isCancelled else { return }
        if force ?? !PlaylistPinRefreshContext.sharesRefreshes {
            invalidateRefresh()
            library.invalidateReads()
        } else {
            if let refreshTask {
                await refreshTask.value
                return
            }
            if let refreshedAt, refreshedAt.duration(to: now()) < .seconds(5) { return }
        }
        let request = generation
        let refresh = UUID()
        refreshRequest = refresh
        let task = Task { [weak self] in
            guard let self else { return }
            await self.readPins(library: library, generation: request, refresh: refresh)
            guard self.refreshRequest == refresh else { return }
            self.refreshTask = nil
        }
        refreshTask = task
        await task.value
    }

    private func readPins(library: any MusicLibraryClient, generation request: UUID, refresh: UUID) async {
        await flush()
        // A failed write must not let an older server snapshot replace local edits.
        guard generation == request, refreshRequest == refresh, !hasPendingWrite, !Task.isCancelled else { return }
        let version = revision
        do {
            async let idsRequest = library.pinnedPlaylistIds()
            async let playlistsRequest = library.libraryPlaylists()
            let (ids, available) = try await (idsRequest, playlistsRequest)
            try Task.checkCancellation()
            guard generation == request, refreshRequest == refresh, revision == version else { return }
            var byID: [String: PlaylistSummary] = [:]
            for playlist in available.forAdding { byID[playlist.id] = playlist }
            pinned = ids.compactMap { $0 == Self.favoritesID ? Self.favorites : byID[$0] }
            let shown = Set(available.shown.map(\.id))
            filteredIDs = Set(pinned.map(\.id).filter { $0 != Self.favoritesID && !shown.contains($0) })
            trimToLimit()
            errorMessage = nil
            cache()
            if pinned.map(\.id) != ids {
                changed()
            } else {
                refreshedAt = now()
            }
        } catch {
            guard generation == request, refreshRequest == refresh, revision == version, !Task.isCancelled else {
                return
            }
            errorMessage = "Couldn't sync pinned playlists. Your saved pins are still available."
        }
    }

    private static let favorites = PlaylistSummary(id: favoritesID, name: "", songCount: 0, duration: 0)

    /// Unpins what is past the limit among the pins that show; true when something was.
    @discardableResult
    private func trimToLimit() -> Bool {
        var room = Self.limit
        let kept = pinned.filter { pin in
            if filteredIDs.contains(pin.id) { return true }
            room -= 1
            return room >= 0
        }
        guard kept.count != pinned.count else { return false }
        pinned = kept
        return true
    }

    /// Completes pending writes before a refresh or when leaving the pin editor.
    public func flush() async {
        debounce?.cancel()
        enqueuePendingWrite()
        await writeTail?.value
    }

    private func changed() {
        invalidateRefresh()
        library?.invalidateReads()
        revision += 1
        pendingWriteID = UUID()
        cache()
        debounce?.cancel()
        debounce = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            self?.enqueuePendingWrite()
        }
    }

    private func invalidateRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
        refreshedAt = nil
        refreshRequest = UUID()
    }

    private func enqueuePendingWrite() {
        guard let pendingWriteID, let accountID, queuedRevision != revision, let library else { return }
        let ids = pinned.map(\.id)
        let request = generation
        let version = revision
        queuedRevision = version
        let previous = writeTail
        // Wait for an in-flight write so an older response cannot overwrite a newer order.
        writeTail = Task { [weak self] in
            await previous?.value
            do {
                try await library.setPinnedPlaylistIds(ids)
                guard let self else { return }
                self.acknowledgeWrite(accountID: accountID, pendingWriteID: pendingWriteID)
                guard self.generation == request else { return }
                if self.queuedRevision == version { self.queuedRevision = nil }
            } catch {
                guard let self, self.generation == request else { return }
                if self.queuedRevision == version { self.queuedRevision = nil }
                guard self.revision == version else { return }
                self.errorMessage = "Couldn't sync pinned playlists. Your change is saved on this device."
            }
        }
    }

    private func cacheKey(_ id: UUID) -> String { "playlists.pins.\(id.uuidString)" }

    private func cachedPins(for accountID: UUID) -> CachedPins? {
        guard let data = defaults.data(forKey: cacheKey(accountID)) else { return nil }
        if let cached = try? JSONDecoder().decode(CachedPins.self, from: data) { return cached }
        guard let playlists = try? JSONDecoder().decode([CachedPlaylist].self, from: data) else { return nil }
        return CachedPins(playlists: playlists, pendingWriteID: nil)
    }

    private func cache() {
        guard let accountID else { return }
        cache(
            CachedPins(
                playlists: pinned.map(CachedPlaylist.init), pendingWriteID: pendingWriteID,
                filteredIDs: filteredIDs.isEmpty ? nil : filteredIDs.sorted()
            ), for: accountID)
    }

    private func cache(_ pins: CachedPins, for accountID: UUID) {
        guard let data = try? JSONEncoder().encode(pins) else { return }
        defaults.set(data, forKey: cacheKey(accountID))
    }

    private func acknowledgeWrite(accountID: UUID, pendingWriteID: UUID) {
        // A response may arrive after an account switch or a newer edit to the same account.
        if var cached = cachedPins(for: accountID), cached.pendingWriteID == pendingWriteID {
            cached.pendingWriteID = nil
            cache(cached, for: accountID)
        }
        guard self.accountID == accountID, self.pendingWriteID == pendingWriteID else { return }
        self.pendingWriteID = nil
        errorMessage = nil
    }
}

private enum PlaylistPinRefreshContext {
    @TaskLocal static var sharesRefreshes = false
}

private struct CachedPins: Codable {
    let playlists: [CachedPlaylist]
    var pendingWriteID: UUID?
    /// Pins the music library filter hides.
    var filteredIDs: [String]?
}

private struct CachedPlaylist: Codable {
    let id: String
    let name: String
    let songCount: Int
    let duration: TimeInterval
    let artworkURL: URL?
    let dateCreated: Date?

    init(_ playlist: PlaylistSummary) {
        id = playlist.id
        name = playlist.name
        songCount = playlist.songCount
        duration = playlist.duration
        artworkURL = playlist.artworkURL
        dateCreated = playlist.dateCreated
    }

    var summary: PlaylistSummary {
        PlaylistSummary(
            id: id, name: name, songCount: songCount, duration: duration, artworkURL: artworkURL,
            dateCreated: dateCreated)
    }
}
