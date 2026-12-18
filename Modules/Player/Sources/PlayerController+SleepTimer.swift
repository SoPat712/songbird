import Foundation
import ObjectiveC
import Observation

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
        sleepTimerState.start(
            SleepTimer(end: .endOfTrack), player: self, entries: [current.id], lastEntryID: current.id)
    }

    /// Pauses after the uninterrupted run of the current album in the queue.
    public func startSleepTimerAtEndOfAlbum() {
        guard let current = queue.current else { return }
        let track = current.track
        guard track.albumId != nil || track.album != nil else {
            startSleepTimerAtEndOfTrack()
            return
        }
        let following = (queue.playingNext + queue.continuePlaying + queue.autoplay).prefix { entry in
            if let albumID = track.albumId { return entry.track.albumId == albumID }
            return entry.track.album == track.album && entry.track.artist == track.artist
        }
        let entries = [current] + Array(following)
        sleepTimerState.start(
            SleepTimer(end: .endOfAlbum),
            player: self,
            entries: Set(entries.map(\.id)),
            lastEntryID: entries.last?.id
        )
    }

    /// Cancels the timer without changing playback.
    public func cancelSleepTimer() {
        sleepTimerState.cancel()
    }

    internal func startSleepTimer(until date: Date, minutes: Int? = nil) {
        sleepTimerState.start(SleepTimer(end: .date(date), minutes: minutes), player: self)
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
    @ObservationIgnored private var entries: Set<UUID> = []
    @ObservationIgnored private var lastEntryID: UUID?
    @ObservationIgnored private var isFading = false

    isolated deinit {
        deadlineTask?.cancel()
    }

    func start(_ timer: SleepTimer, player: PlayerController, entries: Set<UUID> = [], lastEntryID: UUID? = nil) {
        cancel()
        self.player = player
        self.entries = entries
        self.lastEntryID = lastEntryID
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
        isFading = false
        generation = UUID()
        deadlineTask?.cancel()
        deadlineTask = nil
        timer = nil
        entries = []
        lastEntryID = nil
        player = nil
    }

    func didAdvance(from entryId: UUID?) {
        guard let timer, let entryId else { return }
        switch timer.end {
        case .date: return
        case .endOfTrack:
            if entries.contains(entryId) { finish() }
        case .endOfAlbum:
            if entryId == lastEntryID || player?.queue.current.map({ !entries.contains($0.id) }) != false {
                finish()
            } else {
                updateBoundaryFade()
            }
        }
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
            updateBoundaryFade()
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
            (player.queue.current?.id, player.position, player.duration, player.isPlaying, player.status)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observePlayback(generation: generation)
            }
        }
        guard let entryID = snapshot.0, entries.contains(entryID) else {
            finish()
            return
        }
        if entryID == lastEntryID, let duration = snapshot.2, duration > 0,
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
        updateBoundaryFade()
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
        player?.pause()
        cancel()
    }
}
