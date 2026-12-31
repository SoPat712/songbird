import AVFAudio
import CoreML
import Foundation
import Observation
import SongbirdModels

/// Owns playback, preloading and the Core Audio graph. All controls and callbacks use the main actor.
@MainActor
@Observable
public final class AudioPlayer {
    /// The current transport state.
    public private(set) var status: PlaybackStatus = .idle
    /// How it went with the last source the listener chose for this play of the song; nil without one, and where the
    /// song had to start over from it instead of playing on meanwhile.
    public private(set) var sourceChange: SourceChange?
    /// Another source for the playing song is opening while the song plays on.
    public var isChangingSource: Bool { sourceChange == .opening }
    /// The incoming song becomes current at the start of a crossfade.
    public private(set) var currentTrack: PlayableTrack?
    /// Position in the current song's original timeline, in seconds.
    public private(set) var position: TimeInterval = 0
    /// A render-timeline anchor for display-frame extrapolation, independent of progress-bar updates.
    public private(set) var timingAnchor = PlaybackTimingAnchor()
    /// The decoder's known duration, falling back to the track's reported duration.
    public private(set) var duration: TimeInterval?
    /// The active audio overlap, measured in the incoming song's render timeline.
    public private(set) var crossfade: Crossfade?
    /// The settings currently applied to playback, with gains and crossfade duration clamped.
    public private(set) var settings: PlaybackSettings
    /// The correction a streamed song plays at while its own loudness isn't known. Library songs carry the server's
    /// correction; nothing has measured a song that streams from a service until the server holds its whole file, so
    /// it played as mastered, about as much louder than the levelled songs around it as their corrections.
    /// The player sets this to the middle of
    /// the listener's own library.
    @ObservationIgnored public var unmeasuredStreamGain: Float = -8
    /// The heard mix's loudness, bass and beat for the Now Playing colors, measured only while metering is on.
    public let levelMeter = AudioLevelMeter()
    /// The current song's stretches already on this iPhone, in seconds of its timeline, where a seek
    /// starts at once. Updated at most twice a second, and only when they change.
    public private(set) var loadedRanges: [ClosedRange<TimeInterval>] = []
    /// The whole current song is on this iPhone: downloaded, cached, or streamed to its end.
    public private(set) var isFullyLoaded = false

    /// Retained source levels, or nil to disable karaoke without changing the original transport.
    public var karaoke: KaraokeSettings? {
        get { karaokeSettings }
        set {
            let releasesHold = newValue == nil && karaokePlayback.isHolding
            karaokeSettings = newValue?.clampedForPlayback
            // Only turning karaoke on after audio has played joins with a fade; at the very start stems cancel from frame 0.
            let joins = graph.map { $0.playing && $0.frame > 0 } ?? false
            karaokePlayback.setEnabled(karaokeSettings != nil, joining: joins ? current : nil)
            feedKaraoke()
            // Turning karaoke off during a hold releases it at once. Otherwise a karaoke change must not drive the
            // original transport; turning it on takes effect on the transport's own tick.
            if releasesHold { service() }
        }
    }
    /// Whether the on-device separator has finished its background warm-up.
    public var karaokeModelState: KaraokeModelState { karaokePlayback.state }
    /// Moves karaoke splitting to the CPU in the background and back to the configured compute units on return.
    public func setInBackground(_ inBackground: Bool) { karaokePlayback.setInBackground(inBackground) }
    /// Playback is waiting for karaoke's first separated stems after a seek or a new song.
    public var karaokeIsHolding: Bool { karaokePlayback.isHolding }
    /// Final separated audio ahead of the current playhead, in seconds.
    public var karaokeAhead: TimeInterval { karaokePlayback.ahead }
    /// Called on the main actor once per completed separation segment.
    public var onKaraokeSegment: ((KaraokeSegmentStatus) -> Void)? {
        get { karaokePlayback.onSegment }
        set { karaokePlayback.onSegment = newValue }
    }
    private var karaokeSettings: KaraokeSettings?
    @ObservationIgnored let karaokePlayback: KaraokePlayback

    /// Called when automatic playback or a manual skip advances to the next song.
    public var onAdvance: ((PlayableTrack) -> Void)?
    /// Called once when playback reaches the end of the queue, including a failed final song.
    public var onFinished: (() -> Void)?
    /// Reports song failures before skipping, or audio-system errors while retaining the current song.
    public var onError: ((PlayableTrack, any Error) -> Void)?
    /// Called each time the playing song runs out of audio while more of it is still to come: its stream brings
    /// less than it plays. It is called after the engine's own pass, so the listener may load something else.
    public var onUnderrun: ((PlayableTrack) -> Void)?
    /// Called when a song skips a stretch of its file that can't be read and plays on after it.
    public var onUnreadable: ((PlayableTrack, UnreadableAudio) -> Void)?
    /// Where the song before the current one stopped when it ended by itself: its file can hold less than the
    /// library says.
    @ObservationIgnored public private(set) var lastEndPosition: TimeInterval?

    /// Timing for one overlap; pauses and buffering are reflected by the playback timing anchor.
    public struct Crossfade: Equatable, Sendable {
        /// Distinguishes consecutive overlaps, including repeats of the same song.
        public let id: UUID
        /// The song entering the mix, which becomes current when the overlap starts.
        public let nextTrackID: String
        /// The incoming song's position when the overlap starts.
        public let startPosition: TimeInterval
        /// The actual overlap length in seconds of rendered audio.
        public let duration: TimeInterval

        /// Returns clamped, linear audio progress for an incoming render position.
        public func progress(at position: TimeInterval) -> Double {
            guard position.isFinite, duration > 0 else { return 0 }
            return min(1, max(0, (position - startPosition) / duration))
        }
    }

    @ObservationIgnored private let resolver: any StreamResolving
    @ObservationIgnored private let sources: PCMSourceFactory
    @ObservationIgnored private let rendering: Rendering
    @ObservationIgnored private var graph: AudioGraph?
    // Ordering tests supply a graph whose realtime node operations can be held pending.
    @ObservationIgnored var makeGraph: @MainActor (Rendering) throws -> AudioGraph
    @ObservationIgnored private var current: EngineSong? {
        didSet {
            guard current !== oldValue else { return }
            settleSuccessor(isTaken: false)
            if current?.play != oldValue?.play, sourceChange != nil { sourceChange = nil }
        }
    }
    /// The playing song from the source the listener chose, opening while it plays on from the one it has: a service
    /// can take many seconds to answer, and the song was silent for all of them.
    @ObservationIgnored private var successor: EngineSong?
    @ObservationIgnored private var successorTimeout: Task<Void, Never>?
    /// The minute is over, so the source takes over with the audio it has, even without its stems.
    @ObservationIgnored private var successorIsDue = false
    /// Corrections learned after their songs were queued, by song id.
    @ObservationIgnored private var measuredGains: [String: Float] = [:]
    @ObservationIgnored private var gainEases: [String: GainEase] = [:]
    @ObservationIgnored private var next: EngineSong?
    @ObservationIgnored private var outgoing: EngineSong?
    @ObservationIgnored private var transition: Transition? {
        didSet {
            if transition == nil, crossfade != nil { crossfade = nil }
        }
    }
    @ObservationIgnored private var playingRequested = false
    /// Set when audio ran dry mid-song; only then does playback wait for a deeper buffer before resuming.
    /// A seek or a new song starts as soon as half a second is ready.
    @ObservationIgnored private var refillsAfterUnderrun = false
    // Choose a seek's status after feeding, without publishing loading for audio already buffered.
    @ObservationIgnored private var startsNewTimeline = false
    @ObservationIgnored private var servicing = false
    /// When the player last topped up its audio, and how long before that. A long gap in the log means the main thread
    /// was held up, a short one that decoding was slow.
    @ObservationIgnored private var lastServiceAt: ContinuousClock.Instant?
    @ObservationIgnored private var sinceLastService: Duration = .zero
    @ObservationIgnored private var loadingCheckedAt: ContinuousClock.Instant?
    @ObservationIgnored private weak var loadingSong: EngineSong?
    @ObservationIgnored private weak var loadingFeeder: EngineFeeder?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var configurationTask: Task<Void, Never>?
    @ObservationIgnored private var outputVolume: Float = 1
    @ObservationIgnored private var outputVolumeRamp: OutputVolumeRamp?
    @ObservationIgnored private var renderedTime: TimeInterval = 0
    /// When the current song began waiting at its end for audio that never came (`endsStalledSong`).
    @ObservationIgnored private var stalledAtEnd: (song: EngineSong, since: ContinuousClock.Instant)?
    @ObservationIgnored private var timingTimelineID = UUID()
    @ObservationIgnored private var timingPublishedAt: TimeInterval = 0
    @ObservationIgnored private var outputLatency: TimeInterval = 0
    @ObservationIgnored private var openingTask: Task<Void, Never>?
    @ObservationIgnored private var pendingConfigurationChange = false
    @ObservationIgnored private var audioSystemSuspended = false
    @ObservationIgnored private var audioSystemRevision = UUID()
    @ObservationIgnored private var recoverySampleRate: Double?
    @ObservationIgnored private let engineOperations: AudioPlayerNodeExecutor
    @ObservationIgnored private(set) var isMeteringLevels = false

