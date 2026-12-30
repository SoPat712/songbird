import Foundation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels

/// A media item Siri can say and show, and hand back to play.
struct SiriMediaItem: Hashable, Sendable {
    let identifier: SiriPlayIdentifier
    let title: String
    let artist: String?
    var album: String? = nil
    var albumID: String? = nil
    var artistID: String? = nil
}

/// Why a Siri request can't go ahead, so Siri says something sensible instead of waiting.
enum SiriMediaFailure: Error, Hashable, Sendable {
    /// No account, or it's signing out.
    case signedOut
    /// The server can't be reached or answered too slowly, or it's offline and nothing matching is downloaded.
    case unavailable
    /// Nothing in the library, or in allstarr's sources when the account has allstarr, matches.
    case notFound
    /// Something Songbird doesn't play or save, like a podcast.
    case unsupported
}

/// A play request copied out of Siri's intent.
struct SiriPlayRequest: Hashable, Sendable {
    /// Items resolved earlier; empty when Siri hands over a search instead.
    var items: [SiriPlayIdentifier]
    /// Nil when Siri asked for media Songbird doesn't play.
    var query: SiriMediaQuery?
    var location: SiriQueueLocation
    var shuffle: Bool?
    var repeatMode: SiriRepeat
    var resumePlayback: Bool? = nil
}

/// Answers Siri's media requests with the account, player and caches the screens use.
/// Siri can launch Songbird without a window, so everything goes through `SongbirdIntentRuntime`.
@MainActor
final class SiriMediaLibrary {
    static let shared = SiriMediaLibrary()

    /// Siri gives up after a few seconds; a slower answer counts as the server being unavailable.
    private static let deadline = Duration.seconds(8)
    /// How long to look for something closer once there is an answer, well before Siri gives up.
    private static let patience = Duration.seconds(4)
    /// Songs found while resolving, so playing or saving one needs no second request.
    private var foundSongs: [String: PlayableTrack] = [:]
    /// What requests found, by the identifiers Siri keeps, so naming one again needs no second request.
    private var foundItems: [String: SiriMediaItem] = [:]
    private var playlists: LoadedPlaylists?
    private var downloadsActivation: DownloadsActivation?
    private var favoritesTask: Task<Void, Never>?

    private struct Session {
        let accountID: UUID
        let accounts: AccountManager
        let player: PlayerController
        /// Nil while the server can't be reached.
        let connection: MusicAccountConnection?
        /// Offline mode or an unreachable server: only downloads can play.
        let isOffline: Bool
    }

    private struct LoadedPlaylists {
        let accountID: UUID
        let values: [PlaylistSummary]
        let loadedAt: ContinuousClock.Instant
    }

    private struct DownloadsActivation: Equatable {
        let accountID: UUID
        let address: URL?
    }

    /// Songs to start, and the rest of a long artist or playlist to load behind them.
    private struct SiriQueue {
        let tracks: [PlayableTrack]
        let context: QueueContext
        /// Genres and the downloaded library start shuffled, as Decades and Shuffle do.
        var shuffles = false
        var continuation: Continuation?
    }

    private struct Continuation {
        let library: any MusicLibraryClient
        var sort: SongSort = .title
        var artistID: String?
        var playlistID: String?
        var favorites = false
        let offset: Int
        let total: Int
        let seen: Set<String>
    }

    /// The best answer so far, for when Siri's time is up while something closer is still looked for.
    @MainActor
    private final class NearestAnswer {
        private var toASentence: SiriMediaItem?
        private var toTheWords: SiriMediaItem?
        var item: SiriMediaItem? { toASentence ?? toTheWords }

        /// The first of the readings that made sense as a sentence comes before the words themselves.
        func note(_ item: SiriMediaItem, toTheWords isPlain: Bool) {
            if isPlain {
                toTheWords = item
            } else if toASentence == nil {
                toASentence = item
            }
        }
    }

    // MARK: Resolving

    /// What a play request means: the queue or the library for a bare "play music", otherwise the best match.
    func resolvePlay(_ query: SiriMediaQuery) async -> Result<SiriMediaItem, SiriMediaFailure> {
        // Resolution may run before launch has registered its loader. Playback waits for the session.
        if let collection = Self.collectionItem(for: query) { return .success(collection) }
        let nearest = NearestAnswer()
        return await answer(orElse: { nearest.item }) {
            try await self.find(query, in: self.session(), isWhole: true) {
                nearest.note($0, toTheWords: true)
            }.item
        }
    }

