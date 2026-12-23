import Foundation
import LyricsKit
import Observation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import WatchLink

/// Keeps the Watch app in step with the iPhone's player and answers its requests with the app's own loaders and
/// player. It publishes only when something the Watch shows changes (the song, play/pause, a seek, saved, the
/// queue, lyrics), never per playback tick, and does no work at all without a paired Watch that has Songbird.
/// On the main actor it only reads a few observed fields; encoding, sending and image work happen elsewhere.
@MainActor
final class WatchBridge {
    /// The running session's bridge, where WatchConnectivity callbacks and the phone's screens find it.
    private(set) static weak var current: WatchBridge?

    private let accounts: AccountManager
    private let player: PlayerController
    private let connection: WatchConnection
    private let browser: WatchBrowseResponder
    private weak var sharedLyrics: NowPlayingLyricsLoader?
    /// The phone's OpenSubsonic lyrics, which come from their own loader; the Watch only followed the Jellyfin one.
    private weak var sharedSubsonicLyrics: SubsonicLyricsLoader?
    private weak var sharedFacts: ItemFactsStore?
    /// Loads the playing song's lyrics while the Watch is open and no phone screen does (Songbird woken in the
    /// background by the Watch).
    private var fallbackLyrics: NowPlayingLyricsLoader?
    /// The same for an OpenSubsonic account, whose lyrics have their own loader.
    private var fallbackSubsonicLyrics: SubsonicLyricsLoader?
    private let playback = ObservedValue<PlaybackKey>()
    private let upcoming = ObservedValue<QueueKey>()
    private let lyricsState = ObservedValue<LyricsKey>()
    private let favorite = ObservedValue<Bool?>()
    private var isActive = false
    private var publishTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var exported: ExportedLyrics?
    private var fallbackTask: Task<Void, Never>?
    private var savedLookup: Task<Void, Never>?
    private var resyncTask: Task<Void, Never>?
    /// Saves from the Watch still on their way to the server, shown meanwhile.
    private var pendingSaves: [String: Bool] = [:]

    private struct ExportedLyrics {
        let songID: String
        let source: Lyrics
        let lyrics: WatchLyrics
        let revision: String
    }

    init(
        accounts: AccountManager, player: PlayerController, pins: PinnedPlaylists, connection: WatchConnection = .shared
    ) {
        self.accounts = accounts
        self.player = player
        self.connection = connection
        browser = WatchBrowseResponder(accounts: accounts, pins: pins)
        Self.current = self
        watchChanged(resetsDelivery: true)
    }

    /// Lets the bridge follow the lyrics and song facts the phone's screens already load, instead of its own.
    func share(lyrics: NowPlayingLyricsLoader, subsonicLyrics: SubsonicLyricsLoader? = nil, facts: ItemFactsStore) {
        guard sharedLyrics !== lyrics || sharedSubsonicLyrics !== subsonicLyrics || sharedFacts !== facts else {
            return
        }
        sharedLyrics = lyrics
        sharedSubsonicLyrics = subsonicLyrics
        sharedFacts = facts
        guard isActive else { return }
        followLyrics()
        followFavorite()
    }

    /// Starts or stops all the work as a Watch with Songbird comes and goes, and catches up when its app opens.
    func watchChanged(resetsDelivery: Bool) {
        if resetsDelivery { connection.forgetDelivery() }
        let active = connection.hasWatchApp
        if active != isActive {
            isActive = active
            if active { start() } else { stop() }
        }
        guard active else { return }
        if connection.isReachable { fetchMissing() }
        updateResync()
        schedulePublish()
    }

    // MARK: Requests

