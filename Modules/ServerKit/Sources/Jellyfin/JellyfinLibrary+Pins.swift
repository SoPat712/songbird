import Foundation
import JellyfinAPI
import Observation
import SongbirdModels

/// What a pin is saved as: which thing of the server's it is.
public struct PinReference: Hashable, Sendable {
    /// Open, so that a kind added by a later version keeps its place when this one saves the pins.
    public struct Kind: Hashable, Sendable {
        let name: String

        /// The favorite songs' pin counts as a playlist with an id of its own.
        public static let playlist = Kind(name: "playlist")
        public static let album = Kind(name: "album")
        public static let artist = Kind(name: "artist")
    }

    public let kind: Kind
    public let id: String

    public init(kind: Kind, id: String) {
        self.kind = kind
        self.id = id
    }

    /// Music from one of allstarr's services, which only a server running allstarr can open.
    public var isStreamed: Bool {
        kind != .playlist && ["ext-", "alb_", "art_"].contains(where: id.hasPrefix)
    }

    init?(stored: String) {
        let parts = stored.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        self.init(kind: Kind(name: String(parts[0])), id: String(parts[1]))
    }

    var stored: String { "\(kind.name):\(id)" }

    /// The pins two saved lists make together. Versions of the app that pin nothing but playlists read and write only
    /// the playlists' own list, so that one decides which playlists are pinned and how they follow each other;
    /// `pins` says where the albums and artists stand among them. A playlist only the first list knows comes last.
    static func merged(_ pins: [PinReference], playlists: [String]) -> [PinReference] {
        let listed = Set(playlists)
        var rest = playlists[...]
        let placed = pins.filter { $0.kind != .playlist || listed.contains($0.id) }.map { pin in
            guard pin.kind == .playlist, let next = rest.popFirst() else { return pin }
            return PinReference(kind: .playlist, id: next)
        }
        return placed + rest.map { PinReference(kind: .playlist, id: $0) }
    }
}

/// What the server says about a pinned album or artist.
public enum PinnedMusic: Hashable, Sendable {
    case found(PlaylistPin)
    /// Deleted, or no longer the listener's to see.
    case gone
}

extension JellyfinLibrary {
    /// The playlists' ids alone, in order: all that versions before albums and artists read and write.
    private static let playlistPinsKey = "pinnedPlaylists"
    /// Every pin in order, with its kind.
    private static let pinsKey = "pins"

    /// Streamed albums and artists open only where allstarr answers.
    public var opensStreamedMusic: Bool { connection.isAllstarr }

    /// The listener's ordered pins in Songbird's per-user display preferences.
    public func pins() async throws -> [PinReference] {
        if let pins = try await storedPins(id: "songbird-pins", client: "Songbird") { return pins }
        // Pins saved before the rename to Songbird live under Aloud's names; they move over once.
        let legacy = try await storedPins(id: "aloud-pins", client: "Aloud") ?? []
        if !legacy.isEmpty { try await setPins(legacy) }
        return legacy
    }

    /// The pins kept under these names; nil where none were ever saved.
    private func storedPins(id: String, client clientName: String) async throws -> [PinReference]? {
        let response = try await client.getDisplayPreferences(
            .init(
                path: .init(displayPreferencesId: id),
                query: .init(userId: connection.userId, client: clientName)
            ))
        let custom = try response.ok.body.json.customPrefs?.additionalProperties ?? [:]
        let playlists = (custom[Self.playlistPinsKey] ?? nil).map(Self.entries)
        let pins = (custom[Self.pinsKey] ?? nil).map { Self.entries($0).compactMap(PinReference.init(stored:)) }
        guard let playlists else { return pins }
        return PinReference.merged(pins ?? [], playlists: playlists)
    }

    private static func entries(_ stored: String) -> [String] {
        var seen: Set<String> = []
        return stored.split(separator: ",").map(String.init).filter { seen.insert($0).inserted }
    }