    /// What a play request means from the words alone, as iOS 27 hands them over: the first reading of them that names
    /// something exactly, otherwise the nearest of the readings that made sense as a sentence.
    func resolveSpoken(_ words: String) async -> Result<SiriMediaItem, SiriMediaFailure> {
        let readings = SiriSpokenRequest.readings(of: words)
        guard let plain = readings.first else { return await resolvePlay(SiriMediaQuery()) }
        if let collection = Self.collectionItem(for: plain) { return .success(collection) }
        let nearest = NearestAnswer()
        let began = ContinuousClock.now
        return await answer(orElse: { nearest.item }) {
            let session = try await self.session()
            var failure = SiriMediaFailure.notFound
            for reading in readings {
                let hasAnswer = nearest.item != nil
                if hasAnswer, began.duration(to: .now) > Self.patience { break }
                do {
                    // The words of a sentence would match a genre by one of them ("rock songs by …").
                    let isPlain = reading == plain
                    let found = try await self.find(
                        reading, in: session, isWhole: !isPlain || readings.count == 1, since: began
                    ) { nearest.note($0, toTheWords: isPlain) }
                    if found.isSure { return found.item }
                    nearest.note(found.item, toTheWords: isPlain)
                } catch let missing as SiriMediaFailure where missing == .notFound || session.isOffline || hasAnswer {
                    failure = missing
                }
            }
            guard let item = nearest.item else { throw failure }
            return item
        }
    }

    /// Names again what Siri kept by its identifiers. What is gone, or can't be asked for now, is left out.
    func items(for identifiers: [String]) async -> [SiriMediaItem] {
        var items: [SiriMediaItem] = []
        for identifier in identifiers {
            if let known = foundItems[identifier] {
                items.append(known)
            } else if case .success(let item) = await answer({
                try await self.item(for: identifier, in: self.session())
            }) {
                items.append(item)
            }
        }
        return items
    }

    /// The listener's playlists, or those a name could mean.
    func playlists(matching name: String? = nil) async -> [SiriMediaItem] {
        let found: Result<[SiriMediaItem], SiriMediaFailure> = await answer {
            let session = try await self.session()
            var lists = await self.knownPlaylists(in: session) ?? []
            if let name {
                switch try await self.playlistMatch(named: name, in: session) {
                case .one(let playlist): lists = [playlist]
                case .several(let playlists): lists = playlists
                case .missing: lists = []
                }
            } else if lists.isEmpty, let connection = session.connection {
                lists = try await connection.musicLibrary.allPlaylists()
            }
            return lists.map { self.remember(.playlist($0)) }
        }
        return (try? found.get()) ?? []
    }

    /// The song "I like this" or "add this to …" means: the one playing, or the one named.
    func resolveSong(_ query: SiriMediaQuery) async -> Result<SiriMediaItem, SiriMediaFailure> {
        await answer {
            // Only songs are saved or added; "I like this album" doesn't mean the song playing.
            guard query.kind == .song || query.kind == .unspecified else { throw SiriMediaFailure.unsupported }
            let session = try await self.session()
            guard !query.isBare else {
                await session.player.waitForQueueRestoration()
                guard let track = session.player.currentTrack else { throw SiriMediaFailure.notFound }
                return Self.item(for: .song(LibraryTrack(track: track)))
            }
            guard let target = query.target, target.kind == .song || target.kind == .unspecified else {
                throw SiriMediaFailure.unsupported
            }
            var songs = query
            songs.kind = .song
            let item = try await self.match(songs, in: session)
            guard case .media(.song) = item.identifier else { throw SiriMediaFailure.notFound }
            return item
        }
    }

    /// The playlist "add this to <name>" means.
    func resolvePlaylist(named name: String) async -> Result<SiriPlaylistMatch, SiriMediaFailure> {
        await answer {
            let session = try await self.session()
            guard !session.isOffline else { throw SiriMediaFailure.unavailable }
            return try await self.playlistMatch(named: name, in: session)
        }
    }

    // MARK: Acting

    /// Starts what Siri resolved, or searches again when Siri hands over only a search.
    func play(_ request: SiriPlayRequest) async -> Result<Void, SiriMediaFailure> {
        await answer {
            let session = try await self.session()
            let identifier: SiriPlayIdentifier
            if request.query?.meansNowPlaying == true {
                identifier = .yourMusic
            } else if let resolved = request.items.first {
                identifier = resolved
            } else {
                guard let query = request.query else { throw SiriMediaFailure.unsupported }
                identifier = try await self.item(for: query, in: session).identifier
            }
            if request.resumePlayback == true {
                await session.player.waitForQueueRestoration()
                try self.checkSession(session)
            }
            let playbackIdentifier = identifier.resumingCurrentSong(
                session.player.currentTrack?.id, whenRequested: request.resumePlayback == true
            )
            try await self.start(playbackIdentifier, request: request, in: session)
            if let mode = request.repeatMode.mode { session.player.setRepeat(mode) }
            await SongbirdIntentRuntime.shared.publish()
        }
    }

