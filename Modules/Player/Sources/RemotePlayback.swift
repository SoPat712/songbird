import Foundation
import PlaybackEngine
import SongbirdModels

/// A bounded view of the local queue for an external playback device.
public struct RemotePlaybackQueue: Sendable {
    /// Identifies a load, so replies from an earlier queue cannot replace current playback.
    public let revision: UUID
    /// The current occurrence followed by at most fifty upcoming occurrences.
    public let entries: [QueueEntry]
    /// Seconds into the current occurrence.
    public let position: TimeInterval
    /// Whether playback should start after loading.
    public let isPlaying: Bool
    /// The local queue's repeat behavior.
    public let repeatMode: RepeatMode
    /// Whether entries already have their shuffled playback order.
    public let isShuffled: Bool

    /// Creates a queue snapshot without replacing occurrence identities.
    public init(revision: UUID, queue: PlayQueue, position: TimeInterval, isPlaying: Bool) {
        self.revision = revision
        entries =
            (queue.current.map { [$0] } ?? [])
            + Array((queue.playingNext + queue.continuePlaying + queue.autoplay).prefix(50))
        self.position = position
        self.isPlaying = isPlaying
        repeatMode = queue.repeatMode
        isShuffled = queue.isShuffled
    }
}

/// A receiver's playback observation in the current song's timeline.
public struct RemotePlaybackState: Sendable {
    /// The load that produced this observation.
    public let revision: UUID
    /// The local queue occurrence being played.
    public let entryID: UUID
    /// Seconds into that occurrence.
    public let position: TimeInterval
    /// The receiver's known duration, when available.
    public let duration: TimeInterval?
    /// The receiver's transport state.
    public let status: PlaybackStatus
    /// Whether playback should continue, including buffering.
    public let isPlaying: Bool
    /// Why the receiver has nothing to play any more, if it hasn't.
    public let ending: Ending?

    /// How a receiver came to have nothing loaded. Only a new load plays again.
    public enum Ending: Sendable {
        /// It reached the end of its loaded queue.
        case finished
        /// Someone stopped it there: by voice, with the TV's remote or from another phone.
        case stopped
        /// It couldn't play this occurrence.
        case failed
    }

    /// Creates a playback observation; positions are bounded by the player on receipt.
    public init(
        revision: UUID, entryID: UUID, position: TimeInterval, duration: TimeInterval? = nil,
        status: PlaybackStatus, isPlaying: Bool, ending: Ending? = nil
    ) {
        self.revision = revision
        self.entryID = entryID
        self.position = position
        self.duration = duration
        self.status = status
        self.isPlaying = isPlaying
        self.ending = ending
    }
}

/// The transport seam shared by system commands, app controls and external playback devices.
@MainActor
public protocol RemotePlaybackTarget: AnyObject {
    /// The name displayed beside playback controls.
    var deviceName: String { get }
    /// Delivers receiver observations on the main actor.
    var onUpdate: (@MainActor (RemotePlaybackState) -> Void)? { get set }
    /// Reports a session ending; the player resumes its local timeline.
    var onDisconnect: (@MainActor () -> Void)? { get set }
    /// Replaces the receiver queue after a skip or a jump.
    func load(_ queue: RemotePlaybackQueue)
    /// Brings the songs after the current one up to date, without restarting it: after a natural advance, a queue edit,
    /// and a shuffle, repeat or Autoplay change.
    func updateQueue(_ queue: RemotePlaybackQueue)
    /// Starts or resumes receiver playback.
    func play()
    /// Pauses receiver playback.
    func pause()
    /// Seeks in the current song's timeline.
    func seek(to seconds: TimeInterval)
    /// Stops the receiver and releases the session.
    func stop()
    /// Applies a sleep timer's output fade on the receiver.
    func setVolume(_ volume: Float, rampDuration: TimeInterval)
}