    /// A song on its way from the level it was playing at to its measured one.
    private struct GainEase {
        let from: Float
        let duration: TimeInterval
        let startedAt: ContinuousClock.Instant
        let renderedAt: TimeInterval
    }

    private struct OutputVolumeRamp {
        let initial: Float
        let target: Float
        let duration: TimeInterval
        let startedAt: ContinuousClock.Instant
        let renderedAt: TimeInterval
    }

    private struct Transition {
        let id = UUID()
        let outgoing: EngineSong
        let incoming: EngineSong
        var start: AVAudioFramePosition
        var end: AVAudioFramePosition
        var began = false

        var isCrossfade: Bool { end > start }
    }

    /// Creates a player without opening a stream or starting audio hardware.
    public init(
        resolver: any StreamResolving,
        settings: PlaybackSettings = PlaybackSettings(),
        sources: PCMSourceFactory = .live,
        rendering: Rendering = .realtime
    ) {
        self.resolver = resolver
        self.sources = sources
        self.rendering = rendering
        self.settings = settings.clampedForPlayback
        let operations = AudioPlayerNodeExecutor()
        engineOperations = operations
        let karaokePlayback = KaraokePlayback()
        self.karaokePlayback = karaokePlayback
        makeGraph = {
            try AudioGraph(rendering: $0, nodeExecutor: operations, includesStems: karaokePlayback.isConfigured)
        }
        karaokePlayback.onReady = { [weak self] in
            self?.feedKaraoke()
            self?.service()
        }
    }

    deinit {
        tickTask?.cancel()
        configurationTask?.cancel()
        openingTask?.cancel()
        successorTimeout?.cancel()
    }

    /// Supplies a compiled model URL, and optionally a vocals-only model run beside it; loading begins when karaoke
    /// is enabled or explicitly warmed.
    public func setKaraokeModel(at url: URL?, vocalsAt vocalsURL: URL? = nil, computeUnits: MLComputeUnits = .cpuAndGPU)
    {
        karaokePlayback.configure(url: url, vocalsURL: vocalsURL, computeUnits: computeUnits)
    }

    /// Loads and runs the configured model on a utility worker before karaoke is needed.
    public func warmUpKaraokeModel() { karaokePlayback.warmUp() }

    func useKaraokeSeparator(_ separate: @escaping StemSeparation) { karaokePlayback.useSeparator(separate) }

    var karaokeScheduledRanges: [Range<AVAudioFramePosition>] { karaokePlayback.scheduledRanges }

    func prepareKaraokeForRendering() async throws {
        try await prepareForRendering()
        await karaokePlayback.settle()
        service()
    }

    /// Replaces playback and begins resolving the song. Opening and reading use its decoding thread.
    public func load(_ track: PlayableTrack, next: PlayableTrack?, startAt: TimeInterval = 0, autoplay: Bool = true) {
        clearSongs()
        graph?.stop()
        let start = boundedPosition(startAt, duration: track.duration)
        let song = EngineSong(track: track, startAt: start)
        song.startFrame = 0
        current = song
        self.next = next.map { EngineSong(track: $0) }
        currentTrack = track
        position = start
        duration = song.duration
        playingRequested = autoplay
        status = .loading
        timingTimelineID = UUID()
        updateTimingAnchor(force: true)
        resolve(song)
        watchOpening(song)
        startTicking()
        service()
    }

    /// Replaces the following song, including audio scheduled for a transition that has not begun.
    public func setNext(_ track: PlayableTrack?) {
        service()
        if next?.track == track { return }
        if let next, !next.chunks.isEmpty || transition != nil {
            logGlitch(
                "next-replaced",
                "was=\(next.track.id) now=\(track?.id ?? "none") sameSong=\(next.track.id == track?.id)")
        }
        discardPendingTransition(reason: "next-replaced")
        next?.cancel()
        next = track.map { EngineSong(track: $0) }
        service()
    }

    /// Starts or resumes the current song.
    public func play() {
        guard current != nil else { return }
        playingRequested = true
        service()
    }

    /// Pauses without discarding decoded or scheduled audio.
    public func pause() {
        playingRequested = false
        if !audioSystemSuspended {
            graph?.pause()
            updatePosition(force: true)
        }
        if current != nil { status = .paused }
        updateTimingAnchor(force: true)
    }

    /// Freezes the song's exact position while the system owns audio, retaining its decoded source.
    public func suspendForInterruption() {
        pause()
        openingTask?.cancel()
        openingTask = nil
        audioSystemRevision = UUID()
        recoverySampleRate = recoverySampleRate ?? graph?.format.sampleRate
        audioSystemSuspended = true
        if current != nil { status = .paused }
        updateTimingAnchor(force: true)
    }

    /// Rebuilds schedules and warms a stopped engine without starting the song or resolving its source again.
    public func prepareForPlayback() async throws {
        guard audioSystemSuspended, let suspended = current else { return }
        playingRequested = false
        let revision = UUID()
        audioSystemRevision = revision
        let suspendedAt = position
        if graph != nil {
            rebaseScheduledAudio(reason: "interruption", stoppingGraph: true)
            configurationTask?.cancel()
            configurationTask = nil
            graph = nil
        }
        let prepared: AudioGraph
        do {
            prepared = try makeGraph(rendering)
        } catch { throw AudioSystemError(error) }
        do {
            if !rendering.isOffline { try await engineOperations.prepareForPlayback(prepared.engine) }
        } catch {
            prepared.stop()
            throw AudioSystemError(error)
        }
        // A seek or a skip meanwhile gave the engine another start or another song; the graph fits that one as well.
        guard !Task.isCancelled, revision == audioSystemRevision, let song = current else {
            prepared.stop()
            throw CancellationError()
        }
        let seconds = song === suspended ? suspendedAt : position
        let sourceNeedsRecovery = song.snapshot.failure.map { playbackErrorCategory(for: $0) == .audioSystem } ?? false
        if recoverySampleRate.map({ $0 != prepared.format.sampleRate }) == true || sourceNeedsRecovery {
            replaceCurrent(song, at: seconds, rebuildGraph: true)
        }
        installGraph(prepared)
        recoverySampleRate = nil
        audioSystemSuspended = false
        pendingConfigurationChange = false
        refillsAfterUnderrun = false
        if let current { watchOpening(current) }
        service()
    }

    #if DEBUG && os(iOS)
    /// Stops hardware for an interruption probe without changing the song or its stored position.
    public func debugStopAudioEngine() async {
        suspendForInterruption()
        if let graph { await engineOperations.stopForInterruption(graph.engine) }
    }
    #endif

    /// Toggles the requested play/pause state, including while buffering.
    public func togglePlayPause() {
        if playingRequested { pause() } else { play() }
    }

    /// Releases songs and downloads and returns the player to idle.
    public func stop() {
        clearSongs()
        tickTask?.cancel()
        tickTask = nil
        graph?.stop()
        playingRequested = false
        currentTrack = nil
        position = 0
        duration = nil
        status = .idle
        timingTimelineID = UUID()
        timingAnchor = PlaybackTimingAnchor(
            hostTime: PlaybackTimingAnchor.currentHostTime, outputLatency: heardDelay, timelineID: timingTimelineID
        )
    }

    /// How long after a frame leaves its deck it is heard.
    private var heardDelay: TimeInterval { outputLatency + (graph?.limiterDelay ?? 0) }

    /// Updates the route's reported output latency, without capping AirPlay latency.
    public func setOutputLatency(_ seconds: TimeInterval) {
        let latency = seconds.isFinite ? max(0, seconds) : 0
        guard outputLatency != latency else { return }
        outputLatency = latency
        levelMeter.setOutputLatency(latency)
        updateTimingAnchor(force: true)
    }

    /// Measures each song's levels from its queued audio, for `levelsAhead(at:lead:)`.
    @ObservationIgnored public var measuresLevelsAhead = false

    /// The levels heard at a host time, from audio measured while it was queued, or nil when that moment wasn't
    /// measured (measuring is off, or was turned on a moment ago), so the caller can use the tap.
    /// The position is the lyrics' own: the song's rendered position less the route's output latency.
    /// - Parameter lead: Shows each moment this much early, so a swell that takes time to rise peaks on the beat.
    public func levelsAhead(at hostTime: TimeInterval, lead: TimeInterval = 0) -> AudioLevels? {
        guard measuresLevelsAhead, let song = current else { return nil }
        let anchor = timingAnchor
        let position = anchor.position(at: hostTime) - anchor.outputLatency + lead
        guard let levels = song.levelsAhead.levels(at: position) else { return nil }
        guard anchor.rate == 0 else { return levels }
        // Paused or buffering: the levels fall away, as the tap's do when measuring stops.
        let presence = Float(exp(-max(0, hostTime - anchor.hostTime) / AudioLevels.fadeTime))
        return AudioLevels(
            loudness: levels.loudness * presence, bass: levels.bass * presence, pulse: levels.pulse * presence)
    }