    /// Saves the song like the heart does; "dislike" only takes a saved song out of Saved.
    func setAffinity(liked: Bool, song identifier: SiriMediaIdentifier?) async -> Result<Void, SiriMediaFailure> {
        await answer {
            let session = try await self.session()
            // With no server the change is kept on the phone and sent later, as the star's is.
            let track = try await self.song(identifier, in: session)
            let facts = SongbirdIntentRuntime.shared.itemFacts
            do {
                if !liked {
                    var isSaved = facts?.isFavorite(for: track.id)
                    if isSaved == nil, !session.isOffline, let connection = session.connection {
                        isSaved = try await connection.musicLibrary.songDetail(id: track.id).song.isFavorite
                    }
                    guard isSaved != false else { return }
                }
                try await SongFavorites.setFavorite(
                    liked, for: track,
                    source: LibrarySourceID(accountID: session.accountID, musicConnection: session.connection),
                    accounts: session.accounts, factsStore: facts
                )
            } catch {
                throw SiriMediaFailure.unavailable
            }
            // In the background the app's screens don't update, so the lock screen's star is told directly. It shows only
            // while there's a server to save to.
            if session.player.currentTrack?.id == track.id, session.connection != nil {
                session.player.setRemoteLoved(liked)
            }
        }
    }

    /// Adds the song to the named playlist as Add to Playlist does; one it already has counts as added.
    func add(
        song identifier: SiriMediaIdentifier?, toPlaylistNamed name: String
    ) async -> Result<Void, SiriMediaFailure> {
        await answer {
            let session = try await self.session()
            guard !session.isOffline, let connection = session.connection else { throw SiriMediaFailure.unavailable }
            let track = try await self.song(identifier, in: session)
            guard case .one(let playlist) = try await self.playlistMatch(named: name, in: session) else {
                throw SiriMediaFailure.notFound
            }
            try await self.append([track.id], to: playlist.id, of: connection, in: session)
        }
    }

    /// Adds a song, or an album's songs, to a playlist Siri already knows.
    func add(
        _ item: SiriPlayIdentifier, toPlaylist playlist: SiriPlayIdentifier
    ) async -> Result<Void, SiriMediaFailure> {
        await answer {
            let session = try await self.session()
            guard case .media(.playlist(let playlistID)) = playlist else { throw SiriMediaFailure.unsupported }
            guard !session.isOffline, let connection = session.connection else { throw SiriMediaFailure.unavailable }
            let songs: [String]
            switch item {
            case .media(.song(let id)): songs = [try await self.song(.song(id), in: session).id]
            case .media(.album): songs = try await self.queue(for: item, in: session).tracks.map(\.id)
            default: throw SiriMediaFailure.unsupported
            }
            try await self.append(songs, to: playlistID, of: connection, in: session)
        }
    }

    private func append(
        _ songs: [String], to playlistID: String, of connection: MusicAccountConnection, in session: Session
    ) async throws {
        let library = connection.musicLibrary
        do {
            let (_, missing) = try await PlaylistAdditions.check(songs, in: playlistID, library: library)
            guard SongbirdIntentRuntime.shared.isCurrent(session.accountID, connection: connection) else {
                throw SiriMediaFailure.unavailable
            }
            guard !missing.isEmpty else { return }
            try await PlaylistAdditions.write(missing, to: playlistID, library: library)
        } catch let failure as SiriMediaFailure {
            throw failure
        } catch {
            throw SiriMediaFailure.unavailable
        }
    }

    /// Adds a streaming song or album to the library as the song menu does. Everything else is the library's already.
    func addToLibrary(_ item: SiriPlayIdentifier) async -> Result<Void, SiriMediaFailure> {
        await answer {
            let session = try await self.session()
            let capabilities = session.accounts.currentCapabilities
            let id: String
            let unit: AllstarrLibraryUnit
            switch item {
            case .media(.song(let song)): (id, unit) = (song, LibraryAdditionPresentation.songUnit(capabilities))
            case .media(.album(let album)): (id, unit) = (album, .album)
            default: throw SiriMediaFailure.unsupported
            }
            guard LibraryAdditionPresentation.isStreaming(id) else { return }
            guard !session.isOffline else { throw SiriMediaFailure.unavailable }
            guard let facts = SongbirdIntentRuntime.shared.itemFacts,
                LibraryAdditionPresentation.isAvailable(
                    isAllstarr: session.connection?.isAllstarr == true, capabilities: capabilities)
            else { throw SiriMediaFailure.unsupported }
            do {
                try await facts.addToLibrary(id, unit: unit, title: self.foundItems[item.rawValue]?.title)
            } catch {
                throw SiriMediaFailure.unavailable
            }
        }
    }

    /// Starts a radio from the song that's playing.
    func startStation() async -> Result<Void, SiriMediaFailure> {
        await answer {
            let session = try await self.session()
            await session.player.waitForQueueRestoration()
            try self.checkSession(session)
            guard let track = session.player.currentTrack else { throw SiriMediaFailure.notFound }
            guard !session.isOffline else { throw SiriMediaFailure.unavailable }
            guard session.accounts.musicFeatures.showsRadio else { throw SiriMediaFailure.unsupported }
            session.player.startRadio(from: track)
            await SongbirdIntentRuntime.shared.publish()
        }
    }

    // MARK: Session

