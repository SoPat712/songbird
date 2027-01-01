import CoreML
import Foundation
import OSLog
import Observation
import Persistence
import PlaybackEngine
import ServerKit
import SongbirdModels

/// The app's one playback brain: the queue, the engine, play reporting, the Lock Screen and the
/// remote buttons, for the current account. Views read its state and call its methods; nothing
/// else in the app talks to AudioPlayer directly.
@MainActor
@Observable
public final class PlayerController {
    public private(set) var queue = PlayQueue() {
        didSet {
            let has = !queue.playingNext.isEmpty
            if has != hasListenerQueue { hasListenerQueue = has }
        }
    }
    /// Whether the listener has queued songs of their own (Playing Next). Song rows read this, not `queue`, so a song
    /// change doesn't redraw every row on a page; it changes only when the queue empties or gets its first song.
    public private(set) var hasListenerQueue = false
    /// A recommendation request is running; the queue uses this for its loading placeholders.
    public private(set) var isLoadingAutoplay = false
    /// Whether others are being looked for in place of the songs Autoplay picked (`renewAutoplay`).
    public private(set) var isRenewingAutoplay = false
    public private(set) var status: PlaybackStatus = .idle
    public private(set) var currentTrack: PlayableTrack? {
        didSet {
            let has = currentTrack != nil
            if has != hasCurrentTrack { hasCurrentTrack = has }
        }
    }
    /// Whether there is a song at all. The window around the pages reads this, not `currentTrack`, so it isn't built
    /// again for every song.
    public private(set) var hasCurrentTrack = false
    /// Seconds into the current song.
    public private(set) var position: TimeInterval = 0 {
        didSet { countSecondsLeft() }
    }
    /// The whole seconds the current song still has, for a countdown beside the bar with the times. It changes once a
    /// second, in the same moment as the time left there; nil while the song's length isn't known.
    public private(set) var secondsLeft: Int?
    /// The shared display-frame clock for lyrics, including route latency and drift correction.
    public private(set) var lyricsClock = LyricsClock()
    /// The latest render position and its monotonic host time, before lyrics compensation.
    public var timingAnchor: PlaybackTimingAnchor { lyricsClock.anchor }
    /// Shifts every lyrics display by the listener's timing nudge; positive shows lyrics earlier.
    public func setLyricsOffset(_ offset: TimeInterval) {
        guard offset.isFinite, lyricsClock.offset != offset else { return }
        lyricsClock.offset = offset
    }
    /// Changes after each explicit seek, independently of ordinary progress updates.
    public private(set) var seekRevision = 0
    public private(set) var duration: TimeInterval? {
        didSet { countSecondsLeft() }
    }
    /// The local audio overlap, paired with `timingAnchor` for display-frame progress.
    public private(set) var crossfade: AudioPlayer.Crossfade?
    /// True while the listener wants audio (playing, loading or buffering), false when paused or
    /// stopped. Drives the play/pause button.
    public private(set) var isPlaying = false
    public private(set) var playbackSettings = PlaybackSettings()
    public private(set) var qualitySettings = StreamingQualitySettings()
    /// The account whose queue and playback preferences are currently applied.
    public private(set) var accountId: UUID?
    /// The identity of this play, including a fresh identity for every repeat-one handoff.
    public private(set) var playbackID = UUID()
    /// Changes whenever playback installs or restarts a queue, including the same context.
    public private(set) var playGeneration = UUID()
    /// Identifies the latest request to replace playback, including requests still loading songs.
    public private(set) var playbackRequestToken = UUID()
    /// The current stream's resolved encoding, available after resolution completes.
    public private(set) var streamFormat: PlayerStreamFormat?
    /// The account's selected equalizer curve, bypass state and remembered custom curve.
    public private(set) var equalizerState = PlayerEqualizerState()
    /// Whether sleep timers fade during their final minute.
    public private(set) var sleepTimerFadeEnabled = true
    /// Whether this account opens Now Playing in lyrics mode.
    public private(set) var opensNowPlayingInLyrics = true
    /// A short message for the last failed playback request; nil once playback continues.
    public private(set) var lastError: String?
    /// The latest song failure, retained so browsing can present it even after playback advances.
    public private(set) var playbackFailure: PlaybackFailure?
    /// The latest radio that couldn't start, with why. Music already playing goes on, and its next update clears
    /// `lastError`, so that alone was gone before a listener could read it.
    public private(set) var radioFailure: PlaybackFailure?
    /// Something the player did by itself that the listener should hear of, and that isn't a failure.
    public private(set) var playbackNotice: PlaybackNotice?
    /// The connection dropped, so the song is held where it stopped until it returns.
    public private(set) var isWaitingForConnection = false
    /// The song is held because the server answered with an error (its source is failing), not because the phone
    /// is offline. Set only while `isWaitingForConnection` is.
    public private(set) var isWaitingForServer = false
    /// What the server said about the held song, in a few words ("Deezer and Tidal are busy"); the app supplies it
    /// while `isWaitingForServer`, and it clears when the wait ends.
    public var serverWaitDetail: String?
    /// The playing song's stretches already on this iPhone, in seconds of the song, where a jump starts at
    /// once. Empty while casting. Updated at most twice a second, and only when they change.
    public private(set) var loadedRanges: [ClosedRange<TimeInterval>] = []
    /// The whole playing song is on this iPhone: downloaded, in the song cache, or streamed to its end.
    public private(set) var isFullyLoaded = false
    /// Loves or unloves the current song when the lock screen's love button is tapped; the app supplies it.
    @ObservationIgnored public var onRemoteLove: (@MainActor () -> Void)?
    /// The lock screen's and car's covers, from the app's cover cache; the app supplies it.
    @ObservationIgnored public var nowPlayingArtwork: (any NowPlayingArtworkSource)? {
        didSet { nowPlaying?.artworkSource = nowPlayingArtwork }
    }
    /// The external playback device, or nil while playing on this device.
    public private(set) var remoteDeviceName: String?
    /// The heard mix's levels for the Now Playing colors; nil while another device plays.
    /// Not observable: the ambient renderer polls it each frame.
    public var audioLevels: AudioLevelMeter? { remoteTarget == nil ? audio.levelMeter : nil }

    /// The levels heard at a host time from audio measured as it was queued (`setMeasuresLevelsAhead`); nil while
    /// another device plays or when that moment wasn't measured.
    public func levelsAhead(at hostTime: TimeInterval, lead: TimeInterval = 0) -> AudioLevels? {
        remoteTarget == nil ? audio.levelsAhead(at: hostTime, lead: lead) : nil
    }

    public func setMeasuresLevelsAhead(_ on: Bool) {
        audio.measuresLevelsAhead = on
    }

    /// The queues this account played before the current one, newest first.
    public private(set) var earlierQueues: [EarlierQueue] = []

    /// Local engine source levels, or nil when karaoke is off.
    public var karaoke: KaraokeSettings? {
        get { audio.karaoke }
        set { audio.karaoke = newValue }
    }
    /// Availability of the local engine's on-device separator.
    public var karaokeModelState: KaraokeModelState { audio.karaokeModelState }
    /// No service, and the playing song isn't all on this iPhone yet, so karaoke can't split the rest of it.
    var karaokeNeedsConnection: Bool { currentTrack != nil && !isFullyLoaded && !isConnected() }
    public var karaokeIsHolding: Bool { audio.karaokeIsHolding }
    /// Final separated audio ahead of the local playhead, in seconds.
    public var karaokeAhead: TimeInterval { audio.karaokeAhead }

    /// Passes the app's compiled model URLs to the local engine; the vocals-only model is optional.
    public func setKaraokeModel(at url: URL?, vocalsAt vocalsURL: URL? = nil, computeUnits: MLComputeUnits = .cpuAndGPU)
    {
        karaokeModel = KaraokeModelFiles(url: url, vocalsURL: vocalsURL, computeUnits: computeUnits)
        audio.setKaraokeModel(at: url, vocalsAt: vocalsURL, computeUnits: computeUnits)
    }

    private struct KaraokeModelFiles {
        let url: URL?
        let vocalsURL: URL?
        let computeUnits: MLComputeUnits
    }

    /// Warms the configured model without enabling karaoke or changing playback.
    public func warmUpKaraokeModel() { audio.warmUpKaraokeModel() }
    /// The app moved to or from the background (karaoke can't split there; it waits instead of failing).
    public func setInBackground(_ inBackground: Bool) {
        isInBackground = inBackground
        audio.setInBackground(inBackground)
    }

    /// One song failure, with a distinct identity even when consecutive messages match.
    public struct PlaybackFailure: Equatable, Sendable {
        /// The identity of this failure.
        public let id: UUID
        /// The failed song and whether playback skipped or stopped.
        public let message: String
        /// Playback went on with the next song. That is said by a notice (`PlaybackNotice.skipped`), not an alert:
        /// an alert can't show over an active search field or Now Playing, and a skip said nothing at all there.
        public var skipped = false
    }