    /// Taps the heard mix for `levelMeter` while enabled; offline rendering never measures.
    /// Off, the tap is removed and the levels fade to zero.
    public func setLevelMetering(_ enabled: Bool) {
        guard isMeteringLevels != enabled else { return }
        isMeteringLevels = enabled
        graph?.meterLevels(enabled ? levelMeter : nil)
        if !enabled { levelMeter.fadeOut(at: PlaybackTimingAnchor.currentHostTime) }
    }

    /// Whether the current graph has a level tap installed.
    var isMeasuringLevels: Bool { graph?.isMeteringLevels == true }

    /// Seeks in the original song's timeline, cancelling any overlap while retaining the next preload.
    public func seek(to seconds: TimeInterval) {
        guard let song = current else { return }
        move(song, to: boundedPosition(seconds, duration: song.duration))
        service()
    }

    /// Goes on from another place in the song, with the source that is opening for it, if there is one.
    private func move(_ song: EngineSong, to seconds: TimeInterval) {
        let opening = successor
        successor = nil
        replaceCurrent(song, at: seconds, rebuildGraph: false)
        if let opening { openSuccessor(movedFrom: opening, at: seconds) }
    }

    /// Another file stands for the song from now on, so nothing made from the old one is used again.
    public func recordingChanged(ofTrackID id: String) { karaokePlayback.recordingChanged(ofTrackID: id) }

    /// The server has another file for the song than the copy it is playing from: it goes on from the server's, within
    /// the same play, and one that has only just begun begins again.
    public func playServersFile(ofTrackID id: String) {
        guard let song = current, song.track.id == id, playsCopyThatCanGo(song) else { return }
        openAgain(song)
    }

    /// The listener chose where the song comes from: it goes on from there, within the same play, whether it was
    /// streaming or playing from a copy on this iPhone. What is heard plays on until the chosen source has audio.
    public func openAgain(trackID id: String) {
        guard let song = current, song.track.id == id, resolver is any LocalCopyDiscarding else { return }
        guard let graph, !audioSystemSuspended, song.failure == nil, song.startFrame != nil,
            song.scheduledThrough > song.played(at: graph.frame)
        else {
            openAgain(song)
            sourceChange = nil
            return
        }
        openSuccessor(of: song, at: song.position(at: graph.frame, rate: graph.format.sampleRate))
        service()
    }

    private func openSuccessor(of song: EngineSong, at seconds: TimeInterval) {
        // One chosen after another takes its place, with nothing to settle in between.
        successor?.cancel()
        let opening = EngineSong(track: song.track, startAt: seconds, play: song.play)
        opening.standIn = StreamStandIn()
        opening.waitingStems = "\(song.track.id) \(UUID().uuidString)"
        opening.albumGain = song.albumGain
        opening.didResolveAlbumGain = song.didResolveAlbumGain
        opening.isChosenSource = true
        opening.retriedLocalCopy = true
        waitForSuccessor(opening)
    }

    /// A seek takes the source that is still opening along, instead of asking the server for it once more.
    private func openSuccessor(movedFrom opening: EngineSong, at seconds: TimeInterval) {
        guard let feeder = opening.feeder else {
            opening.cancel()
            if let current { openSuccessor(of: current, at: seconds) }
            return
        }
        let moved = EngineSong(track: opening.track, startAt: seconds, play: opening.play)
        moved.standIn = opening.standIn
        moved.waitingStems = opening.waitingStems
        moved.albumGain = opening.albumGain
        moved.didResolveAlbumGain = opening.didResolveAlbumGain
        moved.stream = opening.stream
        moved.isChosenSource = true
        moved.retriedLocalCopy = true
        opening.feeder = nil
        feeder.seek(to: seconds)
        moved.feeder = feeder
        opening.cancel()
        waitForSuccessor(moved)
    }

    private func waitForSuccessor(_ opening: EngineSong) {
        opening.startFrame = graph?.frame ?? 0
        successor = opening
        sourceChange = .opening
        successorIsDue = false
        successorTimeout?.cancel()
        successorTimeout = Task { [weak self, weak opening] in
            do { try await Task.sleep(for: Self.successorPatience) } catch { return }
            guard let self, let opening, self.successor === opening else { return }
            guard self.graph.map({ !Self.hasAudio(opening, on: $0) }) ?? true else {
                // Only its stems are late, as when the CPU splits both sources. The song holds for them after the change.
                self.successorIsDue = true
                self.service()
                return
            }
            self.logGlitch("source-given-up", "of=\(opening.track.id) reason=no-audio")
            self.settleSuccessor(isTaken: false)
        }
    }

    private static let successorPatience: Duration = .seconds(StreamStandIn.patience)
    /// How much of the chosen source is ready before the song goes over to it, in seconds.
    private static let successorReserve: TimeInterval = 2

    private static func hasAudio(_ opening: EngineSong, on graph: AudioGraph) -> Bool {
        let ready = opening.snapshot.generated - opening.played(at: graph.frame)
        return opening.snapshot.ended ? ready > 0 : Double(ready) >= successorReserve * graph.format.sampleRate
    }

    /// Ends the wait for the chosen source: the song goes on from it, or keeps the one it has. Returns that source,
    /// which is the caller's to play or to cancel.
    @discardableResult
    private func settleSuccessor(isTaken: Bool) -> EngineSong? {
        guard let settled = successor else { return nil }
        successorTimeout?.cancel()
        successorTimeout = nil
        successor = nil
        settled.standIn?.end(isReplaced: isTaken)
        if !isTaken { settled.cancel() }
        sourceChange = isTaken ? .changed : .failed
        (resolver as? any LocalCopyDiscarding)?.chosenSourceSettled(for: settled.track, isTaken: isTaken)
        return settled
    }

    /// Feeds the source that is opening, and lets the song go on from it once two seconds of it are ready. Returns true
    /// when it has.
    private func advanceSuccessor(of song: EngineSong, on graph: AudioGraph) -> Bool {
        guard let successor else { return false }
        let now = graph.frame
        resolve(successor)
        feed(successor, at: now)
        if let error = successor.failure {
            // What plays goes on: it is the same song, only not from where the listener wanted it.
            let cause = error as NSError
            logGlitch("source-failed", "of=\(successor.track.id) error=\(cause.domain) \(cause.code)")
            settleSuccessor(isTaken: false)
            return false
        }
        successor.discardPlayed(at: now)
        // The old source gave out: then there is nothing to wait for.
        let isNeeded = song.failure.map { !holdsFailure(of: song, error: $0, at: now) } ?? false
        // With karaoke on, the song keeps its stems until those of the new source can go on from the same place.
        let isReady =
            Self.hasAudio(successor, on: graph)
            && (successorIsDue || !karaokePlayback.isSplitting
                || karaokePlayback.hasSplit(successor, graph: graph, at: now, seconds: Self.successorReserve))
        guard isNeeded || isReady, outgoing == nil, transition?.began != true else { return false }
        logGlitch("source-changed", "of=\(successor.track.id) ready=\(isReady)")
        // Taken out first, or the change of songs would end it.
        settleSuccessor(isTaken: true)
        transition?.incoming.startFrame = nil
        transition = nil
        successor.deck = song.deck
        current = successor
        duration = successor.duration
        let joins = karaokePlayback.isJoining(song)
        rebaseScheduledAudio(reason: "source-changed")
        karaokePlayback.sourceChanged(to: successor, joins: joins)
        song.cancel()
        watchOpening(successor)
        return true
    }

    private func openAgain(_ song: EngineSong) {
        let start = position - song.basePosition < 3 ? song.basePosition : position
        replaceCurrent(song, at: start, rebuildGraph: false, discardingCopy: true)
        service()
    }

    /// Cuts directly to the next song, or finishes the queue when there is no next song.
    public func skipToNext() {
        let song = current
        let target = next
        service()
        // Servicing a pending failure can already promote the intended occurrence.
        guard let song, current === song else { return }
        guard let target else {
            finish(error: nil)
            return
        }
        cut(to: target, notifying: true)
        service()
    }

    /// Plays the current song to its last sample and hands over to the next one only then, with no overlap and
    /// nothing of it queued: a pause in `onAdvance` lands exactly between the two songs. An overlap under way
    /// finishes. Used by a sleep timer that ends with the song.
    public var holdsNextSong = false {
        didSet {
            guard holdsNextSong != oldValue else { return }
            if holdsNextSong { discardPendingTransition(reason: "next-held") }
            service()
        }
    }

    /// Applies EQ and available normalization gains, resolving missing album gains asynchronously.
    /// An overlap already in progress keeps its duration.
    public func apply(_ settings: PlaybackSettings) {
        service()
        let value = settings.clampedForPlayback
        let transitionChanged =
            self.settings.crossfadeSeconds != value.crossfadeSeconds
            || self.settings.crossfadeInsideAlbums != value.crossfadeInsideAlbums
        self.settings = value
        graph?.apply(equalizer: value.equalizer)
        if transitionChanged { discardPendingTransition(reason: "crossfade-setting") }
        service()
    }

