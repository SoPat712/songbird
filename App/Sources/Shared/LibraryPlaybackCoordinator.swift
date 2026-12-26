import Foundation
import Observation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels

/// Finishes paging a playing library queue independently of the screen that started it.
@MainActor
@Observable
final class LibraryPlaybackCoordinator {
    private struct Request {
        let id = UUID()
        let accountID: UUID?
        let context: QueueContext
        /// Changes only once another queue is in place. A radio or album that was asked for and never came leaves this
        /// one playing, so its songs go on coming in.
        let playGeneration: UUID
        let player: PlayerController
    }

    @ObservationIgnored private var request: Request?
    @ObservationIgnored private var task: Task<Void, Never>?

    isolated deinit {
        task?.cancel()
        if let request, request.player.playGeneration == request.playGeneration {
            request.player.setContextLoading(false)
        }
    }

    func continueLoading(
        library: any MusicLibraryClient, sort: SongSort = .title, artistID: String? = nil, playlistID: String? = nil,
        offset: Int, total: Int, skipping loadedRange: Range<Int>? = nil, last: [PlayableTrack] = [],
        opening: SongRows.Opening? = nil, seen: Set<String>, context: QueueContext, accounts: AccountManager,
        player: PlayerController, requestToken: UUID, onFailure: @escaping @MainActor () -> Void
    ) {
        guard player.playbackRequestToken == requestToken else { return }
        cancel()
        guard offset < total || !last.isEmpty || opening != nil else { return }
        let request = Request(
            accountID: accounts.currentAccountId, context: context, playGeneration: player.playGeneration,
            player: player)
        self.request = request
        player.setContextLoading(true)
        let source = accounts.currentLibrarySource
        /// The library where the server is now: a phone that has left home finds nothing at the address it began with.
        @MainActor func current() -> any MusicLibraryClient {
            let now = accounts.currentLibrarySource
            guard now != source, now.library == source.library, let connection = accounts.currentMusicConnection else {
                return library
            }
            return connection.musicLibrary
        }
        task = Task { [weak self] in
            defer { self?.finish(request.id) }
            do {
                var offset = offset
                var total = total
                var seen = seen
                var insertionIndex = 0
                while offset < total {
                    try Task.checkCancellation()
                    guard self?.isCurrent(request, accounts: accounts, player: player) == true else { return }
                    if let loadedRange, loadedRange.contains(offset) {
                        offset = loadedRange.upperBound
                        continue
                    }
                    let limit =
                        loadedRange.map { offset < $0.lowerBound ? min(200, $0.lowerBound - offset) : 200 } ?? 200
                    // A song the playlist holds more than once plays each time. Where its copies share one id, only
                    // their places tell them apart, and the pages don't overlap.
                    let entries: [(id: String, track: PlayableTrack, mayRepeat: Bool)]
                    let pageTotal: Int
                    if let playlistID {
                        let page = try await Self.persisting {
                            try await current().playlistEntries(id: playlistID, startIndex: offset, limit: limit)
                        }
                        entries = page.entries.map { ($0.id, $0.song.track, !$0.idNamesOneCopy) }
                        pageTotal = page.total
                    } else {
                        let page = try await Self.persisting {
                            if let artistID {
                                try await current().artistSongs(id: artistID, startIndex: offset, limit: limit)
                            } else {
                                try await current().songs(sort: sort, startIndex: offset, limit: limit)
                            }
                        }
                        entries = page.songs.map { ($0.id, $0.track, false) }
                        pageTotal = page.total
                    }
                    try Task.checkCancellation()
                    guard self?.isCurrent(request, accounts: accounts, player: player) == true else { return }
                    if entries.isEmpty { break }
                    let tracks = entries.filter { seen.insert($0.id).inserted || $0.mayRepeat }.map(\.track)
                    if let loadedRange, offset < loadedRange.lowerBound {
                        player.insertIntoContext(tracks, atContextIndex: insertionIndex)
                        insertionIndex += tracks.count
                    } else {
                        player.appendToContext(tracks)
                    }
                    offset += entries.count
                    total = pageTotal
                }
                // Songs already here that the page lists after all the others.
                let ending = last.filter { seen.insert($0.id).inserted }
                if !ending.isEmpty, self?.isCurrent(request, accounts: accounts, player: player) == true {
                    player.appendToContext(ending)
                }
                // Then those before the letters, which Songs lists at the end too.
                guard let opening else { return }
                offset = opening.loaded
                total =
                    if let count = opening.count {
                        count
                    } else {
                        try await Self.persisting {
                            do {
                                return try await current().musicLibrarySongCount(before: "A", atOrAfter: nil)
                            } catch SongOffsetError.unavailable { return 0 }
                        }
                    }
                while offset < total {
                    let page = try await Self.persisting {
                        try await current().songs(sort: sort, startIndex: offset, limit: min(200, total - offset))
                    }
                    try Task.checkCancellation()
                    guard self?.isCurrent(request, accounts: accounts, player: player) == true, !page.songs.isEmpty
                    else { return }
                    player.appendToContext(page.songs.map(\.track).filter { seen.insert($0.id).inserted })
                    offset += page.songs.count
                }
            } catch {
                guard !Task.isCancelled,
                    self?.isCurrent(request, accounts: accounts, player: player) == true
                else { return }
                onFailure()
            }
        }
        observe(request, accounts: accounts, player: player)
    }