    func answer(_ request: WatchRequest) async -> WatchReply {
        switch request {
        case .state:
            return .state(state())
        case .command(let command):
            if let failure = await perform(command) { return .failed(failure) }
            return .state(state())
        case .browse(let request):
            return await browser.reply(to: request)
        case .lyrics(let songID):
            return lyricsReply(for: songID)
        case .artwork(let address, let pixels):
            guard let url = URL(string: address), url.scheme == "https" || url.scheme == "http" else {
                return .failed(.invalid)
            }
            let jpeg = await WatchArtworkExport.jpeg(for: url, pixels: min(320, max(32, pixels)))
            return jpeg.map { .artwork($0) } ?? .failed(.notFound)
        }
    }

    private func perform(_ command: WatchCommand) async -> WatchFailure? {
        switch command {
        case .setPlaying(let playing):
            guard player.currentTrack != nil else { return .notFound }
            if playing {
                player.resume()
            } else {
                player.notePause(askedBy: "the watch")
                player.pause()
            }
        case .next(let entryID):
            guard player.currentTrack != nil else { return .notFound }
            // Already past that song: the state in the reply shows the one it went on to.
            guard entryID == nil || entryID == player.queue.current?.id else { return nil }
            player.next()
        case .previous:
            guard player.currentTrack != nil else { return .notFound }
            player.previous()
        case .seek(let position, let songID):
            guard let track = player.currentTrack, position.isFinite else { return .invalid }
            // A line tapped just as its song ended says nothing about the next one; the state in the reply does.
            guard track.id == songID else { return nil }
            // The Watch seeks in lyrics time, as Now Playing's lyrics do.
            player.seek(to: max(0, position - player.lyricsClock.offset))
        case .jump(let entryID):
            player.jump(to: entryID)
        case .setSaved(let saved, let songID):
            return save(saved, songID: songID)
        case .play(let collection, let index, let songID, let shuffle):
            return await play(collection, index: index, songID: songID, shuffle: shuffle)
        }
        return nil
    }

    private func save(_ saved: Bool, songID: String) -> WatchFailure? {
        guard let track = player.currentTrack, track.id == songID else { return .notFound }
        // With no server found the heart is kept on the phone and sent later (`KeptLibraryWrites`).
        guard let accountID = accounts.currentAccountId else { return .offline }
        pendingSaves[songID] = saved
        // The music connection, which every server has: the Jellyfin-only one made the save fail its source check
        // on OpenSubsonic, and the star flipped back.
        let source = LibrarySourceID(accountID: accountID, musicConnection: accounts.currentMusicConnection)
        let accounts = accounts
        let facts = sharedFacts
        Task { [weak self] in
            do {
                try await SongFavorites.setFavorite(
                    saved, for: track, source: source, accounts: accounts, factsStore: facts)
            } catch {
                // The state goes back to the stored answer, and the Watch's heart with it.
            }
            guard let self else { return }
            if self.pendingSaves[songID] == saved { self.pendingSaves[songID] = nil }
            self.schedulePublish()
        }
        return nil
    }

