import Foundation
import Observation
import Player
import ServerKit
import SongbirdModels

/// A mix in Driving Mode: one made from the listener's plays, with its songs, or one the server keeps, whose songs are
/// read when it is played.
enum DrivingMix: Identifiable, Equatable, Sendable {
    case made(Mix)
    case stored(HomeStoredMix)

    var id: String {
        switch self {
        case .made(let mix): mix.id
        case .stored(let mix): mix.id
        }
    }
    var title: String {
        switch self {
        case .made(let mix): mix.title
        case .stored(let mix): mix.summary.name
        }
    }
    var reason: String {
        switch self {
        case .made(let mix): mix.reason
        case .stored(let mix): mix.summary.description
        }
    }
    var artworkURL: URL? {
        switch self {
        case .made(let mix): mix.coverURLs.first ?? mix.tracks.first?.artworkURL
        case .stored(let mix): mix.coverURLs.first
        }
    }
}

/// Favorites and mixes for Driving Mode, read as it opens and kept while it is. Each page read its whole list anew
/// behind loading dots every time it opened, a long look away from the road. They open with what was last there now,
/// also right after launch, and catch up with the server behind it.
@MainActor
@Observable
final class DrivingLibrary {
    struct Request: Equatable {
        let source: LibrarySourceID
        let isOffline: Bool
        /// The server has mixes of its own, the ones Home shows.
        let readsMixes: Bool
    }

    struct Shelf<Item: Equatable>: Equatable {
        enum Phase { case reading, loading, ready, failed }

        fileprivate(set) var items: [Item] = []
        /// `reading` is the moment it takes to look on this device, where loading dots would only flash.
        fileprivate(set) var phase = Phase.reading
        fileprivate var loadedAt: ContinuousClock.Instant?

        /// What it shows is from a while ago, or the server didn't answer the last time.
        var isOld: Bool {
            phase == .ready || phase == .failed
                ? loadedAt.map { $0.duration(to: .now) > .seconds(300) } ?? true : false
        }

        fileprivate mutating func show(_ items: [Item]) {
            if self.items != items { self.items = items }
            phase = .ready
            loadedAt = .now
        }
    }

    private(set) var favorites = Shelf<LibraryTrack>()
    private(set) var mixes = Shelf<DrivingMix>()
    private var request: Request?
    private var favoritesRefresh: Task<Void, Never>?
    private var mixesRefresh: Task<Void, Never>?

    /// Whether what it holds belongs to this account and these libraries.
    func holds(_ source: LibrarySourceID) -> Bool { request?.source.library == source.library }

    func load(_ request: Request, connection: MusicAccountConnection?, service: AllstarrService?) async {
        if self.request?.source.library != request.source.library {
            favorites = Shelf()
            mixes = Shelf()
        } else if self.request?.readsMixes != request.readsMixes {
            // The server's own mixes are other ones than those made from the listener's plays.
            mixes = Shelf()
        }
        self.request = request
        favoritesRefresh?.cancel()
        favoritesRefresh = nil
        mixesRefresh?.cancel()
        mixesRefresh = nil
        async let songs: Void = loadFavorites(connection)
        async let mixes: Void = loadMixes(connection, service)
        _ = await (songs, mixes)
    }

    /// Reads the list again for its page. The read belongs to the library: one that ended with the page, closed before
    /// the answer, left loading dots with nothing behind them.
    @discardableResult
    func refreshFavorites(_ connection: MusicAccountConnection?) -> Task<Void, Never> {
        if let favoritesRefresh { return favoritesRefresh }
        let refresh = Task {
            await loadFavorites(connection)
            if !Task.isCancelled { favoritesRefresh = nil }
        }
        favoritesRefresh = refresh
        return refresh
    }

    @discardableResult
    func refreshMixes(_ connection: MusicAccountConnection?, _ service: AllstarrService?) -> Task<Void, Never> {
        if let mixesRefresh { return mixesRefresh }
        let refresh = Task {
            await loadMixes(connection, service)
            if !Task.isCancelled { mixesRefresh = nil }
        }
        mixesRefresh = refresh
        return refresh
    }

    /// Where the whole list is kept on this device.
    fileprivate static func favoritesKey(_ source: LibrarySourceID) -> String {
        SavedPages.key("driving.favorites", libraries: source.musicLibraryIDs)
    }

