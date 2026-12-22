import Foundation
import ObjectiveC
import Observation
import PlaybackEngine
import SongbirdModels

/// A deadline or playback boundary at which music pauses.
public struct SleepTimer: Equatable, Sendable {
    /// The supported ways to end a listening session.
    public enum End: Equatable, Sendable {
        /// Pause at a wall-clock deadline, even if playback was paused meanwhile.
        case date(Date)
        /// Pause when the current queue occurrence advances or is skipped.
        case endOfTrack
        /// Pause after the current album's consecutive queued songs.
        case endOfAlbum
    }

    /// The selected deadline or playback boundary.
    public let end: End
    /// The selected minute preset, when the timer has a deadline.
    public let minutes: Int?

    /// Creates a sleep timer for display or playback scheduling.
    public init(end: End, minutes: Int? = nil) {
        self.end = end
        self.minutes = minutes
    }

    /// Seconds remaining for a deadline timer; boundary timers have no fixed remaining time.
    public func remaining(at date: Date = .now) -> TimeInterval? {
        guard case .date(let endDate) = end else { return nil }
        return max(0, endDate.timeIntervalSince(date))
    }
}

extension PlayerController {
    /// The active timer, observed by Now Playing and its sleep timer sheet.
    public var sleepTimer: SleepTimer? { sleepTimerState.timer }

    /// Whether the engine exposes a volume control suitable for a sleep fade.
    public var supportsSleepTimerFade: Bool { true }

    /// Replaces the timer with a deadline measured from now.
    public func startSleepTimer(minutes: Int) {
        guard minutes > 0, minutes <= Int.max / 120 else { return }
        let seconds = TimeInterval(minutes) * 60
        guard seconds.isFinite else { return }
        startSleepTimer(until: .now.addingTimeInterval(seconds), minutes: minutes)
    }

    /// Pauses at the current occurrence's engine transition, or when it is skipped.
    public func startSleepTimerAtEndOfTrack() {
        guard let current = queue.current else { return }
        sleepTimerState.start(SleepTimer(end: .endOfTrack), player: self, entryID: current.id)
    }

    /// Pauses after the uninterrupted run of the current album in the queue.
    public func startSleepTimerAtEndOfAlbum() {
        guard let current = queue.current else { return }
        let track = current.track
        guard track.albumId != nil || track.album != nil else {
            startSleepTimerAtEndOfTrack()
            return
        }
        sleepTimerState.start(SleepTimer(end: .endOfAlbum), player: self, album: track)
    }

    /// Cancels the timer without changing playback.
    public func cancelSleepTimer() {
        sleepTimerState.cancel()
    }

    internal func startSleepTimer(until date: Date, minutes: Int? = nil) {
        sleepTimerState.start(SleepTimer(end: .date(date), minutes: minutes), player: self)
    }

    /// While the app is suspended its deadline passes unnoticed; pressing play afterwards starts a new session, which
    /// the late deadline would otherwise pause at once.
    internal func dropExpiredSleepTimer() {
        guard case .date(let date) = sleepTimer?.end, date <= .now else { return }
        cancelSleepTimer()
    }

    internal func sleepTimerDidAdvance(from entryId: UUID?) {
        existingSleepTimerState?.didAdvance(from: entryId)
    }

    internal func sleepTimerPlaybackFinished() {
        existingSleepTimerState?.playbackFinished()
    }

    internal func sleepTimerFadeDidChange() {
        existingSleepTimerState?.fadeSettingChanged()
    }

    private var existingSleepTimerState: PlayerSleepTimerState? {
        objc_getAssociatedObject(self, &PlayerSleepTimerAssociation.key) as? PlayerSleepTimerState
    }

    private var sleepTimerState: PlayerSleepTimerState {
        if let state = existingSleepTimerState {
            return state
        }
        // Association keeps extension state scoped to this controller, including after dismissal.
        let state = PlayerSleepTimerState()
        objc_setAssociatedObject(self, &PlayerSleepTimerAssociation.key, state, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return state
    }
}

@MainActor
private enum PlayerSleepTimerAssociation {
    static var key: UInt8 = 0
}

@MainActor
@Observable
private final class PlayerSleepTimerState {
    private(set) var timer: SleepTimer?
    @ObservationIgnored private weak var player: PlayerController?
    @ObservationIgnored private var deadlineTask: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    /// The one queue occurrence an end-of-song timer plays.
    @ObservationIgnored private var entryID: UUID?
    /// A song of the album an end-of-album timer plays.
    @ObservationIgnored private var album: PlayableTrack?
    /// The current occurrence when nothing else of the session follows it; playback pauses when it ends.
    @ObservationIgnored private var lastEntryID: UUID?
    @ObservationIgnored private var isFading = false

    isolated deinit {
        deadlineTask?.cancel()
    }