    private func session() async throws -> Session {
        let ready: (AccountManager, PlayerController)
        do {
            ready = try await SongbirdIntentRuntime.shared.ready()
        } catch PlaybackIntentError.signedOut {
            throw SiriMediaFailure.signedOut
        } catch {
            throw SiriMediaFailure.unavailable
        }
        let (accounts, player) = ready
        guard let accountID = accounts.currentAccountId else { throw SiriMediaFailure.signedOut }
        let connection = accounts.currentMusicConnection
        // The same preparation the main screen does at launch, which a windowless Siri launch skips.
        let downloads = DownloadManager.shared
        let activation = DownloadsActivation(accountID: accountID, address: connection?.baseURL)
        if downloadsActivation != activation || downloads.accountId != accountID {
            await downloads.activate(accountId: accountID, musicConnection: connection)
            downloadsActivation = activation
        }
        if downloads.reachability.phase == .unknown {
            downloads.useReachability(accounts.currentReachability, accountId: accountID)
        }
        guard let currentID = accounts.currentAccountId,
            !accounts.pendingSignOuts.contains(currentID)
        else { throw SiriMediaFailure.signedOut }
        guard currentID == accountID else { throw SiriMediaFailure.unavailable }
        let isOffline =
            connection == nil
            || (downloads.accountId == accountID && (downloads.settings.offlineMode || downloads.isOffline))
        return Session(
            accountID: accountID, accounts: accounts, player: player, connection: connection, isOffline: isOffline)
    }

    private func checkSession(_ session: Session) throws {
        try Task.checkCancellation()
        guard let accountID = session.accounts.currentAccountId,
            !session.accounts.pendingSignOuts.contains(accountID)
        else { throw SiriMediaFailure.signedOut }
        guard accountID == session.accountID, session.player.accountId == accountID,
            session.accounts.currentMusicConnection?.baseURL == session.connection?.baseURL,
            session.accounts.currentMusicConnection?.userId == session.connection?.userId
        else {
            throw SiriMediaFailure.unavailable
        }
    }

    /// Runs one request within Siri's patience, so a slow server never leaves Siri waiting. `nearest` is the answer when
    /// the time is up before `work` has ended.
    private func answer<Value: Sendable>(
        orElse nearest: @escaping @MainActor @Sendable () -> Value? = { nil },
        _ work: @escaping @MainActor @Sendable () async throws -> Value
    ) async -> Result<Value, SiriMediaFailure> {
        guard !Task.isCancelled else { return .failure(.unavailable) }
        // A task group would wait for database or launch work that doesn't observe cancellation.
        let (answers, continuation) = AsyncStream<Result<Value, SiriMediaFailure>>.makeStream(
            bufferingPolicy: .bufferingNewest(1))
        let operation = Task {
            let result: Result<Value, SiriMediaFailure>
            do {
                result = .success(try await work())
            } catch let failure as SiriMediaFailure {
                result = .failure(failure)
            } catch {
                result = .failure(.unavailable)
            }
            continuation.yield(result)
            continuation.finish()
        }
        let timeout = Task {
            do { try await Task.sleep(for: Self.deadline) } catch { return }
            continuation.yield(nearest().map { .success($0) } ?? .failure(.unavailable))
            continuation.finish()
        }
        defer {
            operation.cancel()
            timeout.cancel()
            continuation.finish()
        }
        for await answer in answers { return answer }
        return .failure(.unavailable)
    }

    // MARK: Matching

    private func item(for query: SiriMediaQuery, in session: Session) async throws -> SiriMediaItem {
        if let collection = Self.collectionItem(for: query) { return collection }
        return try await match(query, in: session)
    }

    private static func collectionItem(for query: SiriMediaQuery) -> SiriMediaItem? {
        switch SiriPlaySearch(query, hasPausedQueue: false) {
        case .resume, .shuffleLibrary:
            return SiriMediaItem(identifier: .yourMusic, title: String(localized: "Your music"), artist: nil)
        case .favorites:
            return SiriMediaItem(identifier: .favorites, title: String(localized: "Favorites"), artist: nil)
        case .specificItem:
            return nil
        }
    }

    /// The best match for a named request: the server's search (with allstarr's sources only when the account
    /// has allstarr, exactly as Search), or the downloads while offline.
    private func match(_ query: SiriMediaQuery, in session: Session) async throws -> SiriMediaItem {
        try await find(query, in: session, isWhole: true).item
    }