    private func loadFavorites(_ connection: MusicAccountConnection?) async {
        guard let request else { return }
        let source = request.source
        if request.isOffline {
            let kept = await DrivingOffline.favorites(source)
            if isCurrent(request) { favorites.show(kept) }
            return
        }
        let key = Self.favoritesKey(source)
        if favorites.items.isEmpty {
            let kept = await ScreenResponseCache.load([LibraryTrack].self, accountID: source.accountID, key: key)
            guard isCurrent(request) else { return }
            favorites.items = kept ?? []
        }
        favorites.phase = favorites.items.isEmpty ? .loading : .ready
        do {
            guard let connection else { throw URLError(.notConnectedToInternet) }
            let songs = try await Self.allFavorites(connection.musicLibrary)
            guard isCurrent(request) else { return }
            favorites.show(songs)
            await ScreenResponseCache.save(songs, accountID: source.accountID, key: key)
        } catch {
            guard isCurrent(request) else { return }
            favorites.loadedAt = nil
            if favorites.items.isEmpty { favorites.phase = .failed }
        }
    }

    /// Playing and shuffling need all of them, not just the first page.
    private nonisolated static func allFavorites(_ library: any MusicLibraryClient) async throws -> [LibraryTrack] {
        var songs: [LibraryTrack] = []
        var seen: Set<String> = []
        var offset = 0
        while true {
            let page = try await library.favoriteSongs(startIndex: offset, limit: 200)
            try Task.checkCancellation()
            songs.append(contentsOf: page.songs.filter { seen.insert($0.id).inserted })
            offset += page.songs.count
            if page.songs.isEmpty || offset >= page.total { return songs }
        }
    }

    /// The same list as Home's, from the same place on this device.
    private func loadMixes(_ connection: MusicAccountConnection?, _ service: AllstarrService?) async {
        guard let request else { return }
        let source = request.source
        if request.isOffline {
            let kept = await DrivingOffline.mixes(source)
            if isCurrent(request) { mixes.show(kept.map(DrivingMix.made)) }
            return
        }
        let accountID = source.accountID
        if mixes.items.isEmpty {
            let kept =
                request.readsMixes
                ? Self.playable(
                    await ScreenResponseCache.load(
                        [HomeStoredMix].self, accountID: accountID, key: "home.stored-mixes") ?? [])
                : Self.playable(
                    await ScreenResponseCache.load([Mix].self, accountID: accountID, key: "home.mixes") ?? [])
            guard isCurrent(request) else { return }
            mixes.items = kept
        }
        mixes.phase = mixes.items.isEmpty ? .loading : .ready
        do {
            guard let connection else { throw URLError(.notConnectedToInternet) }
            if request.readsMixes {
                guard let stored = await HomeModel.loadMixes(service: service, enabled: true) else {
                    throw URLError(.badServerResponse)
                }
                guard isCurrent(request) else { return }
                mixes.show(Self.playable(stored))
                await ScreenResponseCache.save(stored, accountID: accountID, key: "home.stored-mixes")
            } else {
                let made = try await connection.musicLibrary.homeMixes()
                guard isCurrent(request) else { return }
                mixes.show(Self.playable(made))
                await ScreenResponseCache.save(made, accountID: accountID, key: "home.mixes")
            }
        } catch {
            guard isCurrent(request) else { return }
            mixes.loadedAt = nil
            if mixes.items.isEmpty { mixes.phase = .failed }
        }
    }

    /// A mix that is still being built, or has no songs yet, is nothing to choose at the wheel.
    private nonisolated static func playable(_ mixes: [HomeStoredMix]) -> [DrivingMix] {
        mixes.filter(\.isReady).map(DrivingMix.stored)
    }

    private nonisolated static func playable(_ mixes: [Mix]) -> [DrivingMix] {
        mixes.filter { !$0.tracks.isEmpty }.map(DrivingMix.made)
    }

    private func isCurrent(_ request: Request) -> Bool { self.request == request && !Task.isCancelled }

    // MARK: A mix's songs

    /// The songs a mix has now. Where the server takes its time, the ones it had last play instead of nothing.
    nonisolated static func songs(
        of mix: DrivingMix, accountID: UUID?, service: AllstarrService?, patience: Duration = .seconds(2)
    ) async throws -> Mix {
        guard case .stored(let stored) = mix else {
            if case .made(let made) = mix { return made }
            throw SavedMixes.SongsMissing()
        }
        let kept = await SavedMixes.cached(stored.id, accountID: accountID)
        let read: @Sendable () async throws -> Mix = {
            guard let service, service.readsMixes else { throw SavedMixes.SongsMissing() }
            let tracks = try SavedMixes.songs(await service.mixItems(mixId: stored.id), of: stored.summary)
            let mix = Mix(
                id: stored.id, title: stored.summary.name, reason: stored.summary.description, tracks: tracks,
                coverURLs: stored.coverURLs)
            await SavedMixes.keep(mix, accountID: accountID)
            return mix
        }
        guard let kept else { return try await read() }
        return await first(of: read, orAfter: patience, kept)
    }

