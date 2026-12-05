import Foundation
import Observation
import WatchLink
import WidgetKit

/// The Now Playing and Lyrics pages, side by side.
enum WatchPage: Hashable {
    case nowPlaying, lyrics
}

/// Screens pushed over the pages.
enum WatchRoute: Hashable {
    case library
    case list(WatchLibraryList)
    case collection(WatchCollection)
    case upNext
}

enum WatchLibraryList: String, Hashable, CaseIterable {
    case playlists, albums, artists

    var request: WatchBrowseRequest {
        switch self {
        case .playlists: .playlists(offset: 0)
        case .albums: .albums(offset: 0)
        case .artists: .artists(offset: 0)
        }
    }
}

/// The Watch's view of the player: the newest state from the music source, the playing song's lyrics, and the
/// commands the screens send, applied at once on the Watch and confirmed by the reply.
@MainActor
@Observable
final class WatchModel {
    /// The app's model, for the Smart Stack's play/pause intent.
    private(set) static weak var current: WatchModel?

    private(set) var state: WatchPhoneState?
    private(set) var isReachable = false
    /// The playing song's lyrics, once fetched; kept through a refresh of the same song's.
    private(set) var lyrics: WatchLyrics?
    /// False only while the first answer from the iPhone may still be coming, so the app never waits on a spinner.
    private(set) var isSettled = false
    /// A command that didn't reach the iPhone, shown briefly.
    private(set) var failure: WatchFailure?
    var page = WatchPage.nowPlaying
    var path: [WatchRoute] = []

    @ObservationIgnored let source: any WatchMusicSource
    @ObservationIgnored let artwork: WatchArtwork
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var commands: AsyncStream<WatchCommand>.Continuation?
    @ObservationIgnored private var lyricsTask: Task<Void, Never>?
    @ObservationIgnored private var lyricsKey: String?
    @ObservationIgnored private var recentLyrics: [String: WatchLyrics] = [:]
    @ObservationIgnored private var failureTask: Task<Void, Never>?
    @ObservationIgnored private var widgetSnapshot: WatchWidgetSnapshot?

    init(source: any WatchMusicSource) {
        self.source = source
        artwork = WatchArtwork(source: source)
        Self.current = self
    }