    /// The best match, and whether it is exactly what was named. `isWhole`: the words are no sentence, so they can also be
    /// a genre, or a title with its artist's name behind it. `noting` hears of the first answer while a closer one is
    /// still looked for.
    private func find(
        _ query: SiriMediaQuery, in session: Session, isWhole: Bool, since began: ContinuousClock.Instant = .now,
        noting: @MainActor (SiriMediaItem) -> Void = { _ in }
    ) async throws -> (item: SiriMediaItem, isSure: Bool) {
        guard let target = query.target else { throw SiriMediaFailure.notFound }
        if session.isOffline {
            guard target.kind != .genre,
                let hit = SiriMediaMatching.rank(downloadedHits(session.accountID), for: query, allowsAllstarr: true)
                    .first
            else {
                throw SiriMediaFailure.unavailable
            }
            return (remember(hit), SiriMediaMatching.isSure(hit, for: query))
        }
        guard let connection = session.connection else { throw SiriMediaFailure.unavailable }
        let library = connection.musicLibrary
        if target.kind == .genre {
            let genre = try await genre(target.term, library: library)
            return (genre, SiriMediaMatching.closeness(of: genre.title, to: target.term) <= .core)
        }
        // The best match is the server's to choose where it does: Siri then plays what Search shows on top.
        if isWhole, target.kind == .unspecified, query.artist == nil, query.album == nil,
            let jellyfin = connection.jellyfin
        {
            let top = await AllstarrSearchStream(connection: jellyfin)
                .rankedTop(for: target.term, capabilities: session.accounts.currentCapabilities)
            guard SongbirdIntentRuntime.shared.isCurrent(session.accountID, connection: connection) else {
                throw SiriMediaFailure.unavailable
            }
            if let top { return (remember(top), true) }
        }
        var nearest: SearchHit?
        var terms = SiriMediaMatching.searchTerms(for: target.term)
        // allstarr finds a title by its artist's name beside it.
        if isWhole, !connection.isAllstarr, query.artist == nil, target.kind != .artist, target.kind != .playlist {
            terms += SiriMediaMatching.titleTerms(for: target.term)
        }
        for term in terms {
            // What was found so far is an answer. Looking on until Siri's time was up left none at all.
            if nearest != nil, began.duration(to: .now) > Self.patience { break }
            let results: SearchResults
            do {
                results = try await library.search(term, limit: 40)
            } catch {
                if nearest != nil { break }
                throw SiriMediaFailure.unavailable
            }
            guard SongbirdIntentRuntime.shared.isCurrent(session.accountID, connection: connection) else {
                throw SiriMediaFailure.unavailable
            }
            let hits = SiriMediaMatching.rank(results.merged, for: query, allowsAllstarr: connection.isAllstarr)
            guard let hit = hits.first else { continue }
            if SiriMediaMatching.isSure(hit, for: query) { return (remember(hit), true) }
            if nearest == nil {
                nearest = hit
                noting(remember(hit))
            }
        }
        if let nearest { return (remember(nearest), false) }
        // "Play jazz" can arrive without a kind; a genre by that name is the next best answer.
        if isWhole, target.kind == .unspecified, query.artist == nil, query.album == nil {
            return (try await genre(target.term, library: library), false)
        }
        throw SiriMediaFailure.notFound
    }

    private func genre(_ spoken: String, library: any MusicLibraryClient) async throws -> SiriMediaItem {
        let name: String
        do {
            let genres = try await library.musicGenres(matching: spoken)
            guard let best = SiriMediaMatching.bestGenre(genres, spoken: spoken) else {
                throw SiriMediaFailure.notFound
            }
            name = best
        } catch let failure as SiriMediaFailure {
            throw failure
        } catch {
            // A server that can't list genres may still filter songs by one.
            guard (try? await library.genreSongs(named: spoken, limit: 1).isEmpty) == false else {
                throw SiriMediaFailure.notFound
            }
            name = spoken
        }
        return SiriMediaItem(identifier: .media(.genre(name)), title: name, artist: nil)
    }

    private func remember(_ hit: SearchHit) -> SiriMediaItem {
        if case .song(let song) = hit {
            if foundSongs.count >= 100 { foundSongs.removeAll() }
            foundSongs[song.id] = song.track
        }
        let item = Self.item(for: hit)
        if foundItems.count >= 300 { foundItems.removeAll() }
        foundItems[item.identifier.rawValue] = item
        return item
    }

    private func item(for identifier: String, in session: Session) async throws -> SiriMediaItem {
        guard let known = SiriPlayIdentifier(identifier) else { throw SiriMediaFailure.notFound }
        switch known {
        case .yourMusic, .media(.resume), .media(.library):
            return SiriMediaItem(identifier: known, title: String(localized: "Your music"), artist: nil)
        case .favorites:
            return SiriMediaItem(identifier: known, title: String(localized: "Favorites"), artist: nil)
        case .media(.genre(let name)):
            return SiriMediaItem(identifier: known, title: name, artist: nil)
        case .media(.song(let id)):
            return remember(.song(LibraryTrack(track: try await song(.song(id), in: session))))
        case .media(.playlist(let id)):
            if let playlist = await knownPlaylists(in: session)?.first(where: { $0.id == id }) {
                return remember(.playlist(playlist))
            }
            guard let library = session.connection?.musicLibrary else { throw SiriMediaFailure.unavailable }
            return remember(.playlist(try await library.playlist(id: id, entryLimit: 1).summary))
        case .media(.album(let id)):
            guard let library = session.connection?.musicLibrary else { throw SiriMediaFailure.unavailable }
            return remember(.album(try await library.album(id: id).summary))
        case .media(.artist(let id)):
            guard let library = session.connection?.musicLibrary else { throw SiriMediaFailure.unavailable }
            return remember(.artist(try await library.artistSummary(id: id)))
        }
    }