    /// What `read` brings, or `kept` when that fails or takes longer than `patience`.
    nonisolated static func first<Value: Sendable>(
        of read: @escaping @Sendable () async throws -> Value, orAfter patience: Duration, _ kept: Value
    ) async -> Value {
        await withTaskGroup(of: Value.self) { group in
            group.addTask { (try? await read()) ?? kept }
            group.addTask {
                try? await Task.sleep(for: patience)
                return kept
            }
            let first = await group.next() ?? kept
            group.cancelAll()
            return first
        }
    }

    /// The songs of all the mixes, each once. After `patience` it is whatever has come by then.
    nonisolated static func allSongs(
        of mixes: [DrivingMix], accountID: UUID?, service: AllstarrService?, patience: Duration = .seconds(4)
    ) async -> [PlayableTrack] {
        await withTaskGroup(of: (Int, [PlayableTrack])?.self) { group in
            for (index, mix) in mixes.enumerated() {
                group.addTask {
                    (index, (try? await songs(of: mix, accountID: accountID, service: service))?.tracks ?? [])
                }
            }
            group.addTask {
                try? await Task.sleep(for: patience)
                return nil
            }
            var found: [Int: [PlayableTrack]] = [:]
            var isLate = false
            for await answer in group {
                if let answer { found[answer.0] = answer.1 } else { isLate = true }
                if found.count == mixes.count || (isLate && found.contains { !$0.value.isEmpty }) { break }
            }
            group.cancelAll()
            var seen: Set<String> = []
            return mixes.indices.flatMap { found[$0] ?? [] }.filter { seen.insert($0.id).inserted }
        }
    }
}

/// Favorites and mixes with no server in reach, which is much of a drive: what was last saved of them, and of that the
/// songs on this iPhone, since the others can't play.
@MainActor
private enum DrivingOffline {
    static func favorites(_ source: LibrarySourceID) async -> [LibraryTrack] {
        let index = OnPhoneLibrary.shared.index(accountID: source.accountID)
        // The whole list, where Driving Mode has been open with a server before.
        let listed = await ScreenResponseCache.load(
            [LibraryTrack].self, accountID: source.accountID, key: DrivingLibrary.favoritesKey(source))
        let playable = (listed ?? []).filter { !index.playable([$0.track]).isEmpty }
        guard playable.isEmpty else { return playable }
        for page in ["saved-songs", "saved"] {
            let cached = await ScreenResponseCache.loadPage(SearchHit.self, accountID: source.accountID, key: page)
            let saved = await SavedPages.list(
                SearchHit.self, accountID: source.accountID,
                key: SavedPages.key(page, libraries: source.musicLibraryIDs)
            ).value
            let hits = [cached?.items ?? [], saved?.items ?? []].max { $0.count < $1.count } ?? []
            var seen: Set<String> = []
            let songs = hits.compactMap { hit -> LibraryTrack? in
                guard case .song(let song) = hit, !index.playable([song.track]).isEmpty else { return nil }
                return seen.insert(song.id).inserted ? song : nil
            }
            if !songs.isEmpty { return songs }
        }
        return []
    }

    static func mixes(_ source: LibrarySourceID) async -> [Mix] {
        let accountID = source.accountID
        let index = OnPhoneLibrary.shared.index(accountID: accountID)
        var mixes =
            await SavedPages.page(
                [Mix].self, accountID: accountID,
                key: SavedPages.key("home.mixes", libraries: source.musicLibraryIDs)
            ).value ?? []
        let stored =
            await SavedPages.page(
                [HomeStoredMix].self, accountID: accountID,
                key: SavedPages.key("home.stored-mixes", libraries: source.musicLibraryIDs)
            ).value ?? []
        for mix in stored where !mixes.contains(where: { $0.id == mix.id }) {
            mixes.append(await SavedMixes.offline(mix.summary, coverURLs: mix.coverURLs, accountID: accountID))
        }
        return mixes.compactMap { mix in
            let tracks = index.playable(mix.tracks)
            guard !tracks.isEmpty else { return nil }
            return Mix(id: mix.id, title: mix.title, reason: mix.reason, tracks: tracks, coverURLs: mix.coverURLs)
        }
    }
}