    /// A song's measured loudness, arriving after the song was queued or had begun: allstarr measures a streamed
    /// song once it holds the whole file, usually seconds into the first play. A song that is playing eases to it;
    /// one still to come starts at it.
    public func setMeasuredGain(_ gain: Float, forTrackID id: String, easingOver duration: TimeInterval = 1.5) {
        guard gain.isFinite, measuredGains[id] != gain else { return }
        service()
        let audible = [current, transition?.outgoing, transition?.incoming].compactMap { $0 }
            .first { $0.track.id == id }
        let before = audible.map { gainDecibels(for: $0) }
        // A long session's worth; the oldest knowledge is the first to be asked for again anyway.
        if measuredGains.count >= 512, measuredGains[id] == nil { measuredGains.removeAll(keepingCapacity: true) }
        measuredGains[id] = gain
        if let audible, let before, duration > 0, before != gainDecibels(for: audible, eased: false) {
            gainEases[id] = GainEase(
                from: before, duration: duration, startedAt: ContinuousClock.now, renderedAt: renderedTime
            )
        }
        service()
    }

    /// Sets the main mixer's gain in 0...1, optionally ramping over seconds of wall time or offline audio.
    public func setOutputVolume(_ volume: Float, rampDuration: TimeInterval = 0) {
        updateOutputVolume()
        let target = volume.isFinite ? min(1, max(0, volume)) : 1
        let duration = rampDuration.isFinite ? max(0, rampDuration) : 0
        if duration > 0, target != outputVolume {
            outputVolumeRamp = OutputVolumeRamp(
                initial: outputVolume, target: target, duration: duration,
                startedAt: ContinuousClock.now, renderedAt: renderedTime
            )
        } else {
            outputVolumeRamp = nil
            outputVolume = target
            graph?.setOutputVolume(target)
        }
        // A ramp may begin while the normal 100 ms transport tick is sleeping.
        tickTask?.cancel()
        tickTask = nil
        if current != nil || outputVolumeRamp != nil { startTicking() }
    }

