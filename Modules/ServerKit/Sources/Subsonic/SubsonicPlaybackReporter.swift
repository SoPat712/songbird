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
        /// The server never heard of the start, which may be sent again. The play still dates from it.
        var startWasLost = false
        /// Where in the song the play began. One paused past the middle when iOS closed the app has counted by then, and
        /// what is left of the song doesn't count again.
        var start: TimeInterval = 0
        /// The last position heard of, and when, to tell playing on from a jump through the song.
        var position: TimeInterval = 0
        var heardAt: ContinuousClock.Instant
        var isPaused = false
        /// The play has been submitted, which happens once, as soon as enough of the song has gone by. Decided at its
        /// stop alone, a song heard almost to its end and started again, or paused when iOS closed the app, counted
        /// for nothing.
        var isCounted = false
    }

    private let connection: SubsonicConnection
    private let now: @Sendable () -> ContinuousClock.Instant
    private var sessions: [String: Session] = [:]
    private var finished: Set<String> = []
    private var finishedOrder: [String] = []
    private var pending: Task<PlaybackReportDelivery, Never>?

    /// Creates a reporter sharing the connection's transport and extension discovery.
    public init(connection: SubsonicConnection) { self.init(connection: connection, now: { .now }) }

    init(connection: SubsonicConnection, now: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.connection = connection
        self.now = now
    }

    /// Enqueues one now-playing notification per playback session and optional rich playback state.
    public func started(
        track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval,
        isPaused: Bool, method: MusicPlaybackMethod
    ) async {
        _ = enqueue(.started(positionSeconds: positionSeconds, isPaused: isPaused), track, playSessionId)
    }

    /// Enqueues position and pause state when the server offers playback reports.
    public func progress(
        track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval,
        isPaused: Bool, method: MusicPlaybackMethod
    ) async {
        _ = enqueue(.progress(positionSeconds: positionSeconds, isPaused: isPaused), track, playSessionId)
    }

    /// Enqueues a final playback state and one completed scrobble, suppressing duplicate stops.
    public func stopped(track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval) async {
        _ = enqueue(.stopped(positionSeconds: positionSeconds), track, playSessionId)
    }

    /// A play heard offline and delivered later: one scrobble dated when it was heard, if enough of it was. Without the date the server
    /// filed it under the moment the phone came back online, and a morning's offline listening landed in one minute
    /// of its history. No now-playing notice and no playback state, since nothing is playing now.
    public func heardEarlier(
        track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval, startedAt: Date
    ) async {
        _ = enqueue(.heardEarlier(positionSeconds: positionSeconds, startedAt: startedAt), track, playSessionId)
    }

    /// Sends a report after those before it and says what became of it, for a caller that keeps plays until the
    /// server has them. After `.notSent` the same report can be delivered again.
    public func deliver(
        _ event: PlaybackReportEvent, track: PlayableTrack, playSessionId: String
    ) async -> PlaybackReportDelivery {
        guard let report = enqueue(event, track, playSessionId) else { return .sent }
        let delivery = await report.task.value
        guard delivery == .notSent else { return delivery }
        switch event {
        case .started: sessions[playSessionId]?.startWasLost = true
        case .progress: sessions[playSessionId]?.isCounted = report.previousSession?.isCounted ?? false
        case .stopped, .heardEarlier:
            sessions[playSessionId] = report.previousSession
            finished.remove(playSessionId)
            finishedOrder.removeAll { $0 == playSessionId }
        }
        return delivery
    }

    /// Tells of a play whose first reports this reporter didn't see, or saw too late to be of now: when and where in the
    /// song it began, and whether the server has already been told that it counts.
    public func takeUp(_ playSessionId: String, startedAt: Date, from position: TimeInterval, isCounted: Bool) {
        guard let session = sessions[playSessionId] else { return }
        sessions[playSessionId] = Session(
            songID: session.songID, startedAt: startedAt, startWasLost: session.startWasLost, start: position,
            position: session.position, heardAt: session.heardAt, isPaused: session.isPaused, isCounted: isCounted)
    }

    /// Whether a play still going on has been submitted.
    public func hasCounted(_ playSessionId: String) -> Bool { sessions[playSessionId]?.isCounted ?? false }

    private struct Report {
        let task: Task<PlaybackReportDelivery, Never>
        /// What was known of the session before this report, to go back to when a stop wasn't sent.
        let previousSession: Session?
    }

    /// Nil when the report has nothing to say to the server: a repeated start or stop, or a session it doesn't know.
    private func enqueue(_ event: PlaybackReportEvent, _ track: PlayableTrack, _ playSessionId: String) -> Report? {
        let session = sessions[playSessionId]
        let task: Task<PlaybackReportDelivery, Never>
        switch event {
        case .started(let position, let isPaused):
            guard !finished.contains(playSessionId), session?.startWasLost ?? true else { return nil }
            sessions[playSessionId] = Session(
                songID: track.id, startedAt: session?.startedAt ?? .now, start: position, position: position,
                heardAt: now(), isPaused: isPaused)
            task = enqueue { sender in
                try await sender.writingClient.scrobble(id: track.id, submission: false)
                await Self.reportState(isPaused ? .paused : .playing, of: track.id, at: position, to: sender)
            }
        case .progress(let position, let isPaused):
            guard let session, session.songID == track.id else { return nil }
            // Reached by playing on: a jump past the middle and back again isn't a listen.
            let counts =
                !session.isCounted && Self.counts(position - session.start, of: track.duration)
                && (0...Self.longestStep(after: session.heardAt.duration(to: now()), wasPaused: session.isPaused))
                    .contains(position - session.position)
            sessions[playSessionId]?.position = position
            sessions[playSessionId]?.heardAt = now()
            sessions[playSessionId]?.isPaused = isPaused
            if counts { sessions[playSessionId]?.isCounted = true }
            task = enqueue { sender in
                await Self.reportState(isPaused ? .paused : .playing, of: track.id, at: position, to: sender)
                guard counts else { return }
                try await sender.writingClient.scrobble(id: track.id, time: session.startedAt, submission: true)
            }
        case .stopped(let position):
            guard let session, session.songID == track.id else { return nil }
            sessions[playSessionId] = nil
            finish(playSessionId)
            task = enqueue { sender in
                await Self.reportState(.stopped, of: track.id, at: position, to: sender)
                guard !session.isCounted, Self.counts(position - session.start, of: track.duration) else { return }
                try await sender.writingClient.scrobble(id: track.id, time: session.startedAt, submission: true)
            }
        case .heardEarlier(let position, let startedAt):
            // A session that began while online closes as any other; its start was already dated then.
            if session != nil { return enqueue(.stopped(positionSeconds: position), track, playSessionId) }
            guard !finished.contains(playSessionId) else { return nil }
            finish(playSessionId)
            guard Self.counts(position, of: track.duration) else { return nil }
            task = enqueue { try await $0.writingClient.scrobble(id: track.id, time: startedAt, submission: true) }
        }
        return Report(task: task, previousSession: session)
    }

    /// The rich playback state, which only says what is playing now: losing one costs nothing, so it never decides
    /// whether a report was sent.
    private static func reportState(
        _ state: SwiftSonicClient.PlaybackReportState, of songID: String, at position: TimeInterval,
        to connection: SubsonicConnection
    ) async {
        guard SubsonicConnection.supports("playbackReport", in: connection.serverCapabilities) else { return }
        try? await connection.writingClient.reportPlayback(
            mediaId: songID, positionMs: milliseconds(position), state: state, ignoreScrobble: true)
    }

    /// How far a playing song can have come since its last report, `elapsed` ago; a longer way was a jump. It says
    /// where it is every ten seconds, and once a minute in Low Power Mode while the app is off the screen. Time spent
    /// paused brings a song no further.
    static func longestStep(after elapsed: Duration, wasPaused: Bool = false) -> TimeInterval {
        wasPaused ? 30 : max(30, elapsed / .seconds(1) + 5)
    }

    /// Whether a play that went on for `heard` seconds counts: half the song or four minutes, whichever is less. A song
    /// whose length isn't known needs the four minutes.
    public static func counts(_ heard: TimeInterval, of duration: TimeInterval?) -> Bool {
        guard heard.isFinite else { return false }
        let needed = duration.flatMap { $0.isFinite && $0 > 0 ? min($0 / 2, 240) : nil } ?? 240
        return heard >= needed
    }

    func waitForPendingReports() async { _ = await pending?.value }

    private func finish(_ playSessionId: String) {
        finished.insert(playSessionId)
        finishedOrder.append(playSessionId)
        if finishedOrder.count > 2_048 { finished.remove(finishedOrder.removeFirst()) }
    }

    private func enqueue(
        _ operation: @escaping @Sendable (SubsonicConnection) async throws -> Void
    ) -> Task<PlaybackReportDelivery, Never> {
        let previous = pending
        let connection = connection
        let task = Task.detached(priority: .utility) { () -> PlaybackReportDelivery in
            _ = await previous?.value
            do {
                try await connection.loadCapabilities()
            } catch {
                // Nothing of the report itself went out.
                return .notSent
            }
            do {
                try await operation(connection)
                return .sent
            } catch {
                return PlaybackReportDelivery(failure: error)
            }
        }
        pending = task
        return task
    }

    private static func milliseconds(_ seconds: TimeInterval) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        let milliseconds = seconds * 1_000
        return milliseconds < Double(Int.max) ? Int(milliseconds) : Int.max
    }
}