    /// Plays an album or playlist the way their pages on the phone do, paging long playlists in afterwards.
    private func play(_ collection: WatchCollection, index: Int?, songID: String?, shuffle: Bool) async -> WatchFailure?
    {
        let runtime = SongbirdIntentRuntime.shared
        guard let accountID = accounts.currentAccountId else { return .signedOut }
        // Offline the songs on this iPhone play, as from the phone's pages; the server isn't asked.
        guard let connection = accounts.currentMusicConnection, !OfflinePages.isOffline(accounts: accounts) else {
            return playOffline(collection, index: index, songID: songID, shuffle: shuffle, accountID: accountID)
        }
        let requestToken = player.beginPlaybackRequest()
        let library = connection.musicLibrary
        let isCurrent = { [player] in
            runtime.isCurrent(accountID, connection: connection) && player.playbackRequestToken == requestToken
        }
        do {
            switch collection.kind {
            case .album:
                let detail = try await browser.album(id: collection.id, library: library)
                guard isCurrent() else { return .unavailable }
                let tracks = detail.tracks.map(\.track)
                guard !tracks.isEmpty else { return .notFound }
                let context = QueueContext(kind: .album, id: detail.id, title: detail.summary.title)
                // An album keeps its order, so a row whose song goes by another id now is still the same song.
                let start = WatchCommand.startIndex(index, songID: songID, in: tracks.map(\.id)) ?? index
                guard start.map(tracks.indices.contains) ?? true else { return .notFound }
                player.play(
                    tracks, startingAt: start, context: context, shuffle: shuffle, requestToken: requestToken)
            case .playlist:
                let context = QueueContext(kind: .playlist, id: collection.id, title: collection.title)
                let pageSize = 200
                var pageStart = (index ?? 0) / pageSize * pageSize
                var page = try await library.playlistEntries(id: collection.id, startIndex: pageStart, limit: pageSize)
                guard isCurrent() else { return .unavailable }
                guard page.total > 0 else { return .notFound }
                var start = index ?? (shuffle ? Int.random(in: 0..<page.total) : 0)
                if !(pageStart..<(pageStart + page.entries.count)).contains(start) {
                    pageStart = start / pageSize * pageSize
                    page = try await library.playlistEntries(id: collection.id, startIndex: pageStart, limit: pageSize)
                    guard isCurrent() else { return .unavailable }
                }
                let ids = page.entries.map(\.song.id)
                if let local = WatchCommand.startIndex(start - pageStart, songID: songID, in: ids) {
                    start = pageStart + local
                } else if songID != nil {
                    // The playlist changed since the Watch listed it; another song is in that row now.
                    return .notFound
                }
                guard page.entries.indices.contains(start - pageStart) else { return .notFound }
                player.play(
                    page.entries.map(\.song.track), startingAt: start - pageStart, context: context,
                    shuffle: shuffle, requestToken: requestToken
                )
                runtime.playbackCoordinator.continueLoading(
                    library: library, playlistID: collection.id,
                    offset: pageStart == 0 ? page.entries.count : 0, total: page.total,
                    skipping: pageStart == 0 ? nil : pageStart..<(pageStart + page.entries.count),
                    seen: Set(page.entries.map(\.id)), context: context, accounts: accounts, player: player,
                    requestToken: requestToken, onFailure: {}
                )
            case .artist:
                return .invalid
            }
        } catch {
            return isCurrent() ? accounts.watchFailure : .unavailable
        }
        return nil
    }

    private func playOffline(
        _ collection: WatchCollection, index: Int?, songID: String?, shuffle: Bool, accountID: UUID
    ) -> WatchFailure? {
        let here = OnPhoneLibrary.shared
        let tracks: [PlayableTrack]
        let context: QueueContext
        switch collection.kind {
        case .album:
            tracks = here.album(id: collection.id, accountID: accountID)?.tracks.map(\.track) ?? []
            context = QueueContext(kind: .album, id: collection.id, title: collection.title)
        case .playlist:
            tracks =
                here.playlist(id: collection.id, summary: nil, accountID: accountID)?.entries.map(\.song.track) ?? []
            context = QueueContext(kind: .playlist, id: collection.id, title: collection.title)
        case .artist:
            return .invalid
        }
        guard !tracks.isEmpty else { return accounts.watchFailure }
        let start = WatchCommand.startIndex(index, songID: songID, in: tracks.map(\.id))
        player.play(tracks, startingAt: start, context: context, shuffle: shuffle)
        return nil
    }

    private func lyricsReply(for songID: String) -> WatchReply {
        if let exported, exported.songID == songID { return .lyrics(exported.lyrics) }
        guard player.currentTrack?.id == songID, accounts.musicFeatures.showsLyrics else { return .noLyrics }
        switch currentLyricsState() {
        case .none?, .failed?, .waiting?:
            return .noLyrics
        default:
            fetchMissing()
            return .lyricsLoading
        }
    }

    // MARK: State

