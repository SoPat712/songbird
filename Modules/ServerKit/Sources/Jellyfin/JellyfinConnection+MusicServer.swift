import Foundation
import SongbirdModels

extension JellyfinConnection {
    /// Creates this connection's library behind the app's server-neutral interfaces.
    public var musicLibrary: any MusicLibraryClient {
        JellyfinLibrary(connection: self)
    }

    /// Creates the server's stream resolver with the current quality and playback session providers.
    public func musicStreamResolver(
        settings: StreamingQualitySettings = StreamingQualitySettings(),
        networkKind: @escaping @Sendable () -> NetworkKind,
        audioCodec: @escaping @Sendable (PlayableTrack) -> String? = { _ in nil },
        playSessionId: @escaping @Sendable () -> String = { UUID().uuidString }
    ) -> any MusicStreamResolving {
        JellyfinStreamResolver(
            connection: self, settings: settings, networkKind: networkKind,
            audioCodec: audioCodec, playSessionId: playSessionId
        )
    }

    /// Creates the server's ordered, nonblocking playback reporter.
    public func musicPlaybackReporter() -> any MusicPlaybackReporting {
        JellyfinPlaybackReporter(connection: self)
    }
}