    func start(
        _ timer: SleepTimer, player: PlayerController, entryID: UUID? = nil, album: PlayableTrack? = nil
    ) {
        cancel()
        self.player = player
        self.entryID = entryID
        self.album = album
        self.timer = timer
        if case .date = timer.end {
            scheduleDeadline()
        } else {
            observePlayback(generation: generation)
        }
    }

    func cancel() {
        // Restore before releasing the player; cancelled tasks must not alter a replacement timer.
        if isFading { player?.setOutputVolume(1, rampDuration: 0) }
        player?.setHoldsNextSong(false)
        isFading = false
        generation = UUID()
        deadlineTask?.cancel()
        deadlineTask = nil
        timer = nil
        entryID = nil
        album = nil
        lastEntryID = nil
        player = nil
    }

    func didAdvance(from entryId: UUID?) {
        guard let timer, let entryId else { return }
        if case .date = timer.end { return }
        // Repeat can bring the last song, or the album's first, back: the session still ends with that last song.
        if entryId == lastEntryID || player?.queue.current.map({ belongs($0) }) != true {
            finish()
        } else {
            updateBoundary()
        }
    }

    private func belongs(_ entry: QueueEntry) -> Bool {
        guard let album else { return entry.id == entryID }
        if let albumID = album.albumId { return entry.track.albumId == albumID }
        return entry.track.album == album.album && entry.track.artist == album.artist
    }

    /// Read from the queue each time, since shuffling, moving or removing songs changes which one is last.
    private func updateBoundary() {
        if let player, let current = player.queue.current, belongs(current) {
            let queue = player.queue
            let next = queue.playingNext.first ?? queue.continuePlaying.first ?? queue.autoplay.first
            let endsHere = next.map { !belongs($0) } ?? !player.contextHasMore
            lastEntryID = album == nil || endsHere ? current.id : nil
        } else {
            lastEntryID = nil
        }
        // A crossfade would cut the last song short, since the next one takes over where the overlap begins.
        player?.setHoldsNextSong(lastEntryID != nil)
        updateBoundaryFade()
    }

    func playbackFinished() {
        guard let timer else { return }
        if case .date = timer.end { return }
        finish()
    }

    func fadeSettingChanged() {
        guard let timer else { return }
        if case .date = timer.end {
            scheduleDeadline()
        } else {
            updateBoundary()
        }
    }

    private func scheduleDeadline() {
        guard case .date(let date) = timer?.end, let player else { return }
        deadlineTask?.cancel()
        if isFading { player.setOutputVolume(1, rampDuration: 0) }
        isFading = false
        generation = UUID()
        let generation = generation
        let fadeSeconds: TimeInterval = player.sleepTimerFadeEnabled && player.supportsSleepTimerFade ? 60 : 0
        let remaining = max(0, date.timeIntervalSinceNow)
        if fadeSeconds > 0, remaining < fadeSeconds {
            // Turned on, or moved to another device, inside the last minute: the fade picks up where it would be.
            isFading = true
            player.setOutputVolume(Float(remaining / fadeSeconds), rampDuration: 0)
        }
        deadlineTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow - fadeSeconds))) } catch { return }
            guard let self, self.generation == generation else { return }
            if fadeSeconds > 0 {
                self.isFading = true
                self.player?.setOutputVolume(0, rampDuration: max(0, date.timeIntervalSinceNow))
            }
            do { try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow))) } catch { return }
            guard self.generation == generation else { return }
            self.finish()
        }
    }

    private func observePlayback(generation: UUID) {
        guard self.generation == generation, timer != nil, let player else { return }
        let snapshot = withObservationTracking {
            (player.queue.current, player.position, player.duration, player.isPlaying, player.status)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observePlayback(generation: generation)
            }
        }
        guard let entry = snapshot.0, belongs(entry) else {
            finish()
            return
        }
        updateBoundary()
        if entry.id == lastEntryID, let duration = snapshot.2, duration > 0,
            snapshot.3, snapshot.1 >= duration
        {
            finish()
            return
        }
        if !snapshot.3 {
            switch snapshot.4 {
            case .idle, .failed:
                finish()
                return
            default:
                break
            }
        }
    }

    private func updateBoundaryFade() {
        guard let player else { return }
        guard player.sleepTimerFadeEnabled, player.supportsSleepTimerFade,
            player.queue.current?.id == lastEntryID,
            let duration = player.duration, duration.isFinite, duration > 0
        else {
            if isFading { player.setOutputVolume(1, rampDuration: 0) }
            isFading = false
            return
        }
        let remaining = max(0, duration - player.position)
        let window = min(60, duration)
        guard remaining <= window else {
            if isFading { player.setOutputVolume(1, rampDuration: 0) }
            isFading = false
            return
        }
        isFading = true
        player.setOutputVolume(Float(remaining / window), rampDuration: 0)
        if player.isPlaying, player.status == .playing {
            player.setOutputVolume(0, rampDuration: remaining)
        }
    }

    private func finish() {
        let player = player
        player?.notePause(askedBy: "the sleep timer")
        player?.pause()
        cancel()
    }
}