    /// Renders exactly this many stereo frames in offline mode, feeding and firing callbacks synchronously.
    /// Stream resolution is asynchronous; resolve pending songs before the first render.
    public func render(frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer {
        guard rendering.isOffline else { throw AudioEngineFailure.offlineOnly }
        let graph = try obtainGraph()
        guard let output = AVAudioPCMBuffer(pcmFormat: graph.format, frameCapacity: max(1, frames)),
            let channels = output.floatChannelData
        else { throw AudioEngineFailure.allocation }
        output.frameLength = frames
        for channel in 0..<2 { channels[channel].initialize(repeating: 0, count: Int(frames)) }
        var written: AVAudioFrameCount = 0
        while written < frames {
            service()
            if let current, current.resolving, current.feeder == nil { throw AudioEngineFailure.sourceNotReady }
            guard playingRequested, status == .playing, self.graph === graph else { break }
            let now = graph.frame
            var count = min(frames - written, AVAudioFrameCount(max(1, min(4_096, Int(graph.format.sampleRate / 100)))))
            for boundary in upcomingBoundaries(after: now) {
                count = min(count, AVAudioFrameCount(min(AVAudioFramePosition(count), boundary - now)))
            }
            updateVolumes(at: Double(now) + Double(count) / 2)
            updateOutputVolume(renderingAhead: Double(count) / (2 * graph.format.sampleRate))
            let slice = try graph.render(frames: count)
            guard let source = slice.floatChannelData else { throw AudioEngineFailure.render }
            for channel in 0..<2 {
                channels[channel].advanced(by: Int(written)).update(from: source[channel], count: Int(count))
            }
            written += count
            renderedTime += Double(count) / graph.format.sampleRate
            service()
        }
        return output
    }

    /// Lets offline tests settle the asynchronous resolver before synchronous feeding begins.
    internal func prepareForRendering() async throws {
        guard rendering.isOffline else { throw AudioEngineFailure.offlineOnly }
        _ = try obtainGraph()
        while true {
            service()
            let opening = [current, successor, next, outgoing].compactMap { $0 }.filter(\.resolving)
            let pending = opening.compactMap(\.resolution)
            if pending.isEmpty { return }
            for task in pending { await task.value }
        }
    }

    private func obtainGraph() throws -> AudioGraph {
        if let graph { return graph }
        let graph: AudioGraph
        do { graph = try makeGraph(rendering) } catch { throw AudioSystemError(error) }
        installGraph(graph)
        return graph
    }

    private func installGraph(_ graph: AudioGraph) {
        graph.onTransportChange = { [weak self, weak graph] in
            guard let self, let graph, self.graph === graph else { return }
            if let error = graph.startFailure, let song = self.current {
                self.reportFailure(of: song, error: AudioSystemError(error))
            } else {
                self.updatePosition(force: true)
                self.updateTimingAnchor(force: !graph.playing && self.timingAnchor.position != self.position)
            }
        }
        graph.apply(equalizer: settings.equalizer)
        graph.setKaraoke(karaokePlayback.state == .failed ? nil : karaokeSettings)
        updateOutputVolume()
        graph.setOutputVolume(outputVolume)
        if isMeteringLevels { graph.meterLevels(levelMeter) }
        self.graph = graph
        if !rendering.isOffline { observeConfiguration(of: graph) }
    }

    private func resolve(_ song: EngineSong) {
        let gainResolver = resolver as? any AlbumGainResolving
        let needsAlbumGain =
            settings.normalization == .album && song.albumGain == nil
            && !song.didResolveAlbumGain && song.track.albumId?.isEmpty == false && gainResolver != nil
        guard song.stream == nil || needsAlbumGain, !song.resolving, song.failure == nil else { return }
        song.resolving = true
        let resolver = resolver
        let track = song.track
        let existingStream = song.stream
        let copies = resolver as? any LocalCopyDiscarding
        let discarding = song.discardsLocalCopy ? copies : nil
        let choosing = song.isChosenSource ? copies : nil
        song.discardsLocalCopy = false
        song.resolution = Task { [weak self, weak song] in
            do {
                let stream: StreamSource
                if let existingStream {
                    stream = existingStream
                } else if let choosing {
                    // A song skipped at once keeps its copies.
                    try Task.checkCancellation()
                    stream = try await choosing.chosenSource(for: track)
                } else {
                    // The copy on this iPhone goes first, so the song streams.
                    await discarding?.discardLocalCopy(of: track)
                    stream = try await resolver.source(for: track)
                }
                let albumGain: Float?
                if needsAlbumGain {
                    albumGain = try? await gainResolver?.albumGain(for: track)
                } else {
                    albumGain = nil
                }
                guard !Task.isCancelled, let song else { return }
                song.stream = stream
                if needsAlbumGain {
                    song.albumGain = albumGain
                    song.didResolveAlbumGain = true
                }
                song.resolving = false
                song.resolution = nil
            } catch {
                guard !Task.isCancelled, let song else { return }
                song.failure = error
                song.resolving = false
                song.resolution = nil
            }
            if self?.rendering.isOffline == false { self?.service() }
        }
    }

    private func feed(_ song: EngineSong, at frame: AVAudioFramePosition, preloading: Bool = false) {
        guard let graph, song.failure == nil, !song.resolving else { return }
        if song.feeder == nil, let stream = song.stream {
            let track = song.track
            let factory = sources
            let standIn = song.standIn
            song.feeder = EngineFeeder(
                stream: stream, startTime: song.basePosition, format: graph.format,
                factory: PCMSourceFactory { source, startTime in
                    try StreamCache.withPlaybackContext(track: track, standIn: standIn) {
                        try factory.open(source, startTime)
                    }
                }, offline: rendering.isOffline
            )
        }
        guard let feeder = song.feeder else { return }
        // With karaoke on, a preload covers one full Demucs segment (7.8 s), so the next song starts cancelled, and the
        // current song decodes up to four minutes ahead so the separator splits a whole song early;
        // seeks then play from its stem cache.
        let played = song.played(at: frame)
        let rate = graph.format.sampleRate
        let seconds: TimeInterval =
            karaokeSettings == nil
            ? (preloading ? 6 : Self.reserve(afterPlaying: Double(played) / rate)) : (preloading ? 9 : 240)
        feeder.request(through: played + AVAudioFramePosition(rate * seconds))
        if rendering.isOffline { feeder.fillSynchronously() }
        song.refresh()
        karaokePlayback.feed(song, graph: graph, at: frame)
        if current === song, song.snapshot.generated > 0 {
            openingTask?.cancel()
            openingTask = nil
        }
    }

    /// How many seconds of audio to keep ready. The main thread tops it up, and on a hot phone or in the background
    /// that can wait several seconds: with 6 s ready a song on the phone went silent. It grows as the song plays, so
    /// skipping through songs decodes no more than before.
    nonisolated static func reserve(afterPlaying seconds: TimeInterval) -> TimeInterval {
        min(20, 6 + max(0, seconds))
    }

    private func feedKaraoke() {
        guard !audioSystemSuspended, let graph else { return }
        graph.setKaraoke(karaokePlayback.state == .failed ? nil : karaokeSettings)
        let now = graph.frame
        karaokePlayback.retainSongs([current, successor, outgoing, next].compactMap { $0 })
        if let current { feed(current, at: now) }
        if let outgoing { feed(outgoing, at: now) }
        if let current, shouldPreload(current, at: now), let next {
            feed(next, at: now, preloading: transition?.began != true)
        }
        karaokePlayback.updateAhead(current, graph: graph, at: now)
    }

    private func service() {
        guard !servicing else { return }
        let started = ContinuousClock.now
        sinceLastService = lastServiceAt.map { $0.duration(to: started) } ?? .zero
        lastServiceAt = started
        guard !audioSystemSuspended else {
            updateLoading()
            return
        }
        updateOutputVolume()
        guard current != nil else {
            updateLoading()
            if outputVolumeRamp == nil {
                tickTask?.cancel()
                tickTask = nil
            }
            return
        }
        servicing = true
        defer {
            servicing = false
            updateTimingAnchor()
            updateLoading()
        }
        for _ in 0..<8 {
            guard !audioSystemSuspended, let song = current else { return }
            let graph: AudioGraph
            do { graph = try obtainGraph() } catch {
                reportFailure(of: song, error: error)
                continue
            }
            let now = graph.frame
            karaokePlayback.retainSongs([current, successor, outgoing, next].compactMap { $0 })
            karaokePlayback.updateAhead(current, graph: graph, at: now)
            resolve(song)
            feed(song, at: now)
            if pendingConfigurationChange, song.snapshot.generated > 0 {
                handleConfigurationChange()
                continue
            }
            if let outgoing {
                resolve(outgoing)
                feed(outgoing, at: now)
            }
            if shouldPreload(song, at: now), let next {
                resolve(next)
                feed(next, at: now, preloading: transition?.began != true)
            }
            if advanceSuccessor(of: song, on: graph) { continue }
            if let next, retriesFailedPreload(next) { continue }
            if let outgoing, let error = outgoing.failure, !outgoing.reportedFailure {
                outgoing.reportedFailure = true
                onError?(outgoing.track, error)
                guard current === song else { continue }
                outgoing.cancel()
                self.outgoing = nil
                transition = nil
                rebaseScheduledAudio(reason: "outgoing-failed")
                continue
            }
            if let error = song.failure, !holdsFailure(of: song, error: error, at: now) {
                reportFailure(of: song, error: error)
                continue
            }
            if let transition, !transition.began, now < transition.start {
                let changedEnd =
                    transition.isCrossfade && transition.outgoing.endFrame.map({ $0 != transition.end }) == true
                if transition.incoming.failure != nil || changedEnd {
                    discardPendingTransition(reason: changedEnd ? "end-moved" : "next-failed")
                    continue
                }
            }
            do {
                try schedule(song, at: now)
                if let outgoing { try schedule(outgoing, at: now) }
                planTransition(at: now)
                if let transition, !transition.began { try schedule(transition.incoming, at: now) }
            } catch {
                song.failure = error
                continue
            }
            if advanceTransition(at: now) { continue }
            if let end = song.endFrame, now >= end {
                if let gap = song.unreadable {
                    logGlitch(
                        "unreadable",
                        "of=\(song.track.id) from=\(String(format: "%.2f", gap.start)) to=\(String(format: "%.2f", gap.end))"
                    )
                    onUnreadable?(song.track, gap)
                    guard current === song else { continue }
                    move(song, to: gap.end)
                    continue
                }
                // A song that ends having played almost none of its known length (an empty or broken file) failed:
                // it shows as "Couldn't play" with the player's retries, instead of skipping silently.
                if song.isEmptyAtEnd(rate: graph.format.sampleRate) {
                    reportFailure(of: song, error: AudioEngineFailure.emptyAudio)
                    continue
                }
                if let next {
                    if let error = next.failure {
                        current = next
                        self.next = nil
                        song.cancel()
                        outgoing?.cancel()
                        outgoing = nil
                        transition = nil
                        currentTrack = next.track
                        position = 0
                        duration = next.duration
                        reportFailure(of: next, error: error)
                        continue
                    }
                    if next.scheduledThrough > 0, next.startFrame != nil {
                        promote(next, at: now, crossfading: false)
                        continue
                    }
                    if !next.chunks.isEmpty {
                        next.startFrame = now
                        next.deck = song.deck
                        promote(next, at: now, crossfading: false)
                        continue
                    }
                    guard isHeard(through: end, at: now, on: graph) else { return }
                    // This song has played to its end but the next has no audio yet (a slow server): move on
                    // to it as a skip does, so it shows as loading instead of this song sitting at its end.
                    cut(to: next, notifying: true)
                    continue
                }
                guard isHeard(through: end, at: now, on: graph) else { return }
                finish(error: nil)
                return
            }
            updatePosition()
            updateVolumes(at: Double(now))
            updateTransport(at: now)
            if endsStalledSong(song) { continue }
            song.discardPlayed(at: now)
            outgoing?.discardPlayed(at: now)
            karaokePlayback.updateAhead(current, graph: graph, at: now)
            return
        }
    }

    /// Whether the audio up to `end` has left the limiter. Stopping the graph earlier cuts off a song's last moment. One
    /// that ran dry before its end was known is stopped already, and nothing more comes out.
    private func isHeard(
        through end: AVAudioFramePosition, at frame: AVAudioFramePosition, on graph: AudioGraph
    ) -> Bool {
        !graph.playing || Double(frame - end) >= graph.limiterDelay * graph.format.sampleRate
    }

    /// Preloading starts 30 seconds before the change, and a slow server can time it out well before the change
    /// comes; that failure was then reported at the change, though the server may well answer by then. A next song
    /// that fails on the connection or the server starts over once, so its error is reported only if that fails too.
    private func retriesFailedPreload(_ failed: EngineSong) -> Bool {
        guard let failure = failed.failure, !failed.retriedPreload, !failed.reportedFailure else { return false }
        let error = (failure as? any StreamFailureWrapping)?.underlying ?? failure
        guard isPassingStreamFailure(error) else { return false }
        // A URL error's own text holds the stream's address, sign-in and all.
        logGlitch(
            "next-retried", "of=\(failed.track.id) error=\((error as NSError).domain) \((error as NSError).code)")
        if transition?.incoming === failed { discardPendingTransition(reason: "next-retried") }
        let replacement = EngineSong(track: failed.track)
        replacement.albumGain = failed.albumGain
        replacement.didResolveAlbumGain = failed.didResolveAlbumGain
        replacement.retriedPreload = true
        failed.cancel()
        next = replacement
        return true
    }

    /// A failure of the connection or a busy server, which a later request can get past; not the song's own.
    private func isPassingStreamFailure(_ error: any Error) -> Bool {
        func passing(status: Int) -> Bool { status == 408 || status == 429 || (500...599).contains(status) }
        switch error {
        case let failure as ProgressiveDecoder.Failure:
            switch failure {
            case .network, .timedOut: return true
            case .httpStatus(let status): return passing(status: status)
            default: return false
            }
        case let failure as StreamCache.Failure:
            switch failure {
            case .network: return true
            case .httpStatus(let status): return passing(status: status)
            default: return false
            }
        default:
            return NetworkRetryPolicy.isTransient(error)
        }
    }

    /// The decoder reads seconds ahead, so a stream that fails has audio still to play. Like an end of stream, its
    /// failure waits until that audio has played instead of cutting it off. Only the audio system's own errors stop
    /// playback at once, since they mean the output itself has to be prepared again.
    private func holdsFailure(of song: EngineSong, error: any Error, at frame: AVAudioFramePosition) -> Bool {
        guard !song.reportedFailure, song.startFrame != nil, playbackErrorCategory(for: error) != .audioSystem else {
            return false
        }
        // Audio decoded just before the failure may not have been taken yet; feeding stops once a song has failed.
        song.refresh()
        let played = song.played(at: frame)
        return song.chunks.contains { $0.end > played }
    }

    private func shouldPreload(_ song: EngineSong, at frame: AVAudioFramePosition) -> Bool {
        guard let graph else { return false }
        guard let duration = song.duration else { return true }
        return duration - song.position(at: frame, rate: graph.format.sampleRate) <= 30
    }

    private func schedule(_ song: EngineSong, at frame: AVAudioFramePosition) throws {
        guard let graph, let start = song.startFrame, let feeder = song.feeder else { return }
        let played = song.played(at: frame)
        // As much as is decoded ahead (`reserve`): only what is queued here plays on while the main thread is held up.
        // Karaoke's stems are queued by a schedule of their own, and the song's own audio stays level with them.
        let rate = graph.format.sampleRate
        let seconds = karaokeSettings == nil ? Self.reserve(afterPlaying: Double(played) / rate) : 6
        let horizon = frame + AVAudioFramePosition(rate * seconds)
        for chunk in song.chunks {
            let offset = max(chunk.offset, max(song.scheduledThrough, played))
            guard offset < chunk.end else { continue }
            if start + offset >= horizon { break }
            let buffer = try engineBufferSlice(
                chunk.buffer, offset: AVAudioFrameCount(offset - chunk.offset),
                count: AVAudioFrameCount(chunk.end - offset)
            )
            graph.schedule(buffer, on: song.deck, at: start + offset, feeder: feeder)
            song.scheduledThrough = chunk.end
        }
        if measuresLevelsAhead { try measureAhead(song, from: played, rate: rate) }
        karaokePlayback.schedule(song, graph: graph, at: frame)
    }

    /// Measures what is queued and wasn't measured yet. Turned on in the middle of a song it finds up to twenty
    /// seconds of that, so each turn takes a few of them.
    private func measureAhead(_ song: EngineSong, from played: AVAudioFramePosition, rate: Double) throws {
        var left = AVAudioFramePosition(rate * 4)
        for chunk in song.chunks where chunk.offset < song.scheduledThrough {
            let offset = max(chunk.offset, max(song.measuredThrough, played))
            guard offset < chunk.end else { continue }
            guard left > 0 else { return }
            let buffer = try engineBufferSlice(
                chunk.buffer, offset: AVAudioFrameCount(offset - chunk.offset),
                count: AVAudioFrameCount(chunk.end - offset)
            )
            song.levelsAhead.receive(buffer, at: song.basePosition + Double(offset) / rate)
            song.measuredThrough = chunk.end
            left -= chunk.end - offset
        }
    }

    private func planTransition(at frame: AVAudioFramePosition) {
        guard !holdsNextSong, transition == nil, outgoing == nil, let graph, let song = current, let next,
            song.unreadable == nil, next.failure == nil, !next.chunks.isEmpty,
            let end = song.transitionEndFrame(rate: graph.format.sampleRate)
        else { return }
        let rate = graph.format.sampleRate
        let seconds = settings.crossfadeSeconds
        let sameAlbum = song.track.albumId != nil && song.track.albumId == next.track.albumId
        let canFade =
            seconds > 0 && (settings.crossfadeInsideAlbums || !sameAlbum)
            && (song.duration ?? 0) >= 2 * seconds && (next.duration ?? 0) >= 2 * seconds
        let fadeFrames = AVAudioFramePosition((seconds * rate).rounded())
        let start = end - fadeFrames
        if canFade, start >= frame {
            next.deck = 1 - song.deck
            next.startFrame = start
            transition = Transition(outgoing: song, incoming: next, start: start, end: end)
        } else if song.snapshot.ended, song.scheduledThrough >= song.snapshot.generated {
            next.deck = song.deck
            next.startFrame = max(frame, end)
            transition = Transition(outgoing: song, incoming: next, start: max(frame, end), end: max(frame, end))
        }
    }

    @discardableResult
    private func advanceTransition(at frame: AVAudioFramePosition) -> Bool {
        guard var transition else { return false }
        if !transition.began, frame >= transition.start, transition.incoming.scheduledThrough > 0 {
            if transition.isCrossfade {
                transition.began = true
                self.transition = transition
                crossfade = Crossfade(
                    id: transition.id, nextTrackID: transition.incoming.track.id,
                    startPosition: transition.incoming.basePosition,
                    duration: Double(transition.end - transition.start) / (graph?.format.sampleRate ?? 44_100)
                )
                promote(transition.incoming, at: frame, crossfading: true)
            } else {
                promote(transition.incoming, at: frame, crossfading: false)
            }
            return true
        }
        if transition.began, frame >= transition.end {
            outgoing?.cancel()
            outgoing = nil
            self.transition = nil
        }
        return false
    }

    private func promote(_ song: EngineSong, at frame: AVAudioFramePosition, crossfading: Bool) {
        let previous = current
        lastEndPosition = previous?.position(at: frame, rate: graph?.format.sampleRate ?? 44_100)
        if crossfading {
            outgoing = previous
        } else {
            previous?.cancel()
            outgoing?.cancel()
            outgoing = nil
            transition = nil
        }
        current = song
        watchOpening(song)
        if next === song { next = nil }
        currentTrack = song.track
        duration = song.duration
        position = song.position(at: frame, rate: graph?.format.sampleRate ?? 44_100)
        timingTimelineID = UUID()
        updateTimingAnchor(force: true)
        onAdvance?(song.track)
    }

    private func cut(to song: EngineSong, notifying: Bool) {
        lastEndPosition = position
        current?.cancel()
        outgoing?.cancel()
        outgoing = nil
        transition = nil
        karaokePlayback.cancelStreams(clearReservations: true)
        graph?.flush()
        if next === song { next = nil }
        current = song
        watchOpening(song)
        song.deck = 0
        song.startFrame = 0
        song.clearSchedule(at: 0)
        currentTrack = song.track
        position = song.basePosition
        duration = song.duration
        startsNewTimeline = true
        refillsAfterUnderrun = false
        if song.chunks.isEmpty { status = .loading }
        timingTimelineID = UUID()
        updateTimingAnchor(force: true)
        resolve(song)
        if notifying { onAdvance?(song.track) }
    }

    /// A song whose stream never reports its end (its connection left open after the last byte) would sit at its
    /// last second forever. Once it has played to within a second of its known length and nothing more arrives
    /// for two seconds, it ends as if the stream had: the next song plays, or the queue finishes.
    private func endsStalledSong(_ song: EngineSong) -> Bool {
        guard status == .buffering, playingRequested, outgoing == nil, transition == nil,
            let length = song.duration, length.isFinite, length > 1, position >= length - 1
        else {
            if stalledAtEnd?.song === song { stalledAtEnd = nil }
            return false
        }
        let now = ContinuousClock.now
        guard let stalled = stalledAtEnd, stalled.song === song else {
            stalledAtEnd = (song, now)
            return false
        }
        guard stalled.since.duration(to: now) >= .seconds(2) else { return false }
        stalledAtEnd = nil
        if let next { cut(to: next, notifying: true) } else { finish(error: nil) }
        return true
    }

    private func updateTransport(at frame: AVAudioFramePosition) {
        guard let graph, let song = current else { return }
        let starting = startsNewTimeline
        startsNewTimeline = false
        let available = max(0, song.scheduledThrough - song.played(at: frame))
        if starting || status == .loading { refillsAfterUnderrun = false }
        if !playingRequested {
            graph.pause()
            status = available > 0 ? .paused : .loading
            return
        }
        guard available > 0 else {
            if status == .playing, !starting {
                refillsAfterUnderrun = true
                noteUnderrun(of: song)
                logRanDry(song, reason: "empty", at: frame)
            }
            graph.pause()
            status = starting ? .loading : .buffering
            return
        }
        let threshold = refillsAfterUnderrun ? 2.0 : 0.5
        let underfilled = [current, outgoing].compactMap { $0 }.first { active in
            // A failed song plays out what it decoded, as one that ended does; waiting for more would never end.
            let complete =
                (active.snapshot.ended || active.failure != nil) && active.scheduledThrough >= active.snapshot.generated
            let seconds = Double(max(0, active.scheduledThrough - active.played(at: frame))) / graph.format.sampleRate
            return !complete && seconds < threshold
        }
        if !rendering.isOffline, let underfilled {
            if status == .playing, !starting {
                refillsAfterUnderrun = true
                noteUnderrun(of: song)
                logRanDry(underfilled, reason: underfilled === song ? "short" : "outgoing-short", at: frame)
            }
            graph.pause()
            status = .buffering
            return
        }
        if !rendering.isOffline, karaokePlayback.holdsStart(song, graph: graph, at: frame) {
            if status == .playing { logRanDry(song, reason: "karaoke-hold", at: frame) }
            graph.pause()
            if status == .playing { status = .buffering } else if status != .buffering { status = .loading }
            return
        }
        do {
            #if DEBUG
            if !graph.playing, karaokeSettings != nil { KaraokeTrace.log("start frame=\(frame) status=\(status)") }
            #endif
            try graph.start()
            refillsAfterUnderrun = false
            if status != .playing { status = .playing }
        } catch {
            reportFailure(of: song, error: AudioSystemError(error))
        }
    }

    /// Tells the player that `song` ran dry, unless all of it has been handed to the engine: a song that has simply
    /// reached its end is no underrun.
    private func noteUnderrun(of song: EngineSong) {
        guard onUnderrun != nil, !(song.snapshot.ended && song.scheduledThrough >= song.snapshot.generated) else {
            return
        }
        let track = song.track
        Task { @MainActor [weak self] in self?.onUnderrun?(track) }
    }

    /// Playing audio stopped to wait for more: what the song had, for the phone's log.
    private func logRanDry(_ song: EngineSong, reason: String, at frame: AVAudioFramePosition) {
        guard !rendering.isOffline, let graph else { return }
        let rate = graph.format.sampleRate
        let ahead = Double(max(0, song.scheduledThrough - song.played(at: frame))) / rate
        let local = if case .file(let url, _, _)? = song.stream { url.isFileURL } else { false }
        logGlitch(
            "ran-dry",
            "reason=\(reason) of=\(song.track.id) queuedAhead=\(String(format: "%.2f", ahead)) "
                + "decoded=\(String(format: "%.2f", Double(song.snapshot.generated) / rate)) ended=\(song.snapshot.ended) "
                + "local=\(local) sinceTopUp=\(sinceLastService.formatted(.units(allowed: [.milliseconds])))"
        )
    }

    private func logGlitch(_ event: String, _ detail: String) {
        guard !rendering.isOffline else { return }
        let transition =
            transition.map { "\($0.isCrossfade ? "crossfade" : "gapless")\($0.began ? "-began" : "-pending")" }
            ?? "none"
        EngineDiagnostics.record(
            event, songID: current?.track.id, position: position,
            "\(detail) duration=\(duration.map { String(format: "%.2f", $0) } ?? "unknown") next=\(next?.track.id ?? "none") "
                + "transition=\(transition) status=\(status)"
        )
    }

    private var needsFastTicks: Bool {
        outputVolumeRamp != nil || transition?.isCrossfade == true || status == .loading || status == .buffering
    }

    /// `force` publishes the exact position (pause, stop, track changes); the periodic tick doesn't.
    private func updatePosition(force: Bool = false) {
        guard let song = current else { return }
        if duration != song.duration { duration = song.duration }
        let now = song.position(at: graph?.frame ?? 0, rate: graph?.format.sampleRate ?? 44_100)
        // Observers redraw on every write; ~10 updates a second is enough for a progress bar.
        if now != position, force || rendering.isOffline || abs(now - position) >= 0.1 || status != .playing {
            position = now
        }
    }

    private func updateTimingAnchor(force: Bool = false, rate requestedRate: Double? = nil) {
        let now = PlaybackTimingAnchor.currentHostTime
        // Manual rendering only advances when frames are explicitly requested, never with wall time.
        let rate = requestedRate ?? (status == .playing && graph?.playing == true && !rendering.isOffline ? 1.0 : 0.0)
        guard
            force || rate != timingAnchor.rate || timingTimelineID != timingAnchor.timelineID
                || (rate > 0 && now - timingPublishedAt >= 0.5) || rendering.isOffline
        else { return }
        let timing = graph?.timing ?? (frame: 0, hostTime: now)
        let position =
            audioSystemSuspended
            ? self.position
            : current.map { $0.position(at: timing.frame, rate: graph?.format.sampleRate ?? 44_100) }
                ?? timingAnchor.position
        timingAnchor = PlaybackTimingAnchor(
            position: position, hostTime: rate > 0 ? timing.hostTime : now, rate: rate,
            outputLatency: heardDelay, timelineID: timingTimelineID
        )
        timingPublishedAt = now
    }

    private func outputVolumeElapsed(_ ramp: OutputVolumeRamp) -> TimeInterval {
        if rendering.isOffline { return renderedTime - ramp.renderedAt }
        let elapsed = ramp.startedAt.duration(to: ContinuousClock.now).components
        return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
    }

    private func updateOutputVolume(renderingAhead: TimeInterval = 0) {
        guard let ramp = outputVolumeRamp else { return }
        let elapsed = outputVolumeElapsed(ramp) + (rendering.isOffline ? renderingAhead : 0)
        let progress = min(1, max(0, elapsed / ramp.duration))
        outputVolume = ramp.initial + (ramp.target - ramp.initial) * Float(progress)
        if progress >= 1 {
            outputVolume = ramp.target
            outputVolumeRamp = nil
        }
        graph?.setOutputVolume(outputVolume)
    }

    private func updateVolumes(at frame: Double) {
        guard let graph, let song = current else { return }
        var volumes: [Float] = [0, 0]
        if let transition, transition.isCrossfade {
            let progress = min(
                1, max(0, (frame - Double(transition.start)) / Double(transition.end - transition.start)))
            let angle = progress * .pi / 2
            volumes[transition.outgoing.deck] = normalization(for: transition.outgoing) * Float(cos(angle))
            volumes[transition.incoming.deck] = normalization(for: transition.incoming) * Float(sin(angle))
        } else {
            volumes[song.deck] = normalization(for: song)
        }
        for deck in 0..<2 { graph.setVolume(volumes[deck], on: deck) }
    }

    private func normalization(for song: EngineSong) -> Float {
        pow(10, gainDecibels(for: song) / 20)
    }

    /// How far the song's own loudest moment is below full scale in dB, where the server knows it. Raised by more, the
    /// limiter would have to take the peaks back.
    private func headroom(of song: EngineSong) -> Float? {
        let isByAlbum = settings.normalization == .album && song.albumGain != nil
        let peak = isByAlbum ? song.track.albumPeak ?? song.track.trackPeak : song.track.trackPeak
        return peak.flatMap { $0.isFinite && $0 > 0 ? -20 * log10($0) : nil }
    }

    /// The song's correction in dB now: its own, else its measured one, else the stand-in for a streamed song.
    private func gainDecibels(for song: EngineSong, eased: Bool = true) -> Float {
        let id = song.track.id
        let own = song.track.trackGain ?? measuredGains[id]
        // Only a song that streams from a service is without a value for long. A library song without one is on a
        // server that measures none, and plays as mastered like the rest of that library.
        let standIn: Float = id.hasPrefix("ext-") ? unmeasuredStreamGain : 0
        let requested: Float
        switch settings.normalization {
        case .off: return 0
        case .track: requested = own ?? standIn
        case .album: requested = song.albumGain ?? own ?? standIn
        }
        var target = requested.isFinite ? min(6, max(-24, requested)) : 0
        if target > 0, let room = headroom(of: song) { target = min(target, max(0, room)) }
        guard eased, let ease = gainEases[id] else { return target }
        let elapsed: TimeInterval
        if rendering.isOffline {
            elapsed = renderedTime - ease.renderedAt
        } else {
            let passed = ease.startedAt.duration(to: ContinuousClock.now).components
            elapsed = Double(passed.seconds) + Double(passed.attoseconds) / 1e18
        }
        let progress = Float(min(1, max(0, elapsed / ease.duration)))
        guard progress < 1 else {
            gainEases[id] = nil
            return target
        }
        return ease.from + (target - ease.from) * progress
    }

    private func upcomingBoundaries(after frame: AVAudioFramePosition) -> [AVAudioFramePosition] {
        var result: [AVAudioFramePosition] = []
        if rendering.isOffline, let ramp = outputVolumeRamp, let graph {
            let remaining = max(0, ramp.duration - outputVolumeElapsed(ramp)) * graph.format.sampleRate
            if remaining < Double(AVAudioFramePosition.max - frame) {
                result.append(frame + max(1, AVAudioFramePosition(remaining.rounded(.up))))
            }
        }
        if let end = current?.endFrame, end > frame { result.append(end) }
        if let transition {
            if transition.start > frame { result.append(transition.start) }
            if transition.end > frame { result.append(transition.end) }
        }
        return result
    }

    private func reportFailure(of song: EngineSong, error: any Error) {
        guard current === song, !song.reportedFailure else { return }
        if playbackErrorCategory(for: error) == .audioSystem {
            guard !audioSystemSuspended else { return }
            song.failure = nil
            suspendForInterruption()
            onError?(song.track, error)
            return
        }
        if streamsAfterLocalCopyFailed(song, error: error) { return }
        song.reportedFailure = true
        onError?(song.track, error)
        guard current === song else { return }
        if let next {
            cut(to: next, notifying: true)
        } else {
            finish(error: error)
        }
    }

    /// A song whose copy on this iPhone (the song cache or a download) came back empty or wouldn't
    /// play gives that copy up and streams instead, once, without showing an error.
    private func streamsAfterLocalCopyFailed(_ song: EngineSong, error: any Error) -> Bool {
        guard playsCopyThatCanGo(song) else { return false }
        let empty = (error as? AudioEngineFailure).map { if case .emptyAudio = $0 { true } else { false } } ?? false
        let replacement = EngineSong(track: song.track, startAt: empty ? song.basePosition : position)
        replacement.albumGain = song.albumGain
        replacement.didResolveAlbumGain = song.didResolveAlbumGain
        replacement.discardsLocalCopy = true
        replacement.retriedLocalCopy = true
        cut(to: replacement, notifying: false)
        return true
    }

    /// Whether the song plays from a copy on this iPhone that a stream can take the place of, once a play.
    private func playsCopyThatCanGo(_ song: EngineSong) -> Bool {
        guard !song.retriedLocalCopy, case .file(let url, _, _)? = song.stream, url.isFileURL,
            let copies = resolver as? any LocalCopyDiscarding
        else { return false }
        return copies.playsLocalCopy(of: song.track)
    }

    private func finish(error: (any Error)?) {
        guard current != nil else { return }
        updatePosition(force: true)
        updateTimingAnchor(force: true, rate: 0)
        clearSongs()
        graph?.stop()
        tickTask?.cancel()
        tickTask = nil
        playingRequested = false
        status = error.map { .failed($0.localizedDescription) } ?? .idle
        onFinished?()
    }

    private func rebaseScheduledAudio(reason: String, stoppingGraph: Bool = false) {
        guard let graph else { return }
        logGlitch("requeue", "reason=\(reason) playing=\(graph.playing)")
        karaokePlayback.cancelStreams(clearReservations: true)
        graph.pause(requeuing: true)
        let now = graph.frame
        for song in [current, successor, outgoing, next].compactMap({ $0 }) {
            if let start = song.startFrame { song.startFrame = start - now }
            song.clearSchedule(at: 0)
            song.discardPlayed(at: 0)
        }
        if var transition {
            transition.start -= now
            transition.end -= now
            self.transition = transition
        }
        if stoppingGraph { graph.stop() } else { graph.flush() }
    }

    private func discardPendingTransition(reason: String) {
        guard let transition, !transition.began else { return }
        self.transition = nil
        transition.incoming.startFrame = nil
        if transition.incoming.scheduledThrough > 0 { rebaseScheduledAudio(reason: reason) }
    }

    private func replaceCurrent(
        _ song: EngineSong, at seconds: TimeInterval, rebuildGraph: Bool, discardingCopy: Bool = false
    ) {
        #if DEBUG
        KaraokeTrace.log("seek to \(seconds) rebuild=\(rebuildGraph) playing=\(graph?.playing ?? false)")
        #endif
        karaokePlayback.cancelStreams(clearReservations: true)
        // The song is opened anew, and the resolver then gives it the chosen source.
        settleSuccessor(isTaken: true)?.cancel()
        let replacement = EngineSong(track: song.track, startAt: seconds, play: song.play)
        replacement.albumGain = song.albumGain
        replacement.didResolveAlbumGain = song.didResolveAlbumGain
        // A rebuilt graph opens the song anew. By then it may have finished downloading, and the resolver knows of the
        // copy on this iPhone; the old address asked the server for the whole song again, and stopped it without one.
        replacement.stream = rebuildGraph || discardingCopy ? nil : song.stream
        replacement.discardsLocalCopy = discardingCopy
        replacement.retriedLocalCopy = discardingCopy
        replacement.startFrame = 0
        if !rebuildGraph, !discardingCopy, let feeder = song.feeder {
            song.feeder = nil
            feeder.seek(to: seconds)
            replacement.feeder = feeder
        }
        song.cancel()
        outgoing?.cancel()
        outgoing = nil
        transition = nil
        if rebuildGraph {
            graph?.stop()
            configurationTask?.cancel()
            configurationTask = nil
            graph = nil
            if let next {
                let replacement = EngineSong(track: next.track)
                replacement.albumGain = next.albumGain
                replacement.didResolveAlbumGain = next.didResolveAlbumGain
                next.cancel()
                self.next = replacement
            }
        } else {
            graph?.flush()
            next?.startFrame = nil
            next?.clearSchedule(at: 0)
        }
        current = replacement
        position = seconds
        duration = replacement.duration
        startsNewTimeline = true
        refillsAfterUnderrun = false
        timingTimelineID = UUID()
        resolve(replacement)
        watchOpening(replacement)
        startTicking()
    }

    private func boundedPosition(_ seconds: TimeInterval, duration: TimeInterval?) -> TimeInterval {
        let value = seconds.isFinite ? min(1_000_000_000, max(0, seconds)) : 0
        if let duration, duration.isFinite { return min(value, max(0, duration)) }
        return value
    }

    private func clearSongs() {
        karaokePlayback.cancelStreams(clearReservations: true)
        audioSystemRevision = UUID()
        audioSystemSuspended = false
        recoverySampleRate = nil
        openingTask?.cancel()
        openingTask = nil
        pendingConfigurationChange = false
        startsNewTimeline = false
        current?.cancel()
        next?.cancel()
        outgoing?.cancel()
        current = nil
        next = nil
        outgoing = nil
        transition = nil
        updateLoading()
    }

    // Checked on the transport tick, so a paused song's download still shows as it grows. A new
    // song, a seek or a source that has just opened shows at once.
    private func updateLoading() {
        let now = ContinuousClock.now
        let song = current
        if let song, song === loadingSong, song.feeder === loadingFeeder, let checked = loadingCheckedAt,
            checked.duration(to: now) < .milliseconds(500)
        {
            return
        }
        loadingCheckedAt = now
        loadingSong = song
        loadingFeeder = song?.feeder
        let loaded: LoadedAudio
        if let song, case .file(let url, _, _) = song.stream, url.isFileURL {
            // Downloads and songs in the song cache play from a file on this iPhone.
            loaded = LoadedAudio(ranges: song.duration.map { [0...$0] } ?? [], isComplete: true)
        } else {
            loaded = song?.feeder?.loadedAudio ?? LoadedAudio()
        }
        let ranges = loaded.ranges(fromPlayheadAt: position)
        if loadedRanges != ranges { loadedRanges = ranges }
        if isFullyLoaded != loaded.isComplete { isFullyLoaded = loaded.isComplete }
    }

    private func startTicking() {
        guard !rendering.isOffline, tickTask == nil else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                // Volume and crossfade ramps need ~20 ms steps; otherwise the seconds of scheduled audio make 100 ms plenty,
                // which keeps wakeups (and battery use) low while the phone is locked.
                let interval: Duration = self?.needsFastTicks == true ? .milliseconds(20) : .milliseconds(100)
                do { try await Task.sleep(for: interval) } catch { return }
                self?.service()
            }
        }
    }

    private func observeConfiguration(of graph: AudioGraph) {
        configurationTask?.cancel()
        let engine = graph.engine
        configurationTask = Task { [weak self, weak graph] in
            let changes = NotificationCenter.default.notifications(
                named: .AVAudioEngineConfigurationChange, object: engine
            )
            .map { _ in true }
            for await _ in changes {
                guard !Task.isCancelled else { return }
                guard let self, let graph, self.graph === graph else { continue }
                self.handleConfigurationChange()
                return
            }
        }
    }

    private func watchOpening(_ song: EngineSong) {
        openingTask?.cancel()
        openingTask = nil
        guard !rendering.isOffline, song.snapshot.generated == 0 else { return }
        let seconds = song.track.id.hasPrefix("ext-") ? 20.0 : 15.0
        openingTask = Task { [weak self, weak song] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, let song, self.current === song, song.snapshot.generated == 0 else { return }
            StreamDiagnostics.record(
                songID: song.track.id,
                route: song.stream.map {
                    if case .file = $0 { return "static" }
                    return "transcode"
                } ?? "unresolved", event: "failure", bytes: 0, elapsed: seconds, reason: "stall", attempt: 0
            )
            song.failure = ProgressiveDecoder.Failure.timedOut
            self.service()
        }
    }

    // Also used by offline rendering tests, where device notifications are unavailable.
    func handleConfigurationChange() {
        guard !audioSystemSuspended else { return }
        guard let graph else { return }
        guard let song = current else {
            graph.stop()
            self.graph = nil
            configurationTask?.cancel()
            configurationTask = nil
            return
        }
        let rate =
            rendering.isOffline ? graph.format.sampleRate : graph.engine.outputNode.outputFormat(forBus: 0).sampleRate
        if rate != graph.format.sampleRate {
            // Activating a route can change its rate during a cold start. Let the pending
            // response produce audio before replacing a feeder that uses the old output rate.
            if song.feeder != nil, song.snapshot.generated == 0 {
                pendingConfigurationChange = true
                return
            }
            pendingConfigurationChange = false
            let seconds = song.position(at: graph.frame, rate: graph.format.sampleRate)
            logGlitch("rebuild", "reason=output-rate from=\(graph.format.sampleRate) to=\(rate)")
            replaceCurrent(song, at: seconds, rebuildGraph: true)
        } else {
            pendingConfigurationChange = false
            // A graph rebuild at the same rate needs new schedules, not a new HTTP response.
            rebaseScheduledAudio(reason: "configuration", stoppingGraph: true)
            configurationTask?.cancel()
            configurationTask = nil
            self.graph = nil
        }
        service()
    }
}

// Preparation, schedules and lifecycle changes share the same queue, including across graph rebuilds.
private struct AudioPlayerNodeExecutor: AudioGraphNodeExecuting {
    private let queue = DispatchQueue(label: "Playback node operations", qos: .userInitiated)

    func enqueue(_ operation: @escaping @Sendable () -> Void) { queue.async(execute: operation) }

    func prepareForPlayback(_ engine: AVAudioEngine) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            enqueue {
                do {
                    try self.prepare(engine)
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func stopForInterruption(_ engine: AVAudioEngine) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            enqueue {
                engine.stop()
                continuation.resume()
            }
        }
    }
}
