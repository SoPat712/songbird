import Foundation
import SongbirdModels
import SubsonicAPI

/// Delivers ordered now-playing, scrobble and optional playback-state reports without delaying playback.
///
/// A song counts as played once half of it or four minutes has gone by, whichever is less: the rule the app uses for
/// its own Last.fm and ListenBrainz scrobbles. A Subsonic server counts what the app
/// submits, and Navidrome passes it on to the listener's Last.fm, so until then every song that started, even one
/// skipped after two seconds, was a play.
public actor SubsonicPlaybackReporter: MusicPlaybackReporting {
    private struct Session: Sendable {
        let songID: String
        let startedAt: Date
    }

    private let connection: SubsonicConnection
    private var sessions: [String: Session] = [:]
    private var finished: Set<String> = []
    private var finishedOrder: [String] = []
    private var pending: Task<Void, Never>?

    /// Creates a reporter sharing the connection's transport and extension discovery.
    public init(connection: SubsonicConnection) { self.connection = connection }

    /// Enqueues one now-playing notification per playback session and optional rich playback state.
    public func started(
        track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval,
        isPaused: Bool, method: MusicPlaybackMethod
    ) async {
        guard sessions[playSessionId] == nil, !finished.contains(playSessionId) else { return }
        let session = Session(songID: track.id, startedAt: .now)
        sessions[playSessionId] = session
        enqueue { connection in
            guard (try? await connection.loadCapabilities()) != nil else { return }
            try? await connection.writingClient.scrobble(id: track.id, submission: false)
            if SubsonicConnection.supports("playbackReport", in: connection.serverCapabilities) {
                try? await connection.writingClient.reportPlayback(
                    mediaId: track.id, positionMs: Self.milliseconds(positionSeconds),
                    state: isPaused ? .paused : .playing, ignoreScrobble: true
                )
            }
        }
    }

    /// Enqueues position and pause state when the server offers playback reports.
    public func progress(
        track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval,
        isPaused: Bool, method: MusicPlaybackMethod
    ) async {
        guard sessions[playSessionId]?.songID == track.id else { return }
        enqueue { connection in
            guard (try? await connection.loadCapabilities()) != nil else { return }
            guard SubsonicConnection.supports("playbackReport", in: connection.serverCapabilities) else { return }
            try? await connection.writingClient.reportPlayback(
                mediaId: track.id, positionMs: Self.milliseconds(positionSeconds),
                state: isPaused ? .paused : .playing, ignoreScrobble: true
            )
        }
    }

    /// Enqueues a final playback state and one completed scrobble, suppressing duplicate stops.
    public func stopped(track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval) async {
        guard let session = sessions[playSessionId], session.songID == track.id else { return }
        sessions[playSessionId] = nil
        finish(playSessionId)
        enqueue { connection in
            guard (try? await connection.loadCapabilities()) != nil else { return }
            if SubsonicConnection.supports("playbackReport", in: connection.serverCapabilities) {
                try? await connection.writingClient.reportPlayback(
                    mediaId: track.id, positionMs: Self.milliseconds(positionSeconds), state: .stopped,
                    ignoreScrobble: true
                )
            }
            if Self.counts(positionSeconds, of: track.duration) {
                try? await connection.writingClient.scrobble(id: track.id, time: session.startedAt, submission: true)
            }
        }
    }

    /// A play heard offline and delivered later: one scrobble dated when it was heard. Without the date the server
    /// filed it under the moment the phone came back online, and a morning's offline listening landed in one minute
    /// of its history. No now-playing notice and no playback state, since nothing is playing now.
    public func heardEarlier(
        track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval, startedAt: Date
    ) async {
        // A session that began while online closes as any other; its start was already dated then.
        if sessions[playSessionId] != nil {
            await stopped(track: track, playSessionId: playSessionId, positionSeconds: positionSeconds)
            return
        }
        guard !finished.contains(playSessionId) else { return }
        finish(playSessionId)
        guard Self.counts(positionSeconds, of: track.duration) else { return }
        enqueue { connection in
            guard (try? await connection.loadCapabilities()) != nil else { return }
            try? await connection.writingClient.scrobble(id: track.id, time: startedAt, submission: true)
        }
    }

    /// Whether a play that stopped at `position` counts: half the song or four minutes, whichever is less. A song
    /// whose length isn't known needs the four minutes.
    static func counts(_ position: TimeInterval, of duration: TimeInterval?) -> Bool {
        guard position.isFinite else { return false }
        let needed = duration.flatMap { $0.isFinite && $0 > 0 ? min($0 / 2, 240) : nil } ?? 240
        return position >= needed
    }

    func waitForPendingReports() async { await pending?.value }

    private func finish(_ playSessionId: String) {
        finished.insert(playSessionId)
        finishedOrder.append(playSessionId)
        if finishedOrder.count > 2_048 { finished.remove(finishedOrder.removeFirst()) }
    }

    private func enqueue(_ operation: @escaping @Sendable (SubsonicConnection) async -> Void) {
        let previous = pending
        let connection = connection
        pending = Task.detached(priority: .utility) {
            await previous?.value
            await operation(connection)
        }
    }

    private static func milliseconds(_ seconds: TimeInterval) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        let milliseconds = seconds * 1_000
        return milliseconds < Double(Int.max) ? Int(milliseconds) : Int.max
    }
}