    /// The state as it stands; cheap enough to build on every change.
    func state(at date: Date = .now) -> WatchPhoneState {
        guard let accountID = accounts.currentAccountId, !accounts.pendingSignOuts.contains(accountID) else {
            return WatchPhoneState(account: accounts.isLoaded ? .signedOut : .ready, sentAt: date)
        }
        let queue = player.queue
        var upNext: [WatchQueueEntry] = []
        for section in [queue.playingNext, queue.continuePlaying, queue.autoplay] {
            guard upNext.count < WatchLink.upNextLimit else { break }
            upNext += section.prefix(WatchLink.upNextLimit - upNext.count).map {
                WatchQueueEntry(id: $0.id, song: Self.song($0.track))
            }
        }
        var nowPlaying: WatchNowPlaying?
        if let track = player.currentTrack {
            let clock = player.lyricsClock
            // A song that reports playing before its first audio frame still moves.
            let rate = player.status == .playing ? (clock.anchor.rate > 0 ? clock.anchor.rate : 1) : 0
            nowPlaying = WatchNowPlaying(
                song: Self.song(track, duration: player.duration),
                entryID: queue.current?.id,
                isPlaying: player.isPlaying,
                anchor: WatchPlaybackAnchor(
                    position: clock.position(at: PlaybackTimingAnchor.currentHostTime), date: date, rate: rate
                ),
                isSaved: isSaved(track.id),
                lyrics: lyricsStatus(for: track.id),
                canGoNext: queue.current != nil && (queue.upcomingCount > 0 || queue.repeatMode == .all),
                source: queue.context?.title,
                device: player.remoteDeviceName, trouble: Self.trouble(player)
            )
        }
        return WatchPhoneState(
            account: .ready, accountID: accountID, nowPlaying: nowPlaying, upNext: upNext,
            upNextCount: queue.upcomingCount, sentAt: date
        )
    }

    /// What the phone says under the song. The Watch showed a paused song, or one playing without a sound, and no
    /// reason. A skipped song is none: the next one plays.
    fileprivate static func trouble(_ player: PlayerController) -> WatchPlaybackTrouble? {
        if player.isWaitingForConnection {
            return player.isWaitingForServer ? .waitingForServer : .waitingForConnection
        }
        guard !player.isPlaying, player.lastError != nil, player.playbackFailure?.skipped == false else { return nil }
        return .failed
    }

    static func song(_ track: PlayableTrack, duration: TimeInterval? = nil) -> WatchSong {
        WatchSong(
            id: track.id, title: MediaTitleFormatting.song(track.title),
            artist: MediaTitleFormatting.artist(track.artist),
            album: track.album, artwork: track.artworkURL?.absoluteString, duration: duration ?? track.duration
        )
    }

    /// Nil only while nobody knows yet. With no server the star still works where the phone knows the song's state:
    /// the save is kept and sent later, as the phone's and the car's stars do.
    private func isSaved(_ songID: String) -> Bool? {
        // The phone's screens' answer, or what the server or the listener said while none was open.
        pendingSaves[songID] ?? sharedFacts?.isFavorite(for: songID)
            ?? SongFavoriteMemory.shared.songs(of: accounts.currentAccountId)[songID]
    }

    private func lyricsStatus(for songID: String) -> WatchLyricsStatus {
        if let exported, exported.songID == songID { return .available(revision: exported.revision) }
        // A server without lyrics has none to wait for, as the phone hides its Lyrics button there.
        guard accounts.musicFeatures.showsLyrics else { return .none }
        switch currentLyricsState() {
        // Waiting is offline with nothing kept: the Watch said "Loading lyrics" until the server came back.
        case .none?, .failed?, .waiting?: return .none
        default: return .loading
        }
    }