    func start() {
        guard listening == nil else { return }
        source.start()
        let (stream, continuation) = AsyncStream.makeStream(of: WatchCommand.self)
        commands = continuation
        let source = source
        listening = Task { [weak self] in
            for await event in source.events { self?.receive(event) }
        }
        // One command at a time, in the order tapped.
        sending = Task { [weak self] in
            for await command in stream { await self?.run(command) }
        }
        refresh()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            self?.isSettled = true
        }
    }

    /// Asks for the latest state: when the app opens, and when the iPhone comes back in reach.
    func refresh() {
        Task {
            defer { isSettled = true }
            guard case .state(let state)? = try? await source.send(.state) else { return }
            // Not a command's reply: a tap made while it was on its way stays.
            apply(state, isReply: false)
        }
    }

    var nowPlaying: WatchNowPlaying? { state?.nowPlaying }

    /// The lyrics when they belong to the playing song.
    var currentLyrics: WatchLyrics? {
        guard let lyrics, lyrics.songID == nowPlaying?.song.id else { return nil }
        return lyrics
    }

    // MARK: Commands

    func togglePlayPause() {
        edit { now in
            now.isPlaying.toggle()
            now.anchor = now.anchor.moving(now.isPlaying, from: .now)
        }
        commands?.yield(.togglePlayPause)
    }

    /// The Smart Stack's play/pause: there's no screen to show a guess on, so it waits for the iPhone's answer.
    func togglePlayPauseFromIntent() async throws {
        start()
        apply(try await source.perform(.togglePlayPause), isReply: true)
    }

    func next() { commands?.yield(.next) }

    func previous() { commands?.yield(.previous) }

    func seek(to position: TimeInterval) {
        edit { now in
            now.anchor = WatchPlaybackAnchor(position: position, date: .now, rate: now.anchor.rate)
        }
        commands?.yield(.seek(to: position))
    }

    func setSaved(_ saved: Bool) {
        guard let song = nowPlaying?.song else { return }
        edit { $0.isSaved = saved }
        commands?.yield(.setSaved(saved, songID: song.id))
    }

    func jump(to entry: WatchQueueEntry) {
        guard var state else { return }
        if var now = state.nowPlaying, let index = state.upNext.firstIndex(of: entry) {
            now.song = entry.song
            now.entryID = entry.id
            now.isPlaying = true
            now.anchor = WatchPlaybackAnchor(position: 0, date: .now, rate: 0)
            now.isSaved = nil
            now.lyrics = .loading
            state.nowPlaying = now
            state.upNext.removeFirst(index + 1)
            state.upNextCount = max(0, state.upNextCount - index - 1)
            state.sentAt = .now
            self.state = state
        }
        commands?.yield(.jump(to: entry.id))
        showNowPlaying()
    }

    func play(_ collection: WatchCollection, index: Int?, songID: String?, shuffle: Bool) {
        commands?.yield(.play(collection, index: index, songID: songID, shuffle: shuffle))
        showNowPlaying()
    }

    func showNowPlaying() {
        path = []
        page = .nowPlaying
    }

    /// Shows a tap's result before the iPhone confirms it; the edit's time keeps older states from undoing it.
    private func edit(_ change: (inout WatchNowPlaying) -> Void) {
        guard var state, var now = state.nowPlaying else { return }
        change(&now)
        state.nowPlaying = now
        state.sentAt = .now
        self.state = state
        updateWidgets()
    }

    private func run(_ command: WatchCommand) async {
        do {
            apply(try await source.perform(command), isReply: true)
        } catch {
            show(error as? WatchFailure ?? .unavailable)
            // Puts back what the iPhone actually has.
            refresh()
        }
    }

    private func show(_ failure: WatchFailure) {
        self.failure = failure
        failureTask?.cancel()
        failureTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.failure = nil
        }
    }

    // MARK: States

    private func receive(_ event: WatchSourceEvent) {
        switch event {
        case .state(let state):
            apply(state, isReply: false)
        case .reachable(let reachable):
            let cameBack = reachable && !isReachable
            isReachable = reachable
            if cameBack { refresh() }
        }
    }

    /// Keeps the newest state. A command's reply always wins: it reflects the command, whatever the clocks say.
    private func apply(_ newState: WatchPhoneState, isReply: Bool) {
        if !isReply, let state, newState.sentAt <= state.sentAt { return }
        if state != newState { state = newState }
        isSettled = true
        updateLyrics()
        updateWidgets()
    }

    /// Tells the Smart Stack card about a new song or play state, and only then.
    private func updateWidgets() {
        let snapshot = WatchWidgetSnapshot(
            title: nowPlaying?.song.title, artist: nowPlaying?.song.artist, isPlaying: nowPlaying?.isPlaying ?? false
        )
        guard snapshot != widgetSnapshot else { return }
        widgetSnapshot = snapshot
        Task {
            await Task.detached(priority: .utility) { try? snapshot.write() }.value
            WidgetCenter.shared.reloadTimelines(ofKind: WatchWidgetSnapshot.nowPlayingKind)
        }
    }

    private func updateLyrics() {
        guard let now = nowPlaying else {
            lyrics = nil
            lyricsKey = nil
            return
        }
        guard case .available(let revision) = now.lyrics else {
            if now.lyrics == .none || lyrics?.songID != now.song.id { lyrics = nil }
            lyricsKey = nil
            return
        }
        let key = "\(now.song.id)|\(revision)"
        guard key != lyricsKey else { return }
        lyricsKey = key
        if let saved = recentLyrics[key] {
            lyrics = saved
            return
        }
        if lyrics?.songID != now.song.id { lyrics = nil }
        lyricsTask?.cancel()
        let songID = now.song.id
        lyricsTask = Task { [weak self, source] in
            for attempt in 0..<3 {
                if attempt > 0 {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                }
                let reply = try? await source.send(.lyrics(songID: songID))
                guard let self, !Task.isCancelled, self.lyricsKey == key else { return }
                switch reply {
                case .lyrics(let lyrics)?:
                    self.lyrics = lyrics
                    // Going back a song shows its lyrics at once; three songs is plenty.
                    if self.recentLyrics.count >= 3 { self.recentLyrics.removeAll() }
                    self.recentLyrics[key] = lyrics
                    return
                case .noLyrics?:
                    self.lyrics = nil
                    return
                case .lyricsLoading?:
                    // The state names a new revision when they're ready.
                    self.lyricsKey = nil
                    return
                default:
                    continue
                }
            }
            // The next state tries again.
            self?.lyricsKey = nil
        }
    }
}
