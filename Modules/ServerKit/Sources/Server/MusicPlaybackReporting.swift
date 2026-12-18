import Foundation
import SongbirdModels

/// How the player receives audio from a music server.
public enum MusicPlaybackMethod: Sendable {
    /// The player consumes the original media file.
    case directPlay
    /// The player consumes media converted by the server.
    case transcode
}

/// Reports playback without waiting for network delivery. A Subsonic backend maps these events to
/// now-playing and scrobble submissions, retaining session identity to avoid duplicate submissions.
public protocol MusicPlaybackReporting: Sendable {
    /// Enqueues the start of a playback session.
    func started(
        track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval, isPaused: Bool,
        method: MusicPlaybackMethod) async
    /// Enqueues the current playback position and pause state.
    func progress(
        track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval, isPaused: Bool,
        method: MusicPlaybackMethod) async
    /// Enqueues the final position for a playback session.
    func stopped(track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval) async
    /// Enqueues a whole play that was heard earlier and is only delivered now (heard offline). The server should
    /// date it at `startedAt`, and is not told the song is playing now.
    func heardEarlier(track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval, startedAt: Date) async
}

extension MusicPlaybackReporting {
    /// A server that dates plays itself gets the start and the stop one after the other.
    public func heardEarlier(
        track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval, startedAt: Date
    ) async {
        await started(
            track: track, playSessionId: playSessionId, positionSeconds: 0, isPaused: false, method: .directPlay)
        await stopped(track: track, playSessionId: playSessionId, positionSeconds: positionSeconds)
    }
}