    /// The playing song's lyrics from whichever loader is on that song, the phone screens' first.
    private func currentLyricsState() -> NowPlayingLyricsLoader.State? {
        guard let id = player.currentTrack?.id else { return nil }
        // Both states are read before asking which song they are for: that answer isn't observable, so a loader still on
        // the last song has to be followed by its state for the new one's lyrics to be noticed.
        if accounts.currentServerKind == .subsonic {
            let shared = sharedSubsonicLyrics.map { (state: $0.state, follows: $0.follows(id)) }
            let fallback = fallbackSubsonicLyrics.map { (state: $0.state, follows: $0.follows(id)) }
            if let shared, shared.follows { return shared.state }
            if let fallback, fallback.follows { return fallback.state }
            return nil
        }
        let shared = sharedLyrics.map { (state: $0.state, follows: $0.follows(id)) }
        let fallback = fallbackLyrics.map { (state: $0.state, follows: $0.follows(id)) }
        if let shared, shared.follows { return shared.state }
        if let fallback, fallback.follows { return fallback.state }
        return nil
    }

    /// Whether the accounts and the account's saved queue are read. Woken by the Watch, Songbird first told it that
    /// nothing was playing, and the Watch left the page it had opened; the state after that said otherwise.
    private var isReady: Bool {
        guard accounts.isLoaded else { return false }
        // Nobody is signed in, or is about to be: there is no queue to wait for.
        guard let accountID = accounts.currentAccountId, !accounts.pendingSignOuts.contains(accountID) else {
            return true
        }
        return player.accountId == accountID
    }