    private static func item(for hit: SearchHit) -> SiriMediaItem {
        let identifier = SiriPlayIdentifier.media(SiriMediaIdentifier(hit))
        return switch hit {
        case .song(let song):
            SiriMediaItem(
                identifier: identifier, title: MediaTitleFormatting.song(song.track.title),
                artist: MediaTitleFormatting.artist(song.track.artist),
                album: song.track.album.map { MediaTitleFormatting.album($0) },
                albumID: song.track.albumId, artistID: song.track.artistId
            )
        case .album(let album):
            SiriMediaItem(
                identifier: identifier, title: MediaTitleFormatting.album(album.title),
                artist: MediaTitleFormatting.artist(album.artist)
            )
        case .artist(let artist):
            SiriMediaItem(identifier: identifier, title: MediaTitleFormatting.artist(artist.name), artist: nil)
        case .playlist(let playlist):
            SiriMediaItem(identifier: identifier, title: playlist.name, artist: nil)
        }
    }

    /// The downloaded songs, with the albums, artists and playlists they make up.
    private func downloadedHits(_ accountID: UUID) -> [SearchHit] {
        let downloads = DownloadManager.shared
        guard downloads.accountId == accountID else { return [] }
        let tracks = downloads.downloadedItems.map(\.track)
        var albumIDs: Set<String> = []
        var artistIDs: Set<String> = []
        var albums: [SearchHit] = []
        var artists: [SearchHit] = []
        for track in tracks {
            if let id = track.albumId, let title = track.album, albumIDs.insert(id).inserted {
                albums.append(.album(AlbumSummary(id: id, title: title, artist: track.artist)))
            }
            if let id = track.artistId, artistIDs.insert(id).inserted {
                artists.append(.artist(ArtistSummary(id: id, name: track.artist)))
            }
        }
        let playlists = downloads.collections.filter { $0.kind == .playlist }.map {
            SearchHit.playlist(PlaylistSummary(id: $0.itemId, name: $0.title, songCount: $0.itemIds.count, duration: 0))
        }
        return artists + albums + tracks.map { .song(LibraryTrack(track: $0)) } + playlists
    }

    // MARK: Playing

    private func start(_ identifier: SiriPlayIdentifier, request: SiriPlayRequest, in session: Session) async throws {
        let player = session.player
        try checkSession(session)
        switch identifier {
        case .yourMusic:
            await player.waitForQueueRestoration()
            try checkSession(session)
            let action = SiriPlaySearch(
                SiriMediaQuery(meansNowPlaying: request.query?.meansNowPlaying == true),
                // A song still loading or stopped by a dropped connection has a queue worth keeping too.
                hasPausedQueue: player.currentTrack != nil && player.status != .playing && player.status != .idle
            )
            let media: SiriMediaIdentifier = action == .resume ? .resume : .library
            try await start(.media(media), request: request, in: session)
        case .media(.resume):
            await player.waitForQueueRestoration()
            try checkSession(session)
            guard player.currentTrack != nil else {
                return try await start(.media(.library), request: request, in: session)
            }
            if let shuffle = request.shuffle { player.setShuffle(shuffle) }
            player.resume()
        default:
            let placement = request.location.placement
            if placement == .replace { favoritesTask?.cancel() }
            let requestToken = placement == .replace ? player.beginPlaybackRequest() : nil
            let queue = try await self.queue(for: identifier, in: session)
            try checkSession(session)
            switch placement {
            case .replace:
                let shuffle = identifier == .media(.library) ? true : request.shuffle ?? queue.shuffles
                player.play(queue.tracks, context: queue.context, shuffle: shuffle, requestToken: requestToken)
                if let rest = queue.continuation, let requestToken {
                    if rest.favorites {
                        continueFavorites(rest, context: queue.context, in: session, requestToken: requestToken)
                    } else {
                        SongbirdIntentRuntime.shared.playbackCoordinator.continueLoading(
                            library: rest.library, sort: rest.sort, artistID: rest.artistID,
                            playlistID: rest.playlistID,
                            offset: rest.offset, total: rest.total, seen: rest.seen, context: queue.context,
                            accounts: session.accounts, player: player, requestToken: requestToken, onFailure: {}
                        )
                    }
                }
            case .playNext:
                player.playNext(request.shuffle == true ? queue.tracks.shuffled() : queue.tracks)
            case .playLast:
                player.playLast(request.shuffle == true ? queue.tracks.shuffled() : queue.tracks)
            }
        }
    }

