import Combine
import Foundation
import LyricsKit
import Observation
import Player
import ServerKit

/// The playing song's lyrics for what shows them without a screen of the phone's: the Lock Screen, the car and the
/// Watch. The phone's screens load them for themselves, and those are used while there are any. Opened from the car
/// or woken by the Watch, Songbird has no phone screen at all, so the lyrics are loaded here.
@MainActor
@Observable
final class PlayingLyrics {
    /// The running session's, which the phone's screens hand their loaders to.
    @ObservationIgnored private(set) static weak var current: PlayingLyrics?

    @ObservationIgnored private let accounts: AccountManager
    @ObservationIgnored private let player: PlayerController
    @ObservationIgnored private weak var phoneLyrics: NowPlayingLyricsLoader?
    /// OpenSubsonic lyrics come from a loader of their own.
    @ObservationIgnored private weak var phoneSubsonicLyrics: SubsonicLyricsLoader?
    @ObservationIgnored private weak var phoneFacts: ItemFactsStore?
    @ObservationIgnored private var ownLyrics: NowPlayingLyricsLoader?
    @ObservationIgnored private var ownSubsonicLyrics: SubsonicLyricsLoader?
    @ObservationIgnored private var subsonicTask: Task<Void, Never>?
    @ObservationIgnored private var waiting: (songID: String, task: Task<Void, Never>)?
    @ObservationIgnored private let request = ObservedValue<Request?>()
    @ObservationIgnored private let timing = ObservedValue<TimingKey?>()
    @ObservationIgnored private var routeChanges: [AnyCancellable] = []
    /// Who shows the lyrics now, asked before each song's are loaded here.
    @ObservationIgnored var needs: [@MainActor () -> Bool] = []
    /// Raised when a loader comes or goes, so whoever reads the lyrics looks again.
    private var loaders = 0
    /// Raised when the output or its saved delay changes.
    private var outputs = 0

    init(accounts: AccountManager, player: PlayerController) {
        self.accounts = accounts
        self.player = player
        Self.current = self
    }

    /// The phone's screens load the lyrics from here on.
    func share(lyrics: NowPlayingLyricsLoader, subsonicLyrics: SubsonicLyricsLoader, facts: ItemFactsStore) {
        guard phoneLyrics !== lyrics || phoneSubsonicLyrics !== subsonicLyrics || phoneFacts !== facts else { return }
        phoneLyrics = lyrics
        phoneSubsonicLyrics = subsonicLyrics
        phoneFacts = facts
        request.stop()
        timing.stop()
        routeChanges = []
        loaders += 1
    }

    /// Whether the server has lyrics at all.
    var isSupported: Bool { accounts.musicFeatures.showsLyrics }

    var lyrics: Lyrics? {
        if case .showing(let lyrics, _)? = state { lyrics } else { nil }
    }

    /// From whichever loader is on the playing song, the phone screens' first; nil while none is.
    var state: NowPlayingLyricsLoader.State? {
        _ = loaders
        guard let id = player.currentTrack?.id else { return nil }
        // Both states are read before asking which song they are for: that answer isn't observable, so a loader still on
        // the last song has to be followed by its state for the new one's lyrics to be noticed.
        if accounts.currentServerKind == .subsonic {
            let phone = phoneSubsonicLyrics.map { (state: $0.state, follows: $0.follows(id)) }
            let own = ownSubsonicLyrics.map { (state: $0.state, follows: $0.follows(id)) }
            return [phone, own].compactMap { $0 }.first(where: \.follows)?.state
        }
        let phone = phoneLyrics.map { (state: $0.state, follows: $0.follows(id)) }
        let own = ownLyrics.map { (state: $0.state, follows: $0.follows(id)) }
        return [phone, own].compactMap { $0 }.first(where: \.follows)?.state
    }

    // MARK: Without a phone screen

    /// Makes sure the playing song's lyrics are coming, also when no phone screen loads them.
    func loadIfMissing() {
        guard isSupported, let id = player.currentTrack?.id, !isFollowed(id), waiting?.songID != id else { return }
        waiting?.task.cancel()
        // An open phone screen picks the new song up within a moment; only a missing one needs this.
        let delay: Duration = phoneLyrics == nil ? .zero : .seconds(1.5)
        waiting = (
            id,
            Task { [weak self] in
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self else { return }
                self.waiting = nil
                guard self.player.currentTrack?.id == id, !self.isFollowed(id) else { return }
                self.loadHere(from: id)
            }
        )
    }