    /// Gathers the burst of changes a skip or a new queue makes into one message.
    private func schedulePublish() {
        guard isActive, publishTask == nil else { return }
        publishTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            await self?.player.waitForQueueRestoration()
            guard let self, !Task.isCancelled else { return }
            self.publishTask = nil
            guard self.isActive, self.isReady else { return }
            self.connection.publish(self.state())
        }
    }

    // MARK: Following the player

    private func start() {
        playback.start { [unowned self] in
            PlaybackKey(accounts: accounts, player: player)
        } changed: { [unowned self] old, new in
            if let old, old.account != new.account {
                // Two people of one server share its song ids, not their favorites.
                pendingSaves = [:]
                songChanged()
            } else if old?.songID != new.songID {
                songChanged()
            }
            updateResync()
            schedulePublish()
        }
        upcoming.start { [unowned self] in
            QueueKey(queue: player.queue)
        } changed: { [unowned self] _, _ in
            schedulePublish()
        }
        followLyrics()
        followFavorite()
    }

    private func stop() {
        playback.stop()
        upcoming.stop()
        lyricsState.stop()
        favorite.stop()
        for task in [publishTask, exportTask, fallbackTask, savedLookup, resyncTask] { task?.cancel() }
        publishTask = nil
        exportTask = nil
        fallbackTask = nil
        savedLookup = nil
        resyncTask = nil
        fallbackLyrics = nil
        fallbackSubsonicLyrics = nil
        exported = nil
    }

    private func followLyrics() {
        lyricsState.start { [unowned self] in
            LyricsKey(songID: player.currentTrack?.id, state: currentLyricsState())
        } changed: { [unowned self] _, _ in
            lyricsChanged()
        }
    }

    private func followFavorite() {
        favorite.start { [unowned self] in
            player.currentTrack.flatMap { isSaved($0.id) }
        } changed: { [unowned self] _, _ in
            schedulePublish()
        }
    }

    private func songChanged() {
        fallbackTask?.cancel()
        fallbackTask = nil
        savedLookup?.cancel()
        savedLookup = nil
        if connection.isReachable { fetchMissing() }
    }

    /// Exports new lyrics for the Watch off the main actor; the state then tells the Watch to fetch them.
    private func lyricsChanged() {
        defer { schedulePublish() }
        guard let track = player.currentTrack, case .showing(let lyrics, _)? = currentLyricsState(),
            exported?.songID != track.id || exported?.source != lyrics
        else { return }
        exportTask?.cancel()
        let songID = track.id
        exportTask = Task { [weak self] in
            let watch = await Task.detached(priority: .utility) { Self.export(lyrics, songID: songID) }.value
            guard let self, !Task.isCancelled else { return }
            self.exportTask = nil
            self.exported = ExportedLyrics(songID: songID, source: lyrics, lyrics: watch, revision: UUID().uuidString)
            self.schedulePublish()
        }
    }

    private nonisolated static func export(_ lyrics: Lyrics, songID: String) -> WatchLyrics {
        let watch = WatchLyricsExport.lyrics(lyrics, songID: songID)
        // Word timings make a long song's lyrics large; past the message budget its lines go without them.
        if let size = try? WatchWire.encode(WatchReply.lyrics(watch)).count, size > WatchLink.messageBudget {
            return WatchLyricsExport.lyrics(lyrics, songID: songID, wordTiming: false)
        }
        return watch
    }

    /// While the Watch app is open, makes sure the playing song's lyrics and saved state are coming even when no
    /// phone screen is loading them.
    private func fetchMissing() {
        guard isActive, let track = player.currentTrack else { return }
        if !followsLyrics(of: track.id), fallbackTask == nil {
            fallbackTask = Task { [weak self] in
                // An open phone screen picks the new song up within a moment; only a missing one needs this.
                do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
                guard let self else { return }
                self.fallbackTask = nil
                self.loadFallbackLyrics(for: track)
            }
        }
        if isSaved(track.id) == nil, savedLookup == nil, !OfflinePages.isOffline(accounts: accounts),
            let connection = accounts.currentMusicConnection
        {
            let accountID = accounts.currentAccountId
            savedLookup = Task { [weak self] in
                let detail = try? await connection.musicLibrary.songDetail(id: track.id)
                guard let self, !Task.isCancelled else { return }
                self.savedLookup = nil
                guard let detail, self.player.currentTrack?.id == track.id else { return }
                if let accountID, self.isSaved(track.id) == nil {
                    SongFavoriteMemory.shared.note(detail.song.isFavorite, songID: track.id, accountID: accountID)
                }
                self.schedulePublish()
            }
        }
    }

    /// Whether some loader is already on this song.
    private func followsLyrics(of songID: String) -> Bool {
        if accounts.currentServerKind == .subsonic {
            return sharedSubsonicLyrics?.follows(songID) == true || fallbackSubsonicLyrics?.follows(songID) == true
        }
        return sharedLyrics?.itemId == songID || fallbackLyrics?.itemId == songID
    }

    private func loadFallbackLyrics(for track: PlayableTrack) {
        guard isActive, player.currentTrack?.id == track.id, !followsLyrics(of: track.id) else { return }
        guard accounts.currentServerKind != .subsonic else { return loadFallbackSubsonicLyrics(for: track) }
        let loader = fallbackLyrics ?? NowPlayingLyricsLoader()
        if fallbackLyrics == nil {
            fallbackLyrics = loader
            followLyrics()
        }
        let downloads = DownloadManager.shared
        let usesCurrentDownloads = downloads.accountId == accounts.currentAccountId
        loader.update(
            NowPlayingLyricsRequest(
                itemId: track.id,
                source: ItemFactsConnectionID(
                    accountId: accounts.currentAccountId, connection: accounts.currentConnection,
                    capabilities: accounts.currentCapabilities
                ),
                allstarrRich: accounts.currentCapabilities?.supports(.lyricsRich) == true,
                selection: sharedFacts?.lyricsSources(for: track.id)?.chosen,
                generation: sharedFacts?.generation,
                isOffline: usesCurrentDownloads && downloads.isOffline,
                isDownloaded: usesCurrentDownloads && downloads.isDownloaded(track.id)
            ), connection: accounts.currentConnection)
    }

    /// Songbird in the background runs none of the phone's screens, so an OpenSubsonic song had no lyrics on the Watch.
    private func loadFallbackSubsonicLyrics(for track: PlayableTrack) {
        let loader = fallbackSubsonicLyrics ?? SubsonicLyricsLoader()
        if fallbackSubsonicLyrics == nil {
            fallbackSubsonicLyrics = loader
            followLyrics()
        }
        let request = SubsonicLyricsRequest(
            itemID: track.id, source: accounts.currentLibrarySource, isEnabled: accounts.musicFeatures.showsLyrics,
            isOffline: OfflinePages.isOffline(accounts: accounts),
            networkRevision: DownloadManager.shared.networkChanges
        )
        let connection = accounts.currentMusicConnection
        Task { await loader.load(request, connection: connection) }
    }

    /// While the Watch app is open during playback, a state every half minute catches drift no event reports
    /// (a cast device's clock); it's dropped unless the playhead actually moved off its anchor.
    private func updateResync() {
        let wanted = isActive && connection.isReachable && player.status == .playing
        guard wanted != (resyncTask != nil) else { return }
        resyncTask?.cancel()
        resyncTask = nil
        guard wanted else { return }
        resyncTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                self?.schedulePublish()
            }
        }
    }
}