    /// Replaces only the pins, preserving the other display preferences. They are written twice, as every version of
    /// the app reads them: an album in the playlists' list would be thrown out by one that knows playlists only.
    public func setPins(_ pins: [PinReference]) async throws {
        invalidateReads()
        defer { invalidateReads() }
        let response = try await client.getDisplayPreferences(
            .init(
                path: .init(displayPreferencesId: "songbird-pins"),
                query: .init(userId: connection.userId, client: "Songbird")
            ))
        var preferences = try response.ok.body.json
        var custom = preferences.customPrefs ?? .init()
        var seen: Set<PinReference> = []
        let pins = pins.filter { !$0.id.isEmpty && seen.insert($0).inserted }
        custom.additionalProperties[Self.playlistPinsKey] = pins.filter { $0.kind == .playlist }.map(\.id)
            .joined(separator: ",")
        custom.additionalProperties[Self.pinsKey] = pins.map(\.stored).joined(separator: ",")
        preferences.customPrefs = custom
        let updated = try await client.updateDisplayPreferences(
            .init(
                path: .init(displayPreferencesId: "songbird-pins"),
                query: .init(userId: connection.userId, client: "Songbird"),
                body: .json(.init(value1: preferences))
            ))
        _ = try updated.noContent
    }

    /// Looks up pinned albums and artists. One the server couldn't be asked about is left out of the answer.
    public func pinnedMusic(_ pins: [PinReference]) async -> [PinReference: PinnedMusic] {
        let pins = pins.filter { $0.kind == .album || $0.kind == .artist }
        var answers: [PinReference: PinnedMusic] = [:]
        // The library's own come in one answer. A service's are asked one by one: allstarr reads each of them there.
        let library = pins.filter { !$0.isStreamed }
        if !library.isEmpty {
            var query = Operations.GetItems.Input.Query()
            query.userId = connection.userId
            query.ids = library.map(\.id)
            query.fields = [.childCount]
            query.enableImageTypes = [.primary]
            query.enableUserData = false
            guard let items = try? await client.getItems(.init(query: query)).ok.body.json.items else { return [:] }
            for pin in library {
                guard let item = items.first(where: { $0.id == pin.id }), let found = self.pin(pin, item: item) else {
                    continue
                }
                answers[pin] = .found(found)
            }
        }
        for pin in pins where answers[pin] == nil {
            guard !Task.isCancelled else { break }
            // Missing from a list isn't proof enough to unpin something; "not found" for the thing itself is.
            answers[pin] = try? await pinnedItem(pin)
        }
        return answers
    }

    private func pinnedItem(_ pin: PinReference) async throws -> PinnedMusic? {
        let response = try await client.getItem(
            .init(path: .init(itemId: pin.id), query: .init(userId: connection.userId)))
        if case .undocumented(statusCode: 404, _) = response { return .gone }
        return self.pin(pin, item: try response.ok.body.json).map(PinnedMusic.found)
    }

    private func pin(_ pin: PinReference, item: Components.Schemas.BaseItemDto) -> PlaylistPin? {
        guard item.id == pin.id else { return nil }
        return pin.kind == .artist
            ? (try? collectionArtistSummary(from: item)).map(PlaylistPin.artist)
            : (try? albumSummary(from: item)).map(PlaylistPin.album)
    }
}

/// One thing pinned to the top of Library: a playlist, an album, an artist, or the listener's favorite songs.
public enum PlaylistPin: Identifiable, Hashable, Sendable {
    case favorites
    case playlist(PlaylistSummary)
    case album(AlbumSummary)
    case artist(ArtistSummary)

    public var id: String {
        switch self {
        case .favorites: PlaylistPinStore.favoritesID
        case .playlist(let playlist): playlist.id
        case .album(let album): album.id
        case .artist(let artist): artist.id
        }
    }

    public var reference: PinReference {
        switch self {
        case .favorites, .playlist: PinReference(kind: .playlist, id: id)
        case .album: PinReference(kind: .album, id: id)
        case .artist: PinReference(kind: .artist, id: id)
        }
    }

    /// Whether its page can be opened from nothing but its id, as after a restart. The Jellyfin routes the pages load
    /// from know allstarr's streamed music by its services' ids and refuse allstarr's own.
    public var isPinnable: Bool {
        reference.kind == .playlist || !["alb_", "art_"].contains(where: id.hasPrefix)
    }
}