    private func queue(for selection: SiriPlayIdentifier, in session: Session) async throws -> SiriQueue {
        if selection == .favorites { return try await favoritesQueue(in: session) }
        guard case .media(let identifier) = selection else { throw SiriMediaFailure.unsupported }
        if session.isOffline { return try downloadedQueue(for: identifier, accountID: session.accountID) }
        guard let connection = session.connection else { throw SiriMediaFailure.unavailable }
        let library = connection.musicLibrary
        let queue: SiriQueue
        do {
            switch identifier {
            case .song(let id):
                var track = foundSongs[id]
                if track == nil { track = try await library.songDetail(id: id).song.track }
                queue = SiriQueue(
                    tracks: track.map { [$0] } ?? [], context: QueueContext(kind: .search, title: track?.title ?? ""))
            case .album(let id):
                let album = try await library.album(id: id)
                queue = SiriQueue(
                    tracks: album.tracks.map(\.track),
                    context: QueueContext(kind: .album, id: album.id, title: album.summary.title)
                )
            case .artist(let id):
                async let summary = library.artistSummary(id: id)
                let page = try await library.artistSongs(id: id, startIndex: 0, limit: 200)
                var seen: Set<String> = []
                let tracks = page.songs.map(\.track).filter { seen.insert($0.id).inserted }
                let name = (try? await summary)?.name ?? tracks.first?.artist ?? ""
                queue = SiriQueue(
                    tracks: tracks, context: QueueContext(kind: .artist, id: id, title: name),
                    continuation: Continuation(
                        library: library, artistID: id, offset: page.songs.count, total: page.total, seen: seen
                    )
                )
            case .playlist(let id):
                let detail = try await library.playlist(id: id, entryLimit: 200)
                queue = SiriQueue(
                    tracks: detail.entries.map(\.song.track),
                    context: QueueContext(kind: .playlist, id: detail.summary.id, title: detail.summary.name),
                    continuation: Continuation(
                        library: library, playlistID: detail.summary.id, offset: detail.entries.count,
                        total: detail.summary.songCount, seen: Set(detail.entries.map(\.id))
                    )
                )
            case .genre(let name):
                let songs = try await library.genreSongs(named: name)
                queue = SiriQueue(
                    tracks: songs.map(\.track), context: QueueContext(kind: .songs, title: name), shuffles: true)
            case .library:
                let sort =
                    UserDefaults.standard.string(forKey: "library.songs.sort").flatMap(SongSort.init(rawValue:))
                    ?? .title
                let page = try await library.shuffleStart(sort: sort)
                queue = SiriQueue(
                    tracks: page.songs.map(\.track),
                    context: QueueContext(kind: .songs, title: String(localized: "Songs")),
                    shuffles: true,
                    continuation: Continuation(
                        library: library, sort: sort, offset: page.nextStartIndex,
                        total: page.total, seen: Set(page.songs.map(\.id))
                    )
                )
            case .resume:
                throw SiriMediaFailure.notFound
            }
        } catch let failure as SiriMediaFailure {
            throw failure
        } catch {
            throw SiriMediaFailure.unavailable
        }
        guard !queue.tracks.isEmpty else { throw SiriMediaFailure.notFound }
        return queue
    }

    private func favoritesQueue(in session: Session) async throws -> SiriQueue {
        let context = QueueContext(kind: .songs, title: String(localized: "Favorites"))
        if session.isOffline {
            let downloads = DownloadManager.shared
            guard downloads.accountId == session.accountID else { throw SiriMediaFailure.unavailable }
            var savedIDs = Set(downloads.collections.filter { $0.kind == .savedSongs }.flatMap(\.itemIds))
            await AccountResponseCache.shared.use(session.accounts)
            if let cached = await ScreenResponseCache.loadPage(
                SearchHit.self, accountID: session.accountID, key: "saved-songs")
            {
                for case .song(let song) in cached.items where song.isFavorite { savedIDs.insert(song.id) }
            }
            try checkSession(session)
            let facts = SongbirdIntentRuntime.shared.itemFacts
            let tracks = downloads.downloadedItems.map(\.track).filter {
                facts?.isFavorite(for: $0.id) ?? savedIDs.contains($0.id)
            }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            guard !tracks.isEmpty else { throw SiriMediaFailure.unavailable }
            return SiriQueue(tracks: tracks, context: context)
        }
        guard let connection = session.connection else { throw SiriMediaFailure.unavailable }
        let library = connection.musicLibrary
        let page = try await library.favoriteSongs(startIndex: 0, limit: 200)
        guard !page.songs.isEmpty else { throw SiriMediaFailure.notFound }
        return SiriQueue(
            tracks: page.songs.map(\.track), context: context,
            continuation: Continuation(
                library: library, favorites: true, offset: page.songs.count,
                total: page.total, seen: Set(page.songs.map(\.id))
            )
        )
    }

    /// Favorites have their own server filter; continuing with ordinary songs would fill the queue with the library.
    private func continueFavorites(_ rest: Continuation, context: QueueContext, in session: Session, requestToken: UUID)
    {
        let player = session.player
        guard player.playbackRequestToken == requestToken, rest.offset < rest.total else { return }
        let generation = player.playGeneration
        let isCurrent: @MainActor () -> Bool = {
            session.accounts.currentAccountId == session.accountID
                && !session.accounts.pendingSignOuts.contains(session.accountID)
                && session.accounts.currentMusicConnection?.baseURL == session.connection?.baseURL
                && player.playbackRequestToken == requestToken && player.playGeneration == generation
                && player.queue.context == context
        }
        player.setContextLoading(true)
        favoritesTask = Task {
            defer { if player.playGeneration == generation { player.setContextLoading(false) } }
            do {
                var offset = rest.offset
                var total = rest.total
                var seen = rest.seen
                while offset < total {
                    try Task.checkCancellation()
                    guard isCurrent() else { return }
                    let page = try await rest.library.favoriteSongs(startIndex: offset, limit: 200)
                    try Task.checkCancellation()
                    guard isCurrent(), !page.songs.isEmpty else { return }
                    let tracks = page.songs.filter { seen.insert($0.id).inserted }.map(\.track)
                    player.appendToContext(tracks)
                    offset += page.songs.count
                    total = page.total
                }
            } catch {
                // Already loaded favorites can keep playing when the next page is unavailable.
            }
        }
    }