private struct PlaybackKey: Equatable {
    let account: UUID?
    let isLoaded: Bool
    /// The player follows a moment after the accounts are read; its queue is told once it has.
    let playerAccount: UUID?
    let isConnected: Bool
    let track: PlayableTrack?
    let entry: UUID?
    let isPlaying: Bool
    let status: PlaybackStatus
    let seekRevision: Int
    let playbackID: UUID
    let duration: TimeInterval?
    let device: String?
    let trouble: WatchPlaybackTrouble?
    /// The lyrics timing nudge moves the position the Watch is sent, so a nudge is sent at once rather than at the
    /// next resync, which runs only while the Watch app is open during playback.
    let lyricsOffset: TimeInterval

    var songID: String? { track?.id }

    @MainActor
    init(accounts: AccountManager, player: PlayerController) {
        account = accounts.currentAccountId.flatMap { accounts.pendingSignOuts.contains($0) ? nil : $0 }
        isLoaded = accounts.isLoaded
        playerAccount = player.accountId
        isConnected = accounts.currentMusicConnection != nil
        track = player.currentTrack
        entry = player.queue.current?.id
        isPlaying = player.isPlaying
        status = player.status
        seekRevision = player.seekRevision
        playbackID = player.playbackID
        duration = player.duration
        device = player.remoteDeviceName
        trouble = WatchBridge.trouble(player)
        lyricsOffset = player.lyricsClock.offset
    }
}

private struct QueueKey: Equatable {
    let upcoming: [UUID]
    let count: Int
    let repeatMode: RepeatMode
    let source: String?

    init(queue: PlayQueue) {
        var upcoming: [UUID] = []
        for section in [queue.playingNext, queue.continuePlaying, queue.autoplay]
        where upcoming.count < WatchLink.upNextLimit {
            upcoming += section.prefix(WatchLink.upNextLimit - upcoming.count).map(\.id)
        }
        self.upcoming = upcoming
        count = queue.upcomingCount
        repeatMode = queue.repeatMode
        source = queue.context?.title
    }
}

private struct LyricsKey: Equatable {
    let songID: String?
    let state: NowPlayingLyricsLoader.State?
}

/// Follows a value derived from observable state and calls `changed` each time it differs, until stopped. The
/// bridges own these, so they never outlive them and their closures hold them unowned.
@MainActor
final class ObservedValue<Value: Equatable & Sendable> {
    private var generation = 0
    private var value: Value?

    func start(
        _ read: @escaping @MainActor @Sendable () -> Value,
        changed: @escaping @MainActor @Sendable (_ old: Value?, _ new: Value) -> Void
    ) {
        generation += 1
        value = nil
        follow(generation, read, changed)
    }

    func stop() {
        generation += 1
        value = nil
    }

    private func follow(
        _ generation: Int, _ read: @escaping @MainActor @Sendable () -> Value,
        _ changed: @escaping @MainActor @Sendable (Value?, Value) -> Void
    ) {
        guard generation == self.generation else { return }
        let next = withObservationTracking {
            read()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.follow(generation, read, changed) }
        }
        if let value, value == next { return }
        let old = value
        value = next
        changed(old, next)
    }
}