/// Account-scoped, immediately cached pins with ordered, debounced server writes.
@MainActor
@Observable
public final class PlaylistPinStore {
    /// How many pins show, and so how many can be made.
    public static let limit = 6
    /// The id the favorite songs' pin is saved under, in the same ordered list as the playlists'.
    public nonisolated static let favoritesID = "songbird-favorites"

    /// The pins in the listener's chosen order, available before the network responds. Pins the music library
    /// filter hides stay pinned without showing, so choosing all libraries again brings them back.
    public var pins: [PlaylistPin] { shown.compactMap(\.pin) }
    /// The pinned playlists alone, for the places that list playlists (the Watch, CarPlay, widgets).
    public var playlists: [PlaylistSummary] {
        pins.compactMap { if case .playlist(let playlist) = $0 { playlist } else { nil } }
    }
    /// Whether another pin would be one too many.
    public var isFull: Bool { shown.count >= Self.limit }
    private var shown: [Entry] {
        Array(pinned.lazy.filter { $0.pin != nil && !self.filteredIDs.contains($0.reference.id) }.prefix(Self.limit))
    }

    private struct Entry: Equatable {
        let reference: PinReference
        /// Nil while this device doesn't know the thing by name: pinned elsewhere and not looked up yet, or of a kind
        /// this version doesn't have. It keeps its place in what is saved.
        var pin: PlaylistPin?

        init(_ pin: PlaylistPin) {
            reference = pin.reference
            self.pin = pin
        }

        init(reference: PinReference, pin: PlaylistPin?) {
            self.reference = reference
            self.pin = pin
        }
    }