    private func isFollowed(_ id: String) -> Bool {
        if accounts.currentServerKind == .subsonic {
            return phoneSubsonicLyrics?.follows(id) == true || ownSubsonicLyrics?.follows(id) == true
        }
        return phoneLyrics?.itemId == id || ownLyrics?.itemId == id
    }

    /// Loads this song's lyrics, and those of every song after it while there is no phone screen.
    private func loadHere(from songID: String) {
        if ownLyrics == nil {
            ownLyrics = NowPlayingLyricsLoader()
            ownSubsonicLyrics = SubsonicLyricsLoader()
            loaders += 1
        }
        request.start { [weak self] in
            self?.currentRequest()
        } changed: { [weak self] _, new in
            guard let self, let new else { return }
            guard phoneLyrics == nil || new.songID == songID, needs.contains(where: { $0() }) else {
                return request.stop()
            }
            ownLyrics?.update(new.jellyfin, connection: accounts.currentConnection)
            subsonicTask?.cancel()
            subsonicTask = Task { [ownSubsonicLyrics, connection = accounts.currentMusicConnection] in
                await ownSubsonicLyrics?.load(new.subsonic, connection: connection)
            }
        }
        if phoneLyrics == nil { followTiming() }
    }

    private func currentRequest() -> Request {
        let songID = player.currentTrack?.id
        let isSubsonic = accounts.currentServerKind == .subsonic
        let downloads = DownloadManager.shared
        let usesCurrentDownloads = downloads.accountId == accounts.currentAccountId
        let isOffline = usesCurrentDownloads && downloads.isOffline
        let isDownloaded = usesCurrentDownloads && songID.map { downloads.isDownloaded($0) } == true
        let lrclib = accounts.lrclibSong(for: player.currentTrack)
        return Request(
            songID: songID,
            jellyfin: NowPlayingLyricsRequest(
                itemId: isSubsonic ? nil : songID,
                source: ItemFactsConnectionID(
                    accountId: accounts.currentAccountId, connection: accounts.currentConnection,
                    capabilities: accounts.currentCapabilities
                ),
                allstarrRich: accounts.currentCapabilities?.supports(.lyricsRich) == true,
                selection: songID.flatMap { phoneFacts?.lyricsSources(for: $0)?.chosen },
                generation: phoneFacts?.generation, isOffline: isOffline,
                isDownloaded: isDownloaded, lrclib: lrclib
            ),
            subsonic: SubsonicLyricsRequest(
                itemID: songID, source: accounts.currentLibrarySource, isEnabled: isSubsonic && isSupported,
                isOffline: isOffline, networkRevision: downloads.networkChanges, isDownloaded: isDownloaded,
                lrclib: lrclib
            )
        )
    }

    /// The nudges saved for the song and for the output, a car's among them, which the phone's screens apply otherwise.
    private func followTiming() {
        if routeChanges.isEmpty {
            routeChanges = [
                LyricsDeviceDelays.routeChanges.sink { [weak self] in self?.outputs += 1 },
                LyricsDeviceDelays.saves.sink { [weak self] _ in self?.outputs += 1 },
            ]
        }
        timing.start { [weak self] in
            self?.currentTiming()
        } changed: { [weak self] _, new in
            guard let self, let new else { return }
            guard phoneLyrics == nil else { return timing.stop() }
            player.setLyricsOffset(
                LyricsTimingOffsets.offset(
                    accountId: new.accountID, itemId: new.songID, lyrics: new.lyrics, device: LyricsDeviceDelays.current
                ))
        }
    }

    private func currentTiming() -> TimingKey {
        TimingKey(
            accountID: accounts.currentAccountId, songID: player.currentTrack?.id, lyrics: lyrics, outputs: outputs)
    }

    private struct Request: Equatable, Sendable {
        let songID: String?
        let jellyfin: NowPlayingLyricsRequest
        let subsonic: SubsonicLyricsRequest
    }

    private struct TimingKey: Equatable, Sendable {
        let accountID: UUID?
        let songID: String?
        let lyrics: Lyrics?
        let outputs: Int
    }
}
