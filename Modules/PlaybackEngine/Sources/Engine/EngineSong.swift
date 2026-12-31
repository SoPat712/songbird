import AVFAudio
import Foundation
import SongbirdModels

@MainActor
final class EngineSong {
    let track: PlayableTrack
    /// One play of the song, which a seek, a new output or another source goes on with.
    let play: UUID
    let basePosition: TimeInterval
    var albumGain: Float?
    var didResolveAlbumGain = false
    var stream: StreamSource?
    var resolution: Task<Void, Never>?
    var resolving = false
    var feeder: EngineFeeder?
    var snapshot = EngineFeeder.Snapshot()
    var failure: (any Error)?
    var reportedFailure = false
    var chunks: [EnginePCMChunk] = []
    var deck = 0
    var startFrame: AVAudioFramePosition?
    var scheduledThrough: AVAudioFramePosition = 0
    /// The song's levels, measured from its queued audio when the player measures ahead, and how far they reach.
    let levelsAhead = AudioLevelsAhead()
    var measuredThrough: AVAudioFramePosition = 0
    /// The song's copy on this iPhone failed, so this play gives it up and streams the song.
    var discardsLocalCopy = false
    /// The source the listener chose for the song, opening beside the one it plays from.
    var isChosenSource = false
    /// What is heard while this one opens.
    var standIn: StreamStandIn?
    /// The stems of a source that opens while the song plays from another one are split ahead of the change. Until then
    /// none of them play, and they are kept under this name, apart from the song's.
    var waitingStems: String?
    /// The damaged stretch the decoded audio ends at, which the song is about to skip.
    var unreadable: UnreadableAudio?
    /// Already streaming after a failed copy on this iPhone; a failure now is the song's own.
    var retriedLocalCopy = false
    /// A fresh start after its preload failed on the connection or the server; a failure now is reported.
    var retriedPreload = false

    init(track: PlayableTrack, startAt: TimeInterval = 0, play: UUID = UUID()) {
        self.track = track
        self.play = play
        basePosition = startAt
        albumGain = track.albumGain
    }

    deinit {
        resolution?.cancel()
        feeder?.cancel()
    }

    /// What the song's stems are kept under.
    var stemsID: String { waitingStems ?? track.id }

    var duration: TimeInterval? {
        guard let value = snapshot.duration ?? track.duration, value.isFinite, value >= 0 else { return nil }
        return value
    }

    var length: AVAudioFramePosition? {
        snapshot.ended ? snapshot.generated : snapshot.expectedFrames
    }

    /// Whether the song's audio ended with under half a second where the library promised more than five. The
    /// library's duration, not the file's: a broken file can claim to be empty.
    func isEmptyAtEnd(rate: Double) -> Bool {
        guard snapshot.ended, let promised = track.duration ?? duration, promised.isFinite, rate > 0 else {
            return false
        }
        return promised - basePosition > 5 && Double(snapshot.generated) / rate < 0.5
    }

    var endFrame: AVAudioFramePosition? {
        guard let startFrame, let length else { return nil }
        return startFrame + length
    }

    func transitionEndFrame(rate: Double) -> AVAudioFramePosition? {
        if let endFrame { return endFrame }
        guard let startFrame, let duration else { return nil }
        return startFrame + AVAudioFramePosition((max(0, duration - basePosition) * rate).rounded())
    }

    func played(at frame: AVAudioFramePosition) -> AVAudioFramePosition {
        guard let startFrame else { return 0 }
        return max(0, frame - startFrame)
    }

    func position(at frame: AVAudioFramePosition, rate: Double) -> TimeInterval {
        let seconds = basePosition + Double(played(at: frame)) / rate
        return duration.map { min($0, seconds) } ?? seconds
    }

    func refresh() {
        guard let feeder else { return }
        chunks.append(contentsOf: feeder.takeReady())
        snapshot = feeder.snapshot
        // The song plays what it has up to a stretch its file can't give, and goes on after it.
        unreadable = snapshot.failure as? UnreadableAudio
        if unreadable != nil { snapshot.ended = true } else { failure = failure ?? snapshot.failure }
    }

    func discardPlayed(at frame: AVAudioFramePosition) {
        let played = played(at: frame)
        chunks.removeAll { $0.end <= played }
    }

    func clearSchedule(at frame: AVAudioFramePosition) {
        scheduledThrough = played(at: frame)
        feeder?.clearScheduledCounts()
    }

    func cancel() {
        resolution?.cancel()
        resolution = nil
        resolving = false
        feeder?.cancel()
        feeder = nil
        chunks.removeAll()
    }
}