    /// Every pin in order, including those that don't show.
    private var pinned: [Entry] = []
    /// Playlists outside the chosen music libraries, and streamed music on a server that can't open it.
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
    private var streamedLookup: Task<Void, Never>?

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
            streamedLookup?.cancel()
            generation = UUID()
            queuedRevision = nil
        }
        if accountChanged {
            self.accountID = accountID
            revision = 0
            errorMessage = nil
            let cached = accountID.flatMap { cachedPins(for: $0) }
            pinned = cached?.playlists.map { Entry(reference: $0.reference, pin: $0.pin) } ?? []
            filteredIDs = Set(cached?.filteredIDs ?? [])
            pendingWriteID = cached?.pendingWriteID
            if cached != nil { cache() }
        }
        self.library = library
        // Pins kept from before the limit: the first six stay, the rest are unpinned.
        if accountChanged, trimToLimit() { changed() }
    }

    /// Pins something after the ones already pinned, so the order the listener arranged stays as it is (a new pin
    /// used to go to the front). One that is already pinned keeps its place. False when six are
    /// pinned already and this would be a seventh: nothing changes.
    @discardableResult
    public func pin(_ pin: PlaylistPin) -> Bool {
        guard accountID != nil else { return false }
        let entry = Entry(pin)
        if let index = pinned.firstIndex(where: { $0.reference == entry.reference }) {
            // One that doesn't show comes back into view, which counts against the limit like a new pin.
            guard !isFull || shown.contains(where: { $0.reference == entry.reference }) else { return false }
            pinned[index] = entry
        } else {
            guard !isFull else { return false }
            pinned.append(entry)
        }
        filteredIDs.remove(pin.id)
        changed()
        return true
    }

    /// Pins a playlist.
    @discardableResult
    public func pin(_ playlist: PlaylistSummary) -> Bool { pin(.playlist(playlist)) }

    /// Pins the listener's favorite songs.
    @discardableResult
    public func pinFavorites() -> Bool { pin(.favorites) }

    /// Removes a pin.
    public func unpin(_ id: String) {
        guard pinned.contains(where: { $0.reference.id == id }) else { return }
        pinned.removeAll { $0.reference.id == id }
        filteredIDs.remove(id)
        changed()
    }

    /// Applies a move in the shown pins without changing the relative order of the remaining pins. Pins that don't
    /// show keep their places.
    public func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let shown = shown
        guard source.allSatisfy({ shown.indices.contains($0) }),
            (0...shown.count).contains(destination), !source.isEmpty
        else { return }
        let moved = source.sorted().map { shown[$0] }
        let remaining = shown.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let insertion = destination - source.filter { $0 < destination }.count
        var reordered = (Array(remaining.prefix(insertion)) + moved + Array(remaining.dropFirst(insertion)))
            .makeIterator()
        let movable = Set(shown.map(\.reference))
        pinned = pinned.compactMap { movable.contains($0.reference) ? reordered.next() : $0 }
        changed()
    }

    /// Shares launch refreshes inside `operation`, including calls through a pin-store wrapper.
    /// Explicit refreshes outside this scope continue to read the server immediately.
    public static func sharingRefreshes(_ operation: @MainActor () async -> Void) async {
        await PlaylistPinRefreshContext.$sharesRefreshes.withValue(true, operation: operation)
    }

    /// Reconciles with the server, preserving pin order and removing what was deleted and playlists hidden from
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
            async let pinsRequest = library.pins()
            async let playlistsRequest = library.libraryPlaylists()
            let (saved, available) = try await (pinsRequest, playlistsRequest)
            try Task.checkCancellation()
            guard generation == request, refreshRequest == refresh, revision == version else { return }
            pinned = entries(saved, available: available)
            let shown = Set(available.shown.map(\.id))
            filteredIDs = Set(
                pinned.map(\.reference).filter { pin in
                    guard pin.kind == .playlist else { return pin.isStreamed && !library.opensStreamedMusic }
                    return pin.id != Self.favoritesID && !shown.contains(pin.id)
                }.map(\.id))
            trimToLimit()
            errorMessage = nil
            cache()
            lookUpStreamedMusic(in: library)
            // The playlists show without waiting for this. An album or artist that can't be asked about now stays as
            // it was last known.
            let music = pinned.map(\.reference).filter { $0.kind != .playlist && !$0.isStreamed }
            if !music.isEmpty {
                let answers = await library.pinnedMusic(music)
                guard generation == request, refreshRequest == refresh, revision == version, !Task.isCancelled else {
                    return
                }
                apply(answers)
            }
            if pinned.map(\.reference) != saved {
                changed()
            } else {
                refreshedAt = now()
            }
        } catch {
            guard generation == request, refreshRequest == refresh, revision == version, !Task.isCancelled else {
                return
            }
            errorMessage = "Couldn't sync your pins. The saved ones are still available."
        }
    }

    /// The saved pins with what this device can call them: the server's playlists, and albums and artists as they
    /// were last known. A playlist the server doesn't list any more is left out.
    private func entries(_ saved: [PinReference], available: LibraryPlaylists) -> [Entry] {
        let playlists = Dictionary(available.forAdding.map { ($0.id, $0) }) { first, _ in first }
        let known = Dictionary(pinned.map { ($0.reference, $0.pin) }) { first, _ in first }
        return saved.compactMap { reference in
            guard reference.kind == .playlist else { return Entry(reference: reference, pin: known[reference] ?? nil) }
            if reference.id == Self.favoritesID { return Entry(.favorites) }
            return playlists[reference.id].map { Entry(.playlist($0)) }
        }
    }

    private func apply(_ answers: [PinReference: PinnedMusic]) {
        var updated = pinned.filter { answers[$0.reference] != .gone }
        for index in updated.indices {
            if case .found(let pin) = answers[updated[index].reference] { updated[index].pin = pin }
        }
        guard updated != pinned else { return }
        pinned = updated
        cache()
    }

    /// Names the streamed albums and artists that were pinned on another device. Their service can take many seconds,
    /// so nothing waits for it, and one it doesn't have at the moment stays pinned.
    private func lookUpStreamedMusic(in library: any MusicLibraryClient) {
        streamedLookup?.cancel()
        let unnamed = pinned.filter { $0.pin == nil && $0.reference.isStreamed }.map(\.reference)
        guard library.opensStreamedMusic, !unnamed.isEmpty else { return }
        streamedLookup = Task { [weak self] in
            for reference in unnamed {
                let answers = await library.pinnedMusic([reference])
                guard !Task.isCancelled else { return }
                self?.apply(answers.filter { $0.value != .gone })
            }
        }
    }

    /// Returns once the streamed pins under way have their names.
    func waitForStreamedMusic() async { await streamedLookup?.value }

    /// Unpins playlists past the sixth, kept from before there was a limit; true when something was. A version that
    /// counts only playlists can add one to six pins of all kinds: those stay, and show once there is room.
    @discardableResult
    private func trimToLimit() -> Bool {
        var room = Self.limit
        let kept = pinned.filter { entry in
            guard entry.reference.kind == .playlist, !filteredIDs.contains(entry.reference.id) else { return true }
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
        let pins = pinned.map(\.reference)
        let request = generation
        let version = revision
        queuedRevision = version
        let previous = writeTail
        // Wait for an in-flight write so an older response cannot overwrite a newer order.
        writeTail = Task { [weak self] in
            await previous?.value
            do {
                try await library.setPins(pins)
                guard let self else { return }
                self.acknowledgeWrite(accountID: accountID, pendingWriteID: pendingWriteID)
                guard self.generation == request else { return }
                if self.queuedRevision == version { self.queuedRevision = nil }
            } catch {
                guard let self, self.generation == request else { return }
                if self.queuedRevision == version { self.queuedRevision = nil }
                guard self.revision == version else { return }
                self.errorMessage = "Couldn't sync your pins. Your change is saved on this device."
            }
        }
    }

    private func cacheKey(_ id: UUID) -> String { "playlists.pins.\(id.uuidString)" }

    private func cachedPins(for accountID: UUID) -> CachedPins? {
        guard let data = defaults.data(forKey: cacheKey(accountID)) else { return nil }
        if let cached = try? JSONDecoder().decode(CachedPins.self, from: data) { return cached }
        guard let playlists = try? JSONDecoder().decode([CachedPin].self, from: data) else { return nil }
        return CachedPins(playlists: playlists, pendingWriteID: nil)
    }

    private func cache() {
        guard let accountID else { return }
        cache(
            CachedPins(
                playlists: pinned.map { CachedPin($0.reference, pin: $0.pin) }, pendingWriteID: pendingWriteID,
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
    /// Every pin in order, under the name it had when only playlists could be pinned.
    let playlists: [CachedPin]
    var pendingWriteID: UUID?
    /// Pins that are kept without showing.
    var filteredIDs: [String]?
}

/// A pin with what its tile shows, so it draws before the server answers and without one.
private struct CachedPin: Codable {
    /// Missing from caches written when only playlists could be pinned.
    let kind: String?
    let id: String
    let name: String?
    let artist: String?
    let year: Int?
    let songCount: Int?
    let duration: TimeInterval?
    let artworkURL: URL?
    let dateCreated: Date?

    init(_ reference: PinReference, pin: PlaylistPin?) {
        kind = reference.kind.name
        id = reference.id
        var playlist: PlaylistSummary?
        var album: AlbumSummary?
        var person: ArtistSummary?
        switch pin {
        case .playlist(let value): playlist = value
        case .album(let value): album = value
        case .artist(let value): person = value
        case .favorites, nil: break
        }
        name = playlist?.name ?? album?.title ?? person?.name
        artist = album?.artist
        year = album?.year
        songCount = playlist?.songCount ?? album?.songCount ?? person?.songCount
        duration = playlist?.duration
        artworkURL = playlist?.artworkURL ?? album?.artworkURL ?? person?.artworkURL
        dateCreated = playlist?.dateCreated
    }

    var reference: PinReference {
        PinReference(kind: kind.map(PinReference.Kind.init(name:)) ?? .playlist, id: id)
    }

    var pin: PlaylistPin? {
        if id == PlaylistPinStore.favoritesID { return .favorites }
        guard let name else { return nil }
        switch reference.kind {
        case .playlist:
            return .playlist(
                PlaylistSummary(
                    id: id, name: name, songCount: songCount ?? 0, duration: duration ?? 0, artworkURL: artworkURL,
                    dateCreated: dateCreated))
        case .album:
            return .album(
                AlbumSummary(
                    id: id, title: name, artist: artist ?? "", year: year, artworkURL: artworkURL,
                    songCount: songCount))
        case .artist:
            return .artist(ArtistSummary(id: id, name: name, artworkURL: artworkURL, songCount: songCount))
        default:
            return nil
        }
    }
}