    /// Asks again a few times before giving up: music is playing meanwhile, and changing from Wi-Fi to cellular, or from
    /// the server's home address to its other one, takes some seconds. One failed page left the rest of a long playlist
    /// out of the queue.
    private static func persisting<Page: Sendable>(
        _ page: @MainActor () async throws -> Page
    ) async throws -> Page {
        for wait in [Duration.seconds(3), .seconds(10), .seconds(30)] {
            do { return try await page() } catch {
                try Task.checkCancellation()
                // A playlist that is gone stays gone.
                guard KeptLibraryWrites.isUnreachable(error) else { throw error }
                try await Task.sleep(for: wait)
            }
        }
        return try await page()
    }

    /// The same for songs that come some at a time from anywhere else, such as a decade's albums: `next` hands over
    /// the following ones, or nil when there are no more.
    func continueLoading(
        context: QueueContext, accounts: AccountManager, player: PlayerController, requestToken: UUID,
        next: @escaping @MainActor () async throws -> [PlayableTrack]?, onFailure: @escaping @MainActor () -> Void
    ) {
        guard player.playbackRequestToken == requestToken else { return }
        cancel()
        let request = Request(
            accountID: accounts.currentAccountId, context: context, playGeneration: player.playGeneration,
            player: player)
        self.request = request
        player.setContextLoading(true)
        task = Task { [weak self] in
            defer { self?.finish(request.id) }
            do {
                while let tracks = try await next() {
                    try Task.checkCancellation()
                    guard self?.isCurrent(request, accounts: accounts, player: player) == true else { return }
                    player.appendToContext(tracks)
                }
            } catch {
                guard !Task.isCancelled,
                    self?.isCurrent(request, accounts: accounts, player: player) == true
                else { return }
                onFailure()
            }
        }
        observe(request, accounts: accounts, player: player)
    }

    private func isCurrent(_ request: Request, accounts: AccountManager, player: PlayerController) -> Bool {
        self.request?.id == request.id && accounts.currentAccountId == request.accountID
            && player.queue.context == request.context && player.playGeneration == request.playGeneration
    }

    private func observe(_ request: Request, accounts: AccountManager, player: PlayerController) {
        guard self.request?.id == request.id else { return }
        let matches = withObservationTracking {
            let accountID = accounts.currentAccountId
            let context = player.queue.context
            let generation = player.playGeneration
            return accountID == request.accountID && context == request.context
                && generation == request.playGeneration
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observe(request, accounts: accounts, player: player)
            }
        }
        if !matches { cancel() }
    }

    private func finish(_ id: UUID) {
        guard let request, request.id == id else { return }
        self.request = nil
        task = nil
        if request.player.playGeneration == request.playGeneration {
            request.player.setContextLoading(false)
        }
    }

    private func cancel() {
        task?.cancel()
        if let request { finish(request.id) }
    }
}