    /// Offline, only downloaded songs play; anything else is unavailable rather than missing.
    private func downloadedQueue(for identifier: SiriMediaIdentifier, accountID: UUID) throws -> SiriQueue {
        let downloads = DownloadManager.shared
        guard downloads.accountId == accountID else { throw SiriMediaFailure.unavailable }
        let downloaded = downloads.downloadedItems.map(\.track)
        let queue: SiriQueue
        switch identifier {
        case .song(let id):
            let tracks = downloaded.filter { $0.id == id }
            queue = SiriQueue(tracks: tracks, context: QueueContext(kind: .search, title: tracks.first?.title ?? ""))
        case .album(let id):
            let tracks = downloaded.filter { $0.albumId == id }.sorted {
                ($0.discNumber ?? 1, $0.trackNumber ?? 0) < ($1.discNumber ?? 1, $1.trackNumber ?? 0)
            }
            queue = SiriQueue(
                tracks: tracks, context: QueueContext(kind: .album, id: id, title: tracks.first?.album ?? ""))
        case .artist(let id):
            let tracks = downloaded.filter { $0.artistId == id }
            queue = SiriQueue(
                tracks: tracks, context: QueueContext(kind: .artist, id: id, title: tracks.first?.artist ?? ""))
        case .playlist(let id):
            let collection = downloads.collections.first { $0.kind == .playlist && $0.itemId == id }
            queue = SiriQueue(
                tracks: collection?.tracks.filter { downloads.isDownloaded($0.id) } ?? [],
                context: QueueContext(kind: .playlist, id: id, title: collection?.title ?? "")
            )
        case .library:
            queue = SiriQueue(
                tracks: downloaded, context: QueueContext(kind: .songs, title: ThisDevice.onThis), shuffles: true
            )
        case .genre, .resume:
            throw SiriMediaFailure.unavailable
        }
        guard !queue.tracks.isEmpty else { throw SiriMediaFailure.unavailable }
        return queue
    }

    // MARK: Songs and playlists

    private func song(_ identifier: SiriMediaIdentifier?, in session: Session) async throws -> PlayableTrack {
        switch identifier {
        case .song(let id):
            if let found = foundSongs[id] { return found }
            if let current = session.player.currentTrack, current.id == id { return current }
            guard !session.isOffline, let connection = session.connection else { throw SiriMediaFailure.unavailable }
            do {
                return try await connection.musicLibrary.songDetail(id: id).song.track
            } catch {
                throw SiriMediaFailure.unavailable
            }
        case nil, .resume:
            await session.player.waitForQueueRestoration()
            guard let track = session.player.currentTrack else { throw SiriMediaFailure.notFound }
            return track
        default:
            throw SiriMediaFailure.unsupported
        }
    }

    /// Matches against the playlists Songbird already has, and asks the server only when they don't have the name.
    private func playlistMatch(named name: String, in session: Session) async throws -> SiriPlaylistMatch {
        let known = await knownPlaylists(in: session)
        if let known {
            let match = SiriPlaylistMatch(spoken: name, playlists: known)
            if match != .missing { return match }
        }
        guard let connection = session.connection else { throw SiriMediaFailure.unavailable }
        let loaded: [PlaylistSummary]
        do {
            // Asked by name, Siri finds every playlist, as before the music library filter, hidden ones
            // too.
            loaded = try await connection.musicLibrary.allPlaylists()
        } catch {
            throw SiriMediaFailure.unavailable
        }
        guard SongbirdIntentRuntime.shared.isCurrent(session.accountID, connection: connection) else {
            throw SiriMediaFailure.unavailable
        }
        playlists = LoadedPlaylists(accountID: session.accountID, values: loaded, loadedAt: .now)
        // With every music library, Library's list is these but the hidden ones.
        if connection.musicLibraryIds.isEmpty {
            let shown = loaded.filter { !connection.hiddenPlaylistIds.contains($0.id) }
            await ScreenResponseCache.save(shown, accountID: session.accountID, key: "playlists")
            SiriVocabulary.playlistsLoaded(shown, accountID: session.accountID)
        }
        return SiriPlaylistMatch(spoken: name, playlists: loaded)
    }

    /// Playlists from this session or the Playlists screen's saved copy, newest first.
    private func knownPlaylists(in session: Session) async -> [PlaylistSummary]? {
        if let playlists, playlists.accountID == session.accountID,
            ContinuousClock.now - playlists.loadedAt < .seconds(60)
        {
            return playlists.values
        }
        await AccountResponseCache.shared.use(session.accounts)
        return await ScreenResponseCache.load([PlaylistSummary].self, accountID: session.accountID, key: "playlists")
    }
}