    /// Something the player did by itself, with an identity of its own so the same thing twice is told twice.
    public struct PlaybackNotice: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            /// The connection didn't come back, so the player moved on to a song that is on this device.
            case playingOnFromThePhone
            /// The line couldn't carry a song at the chosen quality, so songs are asked small for a while.
            case smallerOnAWeakLine
            /// A song couldn't be played and the next one plays instead; the title is the song that failed.
            case skipped(title: String)
            /// Part of the song's file can't be read, so the song went on after it.
            case skippedDamagedPart
        }

        public let id: UUID
        public let kind: Kind

        public init(id: UUID = UUID(), kind: Kind) {
            self.id = id
            self.kind = kind
        }
    }

    @ObservationIgnored private var audio: AudioPlayer
    /// Kept for a new engine: iOS can restart its audio system, and everything built on the old one is gone.
    @ObservationIgnored private var karaokeModel: KaraokeModelFiles?
    @ObservationIgnored private var isInBackground = false
    /// How many turns of the progress loop have passed since the server last heard where the song is.
    @ObservationIgnored private var turnsSinceReport = 0
    /// Every turn, ten seconds apart, as Jellyfin's own player does. In Low Power Mode the server hears it every sixth
    /// turn while the app is off the screen: each report wakes the phone's radio, which stays on for seconds after it,
    /// so at one every ten seconds it never sleeps through a song already here. Less often won't do: allstarr drops
    /// the next song it prepared after two minutes without a word and the session after three, and Jellyfin takes a
    /// play for ended after five.
    static func reportIsDue(afterTurns turns: Int, inBackground: Bool, savesPower: Bool) -> Bool {
        !(inBackground && savesPower) || turns >= 6
    }
    /// Asked at every turn: Low Power Mode comes on by itself, also in the middle of a song.
    @ObservationIgnored var savesPower: @MainActor () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }
    /// The library songs' corrections seen lately; their middle is what a streamed song plays at until its own
    /// loudness is known.
    @ObservationIgnored private var loudnessStandIn = LoudnessStandIn.load()
    @ObservationIgnored private var remoteTarget: (any RemotePlaybackTarget)?
    @ObservationIgnored private var remoteRevision = UUID()
    /// The order the receiver was last told of, the playing song first.
    @ObservationIgnored private var remoteEntries: [UUID] = []
    /// The receiver has no song loaded: the last one ended, failed or was stopped there. Play and seek commands do
    /// nothing on it then; the song has to be loaded again.
    @ObservationIgnored private var remoteIsEmpty = false
    @ObservationIgnored private var remoteTimelineID = UUID()
    @ObservationIgnored private var levelMeteringRequests = 0
    @ObservationIgnored private let database: AppDatabase
    @ObservationIgnored private let loadSavedQueue: @Sendable (UUID) -> PlayerSavedQueue?
    @ObservationIgnored private let queueWriter: PlayerQueueWriter
    @ObservationIgnored private let streamResolver: PlayerStreamResolver?
    @ObservationIgnored private var accounts: AccountManager?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let defaultPlaybackSettings: PlaybackSettings
    @ObservationIgnored private var accountSettings: [UUID: PlayerAccountSettings] = [:]
    @ObservationIgnored private var lastCrossfadeLength: Double = 4
    @ObservationIgnored private var reporter: (any PlaybackReporting)?
    @ObservationIgnored private var similarTracks: (@Sendable (String, Int) async throws -> [PlayableTrack])?
    /// Autoplay with the listener's recent songs as extra seeds and songs never to return, for a server that takes them.
    @ObservationIgnored private var autoplayTracks:
        (@Sendable (String, Int, [String], [String]) async throws -> [PlayableTrack])?
    @ObservationIgnored private var reportSession: PlayerReportSession?
    @ObservationIgnored private var reportTask: Task<Void, Never>?
    @ObservationIgnored private var persistenceTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var queueRestoreTask: Task<Void, Never>?
    @ObservationIgnored private var queueRestoreId: UUID?
    @ObservationIgnored private var pendingQueueActions: [PendingQueueAction] = []
    @ObservationIgnored private var queueStructureDirty = false
    @ObservationIgnored private var progressTask: Task<Void, Never>?
    @ObservationIgnored private var autoplayTask: Task<Void, Never>?
    @ObservationIgnored private var radioTask: Task<Void, Never>?
    @ObservationIgnored private var radioRequestId: UUID?
    @ObservationIgnored private var autoplayRequestId: UUID?
    @ObservationIgnored private var autoplayGeneration = UUID()
    @ObservationIgnored private var lastAutoplayRequest: AutoplayRequest?
    /// Songs the next Autoplay request leaves out: the list it replaces and the ones that list replaced, newest first
    /// (`renewAutoplay`).
    @ObservationIgnored private var autoplayExclusions: [String] = []
    /// A fresh list was asked for: the current one stays until it arrives, then is swapped in one step.
    @ObservationIgnored private var renewingAutoplay = false
    /// Asks again after a request the server couldn't answer, so a list doesn't stay empty after an outage.
    @ObservationIgnored private var autoplayRetryTask: Task<Void, Never>?
    @ObservationIgnored private var autoplayRetries = 0
    /// Songs taken out of Autoplay since playback last started from something new: they come back only after the rest.
    @ObservationIgnored private var autoplayPicks = AutoplayPicks()
    @ObservationIgnored private var pendingAutoplayContinuation: UUID?
    @ObservationIgnored private var savedQueues: [UUID: PlayerSavedQueue] = [:]
    /// The earlier queue that has the album or playlist Clear took out of this one.
    @ObservationIgnored private var clearedAs: UUID?
    /// The copy the last Clear left, and the song that was playing then.
    @ObservationIgnored private var clearedCopy: (id: UUID, entryID: UUID, upcoming: Set<UUID>)?
    @ObservationIgnored private var libraryTrackIDs: [String: String] = [:]
    // Prepared audio can still use an older ID after the latest map changes.
    @ObservationIgnored private var replacedTrackIDs: [String: String] = [:]
    @ObservationIgnored private var contextTracks: [PlayableTrack] = []
    @ObservationIgnored private var preloadedNext: PlayableTrack?
    @ObservationIgnored private var observedStreamAccount: StreamAccount?
    @ObservationIgnored private var resolvedCover:
        (song: String, given: URL?, item: String, revision: UInt64, url: URL?)?
    /// Where the newest version of each cover is known. The app's players share the one the library's answers
    /// feed; a player made for a test has its own, so songs named alike in another test don't lend it a cover.
    @ObservationIgnored private let covers: CoverVersions
    @ObservationIgnored private var engineLoaded = false
    @ObservationIgnored private var queueHasEnded = false
    @ObservationIgnored private var contextIsLoading = false
    @ObservationIgnored private var isWaitingForContext = false
    @ObservationIgnored private var engineRevision = 0
    @ObservationIgnored private var pendingSkipPosition: TimeInterval?
    @ObservationIgnored private var failedEntryId: UUID?
    @ObservationIgnored private var engineEntryId: UUID?
    @ObservationIgnored private var installedPlaybackRequestToken: UUID?
    @ObservationIgnored private var consecutivePlaybackFailures = 0
    @ObservationIgnored private var firstFailedTrackTitle: String?
    /// Every song counted in the run failed on the server (it answered with an error, or said no source can play it).
    @ObservationIgnored private var failuresAllOnServer = true
    @ObservationIgnored private var connectionWait: ConnectionWait?
    @ObservationIgnored private var playedEntryId: UUID?
    @ObservationIgnored private var decodeRetryEntryId: UUID?
    /// The entry that already loaded again after its first seconds fetched ahead didn't match the rest.
    @ObservationIgnored private var headRetryEntryId: UUID?
    @ObservationIgnored private var storageRetryEntryId: UUID?
    /// The song that was asked again at a smaller quality after its stream timed out or stalled, so it is stepped
    /// down once and then judged like any other.
    @ObservationIgnored private var weakLineEntryId: UUID?
    /// The times the playing song ran out of audio lately, while its stream was still coming.
    /// The queue entry whose play was last reported and the id it was reported under: a load of the same entry
    /// partway through goes on with that play.
    @ObservationIgnored private var reportedPlay: (entryId: UUID, playSessionId: String)?
    @ObservationIgnored private var underruns: (entryId: UUID, count: Int, first: ContinuousClock.Instant)?
    /// A song that runs dry this often within `underrunWindow` is on a line too slow for it.
    static let underrunsBeforeSteppingDown = 2
    static let underrunWindow: Duration = .seconds(45)
    @ObservationIgnored private var decodeRetryTask: Task<Void, Never>?
    @ObservationIgnored private let isConnected: @Sendable () -> Bool
    /// Whether a song plays with no connection: a download, or a song kept whole from listening. The app's player
    /// asks the downloads and the song cache; a player made for a test says for itself.
    @ObservationIgnored var isOnPhone: @MainActor (PlayableTrack) -> Bool = { _ in false }
    @ObservationIgnored private let connectionRetryDelays: [Duration]
    @ObservationIgnored private let connectionRetryNow: @Sendable () -> ContinuousClock.Instant
    @ObservationIgnored private let connectionRetrySleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var nowPlaying: NowPlayingCenter?
    @ObservationIgnored private var remoteCommands: RemoteCommandBinder?
    @ObservationIgnored private let progressInterval: Duration
    @ObservationIgnored private var activationTask: Task<Void, Never>?
    @ObservationIgnored private var activationRevision = UUID()
    @ObservationIgnored private var wasPlayingBeforeInterruption = false
    @ObservationIgnored private var interruptionInProgress = false
    @ObservationIgnored private var audioSystemRecoveryPending = false
    @ObservationIgnored private var resumeAfterAudioSystemRecovery = false
    @ObservationIgnored private var audioSystemError: (any Error)?
    @ObservationIgnored var activateSession: (@MainActor () async throws -> Void)?
    @ObservationIgnored var playEngine: (@MainActor (AudioPlayer) throws -> Void)?
    @ObservationIgnored var audioSystemRetryDelays: [Duration] = [
        .zero, .milliseconds(250), .milliseconds(750), .seconds(2),
    ]
    /// Said when no attempt to take the audio system worked; pressing play tries again.
    static let audioSystemBusyMessage = "Another app is using audio. Press play to try again."

    private struct AutoplayRequest: Equatable {
        let entryId: UUID
        let upcomingIds: Set<UUID>
    }

    private struct ConnectionWait {
        let entryId: UUID
        let began: ContinuousClock.Instant
        /// Paces the next retry.
        var retries = 0
        var onlineRetries = 0
        var onlineElapsed: Duration = .zero
        var onlineBegan: ContinuousClock.Instant?
        var resolverWasOffline = false
        /// Songbird's own server check passed while this song was held, so the connection isn't what it waits for.
        var serverAnswered = false
        var retryTask: Task<Void, Never>?

        mutating func updateConnection(online: Bool, now: ContinuousClock.Instant) {
            if let onlineBegan { onlineElapsed += onlineBegan.duration(to: now) }
            onlineBegan = online ? now : nil
        }
    }

    static let connectionRetryDelays: [Duration] = [.seconds(2), .seconds(4), .seconds(8), .seconds(15), .seconds(30)]
    static let onlineConnectionRetryDelays: [Duration] = [
        .seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15), .seconds(20),
    ]
    private static let onlineConnectionWaitLimit = Duration.seconds(120)
    private static let connectionWaitLimit = Duration.seconds(600)
    /// A song a receiver moved on from this close to its end was heard out. It says where it is once a second.
    private static let receiverEndMargin: TimeInterval = 10
    /// How long a song waits for the connection before the player plays on with what is on the phone.
    static let playOnAfter = Duration.seconds(30)

    private enum PendingQueueAction {
        case action(@MainActor (PlayerController) -> Void)
        case playNext([PlayableTrack])
        case playLast([PlayableTrack])
    }

    #if os(iOS)
    @ObservationIgnored private var audioSession: AudioSessionController?
    @ObservationIgnored private var configurationTask: Task<Void, Never>?
    #endif

    /// Restores the current account's paused queue in the background and connects playback to the system controls.
    public init(accounts: AccountManager, database: AppDatabase) {
        let monitor = NetworkMonitor()
        let resolver = PlayerStreamResolver(networkKind: { monitor.current })
        covers = .shared
        audio = AudioPlayer(resolver: resolver, settings: PlaybackSettings())
        audio.unmeasuredStreamGain = loudnessStandIn.value
        streamResolver = resolver
        isConnected = { monitor.isConnected }
        connectionRetryDelays = Self.connectionRetryDelays
        connectionRetryNow = { .now }
        connectionRetrySleep = { try await Task.sleep(for: $0) }
        self.database = database
        let storage = PlayerQueueStorage(database: database)
        loadSavedQueue = { storage.restore(accountId: $0) }
        queueWriter = PlayerQueueWriter(database: database)
        self.accounts = accounts
        defaults = .standard
        defaultPlaybackSettings = PlaybackSettings()
        accountId = accounts.currentAccountId
        progressInterval = .seconds(10)
        reloadSettings()
        restoreQueue()
        bindEngine()
        observeAccounts()
        configureSystemControls()
        // Scrobbling (non-allstarr servers) runs from launch, not only after Settings opens.
        observeScrobbling(accounts: accounts)
        monitor.onConnectionChange { [weak self] connected in
            Task { await self?.connectionDidChange(isConnected: connected) }
        }
        monitor.onPathChange { _ in StreamNetworkChange.networkChanged() }
        isOnPhone = { [weak self] track in
            guard let accountId = self?.accountId else { return false }
            let downloads = DownloadManager.shared
            let cached = CachedSongsIndex.shared
            return (downloads.accountId == accountId && downloads.isDownloaded(track.id))
                || (cached.accountId == accountId && cached.contains(track.id))
        }
    }

    init(
        audio: AudioPlayer,
        resolver: PlayerStreamResolver? = nil,
        reporter: any PlaybackReporting,
        similarTracks: @escaping @Sendable (String, Int) async throws -> [PlayableTrack],
        database: AppDatabase,
        accountId: UUID,
        progressInterval: Duration = .seconds(10),
        defaults: UserDefaults = .standard,
        queueLoader: (@Sendable (UUID) -> PlayerSavedQueue?)? = nil,
        isConnected: @escaping @Sendable () -> Bool = { true },
        connectionRetryDelays: [Duration] = PlayerController.connectionRetryDelays,
        connectionRetryNow: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        connectionRetrySleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        covers: CoverVersions = CoverVersions()
    ) {
        self.covers = covers
        self.audio = audio
        streamResolver = resolver
        self.isConnected = isConnected
        self.connectionRetryDelays = connectionRetryDelays
        self.connectionRetryNow = connectionRetryNow
        self.connectionRetrySleep = connectionRetrySleep
        self.reporter = reporter
        self.similarTracks = similarTracks
        self.database = database
        let storage = PlayerQueueStorage(database: database)
        loadSavedQueue = queueLoader ?? { storage.restore(accountId: $0) }
        queueWriter = PlayerQueueWriter(database: database)
        self.accountId = accountId
        self.defaults = defaults
        defaultPlaybackSettings = audio.settings
        self.progressInterval = progressInterval
        reloadSettings()
        restoreQueue()
        bindEngine()
    }

    isolated deinit {
        queueRestoreTask?.cancel()
        saveTask?.cancel()
        progressTask?.cancel()
        autoplayTask?.cancel()
        radioTask?.cancel()
        activationTask?.cancel()
        connectionWait?.retryTask?.cancel()
        decodeRetryTask?.cancel()
        #if os(iOS)
        configurationTask?.cancel()
        #endif
        stopReporting(at: engineLoaded ? audio.position : position)
        persistQueue()
        audio.onAdvance = nil
        audio.onFinished = nil
        audio.onError = nil
        audio.onUnderrun = nil
        audio.onUnreadable = nil
        audio.stop()
        remoteTarget?.onUpdate = nil
        remoteTarget?.onDisconnect = nil
        remoteTarget?.stop()
        streamResolver?.onResolved = nil
        streamResolver?.onReplacedCopy = nil
        remoteCommands?.unbind()
        nowPlaying?.clear()
    }

    /// Moves the current queue to an external transport, retaining the local queue and play intent.
    public func setRemoteTarget(_ target: any RemotePlaybackTarget) {
        if deferUntilQueueRestored({ $0.setRemoteTarget(target) }) { return }
        if remoteTarget === target { return }
        let seconds = playbackPosition
        let play = playGoingOn(at: seconds)
        if play == nil { stopReporting(at: seconds) }
        releaseRemoteTarget()
        cancelAudioSystemRecovery()
        audio.pause()
        // A sleep fade under way goes on over there; left as it was here, playback came back almost silent.
        audio.setOutputVolume(1)
        crossfade = nil
        engineLoaded = false
        engineEntryId = nil
        preloadedNext = nil
        streamResolver?.clear()
        streamFormat = nil
        lastError = nil
        resetPlaybackFailures()
        remoteTarget = target
        updateLevelMetering()
        remoteDeviceName = target.deviceName
        remoteTimelineID = UUID()
        position = seconds
        if currentTrack != nil { status = isPlaying ? .loading : .paused }
        target.onUpdate = { [weak self, weak target] state in
            guard let self, let target, self.remoteTarget === target else { return }
            self.receiveRemoteState(state)
        }
        target.onDisconnect = { [weak self, weak target] in
            guard let self, let target, self.remoteTarget === target else { return }
            self.disconnectRemotePlayback()
        }
        if let track = currentTrack {
            beginReporting(track: track, at: seconds, with: play?.first, playSessionId: play?.sessionId)
        }
        reloadRemoteQueue()
        sleepTimerFadeDidChange()
        if isPlaying { startProgressUpdates() }
        updateSystemControls()
    }

    /// Returns playback to this device at the receiver's last position and play intent.
    public func disconnectRemotePlayback() {
        guard remoteTarget != nil else { return }
        let seconds = position
        let hasEnded = queueHasEnded
        releaseRemoteTarget()
        if hasEnded {
            stopReporting(at: seconds)
            audio.stop()
            engineLoaded = false
            status = .idle
            updateSystemControls()
            return
        }
        if queue.current != nil {
            loadCurrent(at: seconds)
        } else {
            stopReporting(at: seconds)
            stopEngine()
        }
        sleepTimerFadeDidChange()
    }

    private func releaseRemoteTarget() {
        guard let target = remoteTarget else { return }
        target.onUpdate = nil
        target.onDisconnect = nil
        remoteTarget = nil
        remoteDeviceName = nil
        remoteRevision = UUID()
        target.stop()
        updateLevelMetering()
    }

    /// Measures the heard mix until a matching `endLevelMetering()`. Nothing is measured while another
    /// device plays; metering resumes when playback returns here.
    public func beginLevelMetering() {
        levelMeteringRequests += 1
        updateLevelMetering()
    }

    public func endLevelMetering() {
        levelMeteringRequests = max(0, levelMeteringRequests - 1)
        updateLevelMetering()
    }

    private func updateLevelMetering() {
        // Nobody reads the levels: queued songs needn't be measured either, least of all with the screen locked.
        if levelMeteringRequests == 0 { audio.measuresLevelsAhead = false }
        audio.setLevelMetering(levelMeteringRequests > 0 && remoteTarget == nil)
    }

    private var remoteQueue: RemotePlaybackQueue {
        RemotePlaybackQueue(revision: remoteRevision, queue: queue, position: position, isPlaying: isPlaying)
    }

    private func reloadRemoteQueue() {
        if isWaitingForContext || pendingAutoplayContinuation != nil {
            remoteTarget?.pause()
            return
        }
        remoteRevision = UUID()
        let queue = remoteQueue
        remoteEntries = queue.entries.map(\.id)
        remoteIsEmpty = false
        remoteTarget?.load(queue)
    }

    /// Tells the receiver of a change after the playing song. Loading its queue again made that song drop out and start
    /// over, each time one was queued, moved or removed, and each time Autoplay found more.
    private func updateRemoteQueue() {
        let queue = remoteQueue
        let entries = queue.entries.map(\.id)
        // A receiver that has played its last song takes no additions; it would count as a lost connection.
        guard !queueHasEnded, !isWaitingForContext, pendingAutoplayContinuation == nil,
            let current = entries.first, current == remoteEntries.first
        else { return reloadRemoteQueue() }
        // Stopped at the speaker, it has no queue left to change, and asking for one counted as a lost connection.
        // Play, a seek and a skip load the queue as it is by then.
        guard !remoteIsEmpty else { return }
        remoteEntries = entries
        remoteTarget?.updateQueue(queue)
    }

    private func receiveRemoteState(_ state: RemotePlaybackState) {
        guard state.revision == remoteRevision, remoteTarget != nil,
            !isWaitingForContext, pendingAutoplayContinuation == nil
        else { return }
        let previousEntryID = queue.current?.id
        if previousEntryID != state.entryID {
            guard
                (queue.history + queue.playingNext + queue.continuePlaying + queue.autoplay)
                    .contains(where: { $0.id == state.entryID })
            else { return }
            // The receiver says where it is about once a second. Skipped there early on, the song wasn't heard out.
            let heardOut = duration.map { $0 - position < Self.receiverEndMargin } ?? false
            stopReporting(at: heardOut ? duration ?? position : position)
            queue.jump(to: state.entryID)
            currentTrack = queue.current?.track
            playbackID = UUID()
            remoteTimelineID = UUID()
            queueStructureDirty = true
        }
        duration = state.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? currentTrack?.duration
        position = boundedPosition(state.position, duration: duration)
        status = state.status
        isPlaying = state.isPlaying
        remoteIsEmpty = state.ending != nil
        if previousEntryID != state.entryID, let track = currentTrack {
            beginReporting(track: track, at: position)
            sleepTimerDidAdvance(from: previousEntryID)
            guard remoteTarget != nil else { return }
        }
        switch state.ending {
        case .failed:
            // As on this device: the next song plays, and three in a row stop.
            skipAfterPlaybackFailure(countsAsSongFailure: true, onServer: true)
        case .finished:
            stopReporting(at: position)
            if queue.peekNext() != nil {
                queue.advance()
                isPlaying = true
                loadCurrent(at: 0)
                sleepTimerDidAdvance(from: state.entryID)
            } else if contextIsLoading || (queue.needsAutoplay && autoplayTask != nil) {
                isWaitingForContext = contextIsLoading
                pendingAutoplayContinuation = contextIsLoading ? nil : queue.current?.id
                isPlaying = true
                status = .buffering
            } else {
                queueHasEnded = true
                isPlaying = false
                status = .idle
                sleepTimerPlaybackFinished()
            }
        case .stopped, nil:
            if state.status == .playing, position > 1 { resetPlaybackFailures() }
            queueHasEnded = false
            if previousEntryID != state.entryID {
                let queue = remoteQueue
                remoteEntries = queue.entries.map(\.id)
                if !remoteIsEmpty { remoteTarget?.updateQueue(queue) }
            }
            requestAutoplay()
        }
        if isPlaying {
            startProgressUpdates()
        } else {
            progressTask?.cancel()
            progressTask = nil
        }
        reportProgress()
        scheduleQueueSave()
        updateSystemControls()
    }

    /// Begins a request to replace playback, invalidating earlier pending requests.
    @discardableResult
    public func beginPlaybackRequest() -> UUID {
        cancelRadio()
        playbackRequestToken = UUID()
        return playbackRequestToken
    }

    /// Replaces the queue's context with `tracks` and starts playing at `index` (or the start;
    /// a random song when `shuffle` and no index).
    /// A supplied request token must still be current and can install playback once; omitting it begins a new request.
    public func play(
        _ tracks: [PlayableTrack], startingAt index: Int? = nil, context: QueueContext? = nil,
        shuffle: Bool = false, requestToken: UUID? = nil
    ) {
        play(
            tracks, startingAt: index, context: context, shuffle: shuffle, requestToken: requestToken,
            dropsPlayingNext: false)
    }

    private func play(
        _ tracks: [PlayableTrack], startingAt index: Int?, context: QueueContext?, shuffle: Bool,
        requestToken: UUID?, dropsPlayingNext: Bool
    ) {
        if let index, !tracks.indices.contains(index) { return }
        if let requestToken {
            guard playbackRequestToken == requestToken, installedPlaybackRequestToken != requestToken else { return }
        } else {
            beginPlaybackRequest()
        }
        dropExpiredSleepTimer()
        // Refreshes can deliver a second result for one play action while its stream is opening.
        installedPlaybackRequestToken = playbackRequestToken
        keep(queueRestoreId == nil ? savedQueue() : nil)
        if dropsPlayingNext { queue.clearPlayingNext() }
        let insertions = finishQueueRestoration()
        cancelRadio()
        stopReporting(at: playbackPosition)
        leaveQueue()
        clearedAs = nil
        contextTracks = tracks
        queue.start(tracks, at: index, context: context, shuffle: shuffle)
        for insertion in insertions {
            switch insertion {
            case .playNext(let tracks): queue.playNext(tracks)
            case .playLast(let tracks): queue.playLast(tracks)
            case .action: break
            }
        }
        replaceTrackIDs(libraryTrackIDs)
        queueHasEnded = false
        resetPlaybackFailures()
        guard queue.current != nil else {
            stopEngine()
            queueDidChange()
            return
        }
        isPlaying = true
        loadCurrent(at: 0)
    }

    /// Ends what belongs to the queue that is about to be replaced: its Autoplay requests, and the rest of a long list
    /// still coming in.
    private func leaveQueue() {
        cancelAutoplay()
        lastAutoplayRequest = nil
        autoplayPicks = AutoplayPicks()
        autoplayRetries = 0
        playGeneration = UUID()
        contextIsLoading = false
        isWaitingForContext = false
        clearedCopy = nil
    }

    /// Plays an earlier queue on from where it stopped, in the order it had, with its repeat mode and the songs queued by
    /// hand. The queue it takes over from becomes the newest earlier one.
    public func bringBack(_ earlier: EarlierQueue.ID) {
        guard queueRestoreId == nil else { return }
        let request = beginPlaybackRequest()
        let writer = queueWriter
        let previous = persistenceTask
        Task { [weak self] in
            let saved = await Task.detached(priority: .userInitiated) {
                await previous?.value
                return await writer.earlierQueue(id: earlier)
            }.value
            guard let self, self.playbackRequestToken == request else { return }
            guard let saved else {
                // One that can't be read leaves the list rather than do nothing at each tap.
                self.updateEarlierQueues { await $0.delete(earlier: earlier, accountId: $1) }
                return
            }
            self.replaceQueue(with: saved, broughtBack: earlier)
        }
    }

    private func replaceQueue(with saved: PlayerSavedQueue, broughtBack id: UUID) {
        let left = savedQueue()
        // After Clear, or paused where it stopped, the song is the same one still and stays where it is.
        let isSameSong =
            left.queue.current?.id == saved.queue.current?.id && !left.hasEnded && !saved.hasEnded
            && !isWaitingForContext && pendingAutoplayContinuation == nil
        let playsOn = isSameSong && (engineLoaded || remoteTarget != nil && !remoteIsEmpty)
        dropExpiredSleepTimer()
        wasPlayingBeforeInterruption = false
        if !playsOn { stopReporting(at: left.position) }
        leaveQueue()
        if saved.hasEnded { stopEngine() }
        queue = saved.queue
        contextTracks = saved.contextTracks
        clearedAs = saved.clearedAs
        queueHasEnded = saved.hasEnded
        replaceTrackIDs(libraryTrackIDs)
        refreshArtwork()
        resetPlaybackFailures()
        if playsOn {
            queueDidChange(keepsSong: true)
            resume()
        } else if saved.hasEnded {
            // Played to its end, it starts over, as Play does with it.
            isPlaying = false
            resume()
        } else {
            isPlaying = true
            loadCurrent(at: isSameSong ? left.position : saved.position)
        }
        // Saved as the current queue before it leaves the earlier ones, so it is always in one of the two places.
        persistQueue()
        keep(left, broughtBack: id)
    }

    /// Keeps a queue among the earlier ones once it is replaced or cleared; nil for the one still loading after a launch,
    /// which is read where it was saved. A long queue takes a while to write, so none of that happens here.
    @discardableResult
    private func keep(_ saved: PlayerSavedQueue?, broughtBack: UUID? = nil) -> UUID {
        let id = UUID()
        updateEarlierQueues { await $0.keep(saved, id: id, broughtBack: broughtBack, accountId: $1) }
        return id
    }

    /// Keeps the queue as it is before Clear takes songs out of it. Both Clear buttons pressed during one song leave one
    /// copy, the first, which has all of them. The copy then stays when what is left of the queue is kept too.
    func keepBeforeClear() {
        guard let entryID = queue.current?.id else { return }
        let upcoming = Set((queue.playingNext + queue.continuePlaying).map(\.id))
        if clearedCopy?.entryID != entryID || clearedCopy?.upcoming.isSuperset(of: upcoming) != true {
            clearedCopy = (id: keep(savedQueue()), entryID: entryID, upcoming: upcoming)
        }
        clearedAs = clearedCopy?.id
    }

    /// Reads or changes what is stored of the earlier queues, after the saves already under way, and shows the result.
    private func updateEarlierQueues(
        _ update: @escaping @Sendable (PlayerQueueWriter, UUID) async -> [EarlierQueue]
    ) {
        guard let accountId else { return }
        let writer = queueWriter
        let previous = persistenceTask
        persistenceTask = Task.detached(priority: .utility) { [weak self] in
            await previous?.value
            let queues = await update(writer, accountId)
            await self?.show(earlierQueues: queues, of: accountId)
        }
    }

    private func show(earlierQueues queues: [EarlierQueue], of accountId: UUID) {
        guard self.accountId == accountId, earlierQueues != queues else { return }
        earlierQueues = queues
    }

    /// Plays one song at once in place of the one playing and keeps everything that was coming: the listener's own
    /// queue, the rest of the album or playlist, and Autoplay. The song it takes the place of goes into history,
    /// so Previous returns to it. With nothing playing the song plays alone, in `context`.
    ///
    /// For a song picked out of search results: it replaces the current one, but not the queue or
    /// Autoplay. The results used to become the queue.
    public func playNow(_ track: PlayableTrack, context: QueueContext? = nil) {
        guard queueRestoreId == nil, queue.current != nil else {
            play([track], startingAt: 0, context: context)
            return
        }
        queue.playNext([track])
        next()
        // A song asked for plays, also in the place of a paused one. Opened again, the app restores its last song
        // paused, and a song picked from search then loaded paused under it: play had to be pressed a second time
        // on the mini player.
        if !isPlaying, queue.current?.track.id == track.id { resume() }
    }

    /// Inserts songs before the remaining context, preserving their order.
    public func playNext(_ tracks: [PlayableTrack]) {
        if !tracks.isEmpty, queueRestoreId != nil {
            pendingQueueActions.append(.playNext(tracks))
            return
        }
        let wasEmpty = queue.current == nil
        if wasEmpty, !tracks.isEmpty { beginPlaybackRequest() }
        queue.playNext(tracks)
        if continueLoadedContext() { return }
        if wasEmpty, queue.current != nil {
            isPlaying = true
            loadCurrent(at: 0)
        } else {
            queueDidChange(keepsSong: true)
        }
    }

    /// Points queued songs at their library copies after allstarr adds them to the library, so the next
    /// play streams the library file and hearts and playlists refer to the same item. The playing song is left as is.
    public func replaceTrackIDs(_ libraryIDs: [String: String]) {
        libraryTrackIDs = libraryIDs
        replacedTrackIDs.merge(libraryIDs) { _, libraryID in libraryID }
        guard queueRestoreId == nil, !libraryIDs.isEmpty else { return }
        let before = queue
        let previousContext = contextTracks
        queue.replaceTrackIDs(libraryIDs)
        for index in contextTracks.indices {
            if let libraryID = libraryIDs[contextTracks[index].id] {
                contextTracks[index].id = libraryID
            }
        }
        if var next = preloadedNext, let libraryID = libraryIDs[next.id] {
            next.id = libraryID
            // The prepared audio is still the same recording; retain it across later queue edits.
            if next == queue.peekNext() { preloadedNext = next }
        }
        guard queue != before || contextTracks != previousContext else { return }
        queueStructureDirty = true
        scheduleQueueSave()
    }

    /// Gives the queue's songs and the playing one their covers' newest addresses after a cover changed on the
    /// server (`CoverVersions`), so the player, the lock screen and the widgets show it without the song being
    /// started again.
    public func refreshArtwork() {
        if let track = currentTrack {
            let newest = withNewestCover(track)
            if newest != track {
                currentTrack = newest
                updateSystemControls()
            }
        }
        guard queueRestoreId == nil else { return }
        let before = queue
        queue.replaceArtwork { newestCover(of: $0) }
        for index in contextTracks.indices {
            contextTracks[index].artworkURL = newestCover(of: contextTracks[index])
        }
        if var next = preloadedNext {
            // The prepared audio is still the same recording; it stays the next song's.
            next.artworkURL = newestCover(of: next)
            preloadedNext = next
        }
        guard queue != before else { return }
        queueStructureDirty = true
        scheduleQueueSave()
    }

    /// Names all of a song's artists wherever the player shows it, once the song's own answer named more than the list
    /// it was played from.
    public func credit(_ artists: [TrackArtist], to songID: String) {
        guard artists.count > 1 else { return }
        if let track = currentTrack, track.id == songID {
            let credited = track.crediting(artists)
            if credited != track {
                currentTrack = credited
                updateSystemControls()
            }
        }
        guard queueRestoreId == nil else { return }
        let before = queue
        queue.credit(artists, to: songID)
        for index in contextTracks.indices where contextTracks[index].id == songID {
            contextTracks[index] = contextTracks[index].crediting(artists)
        }
        if let next = preloadedNext, next.id == songID {
            // The prepared audio is still the same recording; it stays the next song's.
            preloadedNext = next.crediting(artists)
        }
        guard queue != before else { return }
        queueStructureDirty = true
        scheduleQueueSave()
    }

    /// The song as the engine holds it, with the artists the queue knows by now: the engine keeps the song as it was
    /// loaded.
    private func withQueuedArtists(_ track: PlayableTrack) -> PlayableTrack {
        guard let queued = queue.current?.track, queued.id == track.id || queued.id == replacedTrackIDs[track.id],
            queued.artist != track.artist || queued.artists != track.artists
        else { return track }
        var track = track
        track.artist = queued.artist
        track.artists = queued.artists
        return track
    }

    /// The cover the song's own newest answer named comes first, then the newest version of the one it holds: Tick
    /// Tock, by then a library song, played with the picture address it had as a streamed one while its album and
    /// Song details showed the album's.
    private func newestCover(of track: PlayableTrack) -> URL? {
        covers.cover(shownBy: track.id)
            ?? covers.current(track.artworkURL, itemId: track.coverItem)
            ?? (track.albumId == nil ? nil : covers.current(nil, itemId: track.id))
    }

    /// The cover a song will show in the player once it plays: its newest address, as `currentTrack` carries it.
    /// For what stands for a coming song (the next-song card), so it shows the very picture the player will.
    public func coverWhenPlaying(_ track: PlayableTrack) -> URL? {
        newestCover(of: track)
    }

    /// The song as the engine holds it, with its cover's newest address. The engine keeps the song as it was
    /// loaded, and this is asked on every tick, so the answer is kept until the song or a cover changes.
    private func withNewestCover(_ track: PlayableTrack) -> PlayableTrack {
        let revision = covers.revision
        let item = track.coverItem
        if resolvedCover?.song != track.id || resolvedCover?.given != track.artworkURL || resolvedCover?.item != item
            || resolvedCover?.revision != revision
        {
            resolvedCover = (track.id, track.artworkURL, item, revision, newestCover(of: track))
        }
        // What was resolved is what shows: an address the server no longer has gives way to none, which the app
        // then asks the song's own answer to fill (`CoverRefresh`).
        let resolved = resolvedCover?.url
        guard resolved != track.artworkURL else { return track }
        var track = track
        track.artworkURL = resolved
        return track
    }

    /// Appends songs to the listener's Playing Next section.
    public func playLast(_ tracks: [PlayableTrack]) {
        if !tracks.isEmpty, queueRestoreId != nil {
            pendingQueueActions.append(.playLast(tracks))
            return
        }
        let wasEmpty = queue.current == nil
        if wasEmpty, !tracks.isEmpty { beginPlaybackRequest() }
        queue.playLast(tracks)
        if continueLoadedContext() { return }
        if wasEmpty, queue.current != nil {
            isPlaying = true
            loadCurrent(at: 0)
        } else {
            queueDidChange(keepsSong: true)
        }
    }

    /// Whether the song that follows waits for the current one to end, with no crossfade into it.
    func setHoldsNextSong(_ holds: Bool) {
        guard audio.holdsNextSong != holds else { return }
        audio.holdsNextSong = holds
    }

    /// Whether more of the queue's context is still being loaded behind the songs it holds.
    var contextHasMore: Bool { contextIsLoading }

    /// Master output volume (0…1), ramped; used by the sleep timer's fade.
    func setOutputVolume(_ volume: Float, rampDuration: TimeInterval) {
        if let remoteTarget {
            remoteTarget.setVolume(volume, rampDuration: rampDuration)
            return
        }
        audio.setOutputVolume(volume, rampDuration: rampDuration)
    }

    /// Extends the current context, continuing playback if it was waiting for another page.
    public func appendToContext(_ tracks: [PlayableTrack]) {
        guard !tracks.isEmpty else { return }
        if deferUntilQueueRestored({ $0.appendToContext(tracks) }) { return }
        contextTracks.append(contentsOf: tracks)
        queue.appendToContext(tracks)
        if continueLoadedContext() { return }
        queueDidChange(keepsSong: true)
    }

    /// Inserts a page at its canonical context position, continuing playback if it was waiting.
    public func insertIntoContext(_ tracks: [PlayableTrack], atContextIndex index: Int) {
        guard !tracks.isEmpty else { return }
        if deferUntilQueueRestored({ $0.insertIntoContext(tracks, atContextIndex: index) }) { return }
        guard (0...contextTracks.count).contains(index) else { return }
        contextTracks.insert(contentsOf: tracks, at: index)
        queue.insertIntoContext(tracks, atContextIndex: index)
        if continueLoadedContext() { return }
        queueDidChange(keepsSong: true)
    }

    /// Keeps playback buffering at the loaded context's end until paging finishes or is abandoned.
    public func setContextLoading(_ loading: Bool) {
        guard contextIsLoading != loading else { return }
        contextIsLoading = loading
        if loading {
            if pendingAutoplayContinuation != nil {
                pendingAutoplayContinuation = nil
                isWaitingForContext = true
            }
            cancelAutoplay()
            lastAutoplayRequest = nil
        } else if isWaitingForContext {
            if continueLoadedContext() { return }
            isWaitingForContext = false
            queueHasEnded = true
            isPlaying = false
            status = .idle
            scheduleQueueSave()
            updateSystemControls()
            sleepTimerPlaybackFinished()
        } else {
            requestAutoplay()
        }
    }

    /// Toggles the listener's play intent, including while loading or buffering.
    public func togglePlayPause() {
        if isPlaying { pause() } else { resume() }
    }

    /// Notes what outside Songbird's own screens asked for a pause, for the log: a song that stopped by itself and
    /// one paused from the lock screen or a headset look the same afterwards.
    public func notePause(askedBy source: String) {
        guard isPlaying else { return }
        Self.pauseLogger.notice("pause asked by \(source)")
    }

    /// Resumes playback, opening a restored queue only when requested.
    public func resume() {
        if deferUntilQueueRestored({ $0.resume() }) {
            isPlaying = true
            return
        }
        cancelRadio()
        guard !isPlaying else { return }
        dropExpiredSleepTimer()
        resetPlaybackFailures()
        wasPlayingBeforeInterruption = false
        if isWaitingForContext || pendingAutoplayContinuation != nil {
            isPlaying = true
            status = .buffering
            updateSystemControls()
            return
        }
        let restartsQueue = queueHasEnded
        if queueHasEnded {
            beginPlaybackRequest()
            if queue.upcomingCount > 0 {
                // Songs added since the last one ended are what comes next, not the whole album again.
                queue.advance(userInitiated: true)
            } else {
                let tracks =
                    contextTracks.isEmpty
                    ? (queue.history + (queue.current.map { [$0] } ?? [])).map(\.track)
                    : contextTracks
                playGeneration = UUID()
                contextIsLoading = false
                queue.start(tracks, context: queue.context, shuffle: queue.isShuffled)
            }
            queueHasEnded = false
            position = 0
        }
        guard queue.current != nil else { return }
        isPlaying = true
        if let remoteTarget, !restartsQueue, !remoteIsEmpty {
            status = .loading
            remoteTarget.play()
            startProgressUpdates()
            reportProgress()
            updateSystemControls()
            return
        }
        if !engineLoaded {
            loadCurrent(at: position)
        } else {
            activateAndPlay()
            reportProgress()
            startProgressUpdates()
            synchronizeEngine()
            updateSystemControls()
        }
    }

    /// Pauses while retaining the current song, queue and position.
    public func pause() {
        if deferUntilQueueRestored({ $0.pause() }) {
            isPlaying = false
            return
        }
        if isPlaying { Self.pauseLogger.notice("pause at \(AppLog.fixed(self.playbackPosition, 1)) s") }
        cancelRadio()
        wasPlayingBeforeInterruption = false
        activationTask?.cancel()
        activationTask = nil
        activationRevision = UUID()
        resumeAfterAudioSystemRecovery = false
        isPlaying = false
        if decodeRetryTask != nil { status = .paused }
        decodeRetryTask?.cancel()
        decodeRetryTask = nil
        if let remoteTarget {
            remoteTarget.pause()
            status = .paused
        }
        if engineLoaded { audio.pause() }
        if isWaitingForContext || pendingAutoplayContinuation != nil || connectionWait != nil { status = .paused }
        // Play tries the song again straight away.
        endConnectionWait()
        synchronizeEngine()
        reportProgress()
        progressTask?.cancel()
        progressTask = nil
        scheduleQueueSave()
        updateSystemControls()
    }

    /// Skips to the next occurrence, bypassing repeat-one for a listener's skip.
    public func next() {
        if deferUntilQueueRestored({ $0.next() }) { return }
        cancelRadio()
        guard queue.current != nil else { return }
        resetPlaybackFailures()
        let oldPosition = playbackPosition
        if contextIsLoading, queue.upcomingCount == 0 {
            guard !isWaitingForContext else { return }
            let wasPlaying = isPlaying
            stopReporting(at: oldPosition)
            stopEngine()
            isWaitingForContext = true
            queueHasEnded = false
            isPlaying = wasPlaying
            position = oldPosition
            status = wasPlaying ? .buffering : .paused
            queueDidChange()
            return
        }
        // Skipping faster than Autoplay refills used to end playback on the last song. It waits for the next
        // songs instead, as the end of a song does, and asks again if no request is out.
        if queue.upcomingCount == 0, queue.needsAutoplay, similarTracks != nil, remoteTarget == nil {
            guard pendingAutoplayContinuation == nil else { return }
            let wasPlaying = isPlaying
            stopReporting(at: oldPosition)
            stopEngine()
            pendingAutoplayContinuation = queue.current?.id
            queueHasEnded = false
            isPlaying = wasPlaying
            position = oldPosition
            status = wasPlaying ? .buffering : .paused
            if autoplayTask == nil {
                autoplayRetryTask?.cancel()
                autoplayRetryTask = nil
                lastAutoplayRequest = nil
            }
            Self.autoplayLogger.notice("skip at end: waits for autoplay, request out=\(self.autoplayTask != nil)")
            queueDidChange()
            return
        }
        let next = queue.advance(userInitiated: true)
        guard let next else {
            stopReporting(at: oldPosition)
            stopEngine()
            queueHasEnded = true
            queueDidChange()
            return
        }
        if engineLoaded, preloadedNext?.id == next.id {
            pendingSkipPosition = oldPosition
            audio.skipToNext()
            pendingSkipPosition = nil
            synchronizeEngine()
        } else {
            stopReporting(at: oldPosition)
            loadCurrent(at: 0)
        }
    }
    /// Restarts the song when more than 3 s in; otherwise goes to the previous song.
    public func previous() {
        if deferUntilQueueRestored({ $0.previous() }) { return }
        cancelRadio()
        resetPlaybackFailures()
        if playbackPosition > 3 {
            seek(to: 0)
        } else if queue.previous() != nil {
            loadCurrent(at: 0)
        } else {
            seek(to: 0)
        }
    }

    /// Goes to the previous song wherever the current one stands, and does nothing without one. A swipe that has
    /// shown the previous song coming in uses this; `previous()` would restart the song instead.
    public func skipToPrevious() {
        if deferUntilQueueRestored({ $0.skipToPrevious() }) { return }
        guard queue.previousEntry != nil else { return }
        cancelRadio()
        resetPlaybackFailures()
        if queue.previous() != nil { loadCurrent(at: 0) }
    }

    /// A song's loudness measured after it was queued (allstarr's `track.updated` with a loudness change): the
    /// engine eases a playing song to it and starts a coming one at it.
    public func setMeasuredGain(_ gain: Float, forTrackID id: String) {
        audio.setMeasuredGain(gain, forTrackID: id)
    }

    /// The listener chose another recording for this song, so what the phone kept of the old one goes.
    public func recordingChanged(forTrackID id: String) {
        streamResolver?.recordingChanged(itemId: id)
        audio.recordingChanged(ofTrackID: id)
        // Already prepared, it would still play the recording it was opened with.
        if preloadedNext?.id == id { invalidatePreload(reason: "recording") }
    }

    /// The listener chose which service this song plays from. The one that is playing changes over within the same
    /// play: they chose because of what they heard.
    public func sourceChosen(forTrackID id: String) {
        recordingChanged(forTrackID: id)
        guard queue.current?.track.id == id else { return }
        if remoteTarget != nil {
            // The receiver keeps the stream it was given: only a queue loaded anew, at this place in the song, asks the
            // server for the chosen one. Stopped or played to its end, it gets that the next time it starts.
            guard !remoteIsEmpty, !queueHasEnded, !isWaitingForContext, pendingAutoplayContinuation == nil else {
                return
            }
            loadCurrent(at: position)
        } else if engineLoaded {
            audio.openAgain(trackID: id)
        }
    }

    /// How it went with the last source chosen for this play of the song. It is told from here whether the song went over
    /// to it or kept the one it had, which sound the same to a listener who was promised the change.
    public var sourceChange: SourceChange? { remoteTarget == nil ? audio.sourceChange : nil }

    /// The song that plays goes on, while the source chosen for it opens.
    public var isChangingSource: Bool { remoteTarget == nil && audio.isChangingSource }

    /// Plays a song at once from the service the listener chose for it, and keeps the queue.
    public func playFromChosenSource(_ track: PlayableTrack) {
        recordingChanged(forTrackID: track.id)
        streamResolver?.streamsNext(itemId: track.id)
        playNow(track)
    }

    /// The server has another file for a song than the copy on this iPhone, which was opened to play or to come next.
    /// The one playing changes over at once: the old recording was heard to its end under the new one's name.
    private func copyWasReplaced(forTrackID id: String, justOpened: Bool) {
        recordingChanged(forTrackID: id)
        guard justOpened, engineLoaded, remoteTarget == nil, queue.current?.track.id == id else { return }
        audio.playServersFile(ofTrackID: id)
    }

    /// Library songs teach the stand-in level as they are played.
    private func noteLoudness(of tracks: PlayableTrack?...) {
        var changed = false
        for track in tracks {
            guard let track else { continue }
            changed = loudnessStandIn.note(trackID: track.id, gain: track.trackGain) || changed
        }
        guard changed else { return }
        audio.unmeasuredStreamGain = loudnessStandIn.value
        loudnessStandIn.save()
    }

    /// Seeks in the song's original timeline and reports its new position.
    public func seek(to seconds: TimeInterval) {
        if deferUntilQueueRestored({ $0.seek(to: seconds) }) { return }
        guard currentTrack != nil else { return }
        let target = boundedPosition(seconds, duration: duration)
        queueHasEnded = false
        if remoteTarget != nil, remoteIsEmpty {
            loadCurrent(at: target)
        } else if let remoteTarget {
            position = target
            remoteTimelineID = UUID()
            remoteTarget.seek(to: target)
        } else if isWaitingForContext || pendingAutoplayContinuation != nil {
            loadCurrent(at: target)
        } else if engineLoaded {
            if let streamResolver, streamResolver.current?.method == nil, let track = queue.current?.track {
                // Cancel both unresolved requests so duplicate tracks cannot swap their session ids on retry.
                let next = queue.peekNext()
                streamResolver.prepareSeek(next: next)
                preloadedNext = next
                engineRevision += 1
                audio.load(track, next: next, startAt: target, autoplay: isPlaying && !requiresAudioSystemActivation)
                if isPlaying, requiresAudioSystemActivation { activateAndPlay() }
            } else {
                audio.seek(to: target)
            }
            synchronizeEngine()
        } else {
            position = target
        }
        seekRevision += 1
        reportProgress()
        scheduleQueueSave()
        updateSystemControls()
    }

    /// Plays a specific occurrence from the upcoming queue or retained history, also while paused: a song picked from
    /// the list is asked for.
    public func jump(to entryID: UUID) {
        if deferUntilQueueRestored({ $0.jump(to: entryID) }) { return }
        cancelRadio()
        let previousID = queue.current?.id
        queue.jump(to: entryID)
        guard queue.current?.id != previousID else { return }
        dropExpiredSleepTimer()
        wasPlayingBeforeInterruption = false
        resetPlaybackFailures()
        isPlaying = true
        loadCurrent(at: 0)
    }

    /// Changes shuffle for the remaining context without moving the current song.
    public func setShuffle(_ on: Bool) {
        queue.setShuffle(on)
        if deferUntilQueueRestored({ $0.setShuffle(on) }) { return }
        queueDidChange(keepsSong: true)
    }

    /// Changes repeat behavior and refreshes the engine's following song.
    public func setRepeat(_ mode: RepeatMode) {
        if deferUntilQueueRestored({ $0.setRepeat(mode) }) {
            queue.setRepeat(mode)
            return
        }
        if queue.repeatMode != mode, mode == .off { lastAutoplayRequest = nil }
        queue.setRepeat(mode)
        if mode != .off { cancelAutoplay() }
        queueDidChange(keepsSong: true)
    }

    /// Enables similar songs after the queue, or removes upcoming recommendations. Repeat goes off for them: while it
    /// is on, nothing comes after the queue, and the button was lit without bringing a song.
    public func setAutoplay(_ on: Bool) {
        if deferUntilQueueRestored({ $0.setAutoplay(on) }) {
            queue.setAutoplay(on)
            return
        }
        queue.setAutoplay(on)
        if on { queue.setRepeat(.off) } else { cancelAutoplay() }
        lastAutoplayRequest = nil
        queueDidChange(keepsSong: true)
    }

    /// Asks for new songs in place of the ones Autoplay picked, leaving out those and every list replaced before them
    /// since playback started, until the server has no others. The current list stays until
    /// the new one arrives, and stays for good if the server can't answer or has nothing new. Turns Autoplay on if
    /// it was off, and Repeat off, which would keep the songs from coming.
    public func renewAutoplay() {
        if deferUntilQueueRestored({ $0.renewAutoplay() }) { return }
        guard queue.isAutoplayOn else {
            setAutoplay(true)
            return
        }
        queue.setRepeat(.off)
        autoplayPicks.noteOffered(autoplayListIDs)
        cancelAutoplay()
        autoplayExclusions = autoplayPicks.offered
        renewingAutoplay = true
        lastAutoplayRequest = nil
        queueDidChange(keepsSong: true)
        requestAutoplay()
    }

    /// Applies and saves Settings → Playback (crossfade, normalization, equalizer).
    public func update(playback settings: PlaybackSettings) {
        audio.apply(settings)
        playbackSettings = audio.settings
        if playbackSettings.crossfadeSeconds > 0 {
            lastCrossfadeLength = playbackSettings.crossfadeSeconds
        }
        if settings.equalizer != (equalizerState.isEnabled ? equalizerState.curve : .flat) {
            equalizerState.isEnabled = true
            equalizerState.curve = playbackSettings.equalizer
            if equalizerState.curve.preset == .custom { equalizerState.customCurve = equalizerState.curve }
            saveAccountSetting(equalizerState, forKey: "equalizer")
        }
        cacheSettings()
        savePlaybackSettings()
    }

    /// Turns crossfade off or restores this account's last length, initially four seconds.
    public func update(crossfadeEnabled enabled: Bool) {
        guard enabled != (playbackSettings.crossfadeSeconds > 0) else { return }
        var settings = playbackSettings
        settings.crossfadeSeconds = enabled ? lastCrossfadeLength : 0
        update(playback: settings)
    }

    /// Applies and saves streaming quality (Wi-Fi / cellular).
    public func update(quality settings: StreamingQualitySettings) {
        qualitySettings = settings
        cacheSettings()
        saveAccountSetting(settings, forKey: "streamingQuality")
        streamResolver?.update(settings: settings)
        invalidatePreload(reason: "quality")
    }

    /// Applies and saves the selected equalizer while retaining its curve when bypassed.
    public func update(equalizer state: PlayerEqualizerState) {
        equalizerState = state
        var settings = playbackSettings
        settings.equalizer = state.isEnabled ? state.curve : .flat
        audio.apply(settings)
        playbackSettings = audio.settings
        if state.isEnabled { equalizerState.curve = playbackSettings.equalizer }
        if equalizerState.curve.preset == .custom { equalizerState.customCurve = equalizerState.curve }
        cacheSettings()
        saveAccountSetting(equalizerState, forKey: "equalizer")
        savePlaybackSettings()
    }

    /// Saves the account's sleep fade preference and updates an active timer immediately.
    public func update(sleepTimerFadeEnabled enabled: Bool) {
        sleepTimerFadeEnabled = enabled
        cacheSettings()
        saveAccountSetting(enabled, forKey: "sleepTimer.fade")
        sleepTimerFadeDidChange()
    }

    /// Saves the account's preferred initial Now Playing mode.
    public func update(opensNowPlayingInLyrics enabled: Bool) {
        opensNowPlayingInLyrics = enabled
        guard let accountId else { return }
        defaults.set(enabled, forKey: "nowPlaying.opensInLyrics.\(accountId.uuidString)")
    }

    func remove(_ entryIDs: Set<UUID>) {
        if deferUntilQueueRestored({ $0.remove(entryIDs) }) { return }
        guard (queue.playingNext + queue.continuePlaying + queue.autoplay).contains(where: { entryIDs.contains($0.id) })
        else { return }
        // A song taken out of Autoplay comes back only after the rest until playback starts from something new, and
        // shapes the next fresh list; the rest of the list stays as it is.
        for entry in queue.autoplay where entryIDs.contains(entry.id) {
            autoplayPicks.noteRemoval(of: entry.track, id: libraryTrackIDs[entry.track.id] ?? entry.track.id)
        }
        queue.remove(entryIDs)
        lastAutoplayRequest = nil
        queueDidChange(keepsSong: true)
    }

    /// Clears what is left of the album, playlist or other list playback started from; the playing song plays on, and
    /// Autoplay follows it where it is on. Repeat All ends with the list it was for: left on, it went back to the
    /// songs already played and kept Autoplay from filling the empty queue. Repeat One stays.
    func clearContinuePlaying() {
        if deferUntilQueueRestored({ $0.clearContinuePlaying() }) { return }
        guard !queue.continuePlaying.isEmpty || contextIsLoading else { return }
        keepBeforeClear()
        queue.clearContinuePlaying()
        let offersAutoplay = accounts.map { $0.currentMusicCapabilities?.similarTracks == true } ?? true
        if queue.isAutoplayOn, queue.repeatMode == .all, offersAutoplay {
            queue.setRepeat(.off)
        }
        contextTracks = queue.contextTracks
        lastAutoplayRequest = nil
        // A long list still coming in page by page would fill the section again.
        playGeneration = UUID()
        setContextLoading(false)
        queueDidChange(keepsSong: true)
    }

    func move(_ entryID: UUID, to section: PlayQueue.Section, at index: Int) {
        if deferUntilQueueRestored({ $0.move(entryID, to: section, at: index) }) { return }
        guard (queue.playingNext + queue.continuePlaying + queue.autoplay).contains(where: { $0.id == entryID }) else {
            return
        }
        queue.move(entryID, to: section, at: index)
        lastAutoplayRequest = nil
        queueDidChange(keepsSong: true)
    }

    private var playbackPosition: TimeInterval { remoteTarget == nil && engineLoaded ? audio.position : position }

    private func loadCurrent(at seconds: TimeInterval) {
        guard let track = queue.current?.track else { return }
        decodeRetryTask?.cancel()
        decodeRetryTask = nil
        if connectionWait?.entryId != queue.current?.id { endConnectionWait() }
        if remoteTarget != nil {
            // Stopped over there and played on from the same place, the song is still the same play.
            let play = seconds > 1 ? playGoingOn(at: position) : nil
            if play == nil { stopReporting(at: position) }
            isWaitingForContext = false
            pendingAutoplayContinuation = nil
            queueHasEnded = false
            failedEntryId = nil
            engineLoaded = false
            if play == nil { playbackID = UUID() }
            remoteTimelineID = UUID()
            currentTrack = track
            duration = track.duration
            position = boundedPosition(seconds, duration: duration)
            status = isPlaying ? .loading : .paused
            lastError = nil
            streamFormat = nil
            beginReporting(track: track, at: position, with: play?.first, playSessionId: play?.sessionId)
            if isPlaying { startProgressUpdates() }
            queueDidChange()
            return
        }
        isWaitingForContext = false
        pendingAutoplayContinuation = nil
        cancelAudioSystemRecovery()
        // Loaded again partway through (a smaller stream on a weak line, a retry after the connection dropped), the
        // song is still the same play. From its start it is a new one, as when it is repeated or played again.
        let play = seconds > 1 ? playGoingOn(at: playbackPosition) : nil
        if play == nil { stopReporting(at: playbackPosition) }
        let continued = play?.sessionId
        queueHasEnded = false
        failedEntryId = nil
        engineEntryId = queue.current?.id
        // A listen counted by the seconds heard goes on too; one that began again with each reload never got to half.
        if continued == nil { playbackID = UUID() }
        streamFormat = nil
        lastError = nil
        engineRevision += 1
        let next = queue.peekNext()
        streamResolver?.prepare(track, next: next, playSessionId: continued)
        preloadedNext = next
        engineLoaded = true
        position = boundedPosition(seconds, duration: track.duration)
        currentTrack = track
        duration = track.duration
        beginReporting(track: track, at: position, with: play?.first)
        noteLoudness(of: track, next)
        audio.load(track, next: next, startAt: position, autoplay: isPlaying && !requiresAudioSystemActivation)
        if isPlaying, requiresAudioSystemActivation { activateAndPlay() }
        synchronizeEngine()
        if isPlaying { startProgressUpdates() }
        queueDidChange()
    }

    private func bindEngine() {
        audio.onAdvance = { [weak self] track in self?.engineAdvanced(to: track) }
        audio.onFinished = { [weak self] in self?.engineFinished() }
        audio.onUnderrun = { [weak self] track in self?.engineRanDry(on: track) }
        audio.onUnreadable = { [weak self] _, _ in self?.playbackNotice = PlaybackNotice(kind: .skippedDamagedPart) }
        audio.onError = { [weak self] track, error in
            guard let self else { return }
            // A failed preload can become current without an advance callback from the engine.
            let sessionId = (error as? PlayerStreamFailure)?.sessionId
            let failedPreload =
                sessionId.map { $0 == self.streamResolver?.next?.id }
                ?? (self.queue.current?.track.id != track.id && self.preloadedNext?.id == track.id)
            if failedPreload {
                self.engineAdvanced(to: track)
            }
            if let sessionId, sessionId != self.streamResolver?.current?.id { return }
            self.handlePlaybackFailure(of: track, error: error)
        }
        streamResolver?.onReplacedCopy = { [weak self] id, justOpened in
            self?.copyWasReplaced(forTrackID: id, justOpened: justOpened)
        }
        streamResolver?.onResolved = { [weak self] resolution in
            guard let self else { return }
            if self.streamResolver?.current === resolution {
                self.streamFormat = resolution.format
                // Gone over to the source the listener chose, the song is still the same play.
                if let session = self.reportSession,
                    session.resolution.playSessionId == resolution.playSessionId
                {
                    session.resolution = resolution
                }
            }
            if let session = self.reportSession, session.resolution === resolution { self.flushReports(for: session) }
        }
        observeEngine()
    }

    private func handlePlaybackFailure(of track: PlayableTrack, error: any Error) {
        guard engineLoaded, let entry = queue.current, entry.track.id == track.id,
            failedEntryId != entry.id
        else { return }
        let underlying = (error as? PlayerStreamFailure)?.underlying ?? error
        if playbackErrorCategory(for: underlying) == .audioSystem {
            let shouldPlay = isPlaying || resumeAfterAudioSystemRecovery
            holdForAudioSystemFailure(underlying, shouldPlay: shouldPlay)
            if activationTask == nil, !interruptionInProgress { retryAudioSystem(shouldPlay: shouldPlay) }
            return
        }
        if audio.status == .playing, audio.position > 0 {
            playedEntryId = entry.id
            resetPlaybackFailures()
        }
        if streamResolver?.current?.discardedLocalCopy == true { decodeRetryEntryId = entry.id }
        if retryDecodeFailure(of: track, error: error, entry: entry.id) { return }
        // The rest of the song didn't match the first seconds fetched ahead of it (Allstarr took it from another
        // service): it loads again from where it is, without them, once. Nothing about the line or the song failed.
        if PlaybackFailureCause.isHeadMismatch(error), headRetryEntryId != entry.id {
            headRetryEntryId = entry.id
            loadCurrent(at: playbackPosition)
            return
        }
        // A full iPhone fails every song alike, and it isn't the connection. The songs kept from earlier plays make
        // room once; when that isn't enough, the message says what is.
        if PlaybackFailureCause.isStorageFull(underlying) {
            let seconds = playbackPosition
            let makesRoom = storageRetryEntryId != entry.id && isPlaying
            storageRetryEntryId = entry.id
            endConnectionWait()
            if makesRoom { suspendReporting(at: seconds) } else { stopReporting(at: seconds) }
            stopEngine()
            queueHasEnded = false
            position = seconds
            isPlaying = makesRoom
            status = makesRoom ? .buffering : .paused
            if makesRoom {
                decodeRetryTask = Task { [weak self] in
                    await self?.streamResolver?.makeRoom()
                    guard !Task.isCancelled, let self, self.isPlaying, self.queue.current?.id == entry.id else {
                        return
                    }
                    self.decodeRetryTask = nil
                    self.loadCurrent(at: seconds)
                }
            } else {
                publishPlaybackFailure("This device is out of storage. Free up some space, then press play.")
            }
            queueDidChange()
            updateSystemControls()
            return
        }
        // The server turned the account down: each song after this one would fail alike, three skipped, and the
        // message blamed the connection.
        if PlaybackFailureCause.isSignInRefused(underlying) {
            endConnectionWait()
            stopReporting(at: playbackPosition)
            stopEngine()
            queueHasEnded = false
            isPlaying = false
            status = .paused
            publishPlaybackFailure(
                "Your server didn't accept your sign-in. Sign in again in Settings.")
            queueDidChange()
            return
        }
        // The server answered Songbird's own check while this song was held, and its stream failed again: the
        // connection is fine, and it is this song the server can't open. One song the server answered 500 for sat on
        // "Waiting for connection" for two minutes while everything else played ("Juicy").
        // A stream that timed out or stalled while the phone is connected isn't the song's fault on a slow line:
        // the song is asked again smaller, once, before the rule below can give it up. At full quality a slow
        // line failed every song in turn, each skipped with "Couldn't play" (seen at 256 kbps).
        var steppedDown = false
        if weakLineEntryId != entry.id, PlaybackFailureCause.isSlowLine(underlying), isConnected(),
            streamResolver?.noteWeakLine() == true
        {
            weakLineEntryId = entry.id
            steppedDown = true
            // The listener hears the difference; the pill says why.
            playbackNotice = PlaybackNotice(kind: .smallerOnAWeakLine)
        }
        if !steppedDown, let wait = connectionWait, wait.entryId == entry.id, wait.serverAnswered,
            PlaybackFailureCause(error) == .connection, underlying as? DownloadPlaybackError != .noConnection
        {
            endConnectionWait()
            skipAfterPlaybackFailure(countsAsSongFailure: true, onServer: true)
            return
        }
        if waitForConnection(after: error, entry: entry.id) { return }
        endConnectionWait()
        skipAfterPlaybackFailure(
            countsAsSongFailure: PlaybackFailureCause(error) == .song,
            onServer: PlaybackFailureCause.isServerAnswer(error) || PlaybackFailureCause.isUnplayable(error))
    }

    /// The playing song ran out of audio while its stream was still coming. Once is a hiccup. Twice in a short
    /// while, the line brings less than the song plays, and it would go on in bursts of a couple of seconds to its
    /// end: on a line a quarter too slow for a 24-bit file, a song of 170 s took 279 s in the simulator. The stall
    /// rule never saw it, because bytes kept arriving. The song is asked again from where it is at 128 kbps, and at
    /// 64 if that runs dry too.
    private func engineRanDry(on track: PlayableTrack) {
        guard engineLoaded, isPlaying, remoteTarget == nil, let entry = queue.current, entry.track.id == track.id,
            let resolver = streamResolver, let session = resolver.current, session.track.id == track.id,
            session.source?.isLocalFile == false, !session.isFullyLoaded, resolver.chosen == nil, isConnected()
        else { return }
        let now = connectionRetryNow()
        var seen =
            underruns.flatMap { $0.entryId == entry.id && $0.first.duration(to: now) < Self.underrunWindow ? $0 : nil }
            ?? (entryId: entry.id, count: 0, first: now)
        seen.count += 1
        underruns = seen
        guard seen.count >= Self.underrunsBeforeSteppingDown else { return }
        underruns = nil
        guard resolver.noteWeakLine(.slow) || resolver.noteWeakLine(.weak) else { return }
        playbackNotice = PlaybackNotice(kind: .smallerOnAWeakLine)
        loadCurrent(at: playbackPosition)
    }

    private func skipAfterPlaybackFailure(countsAsSongFailure: Bool, onServer: Bool = false) {
        guard let entry = queue.current, failedEntryId != entry.id else { return }
        let track = entry.track
        failedEntryId = entry.id
        if countsAsSongFailure {
            consecutivePlaybackFailures += 1
            failuresAllOnServer = (consecutivePlaybackFailures == 1 || failuresAllOnServer) && onServer
            if firstFailedTrackTitle == nil { firstFailedTrackTitle = track.title }
        }

        if countsAsSongFailure, consecutivePlaybackFailures >= 3 {
            stopReporting(at: playbackPosition)
            stopEngine()
            queueHasEnded = false
            status = .paused
            // Songs the server answered for failed there, not on the connection, so the message doesn't send the
            // listener to check it.
            let songs = "\(firstFailedTrackTitle ?? track.title) and the next 2 songs"
            publishPlaybackFailure(
                failuresAllOnServer
                    ? "Couldn't play \(songs). Your server couldn't open them. Try again later."
                    : "Couldn't play \(songs). Check your connection and try again."
            )
            queueDidChange()
            return
        }

        let failedSongs =
            countsAsSongFailure && consecutivePlaybackFailures > 1
            ? "\(firstFailedTrackTitle ?? track.title) and the next song" : track.title
        let next =
            queue.repeatMode == .one
            ? (queue.playingNext.first ?? queue.continuePlaying.first ?? queue.autoplay.first)?.track
            : queue.peekNext()
        guard let next else {
            let waitsForContext = contextIsLoading && isPlaying
            stopReporting(at: playbackPosition)
            stopEngine()
            queueHasEnded = false
            if waitsForContext {
                isWaitingForContext = true
                isPlaying = true
                status = .buffering
            }
            publishPlaybackFailure("Couldn't play \(failedSongs).")
            queueDidChange()
            return
        }
        let message = "Couldn't play \(failedSongs). Skipped to the next song."
        if preloadedNext?.id == next.id, queue.repeatMode != .one {
            // The engine cuts to its preload after onError; its advance callback moves the queue once.
            publishPlaybackFailure(message, skipped: failedSongs)
        } else {
            queue.advance(userInitiated: true)
            // Replacing the failed song prevents a second advance when onError returns.
            loadCurrent(at: 0)
            sleepTimerDidAdvance(from: entry.id)
            publishPlaybackFailure(message, skipped: failedSongs)
        }
    }

    private func retryDecodeFailure(of track: PlayableTrack, error: any Error, entry entryId: UUID) -> Bool {
        guard isPlaying, decodeRetryEntryId != entryId, PlaybackFailureCause.isDecodeFailure(error),
            playedEntryId == entryId || streamResolver?.playsLocalCopy(of: track) == true
        else { return false }
        decodeRetryEntryId = entryId
        let seconds = playbackPosition
        let discarded = streamResolver?.discardFailedSource(of: track)
        suspendReporting(at: seconds)
        stopEngine()
        queueHasEnded = false
        isPlaying = true
        position = seconds
        status = .buffering
        decodeRetryTask = Task { [weak self] in
            await discarded?.value
            guard !Task.isCancelled, let self, self.isPlaying, self.queue.current?.id == entryId else { return }
            self.decodeRetryTask = nil
            self.loadCurrent(at: seconds)
        }
        synchronizeLyricsClock()
        queueDidChange()
        updateSystemControls()
        return true
    }

    /// Holds the song where it stopped when the connection failed rather than the song. Returns false
    /// when it should be skipped instead: the error is the song's own, or it kept failing while connected.
    private func waitForConnection(after error: any Error, entry entryId: UUID) -> Bool {
        guard PlaybackFailureCause(error) == .connection else { return false }
        let now = connectionRetryNow()
        var wait =
            connectionWait.flatMap { $0.entryId == entryId ? $0 : nil }
            ?? ConnectionWait(entryId: entryId, began: now)
        // The resolver's "no connection" can come from a stale server check while the phone is connected.
        wait.resolverWasOffline =
            ((error as? PlayerStreamFailure)?.underlying ?? error) as? DownloadPlaybackError == .noConnection
        wait.updateConnection(online: isConnected() && !wait.resolverWasOffline, now: now)
        guard wait.onlineElapsed < Self.onlineConnectionWaitLimit else { return false }
        let seconds = playbackPosition
        let wasPlaying = isPlaying
        suspendReporting(at: seconds)
        stopEngine()
        queueHasEnded = false
        isPlaying = wasPlaying
        position = seconds
        status = wasPlaying ? .buffering : .paused
        if wasPlaying {
            connectionWait = wait
            isWaitingForConnection = true
            let server = PlaybackFailureCause.isServerAnswer(error)
            if isWaitingForServer != server { isWaitingForServer = server }
        }
        synchronizeLyricsClock()
        scheduleConnectionRetry()
        queueDidChange()
        updateSystemControls()
        return true
    }

    private func scheduleConnectionRetry() {
        guard var wait = connectionWait else { return }
        wait.retryTask?.cancel()
        let now = connectionRetryNow()
        wait.updateConnection(online: isConnected() && !wait.resolverWasOffline, now: now)
        var delay: Duration
        if wait.onlineBegan != nil {
            let delays = Self.onlineConnectionRetryDelays
            delay = min(
                delays[min(wait.onlineRetries, delays.count - 1)],
                max(.zero, Self.onlineConnectionWaitLimit - wait.onlineElapsed))
            wait.onlineRetries += 1
        } else {
            delay = connectionRetryDelays[min(wait.retries, connectionRetryDelays.count - 1)]
        }
        // With a song on the phone to play on with, a retry falls on the moment the player would move on to it.
        let waited = wait.began.duration(to: now)
        if waited < Self.playOnAfter, nextOnPhone() != nil { delay = min(delay, Self.playOnAfter - waited) }
        let sleep = connectionRetrySleep
        wait.retryTask = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.retryAfterConnectionWait()
        }
        connectionWait = wait
    }

    /// Tries the held song again from where it stopped, or keeps waiting while there's still no connection.
    private func retryAfterConnectionWait() {
        guard var wait = connectionWait, isPlaying, queue.current?.id == wait.entryId else { return }
        let now = connectionRetryNow()
        wait.updateConnection(online: isConnected() && !wait.resolverWasOffline, now: now)
        if wait.began.duration(to: now) >= Self.connectionWaitLimit {
            // Play goes on from here with the same play; stopped, the rest of the song wasn't reported.
            suspendReporting(at: position)
            endConnectionWait()
            isPlaying = false
            status = .paused
            publishPlaybackFailure("There was no connection for 10 minutes. Press play to try again.")
            updateSystemControls()
            return
        }
        if wait.onlineElapsed >= Self.onlineConnectionWaitLimit {
            let seconds = playbackPosition
            stopReporting(at: seconds)
            stopEngine()
            isPlaying = true
            position = seconds
            skipAfterPlaybackFailure(countsAsSongFailure: false)
            return
        }
        // Half a minute without the song: the music goes on with what is on the phone, if the queue holds any
        // (before, the song waited up to ten minutes).
        if wait.began.duration(to: now) >= Self.playOnAfter, playOnFromThePhone() {
            playbackNotice = PlaybackNotice(kind: .playingOnFromThePhone)
            return
        }
        wait.retries += 1
        connectionWait = wait
        // A copy on this iPhone needs no connection: the song finished downloading before it had to be opened again.
        guard isConnected() || queue.current.map({ isOnPhone($0.track) }) == true else {
            scheduleConnectionRetry()
            return
        }
        loadCurrent(at: position)
        // A slow resolution or stream open still belongs to the same two-minute hold.
        guard var pending = connectionWait, pending.onlineBegan != nil else { return }
        pending.retryTask?.cancel()
        let remaining = max(.zero, Self.onlineConnectionWaitLimit - pending.onlineElapsed)
        let sleep = connectionRetrySleep
        pending.retryTask = Task { [weak self] in
            do { try await sleep(remaining) } catch { return }
            guard !Task.isCancelled else { return }
            self?.retryAfterConnectionWait()
        }
        connectionWait = pending
    }

    /// The phone found a network again: try the held song now rather than at the next scheduled retry.
    func connectionDidChange(isConnected connected: Bool) {
        guard var wait = connectionWait else { return }
        wait.updateConnection(online: connected && !wait.resolverWasOffline, now: connectionRetryNow())
        connectionWait = wait
        guard connected else {
            scheduleConnectionRetry()
            return
        }
        connectionWait?.retries = 0
        connectionWait?.onlineRetries = 0
        retryAfterConnectionWait()
    }

    /// The server answered again after Songbird's check had marked it unreachable: try the held song now. Retries had
    /// grown up to 30 s apart, so a song stayed on "Waiting for connection" long after the server was back.
    public func serverIsReachableAgain() {
        connectionDidChange(isConnected: isConnected())
    }

    /// Songbird's server check passed while a song is held on "Waiting for connection": try the song now, and if
    /// its stream fails once more, that failure is the song's and it is skipped like any song that can't be played.
    /// A server that is down (a restart, a lost network) fails the check, so its songs keep waiting as before.
    public func serverAnsweredWhileWaiting() {
        guard var wait = connectionWait, !wait.serverAnswered, isConnected() else { return }
        wait.serverAnswered = true
        connectionWait = wait
        connectionDidChange(isConnected: true)
    }

    /// Moves on to the next song in the queue that plays with no connection, passing over the ones that don't;
    /// they go to the queue's history, where the listener finds them again. False, with nothing changed, when the
    /// queue holds no such song.
    @discardableResult
    public func playOnFromThePhone() -> Bool {
        guard let held = queue.current, let next = nextOnPhone() else { return false }
        endConnectionWait()
        queue.jump(to: next.id)
        resetPlaybackFailures()
        loadCurrent(at: 0)
        sleepTimerDidAdvance(from: held.id)
        return true
    }

    /// Whether a song plays with no connection.
    public func playsWithoutConnection(_ track: PlayableTrack) -> Bool {
        isOnPhone(track)
    }

    private func nextOnPhone() -> QueueEntry? {
        // Repeating one song, the listener asked for that song and no other.
        guard queue.repeatMode != .one else { return nil }
        return (queue.playingNext + queue.continuePlaying + queue.autoplay).first { isOnPhone($0.track) }
    }

    private func endConnectionWait() {
        connectionWait?.retryTask?.cancel()
        connectionWait = nil
        if isWaitingForConnection { isWaitingForConnection = false }
        if isWaitingForServer { isWaitingForServer = false }
        if serverWaitDetail != nil { serverWaitDetail = nil }
    }

    private func publishPlaybackFailure(_ message: String, skipped title: String? = nil) {
        lastError = message
        playbackFailure = PlaybackFailure(id: UUID(), message: message, skipped: title != nil)
        if let title { playbackNotice = PlaybackNotice(kind: .skipped(title: title)) }
    }

    private func resetPlaybackFailures() {
        consecutivePlaybackFailures = 0
        firstFailedTrackTitle = nil
    }

    private func observeEngine() {
        let engine = audio
        let snapshot = withObservationTracking {
            (
                engine.status, engine.currentTrack, engine.position, engine.duration, engine.timingAnchor,
                engine.crossfade,
                engine.loadedRanges, engine.isFullyLoaded
            )
        } onChange: { [weak self, weak engine] in
            Task { @MainActor [weak self, weak engine] in
                guard let self, let engine, self.audio === engine else { return }
                self.observeEngine()
            }
        }
        mirror(status: snapshot.0, track: snapshot.1, position: snapshot.2, duration: snapshot.3)
    }

    private func synchronizeEngine() {
        mirror(status: audio.status, track: audio.currentTrack, position: audio.position, duration: audio.duration)
    }

    private func mirror(status: PlaybackStatus, track: PlayableTrack?, position: TimeInterval, duration: TimeInterval?)
    {
        let track = track.map(withNewestCover).map(withQueuedArtists)
        let onDevice = engineLoaded && remoteTarget == nil
        let crossfade = onDevice ? audio.crossfade : nil
        if self.crossfade != crossfade { self.crossfade = crossfade }
        let loadedRanges = onDevice ? audio.loadedRanges : []
        if self.loadedRanges != loadedRanges { self.loadedRanges = loadedRanges }
        let isFullyLoaded = onDevice && audio.isFullyLoaded
        if self.isFullyLoaded != isFullyLoaded { self.isFullyLoaded = isFullyLoaded }
        guard engineLoaded else { return }
        let status: PlaybackStatus =
            audioSystemRecoveryPending || interruptionInProgress
            ? .paused
            : (status == .loading ? (isPlaying ? .buffering : .paused) : status)
        let metadataChanged = self.status != status || currentTrack != track || self.duration != duration
        self.status = status
        currentTrack = track
        self.position = position
        self.duration = duration
        synchronizeLyricsClock()
        if status == .playing, position > 0 {
            playedEntryId = queue.current?.id
            resetPlaybackFailures()
            lastError = nil
            endConnectionWait()
        }
        if reportSession?.resolution.track.id == track?.id { reportSession?.position = position }
        if metadataChanged || nowPlaying?.hasDrifted(from: position) == true { updateSystemControls() }
    }

    private func countSecondsLeft() {
        let left: Int? = duration.flatMap { duration in
            guard duration.isFinite, duration > 0, position.isFinite else { return nil }
            return Int(min(Double(Int.max / 2), (duration - min(max(0, position), duration)).rounded(.down)))
        }
        if secondsLeft != left { secondsLeft = left }
    }

    private func synchronizeLyricsClock() {
        let anchor: PlaybackTimingAnchor
        if remoteTarget != nil {
            anchor = PlaybackTimingAnchor(
                position: position, hostTime: PlaybackTimingAnchor.currentHostTime,
                rate: status == .playing ? 1 : 0, timelineID: remoteTimelineID
            )
        } else if engineLoaded {
            anchor = audio.timingAnchor
        } else {
            anchor = PlaybackTimingAnchor(
                position: position, hostTime: 0, outputLatency: audio.timingAnchor.outputLatency,
                timelineID: queue.current?.id ?? playbackID
            )
        }
        guard anchor != lyricsClock.anchor else { return }
        lyricsClock.receive(anchor, at: PlaybackTimingAnchor.currentHostTime)
    }

    private func engineAdvanced(to track: PlayableTrack) {
        guard remoteTarget == nil else { return }
        engineRevision += 1
        let previousEntryId = engineEntryId
        let skipPosition = pendingSkipPosition
        pendingSkipPosition = nil
        if previousEntryId != nil, failedEntryId != previousEntryId, skipPosition == nil {
            // A natural handoff can precede the progress observer's first update.
            resetPlaybackFailures()
        }
        var stopPosition =
            skipPosition
            ?? (failedEntryId == engineEntryId ? reportSession?.position : reportSession?.resolution.track.duration)
        // A file that held far less than the library says didn't play to its end, whatever the length on record.
        if skipPosition == nil, let length = stopPosition, let end = audio.lastEndPosition,
            end < length - max(15, audio.settings.crossfadeSeconds + 5)
        {
            stopPosition = end
        }
        stopReporting(at: stopPosition ?? reportSession?.position ?? position)
        if skipPosition == nil { queue.advance() }
        guard let queuedTrack = queue.current?.track,
            queuedTrack.id == track.id || replacedTrackIDs[track.id] == queuedTrack.id
        else {
            if queue.current != nil { loadCurrent(at: 0) } else { stopEngine() }
            return
        }
        streamResolver?.advance(to: track)
        preloadedNext = nil
        queueHasEnded = false
        failedEntryId = nil
        engineEntryId = queue.current?.id
        playbackID = UUID()
        playedEntryId = nil
        decodeRetryEntryId = nil
        streamFormat = streamResolver?.current?.format
        lastError = nil
        beginReporting(track: queuedTrack, at: audio.position)
        // The audio session was still being made ready for the song before. That attempt ends with its song, so
        // without one of its own this song showed as playing and stayed silent.
        if activationTask != nil, isPlaying || resumeAfterAudioSystemRecovery { activateAndPlay() }
        synchronizeEngine()
        sleepTimerDidAdvance(from: previousEntryId)
        queueDidChange()
    }

    private func engineFinished() {
        guard remoteTarget == nil else { return }
        crossfade = nil
        stopReporting(at: audio.position)
        engineLoaded = false
        isWaitingForContext = contextIsLoading && isPlaying
        if !isWaitingForContext, isPlaying, failedEntryId == nil, queue.upcomingCount == 0,
            queue.needsAutoplay, autoplayTask != nil, similarTracks != nil
        {
            pendingAutoplayContinuation = queue.current?.id
        }
        let isWaiting = isWaitingForContext || pendingAutoplayContinuation != nil
        queueHasEnded = !isWaiting
        if isWaiting {
            status = .buffering
        } else {
            isPlaying = false
            status = .idle
        }
        position = audio.position
        preloadedNext = nil
        engineEntryId = nil
        streamResolver?.clear()
        progressTask?.cancel()
        progressTask = nil
        scheduleQueueSave()
        updateSystemControls()
        if !isWaiting {
            deactivateStoppedSession()
            sleepTimerPlaybackFinished()
        }
    }

    private func continueLoadedContext() -> Bool {
        let waitsForAutoplay = pendingAutoplayContinuation.map { $0 == queue.current?.id } ?? false
        guard isWaitingForContext || waitsForAutoplay,
            queue.upcomingCount > 0
        else { return false }
        isWaitingForContext = false
        pendingAutoplayContinuation = nil
        queueHasEnded = false
        let previousEntryId = queue.current?.id
        queue.advance(userInitiated: true)
        if isPlaying {
            loadCurrent(at: 0)
        } else {
            currentTrack = queue.current?.track
            position = 0
            duration = currentTrack?.duration
            status = .paused
            queueDidChange()
        }
        sleepTimerDidAdvance(from: previousEntryId)
        return true
    }

    private func stopEngine() {
        decodeRetryTask?.cancel()
        decodeRetryTask = nil
        endConnectionWait()
        crossfade = nil
        cancelAudioSystemRecovery()
        engineLoaded = false
        isWaitingForContext = false
        pendingAutoplayContinuation = nil
        audio.stop()
        streamResolver?.clear()
        streamFormat = nil
        engineEntryId = nil
        preloadedNext = nil
        isPlaying = false
        status = .idle
        currentTrack = queue.current?.track
        position = 0
        duration = currentTrack?.duration
        progressTask?.cancel()
        progressTask = nil
        updateSystemControls()
        deactivateStoppedSession()
    }

    /// `keepsSong` is for changes to the songs after the playing one, which another device takes while it plays on.
    private func queueDidChange(keepsSong: Bool = false) {
        queueStructureDirty = true
        refreshNext()
        if continueLoadedContext() { return }
        scheduleQueueSave()
        updateSystemControls()
        requestAutoplay()
        guard remoteTarget != nil else { return }
        if keepsSong { updateRemoteQueue() } else { reloadRemoteQueue() }
    }

    private static let preloadLogger = AppLog("engine")
    private static let pauseLogger = AppLog("engine")
    private static let autoplayLogger = AppLog("autoplay")

    private func refreshNext(force: Bool = false) {
        // The next two songs' first seconds wait in memory, so a quick skip, or a second one, starts at once. Here
        // and not only on queue changes: songs Autoplay adds arrive by this way alone.
        streamResolver?.setUpcoming(engineLoaded && remoteTarget == nil ? queue.peekUpcoming(2) : [])
        guard engineLoaded else { return }
        let next = queue.peekNext()
        guard force || next != preloadedNext else { return }
        let revision = engineRevision
        preloadedNext = next
        streamResolver?.setNext(next)
        noteLoudness(of: next)
        audio.setNext(next)
        // setNext services audio first, which can itself advance and change the desired preload.
        if engineRevision != revision { refreshNext(force: true) }
    }

    private func invalidatePreload(reason: String) {
        guard engineLoaded else { return }
        // In the phone's log, beside the engine's own lines: a prepared next song thrown away near a song's end is heard.
        if let preloadedNext {
            Self.preloadLogger.notice(
                "event=preload-dropped reason=\(reason) next=\(preloadedNext.id) position=\(AppLog.fixed(self.position, 2))"
            )
        }
        preloadedNext = nil
        streamResolver?.setNext(nil)
        audio.setNext(nil)
        refreshNext(force: true)
    }

    private var requiresAudioSystemActivation: Bool {
        activateSession != nil || playEngine != nil || audioSystemRecoveryPending
    }

    private func activateAndPlay() {
        if requiresAudioSystemActivation { retryAudioSystem(shouldPlay: true) } else { audio.play() }
    }

    private func holdForAudioSystemFailure(_ error: any Error, shouldPlay: Bool) {
        audioSystemError = error
        audioSystemRecoveryPending = true
        resumeAfterAudioSystemRecovery = shouldPlay
        audio.suspendForInterruption()
        position = audio.position
        isPlaying = false
        status = .paused
        progressTask?.cancel()
        progressTask = nil
        reportProgress()
        scheduleQueueSave()
        updateSystemControls()
    }

    private func retryAudioSystem(shouldPlay: Bool) {
        guard engineLoaded, remoteTarget == nil else { return }
        activationTask?.cancel()
        let revision = UUID()
        activationRevision = revision
        resumeAfterAudioSystemRecovery = shouldPlay
        let engine = audio
        let entryId = queue.current?.id
        let engineRevision = self.engineRevision
        activationTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.activationRevision == revision {
                    self.activationTask = nil
                    if !self.audioSystemRecoveryPending { self.resumeAfterAudioSystemRecovery = false }
                }
            }
            var failed = false
            for delay in self.audioSystemRetryDelays {
                if delay > .zero {
                    do { try await Task.sleep(for: delay) } catch { return }
                }
                guard !Task.isCancelled, self.activationRevision == revision,
                    self.audio === engine, self.engineLoaded, self.engineRevision == engineRevision,
                    self.queue.current?.id == entryId
                else { return }
                do {
                    try await self.activateSession?()
                    try Task.checkCancellation()
                    try await engine.prepareForPlayback()
                    guard !Task.isCancelled, self.activationRevision == revision,
                        self.audio === engine, self.engineLoaded, self.engineRevision == engineRevision,
                        self.queue.current?.id == entryId
                    else { return }
                    self.audioSystemRecoveryPending = false
                    self.audioSystemError = nil
                    self.interruptionInProgress = false
                    self.isPlaying = shouldPlay
                    if shouldPlay {
                        if let play = self.playEngine { try play(engine) } else { engine.play() }
                    } else {
                        engine.pause()
                    }
                    if let error = self.audioSystemError { throw error }
                    guard !Task.isCancelled, self.activationRevision == revision,
                        self.engineRevision == engineRevision, self.queue.current?.id == entryId
                    else { return }
                    self.resumeAfterAudioSystemRecovery = false
                    self.synchronizeEngine()
                    if shouldPlay { self.startProgressUpdates() }
                    self.reportProgress()
                    self.updateSystemControls()
                    return
                } catch is CancellationError { return } catch {
                    guard !Task.isCancelled, self.activationRevision == revision else { return }
                    self.holdForAudioSystemFailure(AudioSystemError(error), shouldPlay: shouldPlay)
                    failed = true
                }
            }
            // Every attempt failed, so another app still holds the audio system. Play pressed on the lock screen or
            // in the car would otherwise do nothing and say nothing; the next retry only comes with the app opening.
            guard failed, shouldPlay, !Task.isCancelled, self.activationRevision == revision,
                self.audioSystemRecoveryPending
            else { return }
            self.publishPlaybackFailure(PlayerController.audioSystemBusyMessage)
        }
    }

    private func cancelAudioSystemRecovery() {
        activationTask?.cancel()
        activationTask = nil
        activationRevision = UUID()
        wasPlayingBeforeInterruption = false
        interruptionInProgress = false
        audioSystemRecoveryPending = false
        resumeAfterAudioSystemRecovery = false
        audioSystemError = nil
    }

    private func deactivateStoppedSession() {
        #if os(iOS)
        guard let audioSession else { return }
        Task { [weak self] in
            guard let self, !self.engineLoaded, !self.isPlaying else { return }
            await audioSession.deactivate()
        }
        #endif
    }

    private func requestAutoplay() {
        let replacing = renewingAutoplay && queue.isAutoplayOn && queue.repeatMode == .off
        guard engineLoaded || remoteTarget != nil || pendingAutoplayContinuation != nil,
            !contextIsLoading, queue.needsAutoplay || replacing, autoplayTask == nil,
            let entry = queue.current, let similarTracks
        else { return }
        let request = AutoplayRequest(
            entryId: entry.id,
            upcomingIds: Set((queue.playingNext + queue.continuePlaying + queue.autoplay).map(\.id))
        )
        guard request != lastAutoplayRequest else { return }
        lastAutoplayRequest = request
        let requestId = UUID()
        let generation = autoplayGeneration
        autoplayRequestId = requestId
        isLoadingAutoplay = true
        isRenewingAutoplay = replacing
        autoplayRetryTask?.cancel()
        let exclusions = autoplayExclusions
        autoplayExclusions = []
        renewingAutoplay = false
        let renewing = !exclusions.isEmpty
        let recent = recentAutoplaySeeds(after: entry)
        // A server that takes seeds blends the last few songs itself and leaves out what the listener removed, in
        // one request. Elsewhere a fresh list the listener asked for blends them here, one request per song.
        let serverAutoplay =
            accounts?.currentServerKind == .allstarr
                && accounts?.currentCapabilities?.supports(.autoplaySeeds) == true ? autoplayTracks : nil
        let seeds = serverAutoplay == nil && renewing ? recent : [entry.track.id]
        let exclude = serverAutoplay == nil ? [] : autoplayExclusionHints(replacing: exclusions)
        // A renewed list asks for more, so enough are left once the songs the server wasn't told of are taken out here;
        // so does a second try after a list that was all songs already played.
        let untold = Set(exclusions).subtracting(exclude).count
        let limit = renewing ? min(200, max(40, 20 + untold)) : autoplayRetries > 0 ? 40 : 20
        let asked = ContinuousClock.now
        Self.autoplayLogger.notice(
            "request seed=\(entry.track.id) limit=\(limit) seeds=\(serverAutoplay == nil ? seeds.count : recent.count) server=\(serverAutoplay != nil) upcoming=\(self.queue.upcomingCount)"
        )
        autoplayTask = Task { [weak self] in
            let lists: [[PlayableTrack]?]
            if let serverAutoplay {
                do {
                    lists = [try await serverAutoplay(entry.track.id, limit, Array(recent.dropFirst()), exclude)]
                } catch {
                    Self.autoplayLogger.notice(
                        "request failed: \((error as NSError).domain) \((error as NSError).code)")
                    lists = [nil]
                }
            } else {
                lists = await withTaskGroup(of: (Int, [PlayableTrack]?).self) { group in
                    for (index, seed) in seeds.enumerated() {
                        group.addTask { (index, try? await similarTracks(seed, limit)) }
                    }
                    var lists = [[PlayableTrack]?](repeating: nil, count: seeds.count)
                    for await (index, list) in group { lists[index] = list }
                    return lists
                }
            }
            guard let self, self.autoplayRequestId == requestId else { return }
            self.autoplayTask = nil
            self.autoplayRequestId = nil
            self.isLoadingAutoplay = false
            self.isRenewingAutoplay = false
            guard !Task.isCancelled, self.autoplayGeneration == generation else {
                self.requestAutoplay()
                return
            }
            let elapsed = asked.duration(to: .now).components
            let returned = lists.map { $0.map { "\($0.count)" } ?? "failed" }.joined(separator: ",")
            Self.autoplayLogger.notice(
                "answer seed=\(entry.track.id) returned=\(returned) ms=\(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)"
            )
            guard lists.contains(where: { $0 != nil }) else {
                // The server didn't answer: a list being replaced stays as it was; an empty one asks again soon.
                self.lastAutoplayRequest = nil
                self.retryAutoplay()
                self.finishAutoplayContinuation()
                return
            }
            guard self.queue.needsAutoplay || (replacing && self.queue.isAutoplayOn) else {
                self.finishAutoplayContinuation()
                return
            }
            let excludedIDs = Set(
                [entry.track.id, self.queue.current?.track.id].compactMap { $0 }
                    .map { self.libraryTrackIDs[$0] ?? $0 })
            // Refill compares library identities too, so a moved suggestion cannot return under its streaming ID.
            let suggestions = lists.map { list in
                (list ?? []).compactMap { track -> PlayableTrack? in
                    var track = track
                    track.id = self.libraryTrackIDs[track.id] ?? track.id
                    return excludedIDs.contains(track.id) ? nil : track
                }
            }
            let played = self.queue.history.map { self.libraryTrackIDs[$0.track.id] ?? $0.track.id }
            var recommendations = self.autoplayPicks.choose(
                suggestions.count > 1 ? AutoplayPicks.blend(suggestions) : suggestions[0],
                played: played, renewing: renewing
            )
            if renewing {
                let known = Set(exclusions)
                let fresh = recommendations.filter { !known.contains($0.id) }
                let shown = self.autoplayListIDs
                if fresh.count < 5, known.count > shown.count {
                    // Every list the server had was offered: the round begins again, without the one on screen.
                    self.autoplayPicks.startOver(without: shown)
                    self.autoplayExclusions = shown
                    self.renewingAutoplay = true
                    self.lastAutoplayRequest = nil
                    self.requestAutoplay()
                    return
                }
                // A server with few similar songs may have nothing new: then the same songs in a new order.
                recommendations = fresh.count >= 5 ? Array(fresh.prefix(20)) : recommendations.shuffled()
            }
            Self.autoplayLogger.notice(
                "picked seed=\(entry.track.id) count=\(recommendations.count) upcoming=\(self.queue.upcomingCount)"
            )
            if !replacing, recommendations.isEmpty, self.queue.upcomingCount == 0 {
                // Everything that came back was played already: ask again for more before the queue runs out,
                // rather than not again until the song changes.
                self.lastAutoplayRequest = nil
                self.retryAutoplay()
                self.finishAutoplayContinuation()
                return
            }
            self.autoplayRetries = 0
            if replacing {
                // Nothing came back: keep the list there is rather than leave Autoplay empty.
                guard !recommendations.isEmpty else {
                    self.finishAutoplayContinuation()
                    return
                }
                self.queue.clearAutoplay()
            }
            self.queue.appendAutoplay(recommendations)
            self.queueStructureDirty = true
            if self.continueLoadedContext() { return }
            self.finishAutoplayContinuation()
            self.refreshNext()
            self.scheduleQueueSave()
            self.updateSystemControls()
            self.requestAutoplay()
            if self.remoteTarget != nil { self.updateRemoteQueue() }
        }
    }

    /// The playing song and up to two different songs played just before it.
    private func recentAutoplaySeeds(after entry: QueueEntry) -> [String] {
        var seen: Set<String> = [libraryTrackIDs[entry.track.id] ?? entry.track.id]
        var seeds = [entry.track.id]
        for past in queue.history.reversed() where seeds.count < 3 {
            if seen.insert(libraryTrackIDs[past.track.id] ?? past.track.id).inserted { seeds.append(past.track.id) }
        }
        return seeds
    }

    /// The songs Autoplay has lined up, by library identity.
    private var autoplayListIDs: [String] { queue.autoplay.map { libraryTrackIDs[$0.track.id] ?? $0.track.id } }

    /// What a server that takes exclusions should never return: the lists a fresh one replaces and the last 30
    /// played. Older plays stay allowed, so a small library still has something to offer. Songs the listener took
    /// out aren't sent: they may come back, after the rest (`AutoplayPicks.choose`).
    private func autoplayExclusionHints(replacing exclusions: [String]) -> [String] {
        let played = queue.history.suffix(30).reversed().map { libraryTrackIDs[$0.track.id] ?? $0.track.id }
        var seen: Set<String> = []
        // The server takes 200, all of them in the address, which a proxy before it may cut off at 8 KB: the oldest of
        // the replaced lists give way, and are taken out of the answer instead.
        var hints: [String] = []
        var room = 6_000
        for id in exclusions.prefix(20) + played + exclusions.dropFirst(20) where seen.insert(id).inserted {
            room -= id.utf8.count + "&exclude=".utf8.count
            guard room >= 0, hints.count < 200 else { break }
            hints.append(id)
        }
        return hints
    }

    /// Three more tries, 15 s, 1 min and 4 min apart: enough to ride out a server restart without asking a server
    /// that never has similar songs again and again.
    private func retryAutoplay() {
        autoplayRetryTask?.cancel()
        guard autoplayRetries < 3 else { return }
        let delay = 15 * Int(pow(4, Double(autoplayRetries)))
        autoplayRetries += 1
        autoplayRetryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.autoplayRetryTask = nil
            self.requestAutoplay()
        }
    }

    private func cancelAutoplay() {
        autoplayGeneration = UUID()
        autoplayTask?.cancel()
        autoplayRetryTask?.cancel()
        autoplayRetryTask = nil
        renewingAutoplay = false
        isLoadingAutoplay = false
        isRenewingAutoplay = false
        finishAutoplayContinuation()
    }

    private func finishAutoplayContinuation() {
        guard pendingAutoplayContinuation != nil else { return }
        pendingAutoplayContinuation = nil
        queueHasEnded = true
        isPlaying = false
        status = .idle
        scheduleQueueSave()
        updateSystemControls()
        sleepTimerPlaybackFinished()
    }

    func startRadio(itemId: String, title: String, seed: PlayableTrack?, fromArtist: Bool = false) {
        let requestToken = beginPlaybackRequest()
        lastError = nil
        radioFailure = nil
        var requestSimilarTracks = similarTracks
        if fromArtist, let library = accounts?.currentMusicConnection?.musicLibrary {
            requestSimilarTracks = { try await library.artistRadio(id: $0, limit: $1) }
        }
        guard let similarTracks = requestSimilarTracks else {
            radioFailed(title: title, hasNoSongs: false)
            return
        }
        let requestId = UUID()
        let accountId = accountId
        radioRequestId = requestId
        radioTask = Task { [weak self] in
            do {
                let mix = try await similarTracks(itemId, 50)
                guard !Task.isCancelled, let self, self.radioRequestId == requestId,
                    self.playbackRequestToken == requestToken,
                    self.accountId == accountId,
                    self.accounts == nil || self.accounts?.currentAccountId == accountId
                else { return }
                var seen: Set<String> = []
                let tracks = ((seed.map { [$0] } ?? []) + mix).filter { seen.insert($0.id).inserted }
                // A server with no recommendations answers with nothing, or with the song itself. Playing that
                // alone would replace the listener's queue and stop after one song.
                guard tracks.contains(where: { $0.id != itemId }) else {
                    self.cancelRadio()
                    self.radioFailed(title: title, hasNoSongs: true)
                    return
                }
                self.play(
                    tracks, startingAt: nil, context: QueueContext(kind: .mix, id: itemId, title: title),
                    shuffle: false, requestToken: requestToken, dropsPlayingNext: true)
            } catch {
                guard !Task.isCancelled, let self, self.radioRequestId == requestId,
                    self.playbackRequestToken == requestToken,
                    self.accountId == accountId,
                    self.accounts == nil || self.accounts?.currentAccountId == accountId
                else { return }
                self.cancelRadio()
                self.radioFailed(title: title, hasNoSongs: false)
            }
        }
    }

    private func radioFailed(title: String, hasNoSongs: Bool) {
        let message = "Couldn't start \(title)."
        lastError = message
        // A queue restored after this would reset the status, so apply the failure after it.
        if deferUntilQueueRestored({ $0.radioFailed(title: title, hasNoSongs: hasNoSongs) }) { return }
        radioFailure = PlaybackFailure(
            id: UUID(),
            message: hasNoSongs
                ? "Your server has no songs to play with it." : "Check your connection and try again.")
        if !engineLoaded { status = .failed(message) }
    }

    private func cancelRadio() {
        radioTask?.cancel()
        radioTask = nil
        radioRequestId = nil
    }

    /// `first` is what a play already under way reports first after being loaded again, in place of a start.
    private func beginReporting(
        track: PlayableTrack, at seconds: TimeInterval, with first: PlayerReportEvent? = nil,
        playSessionId: String? = nil
    ) {
        guard let reporter else { return }
        let resolution = streamResolver?.current ?? PlayerStreamSession(track: track, playSessionId: playSessionId)
        if streamResolver == nil || remoteTarget != nil { resolution.method = .directPlay }
        let session = PlayerReportSession(resolution: resolution, reporter: reporter, position: seconds)
        reportSession = session
        if let entry = queue.current, entry.track.id == track.id {
            reportedPlay = (entry.id, resolution.playSessionId)
        }
        switch first {
        case .progress: session.pending.append(.progress(position: seconds, paused: !isPlaying))
        case .started, .stopped, nil: session.pending.append(.started(position: seconds, paused: !isPlaying))
        }
        flushReports(for: session)
    }

    /// Lets go of the current song's reports so that they go on under the same play, on this device or another one,
    /// and says what goes out first. A stop and a second start read as a skip at that position for a song that kept
    /// playing (Allstarr), or counted it twice. Its reports go on as progress, which carries the new way of playing. A
    /// start that hadn't gone out yet still goes out, once. Nil when this song has no play under way.
    private func playGoingOn(at seconds: TimeInterval) -> (sessionId: String, first: PlayerReportEvent)? {
        guard let session = reportSession, let reportedPlay, reportedPlay.entryId == queue.current?.id,
            session.resolution.playSessionId == reportedPlay.playSessionId
        else { return nil }
        reportSession = nil
        let startIsWaiting = session.pending.contains { if case .started = $0 { true } else { false } }
        let first: PlayerReportEvent =
            startIsWaiting
            ? .started(position: seconds, paused: !isPlaying) : .progress(position: seconds, paused: !isPlaying)
        return (reportedPlay.playSessionId, first)
    }

    private func reportProgress() {
        guard let session = reportSession else { return }
        turnsSinceReport = 0
        session.position = playbackPosition
        session.pending.append(.progress(position: session.position, paused: !isPlaying))
        flushReports(for: session)
    }

    /// The song stops for a moment but its play goes on (a retry after a failed decode, a wait for the connection).
    /// The server hears where it is held, not a stop: a stop there is kept as a skip the listener never made, and
    /// the start that followed as a second beginning (Allstarr). `loadCurrent` reports the play on
    /// when the song comes back; whatever ends it instead sends its stop.
    private func suspendReporting(at seconds: TimeInterval) {
        guard let session = reportSession else { return }
        session.position = max(0, seconds)
        session.pending.append(.progress(position: session.position, paused: true))
        flushReports(for: session)
    }

    private func stopReporting(at seconds: TimeInterval) {
        guard let session = reportSession else { return }
        session.pending.append(.stopped(position: max(0, seconds)))
        // A load cancelled before resolution never acquired a server transcode.
        if session.resolution.method == nil { session.resolution.method = .directPlay }
        flushReports(for: session)
        reportSession = nil
        reportedPlay = nil
    }

    private func flushReports(for session: PlayerReportSession) {
        guard let method = session.resolution.method, !session.pending.isEmpty else { return }
        let events = session.pending
        session.pending.removeAll()
        let reporter = session.reporter
        let track = session.resolution.track
        let id = session.resolution.playSessionId
        let previous = reportTask
        reportTask = Task {
            await previous?.value
            for event in events {
                switch event {
                case .started(let position, let paused):
                    await reporter.started(
                        track: track, playSessionId: id, positionSeconds: position, isPaused: paused, method: method)
                case .progress(let position, let paused):
                    await reporter.progress(
                        track: track, playSessionId: id, positionSeconds: position, isPaused: paused, method: method)
                case .stopped(let position):
                    await reporter.stopped(track: track, playSessionId: id, positionSeconds: position)
                }
            }
        }
    }

    private func startProgressUpdates() {
        guard progressTask == nil else { return }
        let interval = progressInterval
        progressTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                guard let self, self.isPlaying else { return }
                self.synchronizeEngine()
                self.turnsSinceReport += 1
                if Self.reportIsDue(
                    afterTurns: self.turnsSinceReport, inBackground: self.isInBackground, savesPower: self.savesPower())
                {
                    self.reportProgress()
                }
                self.persistQueue()
            }
        }
    }

    func activateAccount(_ id: UUID?) {
        guard accountId != id else { return }
        releaseRemoteTarget()
        stopReporting(at: playbackPosition)
        saveTask?.cancel()
        persistQueue()
        beginPlaybackRequest()
        cancelAutoplay()
        cancelSleepTimer()
        stopEngine()
        libraryTrackIDs.removeAll()
        replacedTrackIDs.removeAll()
        accountId = id
        resetPlaybackFailures()
        playbackFailure = nil
        lastAutoplayRequest = nil
        lastError = nil
        reloadSettings()
        restoreQueue()
    }

    private func reloadSettings() {
        let values: PlayerAccountSettings
        if let id = accountId {
            if let saved = accountSettings[id] {
                values = saved
            } else {
                let preferences =
                    (try? database.setting(
                        PlayerPlaybackPreferences.self, forKey: "playback", accountId: id,
                        defaultValue: PlayerPlaybackPreferences(playback: defaultPlaybackSettings)
                    )) ?? PlayerPlaybackPreferences(playback: defaultPlaybackSettings)
                let playback = preferences.playback
                let equalizer = PlayerEqualizerState(defaults: defaults, playback: playback)
                values = PlayerAccountSettings(
                    playback: playback,
                    lastCrossfadeLength: preferences.lastCrossfadeLength,
                    quality: (try? database.setting(
                        StreamingQualitySettings.self, forKey: "streamingQuality", accountId: id,
                        defaultValue: StreamingQualitySettings()))
                        ?? StreamingQualitySettings(),
                    equalizer: (try? database.setting(
                        PlayerEqualizerState.self, forKey: "equalizer", accountId: id, defaultValue: equalizer))
                        ?? equalizer,
                    sleepTimerFadeEnabled: (try? database.setting(
                        Bool.self, forKey: "sleepTimer.fade", accountId: id, defaultValue: true)) ?? true
                )
            }
        } else {
            values = PlayerAccountSettings(
                playback: defaultPlaybackSettings,
                lastCrossfadeLength: defaultPlaybackSettings.crossfadeSeconds > 0
                    ? defaultPlaybackSettings.crossfadeSeconds : 4,
                quality: StreamingQualitySettings(), equalizer: PlayerEqualizerState(), sleepTimerFadeEnabled: true
            )
        }
        lastCrossfadeLength =
            values.lastCrossfadeLength.isFinite
            ? min(12, max(1, values.lastCrossfadeLength)) : 4
        equalizerState = values.equalizer
        sleepTimerFadeEnabled = values.sleepTimerFadeEnabled
        let legacyLyrics = defaults.object(forKey: "nowPlaying.opensInLyrics") as? Bool ?? true
        if let accountId {
            let key = "nowPlaying.opensInLyrics.\(accountId.uuidString)"
            opensNowPlayingInLyrics = defaults.object(forKey: key) as? Bool ?? legacyLyrics
            if defaults.object(forKey: key) == nil { defaults.set(opensNowPlayingInLyrics, forKey: key) }
        } else {
            opensNowPlayingInLyrics = legacyLyrics
        }
        var playback = values.playback
        playback.equalizer = equalizerState.isEnabled ? equalizerState.curve : .flat
        audio.apply(playback)
        playbackSettings = audio.settings
        qualitySettings = values.quality
        streamResolver?.update(settings: qualitySettings)
        cacheSettings()
    }

    private func cacheSettings() {
        guard let accountId else { return }
        accountSettings[accountId] = PlayerAccountSettings(
            playback: playbackSettings, lastCrossfadeLength: lastCrossfadeLength, quality: qualitySettings,
            equalizer: equalizerState, sleepTimerFadeEnabled: sleepTimerFadeEnabled
        )
    }

    private func saveAccountSetting<T: Encodable & Sendable>(_ value: T, forKey key: String) {
        guard let accountId else { return }
        saveSetting(value, forKey: "\(key).\(accountId.uuidString)")
    }

    private func savePlaybackSettings() {
        saveAccountSetting(
            PlayerPlaybackPreferences(
                playback: playbackSettings, lastCrossfadeLength: lastCrossfadeLength
            ),
            forKey: "playback"
        )
    }

    /// What of an account a prepared stream depends on: not its chosen libraries, hidden playlists or features.
    struct StreamAccount: Equatable {
        var id: UUID?
        var address: URL?
        var userId: String?
        var authorization: String?
        var deviceId: String?
        var isAllstarr = false
        var credentialGeneration: UUID?
        var securityPolicy: TransportSecurityPolicy?

        init(id: UUID?, connection: MusicAccountConnection?) {
            self.id = id
            guard let connection else { return }
            address = connection.baseURL
            userId = connection.userId
            authorization = connection.authorization
            deviceId = connection.deviceId
            isAllstarr = connection.jellyfin?.isAllstarr == true
            credentialGeneration = connection.credentialGeneration
            securityPolicy = connection.securityPolicy
        }
    }

    private func observeAccounts() {
        guard let accounts else { return }
        let snapshot = withObservationTracking {
            (accounts.currentAccountId, accounts.currentMusicConnection)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeAccounts() }
        }
        activateAccount(snapshot.0)
        streamResolver?.configure(musicConnection: snapshot.1, settings: qualitySettings)
        // The account's state is written again, unchanged, by every check of its server (opening the app, the
        // network changing). Only a different server, address or sign-in makes the prepared next song the wrong
        // one: throwing it away near a song's end stops the playing audio to queue it again, which is heard.
        let streams = StreamAccount(id: snapshot.0, connection: snapshot.1)
        #if DEBUG
        // `-SongbirdDebugAccountDropsNext`: as it was, to see the difference in the simulator.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugAccountDropsNext") { observedStreamAccount = nil }
        #endif
        if streams != observedStreamAccount {
            let sameAccount = streams.id == observedStreamAccount?.id
            observedStreamAccount = streams
            // A next song prepared from its copy on this iPhone needs no server, found or lost.
            if !(sameAccount && streamResolver?.next?.source?.isLocalFile == true) {
                invalidatePreload(reason: "account")
            }
        }
        if let connection = snapshot.1 {
            // Plays made offline queue durably and flush when the network returns.
            reporter =
                DownloadManager.shared.playbackReporter(accountId: snapshot.0, musicConnection: connection)
                ?? connection.musicPlaybackReporter()
            let library = connection.musicLibrary
            similarTracks = { itemId, limit in try await library.similarTracks(to: itemId, limit: limit) }
            autoplayTracks = { itemId, limit, seeds, exclude in
                try await library.autoplayTracks(to: itemId, limit: limit, seeds: seeds, exclude: exclude)
            }
        } else {
            // Opened with no connection, the account has no server to report to yet. What is played from the phone
            // is kept all the same, or a flight's listening would never reach the listener's history.
            reporter = DownloadManager.shared.playbackReporterKeepingPlays(accountId: snapshot.0)
            similarTracks = nil
            autoplayTracks = nil
        }
        #if DEBUG
        if UnreportedPlays.isOn, reporter != nil { reporter = UnreportedPlays() }
        #endif
        updateSystemControls()
    }

    private func restoreQueue() {
        queueRestoreTask?.cancel()
        queueRestoreTask = nil
        queueRestoreId = nil
        pendingQueueActions.removeAll()
        queueStructureDirty = false
        earlierQueues = []
        guard let accountId else {
            installQueue(nil)
            return
        }
        if let saved = savedQueues[accountId] {
            installQueue(saved)
            updateEarlierQueues { await $0.earlierQueues(accountId: $1) }
            return
        }
        installQueue(nil)
        let requestId = UUID()
        queueRestoreId = requestId
        let load = loadSavedQueue
        let writer = queueWriter
        let previous = persistenceTask
        queueRestoreTask = Task { [weak self] in
            let (saved, earlier) = await Task.detached(priority: .utility) {
                await previous?.value
                return (load(accountId), await writer.earlierQueues(accountId: accountId))
            }.value
            guard !Task.isCancelled, let self, self.queueRestoreId == requestId,
                self.accountId == accountId,
                self.accounts == nil || self.accounts?.currentAccountId == accountId
            else { return }
            self.queueRestoreTask = nil
            self.queueRestoreId = nil
            self.installQueue(saved)
            self.savedQueues[accountId] = saved
            self.earlierQueues = earlier
            self.applyPendingQueueActions()
            self.replaceTrackIDs(self.libraryTrackIDs)
            self.updateSystemControls()
        }
    }

    private func installQueue(_ saved: PlayerSavedQueue?) {
        playGeneration = UUID()
        contextIsLoading = false
        isWaitingForContext = false
        queue = saved?.queue ?? PlayQueue()
        contextTracks = saved?.contextTracks ?? []
        clearedAs = saved?.clearedAs
        clearedCopy = nil
        replaceTrackIDs(libraryTrackIDs)
        queueHasEnded = saved?.hasEnded ?? false
        currentTrack = queue.current?.track
        position = boundedPosition(saved?.position ?? 0, duration: currentTrack?.duration)
        duration = currentTrack?.duration
        isPlaying = false
        status = currentTrack == nil ? .idle : .paused
        engineLoaded = false
    }

    private func deferUntilQueueRestored(_ action: @escaping @MainActor (PlayerController) -> Void) -> Bool {
        guard queueRestoreId != nil else { return false }
        pendingQueueActions.append(.action(action))
        return true
    }

    private func finishQueueRestoration() -> [PendingQueueAction] {
        queueRestoreTask?.cancel()
        queueRestoreTask = nil
        queueRestoreId = nil
        let actions = pendingQueueActions
        pendingQueueActions.removeAll()
        var insertions: [PendingQueueAction] = []
        for action in actions {
            switch action {
            case .action(let apply): apply(self)
            case .playNext, .playLast: insertions.append(action)
            }
        }
        return insertions
    }

    private func applyPendingQueueActions() {
        let actions = pendingQueueActions
        pendingQueueActions.removeAll()
        for action in actions {
            switch action {
            case .action(let apply): apply(self)
            case .playNext(let tracks): playNext(tracks)
            case .playLast(let tracks): playLast(tracks)
            }
        }
    }

    /// Waits for the saved queue to load, so a cold launch from Siri can tell whether there's one to resume.
    public func waitForQueueRestoration() async {
        await queueRestoreTask?.value
    }

    private func scheduleQueueSave() {
        guard queueRestoreId == nil else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            self?.persistQueue()
        }
    }

    /// The queue as it is now. It was last heard when it last moved: one paused yesterday and replaced today stopped
    /// yesterday.
    private func savedQueue() -> PlayerSavedQueue {
        let position = playbackPosition
        let last = accountId.flatMap { savedQueues[$0] }
        let hasMoved = last?.position != position || last?.queue.current?.id != queue.current?.id
        return PlayerSavedQueue(
            queue: queue, position: position, contextTracks: contextTracks, hasEnded: queueHasEnded,
            clearedAs: clearedAs, heardAt: hasMoved ? .now : last?.heardAt)
    }

    private func persistQueue() {
        guard let accountId, queueRestoreId == nil else { return }
        guard isSignedIn(to: accountId) else { return }
        let saved = savedQueue()
        let previousQueue = savedQueues[accountId]
        let structureChanged =
            queueStructureDirty
            && (previousQueue?.queue != queue || previousQueue?.contextTracks != contextTracks)
        queueStructureDirty = false
        savedQueues[accountId] = saved
        let checkpoint = PlayerQueueCheckpoint(
            entryId: queue.current?.id, position: saved.position, hasEnded: queueHasEnded, heardAt: saved.heardAt)
        let writer = queueWriter
        let structure = structureChanged ? saved : nil
        let previous = persistenceTask
        persistenceTask = Task.detached(priority: .utility) { [weak self] in
            await previous?.value
            guard await self?.isSignedIn(to: accountId) != false else { return }
            await writer.save(structure: structure, checkpoint: checkpoint, accountId: accountId)
        }
    }

    /// Signing out removes the account's queue. The one still here, or a save still waiting, would bring it back.
    private func isSignedIn(to accountId: UUID) -> Bool {
        accounts?.accounts.contains { $0.id == accountId } ?? true
    }

    private func saveSetting<T: Encodable & Sendable>(_ value: T, forKey key: String) {
        let database = database
        let previous = persistenceTask
        persistenceTask = Task.detached(priority: .utility) {
            await previous?.value
            try? database.setSetting(value, forKey: key)
        }
    }

    func flushPersistence() async {
        await waitForQueueRestoration()
        saveTask?.cancel()
        persistQueue()
        await persistenceTask?.value
    }

    func flushReporting() async {
        await reportTask?.value
    }

    private func configureSystemControls() {
        nowPlaying = NowPlayingCenter()
        nowPlaying?.artworkHeaders = { [weak self] url in
            self?.accounts?.currentMusicConnection?.customHeaderFields(for: url) ?? [:]
        }
        remoteCommands = RemoteCommandBinder(
            handlers: RemoteCommandHandlers(
                play: { [weak self] in self?.resume() },
                pause: { [weak self] in
                    self?.notePause(askedBy: "the lock screen, Control Center or a headset")
                    self?.pause()
                },
                toggle: { [weak self] in
                    self?.notePause(askedBy: "the lock screen, Control Center or a headset")
                    self?.togglePlayPause()
                },
                next: { [weak self] in self?.next() },
                previous: { [weak self] in self?.previous() },
                seek: { [weak self] in self?.seek(to: $0) },
                toggleLove: { [weak self] in self?.onRemoteLove?() }
            ))
        #if os(iOS)
        let session = AudioSessionController()
        audioSession = session
        activateSession = { try await session.activate() }
        session.onEvent = { [weak self] event in self?.handleAudioSession(event) }
        session.onOutputLatencyChange = { [weak self] latency in
            guard let self else { return }
            self.audio.setOutputLatency(latency)
            self.synchronizeLyricsClock()
        }
        configurationTask = Task { await session.configure() }
        #endif
        updateSystemControls()
    }

    /// Shows the current song as loved or not on the lock screen; nil hides the love button.
    public func setRemoteLoved(_ loved: Bool?) {
        remoteCommands?.setLoved(loved)
    }

    private func updateSystemControls() {
        synchronizeLyricsClock()
        nowPlaying?.update(
            track: currentTrack, status: status, position: position, duration: duration,
            queueIndex: queue.current == nil ? nil : queue.earlierCount,
            queueCount: queue.earlierCount + (queue.current == nil ? 0 : 1) + queue.upcomingCount
        )
        // A long queue holds thousands of songs; only the first few are read, without copying the rest.
        let upcoming = [queue.playingNext, queue.continuePlaying, queue.autoplay].lazy.joined().prefix(3)
        nowPlaying?.prepareArtwork(next: upcoming.lazy.compactMap(\.track.artworkURL).first)
        remoteCommands?.setAvailability(
            canGoNext: queue.current != nil && (queue.upcomingCount > 0 || queue.repeatMode == .all),
            canGoPrevious: currentTrack != nil,
            canSeek: currentTrack != nil && duration.map { $0.isFinite && $0 > 0 } == true
        )
    }

    func handleAudioSession(_ event: AudioSessionEvent) {
        guard remoteTarget == nil else { return }
        if event != .applicationBecameActive {
            Self.pauseLogger.notice("audio session: \(String(describing: event))")
        }
        switch event {
        case .interruptionBegan:
            let wasPlaying =
                isPlaying || resumeAfterAudioSystemRecovery
                || (interruptionInProgress && wasPlayingBeforeInterruption)
            pause()
            audio.suspendForInterruption()
            interruptionInProgress = true
            audioSystemRecoveryPending = true
            wasPlayingBeforeInterruption = wasPlaying
            position = audio.position
            status = currentTrack == nil ? .idle : .paused
            scheduleQueueSave()
            updateSystemControls()
        case .interruptionEnded(let shouldResume):
            let resumeRequested = (wasPlayingBeforeInterruption || resumeAfterAudioSystemRecovery) && shouldResume
            wasPlayingBeforeInterruption = false
            interruptionInProgress = false
            // A call during a hold for the connection (or a retry) found nothing loaded, and the audio system's
            // retry needs a loaded song: the song loads again instead. The music stayed off after the call.
            if resumeRequested, !engineLoaded, remoteTarget == nil, queue.current != nil {
                resume()
                return
            }
            retryAudioSystem(shouldPlay: resumeRequested)
        case .outputLost:
            pause()
        case .applicationBecameActive:
            if audioSystemRecoveryPending {
                retryAudioSystem(shouldPlay: resumeAfterAudioSystemRecovery)
            }
        case .mediaServicesReset:
            let seconds = playbackPosition
            pause()
            interruptionInProgress = false
            #if os(iOS)
            if let streamResolver {
                // The song goes on in the new engine, and so does its play (`loadCurrent`).
                position = seconds
                audio.onAdvance = nil
                audio.onFinished = nil
                audio.onError = nil
                audio.onUnderrun = nil
                audio.onUnreadable = nil
                audio.stop()
                let replaced = audio
                audio = AudioPlayer(resolver: streamResolver, settings: playbackSettings)
                audio.unmeasuredStreamGain = loudnessStandIn.value
                audio.measuresLevelsAhead = replaced.measuresLevelsAhead
                audio.holdsNextSong = replaced.holdsNextSong
                audio.setInBackground(isInBackground)
                if let karaokeModel {
                    audio.setKaraokeModel(
                        at: karaokeModel.url, vocalsAt: karaokeModel.vocalsURL,
                        computeUnits: karaokeModel.computeUnits)
                }
                audio.karaoke = replaced.karaoke
                engineLoaded = false
                bindEngine()
                updateLevelMetering()
                sleepTimerFadeDidChange()
                if queue.current != nil { loadCurrent(at: seconds) }
            } else {
                audio.seek(to: seconds)
            }
            #else
            audio.seek(to: seconds)
            #endif
            audio.suspendForInterruption()
            audioSystemRecoveryPending = true
            retryAudioSystem(shouldPlay: false)
        }
    }

    #if DEBUG && os(iOS)
    /// Stops the local hardware for the launch-argument interruption probe.
    public func debugStopAudioEngine() async {
        guard remoteTarget == nil else { return }
        await audio.debugStopAudioEngine()
    }
    #endif

    private func boundedPosition(_ seconds: TimeInterval, duration: TimeInterval?) -> TimeInterval {
        let seconds = seconds.isFinite ? min(1_000_000_000, max(0, seconds)) : 0
        guard let duration, duration.isFinite else { return seconds }
        return min(seconds, max(0, duration))
    }
}
