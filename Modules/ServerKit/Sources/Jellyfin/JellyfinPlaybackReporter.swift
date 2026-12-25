import Foundation
import JellyfinAPI
import OpenAPIRuntime
import OpenAPIURLSession
import SongbirdModels
import os

/// The delivery method Jellyfin should associate with a playback session.
public typealias JellyfinPlaybackMethod = MusicPlaybackMethod

/// Sends playback events in order without making playback wait for the server.
public actor JellyfinPlaybackReporter: MusicPlaybackReporting {
    private let client: JellyfinAPI.Client
    private let logger = Logger(subsystem: "me.joshpatra.songbird", category: "playback-reporting")
    private var pendingReport: Task<Void, Never>?
    private let userId: String

    /// Creates a reporter using the connection's authentication and the supplied transport.
    public init(
        connection: JellyfinConnection,
        transport: any ClientTransport = URLSessionTransport.api
    ) {
        client = connection.makeClient(transport: transport)
        userId = connection.userId
    }

    /// Enqueues a playback-start report and returns without waiting for its delivery.
    public func started(
        track: PlayableTrack,
        playSessionId: String,
        positionSeconds: TimeInterval,
        isPaused: Bool,
        method: JellyfinPlaybackMethod
    ) async {
        let payload = Components.Schemas.PlaybackStartInfo(
            canSeek: true,
            itemId: track.id,
            isPaused: isPaused,
            positionTicks: Self.ticks(for: positionSeconds),
            playMethod: .init(value1: Self.playMethod(for: method)),
            playSessionId: playSessionId
        )
        await JellyfinPlayingFavorites.shared.reported(
            .init(userId: userId, itemId: track.id), session: playSessionId, position: positionSeconds)
        enqueue(operationID: Operations.ReportPlaybackStart.id) { [client] in
            let response = try await client.reportPlaybackStart(body: .json(.init(value1: payload)))
            _ = try response.noContent
        }
    }

    /// Enqueues the current position and pause state without waiting for delivery.
    public func progress(
        track: PlayableTrack,
        playSessionId: String,
        positionSeconds: TimeInterval,
        isPaused: Bool,
        method: JellyfinPlaybackMethod
    ) async {
        let payload = Components.Schemas.PlaybackProgressInfo(
            canSeek: true,
            itemId: track.id,
            isPaused: isPaused,
            positionTicks: Self.ticks(for: positionSeconds),
            playMethod: .init(value1: Self.playMethod(for: method)),
            playSessionId: playSessionId
        )
        enqueue(operationID: Operations.ReportPlaybackProgress.id) { [client] in
            let response = try await client.reportPlaybackProgress(body: .json(.init(value1: payload)))
            _ = try response.noContent
        }
    }

    /// Enqueues a playback-stop report after previously enqueued events.
    public func stopped(
        track: PlayableTrack,
        playSessionId: String,
        positionSeconds: TimeInterval
    ) async {
        let payload = Components.Schemas.PlaybackStopInfo(
            itemId: track.id,
            positionTicks: Self.ticks(for: positionSeconds),
            playSessionId: playSessionId
        )
        let favorite = JellyfinPlayingFavorites.Key(userId: userId, itemId: track.id)
        enqueue(operationID: Operations.ReportPlaybackStopped.id) { [client, userId] in
            let response = try await client.reportPlaybackStopped(body: .json(.init(value1: payload)))
            _ = try response.noContent
            // Jellyfin has now saved the play, with the favorite flag it read when the song started. A heart or
            // unheart given during the song goes again, after that save and never before it.
            guard
                let change = await JellyfinPlayingFavorites.shared.stopped(favorite, session: playSessionId)
            else { return }
            if change.isFavorite {
                _ = try await client.markFavoriteItem(
                    .init(
                        path: .init(itemId: track.id), query: .init(userId: userId)
                    )
                ).ok
            } else {
                _ = try await client.unmarkFavoriteItem(
                    .init(
                        path: .init(itemId: track.id), query: .init(userId: userId)
                    )
                ).ok
            }
        }
    }

    private func enqueue(
        operationID: String,
        operation: @escaping @Sendable () async throws -> Void
    ) {
        let previousReport = pendingReport
        let logger = logger
        pendingReport = Task.detached(priority: .utility) {
            await previousReport?.value
            do {
                try await operation()
            } catch {
                logger.error("\(operationID, privacy: .public) failed: \(String(describing: error), privacy: .private)")
            }
        }
    }

    private static func playMethod(for method: JellyfinPlaybackMethod) -> Components.Schemas.PlayMethod {
        switch method {
        case .directPlay: .directPlay
        case .transcode: .transcode
        }
    }

    private static func ticks(for seconds: TimeInterval) -> Int64 {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        let ticks = seconds * 10_000_000
        guard ticks < Double(Int64.max) else { return .max }
        return Int64(ticks)
    }
}
